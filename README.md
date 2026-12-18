<p align="center"><a href="README.en.md">English</a> · <b>Русский</b></p>

![ORIUM — Beyond distance](docs/assets/hero.svg)

<p align="center">
<a href="https://github.com/abobafrog/orium/actions/workflows/checks.yml"><img alt="Rust checks" src="https://github.com/abobafrog/orium/actions/workflows/checks.yml/badge.svg" /></a>
<a href="LICENSE"><img alt="Apache 2.0" src="https://img.shields.io/badge/license-Apache--2.0-8caee0" /></a>
<img alt="Developer alpha" src="https://img.shields.io/badge/status-developer%20alpha-e6b86a" />
<img alt="Rust 1.95" src="https://img.shields.io/badge/Rust-1.95-d6a074" />
<img alt="Swift" src="https://img.shields.io/badge/Swift-native%20UI-f08062" />
</p>

**Ваш компьютер — с собой на iPhone.** ORIUM соединяет терминал, локальные веб-проекты и инструменты наблюдения в одном нативном рабочем пространстве. Прямой LAN и собственный relay доставляют один и тот же SSH-поток с обязательной проверкой ключа хоста.

[Установить](#установка) · [Возможности](#возможности) · [Архитектура](#архитектура) · [Измерения](#измерения) · [Сборка](#сборка-из-исходников) · [Roadmap](ROADMAP.md)

> **Developer alpha.** Базовый путь SSH → tmux → localhost проверен на физическом iPhone. Новые функции имеют отдельные границы проверки; зелёный Linux CI не означает приёмку iOS или Windows. Подробности — в [TESTING](TESTING.md).

## Идея проекта

Рабочая среда остаётся на вашем компьютере: процессы, инструменты и веб-серверы продолжают работать там же. iPhone становится нативным окном в эту среду — с терминалом, браузером проектов и телеметрией.

ORIUM объединяет три части: **рабочее пространство** на телефоне, **Host** у владельца компьютера и **доставку байтов** напрямую по LAN или через собственный relay. Доверие проверяет SSH на конечных устройствах; адрес relay и найденный LAN host сами по себе не подтверждают личность компьютера.

## Сценарий на одном экране

| Задача | Как это работает |
|---|---|
| Продолжить работу | Подключиться к tmux и вернуться к запущенному процессу |
| Открыть dev-сервер | Явно разрешить loopback-порт и открыть проект в WKWebView |
| Проверить состояние | Посмотреть реальные метрики, процессы и сохранённую историю |
| Разобраться в проблеме | Открыть Git status, порты, Docker inventory или HTTP Doctor |
| Вернуться после разрыва | Повторить SSH pin/auth и восстановить tmux без повтора старого ввода |

## Почему ORIUM

- **Нативный рабочий интерфейс.** SwiftUI, SwiftTerm и WKWebView вместо пересылки всего рабочего стола для каждой задачи.
- **Одна модель доверия.** LAN и relay меняют доставку, сохраняя проверку SSH host key и ключа устройства.
- **Наблюдаемость рядом с работой.** Терминал, localhost-проекты, мониторинг и read-only инструменты в одном приложении.
- **Своя инфраструктура.** Relay можно разместить самостоятельно; установщики работают локально без обращения к нему.
- **Ограниченные ресурсы.** Shared collector, bounded queues и явная отмена; фактические короткие измерения приведены ниже.

## Возможности

| Инструмент | Что уже реализовано | Проверка и границы |
|---|---|---|
| Терминал | SwiftTerm, настоящий PTY, до четырёх вкладок, специальные клавиши и вставка | Две вкладки и восстановление процесса tmux проверены на iPhone; нагрузка четырёх renderer ещё впереди |
| Подключение | LAN discovery, прямой транспорт, fallback через WSS relay, SSH host pin, повторное подключение | Базовые LAN/relay и LTE/Wi-Fi проверены на iPhone с включённым VPN |
| Веб-проекты | SSH forwarding разрешённых loopback-портов, WKWebView, локальные названия проектов | localhost проверен на iPhone; совместимость HMR/CORS зависит от проекта |
| Мониторинг | Общий Rust collector, CPU/RAM, процессы, диски, сеть и доступные метрики ОС | Живые основные метрики проверены на iPhone; поддержка метрик различается по ОС |
| История и оповещения | SQLite schema 2, графики, экспорт, локальные правила и события | Новая история и правила проверены локально; полная приёмка на устройствах ещё нужна |
| Процессы и память | Нативный список, top RAM и завершение выбранного процесса с подтверждением; Happ и подключение защищены | Локальные проверки; действия требуют отдельного подтверждения в UI |
| Файлы | SFTP: папки, потоковая загрузка и скачивание, прогресс/отмена | Локальные stock OpenSSH и pinned SSH tests; физическая приёмка iPhone ещё нужна. [Границы](docs/SFTP.md) |
| Git | Read-only status, история, ветки и ограниченные отчёты через отдельный helper | Базовое чтение проверено на iPhone; полная матрица diff ещё не принята |
| Инструменты разработчика | Инспектор портов, HTTP Doctor, Pocket DevTools, Docker inventory, быстрые команды | Реализованы; набор локальных проверок не заменяет полную device matrix |
| Экран Mac | Разовый ограниченный JPEG preview с явным разрешением macOS | Проверен на iPhone; видеопотока и управления мышью нет |
| Виджеты и Dynamic Island | WidgetKit, состояние соединения, CPU Live Activity | Локальная сборка и Simulator; физический iPhone ещё требуется |
| APNs | Регистрация и provider с ключом в Keychain | Подготовлено; доставка не принята. Нужна платная Apple Developer Program; Personal Team по умолчанию без APNs |
| Host | Нативный macOS UI, Linux CLI/collector/history, Windows CLI и необязательная GUI | Последние Linux/Windows установщики требуют отдельной проверки на пользовательских ОС |

В исходниках добавлены [нативный Windows snapshot и менеджер доверенных устройств Mac](docs/WINDOWS_MONITOR_AND_TRUST.md). Их границы приёмки отделены от публичной alpha; полноценный remote desktop остаётся в [плане](ROADMAP.md).

## Установка

Готовые пакеты и точные команды: **[ORIUM Releases](https://github.com/abobafrog/orium-releases)**.

| Платформа | Пакет | Команда после получения и распаковки |
|---|---|---|
| macOS Apple Silicon | Полный offline ZIP | `bash ./install-macos.sh` |
| Linux x86_64 | tar.gz | `bash ./install.sh` |
| Windows x86_64 | ZIP | `.\orium-host.exe install` |
| iPhone / iPad | Исходники и Xcode | [Сборка и настройка iOS](docs/SETUP_IPHONE.md) |

Установка из локального пакета работает **без сети, relay и SSH к серверу**. Скачать пакет можно с GitHub или передать локально. Установщики не запускают приложение и не меняют SSH, firewall, VPN, автозапуск или PATH. Удалённое подключение настраивается отдельно.

macOS public alpha подписана ad-hoc, без notarization; Windows — без Authenticode. Не отключайте системную защиту ради установки. iOS пока распространяется через собственную сборку; TestFlight/App Store не настроены. [Подробности и контрольные суммы](docs/OFFLINE_INSTALL.md).

## Архитектура

```mermaid
flowchart LR
    UI["iPhone · SwiftUI / SwiftTerm / WKWebView"] --> FFI["C ABI"]
    FFI --> Core["Rust Core · pinned SSH client"]
    Core --> Stream["AsyncRead + AsyncWrite"]
    Stream -->|LAN| Host["ORIUM Host"]
    Stream -->|WSS| Relay["Собственный relay · непрозрачный поток"]
    Relay -->|WSS| Host
    Host -->|numeric loopback| SSH["Системный OpenSSH"]
    SSH --> Tmux["PTY / tmux"]
    SSH -->|разрешённые порты| Web["Локальные проекты и инструменты"]
```

**SSH заканчивается на iPhone и компьютере.** Relay не расшифровывает SSH, не получает терминальный ввод, экран или содержимое сайтов. Он видит сетевые метаданные и может прервать связь. Начальный host pin нужно сверить независимым доверенным способом.

Swift отвечает за интерфейс, Keychain и жизненный цикл; Rust — за transport, SSH, ограниченные очереди, отмену и collector. Helper подключается только к явно настроенному numeric loopback SSH. Веб-туннели доступны только для разрешённых numeric loopback-портов.

```text
apps/ios/            SwiftUI, terminal, browser, widgets, Live Activity
apps/macos/          Host UI, Git/screen helpers, optional APNs provider
crates/core/         SSH sessions, PTY, tunnels, reconnect, pairing
crates/transport/    bounded WebSocket ↔ async byte stream
crates/protocol/     wire types, limits, private bootstrap files
crates/mac-agent/    Host lifecycle, LAN, Linux/Windows adapters
crates/monitor/      shared collector, history, rules, native OS adapters
crates/relay-server/ routing, hashed credentials, revoke, health/metrics
crates/ffi/         C interface for Swift
crates/cli/         interactive reference client
scripts/            build, local installers, verification
```

История монитора хранится на host по явному включению. Collector обслуживает bounded subscriptions; медленный consumer отключается. Пока действует запомненное подтверждение, при сворачивании ORIUM оставляет сеанс открытым. iOS может приостановить приложение или закрыть соединение. Face ID/код можно запоминать на 30 минут для того же профиля, включая блокировку телефона; Stop, смена профиля и перезапуск сбрасывают подтверждение. tmux сохраняет процесс, а новое соединение снова проходит SSH pin и авторизацию; накопленный ввод не воспроизводится.

[Полная архитектура](ARCHITECTURE.md) · [Модель угроз](SECURITY.md) · [Сетевые ограничения](docs/NETWORKING.md)

## Измерения

![Наблюдавшийся пик RSS отдельного collector](docs/assets/collector-rss.svg)

Реальный локальный regression: **четыре отдельные фазы по 60 секунд**, macOS Apple Silicon, release collector после исправления atomic history. Каждая фаза — новый процесс. Пик измерен выборкой `ps`, не непрерывным profiler. Это память **только collector**, без SwiftUI/SSH/терминала. Завершение после EOF в этих пробах: 2–8 мс. Это наблюдение, не гарантия задержки или предела RAM.

![Размеры опубликованных пакетов](docs/assets/packages.svg)

Размеры показывают отдельные загрузки, MB = 1 000 000 байт. macOS включает offline installer и DMG, Linux/Windows — свои host-пакеты. Это разные комплекты, а не сравнение эффективности ОС. Все функции соответствующих пакетов сохранены; одинаковые тексты лицензий объединены побайтно.

[Методика, исходные числа и ограничения](PERFORMANCE.md) · [JSON измерений](docs/benchmarks/2026-12-07.json) · [Экономия места при сборке](docs/BUILD_STORAGE.md)

## Сборка из исходников

Нужны Git, **Rust 1.95.0** и системные инструменты компиляции. Для нативных UI — macOS со Swift 6 / полным Xcode и нужными SDK. Linux CI использует Ubuntu 24.04; release binary Linux собирается на Ubuntu 22.04. Поддержка старейших заявленных ОС отдельно не принята.

```sh
git clone https://github.com/abobafrog/orium.git
cd orium
rustup toolchain install 1.95.0 --profile minimal --component rustfmt --component clippy
rustup override set 1.95.0
cargo +1.95.0 build --workspace --locked
```

macOS Host, приватность путей сборки и ad-hoc подпись:

```sh
ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh
```

iOS: [подготовить Rust targets и FFI](docs/SETUP_IPHONE.md), затем:

```sh
python3 scripts/generate-xcode-project.py --clean-signing
bash scripts/build-ios-app.sh simulator
```

Для физического iPhone выберите собственную signing team в Xcode. Не коммитьте её, provisioning profiles, ключи или профили доступа. APNs/App Groups включаются явно только для подходящей платной team. Инструкции: [Mac](docs/SETUP_MAC.md) · [iPhone](docs/SETUP_IPHONE.md) · [собственный relay](docs/SETUP_RELAY.md).

## Участие

Начните с [CONTRIBUTING](CONTRIBUTING.md), [плана развития](ROADMAP.md) и [известных ограничений](docs/KNOWN_LIMITATIONS.md). Для bug report укажите платформу и шаги воспроизведения, предварительно удалив адреса, ключи, профили и персональные данные.

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
python3 scripts/check-public-tree.py
```

Тестам нужен loopback bind. Внешние подключения и изменения системных служб требуют отдельной настройки владельцем; VPN остаётся включённым.

**Лицензия:** [Apache-2.0](LICENSE). Лицензии зависимостей включаются в release-пакеты. Название Zvyaz сохраняется в части внутренних module/bundle/wire identifiers для совместимости.
