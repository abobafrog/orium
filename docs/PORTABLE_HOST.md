# ORIUM Host для Linux и Windows

Это переносимый **foreground CLI**, а не завершённое настольное приложение для обеих ОС. Прежние имена crates и `zvyaz-mac-agent` сохранены для совместимости.

## Что проверено

- Linux arm64: сборка и настоящий запуск в отдельном контейнере.
- Linux x86_64: сборка, запуск и проверка конфигурации на Ubuntu владельца. По отдельному разрешению запущен тестовый Host с выделенным loopback SSH. Через интернет проверены WSS/TLS, SSH pin и отказ неизвестному ключу. Терминал владельца и localhost на физическом iPhone ещё ожидают подтверждения.
- Windows x86_64: выполнены cross-check и полная сборка `.exe` с MinGW. На Windows бинарник ещё не запускался. GUI, установщик, DPAPI, Windows-служба, собственный ConPTY и нативный сборщик метрик не реализованы.

Артефакты: `build/releases/windows-x86_64/orium-host.exe`, `build/releases/linux-x86_64/orium-host-expiring`. Контрольные суммы — `build/releases/checksums.json`.

## Использование CLI

Сборка: `cargo build --locked -p zvyaz-mac-agent --bin orium-host`.

- `orium-host install` — Windows-only установка бинарного файла в `%LOCALAPPDATA%\ORIUM\versions\0.1.0\orium-host.exe`, без запуска агента или системных изменений. Повтор идентичного файла допустим; другой файл той же версии не перезаписывается.
- `orium-host information` — версия, ОС, архитектура бинарника и возможности транспорта, без секретов.
- `orium-host check -` — проверка JSON из stdin; без открытия sockets и изменения служб.
- `orium-host run -` — foreground-запуск выбранных транспортов. После JSON нужно закрыть stdin.
- `--supervised` — внутренний режим оболочки с ограниченным length-prefixed вводом; закрытие родительского канала останавливает дочерний процесс и listener.

Пример без секретов, только для явно выбранного LAN endpoint:

```json
{"version":1,"ssh":"127.0.0.1:22","lan":"192.168.1.20:19231"}
```

`relay` — необязательный объект прежней схемы RelayCredentials. `expires_at` — необязательный Unix timestamp не более чем на 30 дней вперёд. По сроку закрываются и уже открытые транспорты. Реальные тесты дочернего процесса проверяют deadline, EOF родителя, заблокированную передачу и освобождение listener.

Секреты не передаются в аргументах, не печатаются и не сохраняются самим CLI. Защищённое хранение — обязанность вызывающей оболочки. Windows DPAPI adapter пока отсутствует. CLI не устанавливает OpenSSH, не меняет службы, firewall, authorized_keys или VPN. На Windows используется заранее настроенный системный OpenSSH; tmux в профиле iPhone следует отключить.

## LAN в приложениях

На Mac: «Настройки → Прямое LAN-подключение», собственный частный числовой адрес и порт, затем явное подтверждение включения. По умолчанию выключено.

На iPhone: «Настройки → Прямое подключение по LAN», тот же endpoint и «Использовать LAN». Для возврата — «Использовать Relay». Старые профили остаются на Relay; ключ и SSH pin не меняются.

Разрешены RFC1918 IPv4, IPv6 ULA и loopback для тестов. Имена, публичные, wildcard, mapped и link-local адреса запрещены. Только обычная маршрутизация ОС: ORIUM не меняет Happ, DNS или маршруты и не обходит VPN. Если Happ не пропускает адрес, нужно вернуться на Relay, а не перенастраивать сеть автоматически. Discovery и автоматического fallback пока нет.

LAN использует SSH поверх TCP с тем же обязательным host pin и аутентификацией ключом. Это отдельный транспорт; проверка TLS у внешнего WSS Relay не отключается. Назначение Host — только numeric loopback SSH; разрешённые веб-туннели также ограничены numeric loopback.

Пределы: 4 одновременных потока, 8 новых подключений в минуту, до часа на поток, ограниченные duplex-буферы 64 KiB. Закрытие приложения/отмена завершают listener и заблокированный ввод-вывод. Физическая LAN-проверка при включённом Happ ещё не выполнена; loopback fixture её не заменяет.

Структурированный мониторинг macOS не объявляется работающим на Linux/Windows. Недоступные метрики не подменяются значениями.

## Подпись macOS

Скрипт сборки теперь использует существующую Apple Development identity, если найдена ровно одна. `ORIUM_CODESIGN_IDENTITY=-` явно выбирает ad-hoc. Bundle/Keychain IDs сохранены, ACL не ослабляются. Проверен отдельный signed bundle с прежней Team; это не Developer ID/notarized distribution. После смены канала подписи macOS может один раз попросить доступ к прежнему Keychain item. Отсутствие повторных запросов требует отдельной runtime-проверки.

Источники: [Tokio IO](https://docs.rs/tokio/latest/tokio/io/fn.copy_bidirectional.html), [Microsoft OpenSSH](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse), [Apple Code Signing Guide](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Procedures/Procedures.html). Установка Windows OpenSSH может открыть firewall rule; ORIUM её не выполняет.


## Windows-пакет alpha: одна команда после распаковки

Архив: `build/releases/ORIUM-Host-Windows-x86_64-alpha-20261206-brand.zip`. Внутри только x86_64 PE32+ `orium-host.exe`, `INSTALL.txt` и SHA256SUMS. Секретов и профилей нет. На Windows в PowerShell каталога после распаковки:

```powershell
.\orium-host.exe install
& "$env:LOCALAPPDATA\ORIUM\versions\0.1.0\orium-host.exe" information
```

Первая строка — установка, вторая — отдельная проверка. Установка не требует администратора, не меняет ExecutionPolicy/Defender/SmartScreen, PATH, службы, firewall, SSH, VPN или автозапуск. Выбор пути из LOCALAPPDATA проверяется на reparse points; файл создаётся исключительно через create_new, копия сравнивается побайтово, существующий другой файл сохраняется. Сам CLI не хранит конфигурацию/ключи. Это **не** готовое сопряжение: loopback-only Windows OpenSSH, ключ доверенного устройства, отдельный маршрут и SSH pin ещё нужно подготовить и физически проверить; tmux выключается в профиле Windows. Ни профиль Mac, ни Ubuntu повторно использовать нельзя.

Новый `.exe` с install cross-built офлайн существующим MinGW toolchain. Локальные fixture-тесты проверяют идемпотентность, отказ перезаписи, пустого файла и symlink. Windows API-ветка компилируется, но ещё не запускалась на Windows; Authenticode-подпись отсутствует. Архив и PE headers/SHA256/состав проверены локально. Публичная установка через HTTPS одной командой требует отдельно согласованного размещения релиза; адреса/сервера не менялись, `irm | iex` не предлагается как опубликованный путь.

Контрольная сумма перед запуском: `Get-FileHash .\orium-host.exe -Algorithm SHA256` ([Microsoft Get-FileHash](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/get-filehash?view=powershell-5.1)). Сверяйте с доверенной копией, а не только файлом из того же архива. ExecutionPolicy не обходится и не изменяется ([Microsoft](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies/)).
