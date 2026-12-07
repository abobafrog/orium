#!/usr/bin/env python3
"""Package the locally cross-built Windows alpha; no upload or secret files."""
import argparse
import hashlib
import json
import re
from pathlib import Path
import struct
import zipfile

ROOT = Path(__file__).resolve().parents[1]
INSTALL_TEXT = """ORIUM Host — Windows x86_64 developer alpha

Распакуйте архив в отдельную папку. В PowerShell этой папки выполните:

.\\orium-host.exe install

Без администратора, службы, автозапуска, изменений PATH, SSH, firewall или VPN.
Агент копируется в %LOCALAPPDATA%\\ORIUM\\versions\\0.1.0\\orium-host.exe.
Повторная установка того же файла допустима; другой файл той же версии не перезаписывается.
Для проверки установленного агента:

& \"$env:LOCALAPPDATA\\ORIUM\\versions\\0.1.0\\orium-host.exe\" information

Это установка бинарного файла, а не готового удалённого доступа. Требуются отдельно
согласованные loopback-only OpenSSH, ключ доверенного iPhone, host pin и маршрут Relay.
Профиль Mac/Ubuntu не переносите на Windows. tmux на Windows нужно отключить.
Установщик не создаёт/не сохраняет профили и не передаёт приватные ключи.
Профиль можно импортировать из stdin командой `profile-import -`: JSON проверяется и
сохраняется только в зашифрованном DPAPI-файле текущего пользователя Windows.
Существующий профиль не перезаписывается. `profile-check` проверяет расшифровку и
валидность без открытия портов. `run-saved` запускает явно настроенный профиль.
Файлы исходного JSON после импорта удаляйте самостоятельно после проверки.
`gui` открывает необязательную Windows Forms оболочку: импорт, запуск и остановка.
Закрытие окна останавливает дочерний Rust Host; сеть/секреты обрабатывает Rust.
ExecutionPolicy не меняется и не обходится. Наличие GUI на вашей Windows требует проверки.
Windows-служба и нативный мониторинг Windows пока не реализованы.
Happ должен оставаться включённым. Не отключайте Defender/SmartScreen или TLS.

Сборка проверена cross-build; на физической Windows ещё не запускалась.
Файлы не подписаны Authenticode. Публичные пакеты: https://github.com/abobafrog/orium-releases.
Перед запуском сверьте SHA256 файла с доверенной копией контрольной суммы:
Get-FileHash .\\orium-host.exe -Algorithm SHA256

Удаление: вручную удалите только каталог этой версии после остановки агента.
Не удаляйте свои отдельно созданные профили или SSH-ключи вместе с ним.
"""

def validate_binary(data: bytes):
    if not 1024 <= len(data) <= 128 * 1024 * 1024 or data[:2] != b'MZ':
        raise ValueError('expected bounded Windows PE executable')
    offset = struct.unpack_from('<I', data, 0x3c)[0]
    if offset + 26 > len(data) or data[offset:offset+4] != b'PE\0\0':
        raise ValueError('invalid PE header')
    if struct.unpack_from('<H', data, offset+4)[0] != 0x8664 or struct.unpack_from('<H', data, offset+24)[0] != 0x20b:
        raise ValueError('expected x86_64 PE32+')


def package(binary: Path, destination: Path, install_version: str = "0.1.0", third_party_notices: bytes | None = None):
    if not third_party_notices or len(third_party_notices)>8*1024*1024:
        raise ValueError("bounded third-party license texts are required")
    if not re.fullmatch(r"[0-9][A-Za-z0-9.-]{0,63}",install_version):
        raise ValueError("invalid install version")
    if binary.is_symlink() or not binary.is_file():
        raise ValueError('binary must be a regular file')
    if binary.stat().st_size > 128*1024*1024:
        raise ValueError('binary too large')
    data = binary.read_bytes()
    validate_binary(data)
    digest = hashlib.sha256(data).hexdigest()
    destination.parent.mkdir(parents=True, exist_ok=True)
    with destination.open('xb') as stream:
        with zipfile.ZipFile(stream, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
            entries = {'orium-host.exe':data,'INSTALL.txt':INSTALL_TEXT.replace('0.1.0',install_version).encode('utf-8'), 'SHA256SUMS.txt':f'{digest}  orium-host.exe\n'.encode(), 'LICENSE.txt':(ROOT/'LICENSE').read_bytes(), 'THIRD-PARTY-NOTICES.txt':third_party_notices}
            for name, value in entries.items():
                info = zipfile.ZipInfo(name, date_time=(2026,12,6,0,0,0))
                info.external_attr = 0o100644 << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(info, value, compresslevel=9)
    with zipfile.ZipFile(destination) as archive:
        if archive.testzip() is not None or archive.read('orium-host.exe') != data:
            raise ValueError('package verification failed')
    return {'version':1,'install_version':install_version,'platform':'windows-x86_64','binary_sha256':digest,'package_sha256':hashlib.sha256(destination.read_bytes()).hexdigest(),'files':list(entries),'windows_runtime_verified':False,'public_download_published':False}

if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--binary',type=Path,default=ROOT/'build/releases/windows-x86_64/orium-host-stripped.exe')
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--install-version',default='0.1.0')
    parser.add_argument('--third-party-notices',type=Path,required=True)
    args=parser.parse_args()
    print(json.dumps(package(args.binary,args.output,args.install_version,args.third_party_notices.read_bytes()),indent=2))
