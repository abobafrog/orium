# ORIUM Host: Linux и Windows

Host использует общий Rust transport и pinned SSH на iPhone. Он подключает stream только к явно настроенному numeric loopback SSH endpoint. Внутренние crate names сохранены для совместимости.

## Реализовано

- Linux: foreground CLI, direct LAN/relay, native collector/history, подготовленные systemd user templates.
- Windows: x86_64 CLI, per-user installer, DPAPI profile import/check/run, необязательная Windows Forms GUI.
- Windows-служба, собственный ConPTY и нативный Windows collector пока отсутствуют. Терминал использует отдельно настроенный системный OpenSSH; tmux на Windows нужно отключить.

## Сборка и проверки

```sh
cargo build --locked -p zvyaz-mac-agent --bin orium-host
```

Linux release workflow собирает exact SHA нативно на Ubuntu 22.04 и выполняет read-only information smoke. Windows release workflow cross-builds x86_64 GNU на Ubuntu с MinGW; он не запускает Windows EXE. Последние installer/GUI/SSH требуют приёмки на пользовательской Windows/Ubuntu. [Матрица](../TESTING.md).

## CLI

- `orium-host information` — версия, ОС и архитектура, без конфигурации и секретов.
- `orium-host check -` — проверить JSON из stdin без sockets/служб.
- `orium-host run -` — foreground-запуск выбранных transport после закрытия stdin.
- `orium-host install` — Windows per-user install без запуска/служб/PATH.
- `profile-import -`, `profile-check`, `run-saved` — Windows DPAPI adapter текущего пользователя.
- `gui` — необязательная Windows GUI; закрытие останавливает дочерний Rust Host.
- `--supervised` — внутренний bounded length-prefixed IPC, EOF останавливает child/listener.

JSON без секретов, только пример явно выбранного LAN bind:

```json
{"version":1,"ssh":"127.0.0.1:22","lan":"192.168.1.20:19231"}
```

Адрес LAN нужно заменить своим допустимым интерфейсом; это не автоматическая настройка сети. Remote services остаются numeric loopback. `relay` — optional scoped routing credentials; `expires_at` проверяется endpoint. Credentials не следует передавать через аргументы или публиковать в логах.

Установка пакета не устанавливает OpenSSH, не разрешает ключи и не меняет firewall, authorized_keys, login items, сон или VPN. Доступ настраивает владелец отдельно. [Offline install](OFFLINE_INSTALL.md), [security](../SECURITY.md).
