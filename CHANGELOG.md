# Изменения

## Следующая iOS-сборка · build 3

- Face ID/код запоминается на 30 минут для того же компьютера; настройку можно отключить.
- Подтверждение сбрасывается Stop, сменой профиля и перезапуском. Срок не продлевается reconnect; SSH host pin проверяется всегда.
- Исправлен запуск обычной macOS-сборки системным Bash без дополнительных public-build flags.

## 0.1.0 — developer alpha, 7 декабря 2026

- Первое публичное дерево исходников ORIUM под Apache-2.0.
- iPhone/macOS workspace: pinned SSH, LAN/relay, terminal/tmux, localhost projects.
- Shared collector, SQLite history schema 2, графики/экспорт, локальные правила и события; atomic open/migration.
- Read-only Git, developer tools, native process view, one-shot screen preview.
- WidgetKit и CPU Live Activity; optional APNs foundation, доставка ещё не принята.
- Компактные offline installers, checksums, license inventory и Rust CI.
- Русский README и English overview, архитектурные схемы и измеренные графики.

Статус функций и устройств — в [README](README.md) и [TESTING](TESTING.md). Номер alpha-пакета и его exact provenance записываются отдельно в release manifest.
