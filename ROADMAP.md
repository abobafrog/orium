# План развития

Статус на 10 декабря 2026. Реализация, локальная проверка и приёмка на устройствах — разные этапы. [Матрица проверок](TESTING.md).

## Реализовано

- Общий byte-stream transport, direct LAN и WSS relay с end-to-end pinned SSH.
- Нативные iPhone/Mac интерфейсы, PTY/SwiftTerm, tmux reconnect, loopback web projects.
- SFTP file browser: папки, загрузка/скачивание, прогресс/отмена; локальные fixtures, физическая приёмка ещё нужна.
- Shared Rust collector, нативные метрики macOS/Linux, история SQLite schema 2, графики/экспорт, локальные правила и события.
- Read-only Git, process/port tools, Docker inventory, HTTP Doctor, Pocket DevTools, one-shot screen preview.
- Windows Win32 snapshot: CPU, физическая RAM, системный диск, uptime; iPhone экран с ограниченным опросом. Код и локальные проверки не означают Windows runtime acceptance.
- Менеджер устройств Mac: имена в Keychain, точная проверка OS SSH-grant, срок доверия, подтверждение отзыва и продолжение незавершённого отзыва.
- QR/enrollment foundation и ограниченный issuer; до завершённой модели доверия остаются перечисленные ниже проверки.
- WidgetKit и CPU Live Activity; optional APNs registration/provider без заявления о принятой доставке.
- Установщики macOS/Linux/Windows, checksums, license inventory, offline installation, CI.

## Ближайшая приёмка

- [ ] Физический iPhone: новая история/правила, process actions, widgets, Dynamic Island.
- [ ] APNs: платная Developer Program, корректные entitlements, физическая доставка и lifecycle.
- [ ] Linux: установка актуального пакета на пользовательской Ubuntu, history/systemd lifecycle.
- [ ] Windows: приёмка актуального installer, GUI/DPAPI/SSH и нового нативного read-only snapshot на физической системе; runtime CI ещё не выполнен.
- [ ] Полная матрица background/lock/auth/reconnect, четыре terminal renderer, hostile output.
- [ ] Многосуточные ресурсные тесты, battery/energy, system-wide memory и frame latency.
- [ ] Release signing: Developer ID/notarization, Authenticode, воспроизводимые toolchains и provenance.

## Безопасность и доверие

- [ ] Endpoint + relay enforced expiry, rotation, replay/revoke/restart matrix.
- [ ] Физическая приёмка менеджера доверенных устройств Mac: переименование, повторная выдача, истечение, отзыв и перезапуск. Автоматическое удаление OS SSH-ключей не входит в менеджер.
- [ ] Независимый security review SSH/FFI/terminal/web/enrollment boundaries.
- [ ] Дополнительные внешние relay quotas и fault/load acceptance без изменения VPN/системных маршрутов.

## Расширение продукта

- [ ] Физическая приёмка SFTP picker/export, больших файлов и background/revoke; Windows SFTP compatibility.
- [ ] Полноценный remote desktop вместо одиночного JPEG preview.
- [ ] Более полная Git diff matrix и дальнейшие инструменты рабочего пространства.
- [ ] Дистрибуция iOS через подходящий канал после signing/device acceptance.

Публичные сроки не обещаны. Новые функции не должны обходить SSH pin, TLS trust, loopback allowlist или согласие владельца на изменение ОС.
