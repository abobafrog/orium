#!/usr/bin/env python3
"""Read-only candidate verification; optional private, read-only DMG mount.

Does not install/launch applications, register services or contact a public Host.
Use trusted SHA256SUMS obtained independently to authenticate a downloaded bundle.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tarfile
import tempfile
import zipfile


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def verify(root, mount_dmg=False):
    root = root.resolve(strict=True)
    checked = set()
    for line in (root / 'SHA256SUMS.txt').read_text().splitlines():
        expected, name = line.split('  ', 1)
        path = root / name
        if path.is_symlink() or not path.is_file() or not path.resolve().is_relative_to(root) or name in checked:
            raise ValueError('unsafe checksum entry')
        if digest(path) != expected:
            raise ValueError('checksum mismatch: ' + name)
        checked.add(name)
    actual = {p.relative_to(root).as_posix() for p in root.rglob('*') if p.is_file()} - {'SHA256SUMS.txt'}
    if checked != actual:
        raise ValueError('unchecked candidate files')
    manifest = json.loads((root / 'release.json').read_text())
    audit = json.loads((root / 'rustsec.json').read_text())
    if manifest['publicly_published'] or audit['vulnerabilities']['count'] or manifest['cargo_lock_sha256'] != digest(root / 'Cargo.lock'):
        raise ValueError('invalid candidate security metadata')
    inventory=json.loads((root/'THIRD-PARTY-NOTICES/inventory.json').read_text())
    for package in inventory:
        if set(package['texts']) != {text['original'] for text in package['resolved_texts']}:
            raise ValueError('incomplete license associations')
        for text in package['resolved_texts']:
            path=root/'THIRD-PARTY-NOTICES'/text['file']
            if not path.resolve().is_relative_to(root/'THIRD-PARTY-NOTICES') or digest(path)!=text['sha256']:
                raise ValueError('deduplicated license text mismatch')
    reports = {}
    for platform, item in manifest['platforms'].items():
        asset = root / item['asset']
        if asset.name != item['asset'] or asset.name not in checked:
            raise ValueError('unsafe release asset')
        if platform == 'windows':
            with zipfile.ZipFile(asset) as archive:
                if len(archive.infolist()) != 5 or set(archive.namelist()) != {'orium-host.exe', 'INSTALL.txt', 'SHA256SUMS.txt', 'LICENSE.txt', 'THIRD-PARTY-NOTICES.txt'} or archive.testzip() is not None:
                    raise ValueError('invalid Windows archive')
                binary = archive.read('orium-host.exe')
                binary_hash = hashlib.sha256(binary).hexdigest()
                if binary_hash != item['input_binary_sha256'] or binary_hash != item['binary_sha256'] or archive.read('SHA256SUMS.txt').decode() != f'{binary_hash}  orium-host.exe\n':
                    raise ValueError('Windows binary hash mismatch')
                if item['install_version'] != manifest['release'] or item['install_version'] not in archive.read('INSTALL.txt').decode():
                    raise ValueError('Windows installation directory/version mismatch')
            reports[platform] = 'ZIP and executable hashes verified; runtime not executed'
        elif platform == 'linux':
            with tarfile.open(asset) as archive:
                members = archive.getmembers()
                if len(members) != 7 or {m.name for m in members} != {'orium-host', 'orium-monitor', 'INSTALL.txt', 'install.sh', 'BINARY-SHA256SUMS.txt', 'LICENSE.txt', 'THIRD-PARTY-NOTICES.txt'}:
                    raise ValueError('invalid Linux archive')
                for member in members:
                    if not member.isfile() or not 1 <= member.size <= 128*1024*1024:
                        raise ValueError('unsafe Linux archive entry')
                    with archive.extractfile(member) as stream:
                        if hashlib.sha256(stream.read()).hexdigest() != item['files'][member.name]:
                            raise ValueError('Linux binary hash mismatch')
            reports[platform] = 'tar members and executable hashes verified'
        elif platform == 'macos' and mount_dmg:
            with tempfile.TemporaryDirectory(prefix='orium-release-mount-') as temporary:
                point = Path(temporary) / 'volume'
                point.mkdir()
                mounted = False
                try:
                    subprocess.run(['hdiutil', 'attach', '-quiet', '-readonly', '-nobrowse', '-mountpoint', str(point), str(asset)], check=True, timeout=60)
                    mounted = True
                    app = point / 'ORIUM Host.app'
                    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True, timeout=30)
                    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
                    if info['CFBundleVersion'] != item['build']:
                        raise ValueError('DMG bundle version mismatch')
                    for entry in ['LICENSE.txt', 'RELEASE-NOTES.txt', 'THIRD-PARTY-NOTICES/inventory.json']:
                        if not (point / entry).is_file():
                            raise ValueError('missing DMG documentation/licenses')
                    if (point / 'Applications').readlink() != Path('/Applications'):
                        raise ValueError('invalid Applications link')
                    reports[platform] = 'read-only DMG mount, signature, build and licenses verified; no install/launch'
                finally:
                    if mounted:
                        subprocess.run(['hdiutil', 'detach', '-quiet', str(point)], check=True, timeout=30)
        else:
            reports[platform] = 'asset checksum verified'
    return {'version': 1, 'release': manifest['release'], 'checked_files': len(checked), 'rustsec_vulnerabilities': 0, 'platforms': reports}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--mount-dmg', action='store_true')
    args = parser.parse_args()
    print(json.dumps(verify(args.candidate, args.mount_dmg), indent=2))


if __name__ == '__main__':
    main()
