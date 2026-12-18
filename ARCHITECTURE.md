# Архитектура ORIUM

[README](README.md) · [English overview](README.en.md#architecture) · [Безопасность](SECURITY.md)

## Один SSH поверх двух способов доставки

```mermaid
flowchart TB
    subgraph Phone["iPhone · trust boundary"]
        UI["SwiftUI / SwiftTerm / WKWebView"] --> FFI["C ABI · bounded events"]
        FFI --> Core["Rust Core · SSH client / mandatory host pin"]
        Core --> Stream["AsyncRead + AsyncWrite"]
        Keys["Keychain / LocalAuthentication"] --> UI
    end
    Stream -->|direct LAN bytes| Host
    Stream -->|WSS| Relay["Self-hosted relay · routing / hashed credentials"]
    Relay -->|opaque SSH bytes over WSS| Host["Host helper · numeric loopback only"]
    Host --> OpenSSH["System OpenSSH · endpoint authentication"]
    OpenSSH --> PTY["PTY / tmux"]
    OpenSSH -->|explicit loopback allowlist| Service["Web projects / structured tools"]
```

LAN discovery — подсказка адреса, а не доказательство доверия. При смене транспорта SSH pin и public-key authentication обязательны заново. Relay не завершает SSH. TLS заканчивается у клиентов и TLS proxy; сама по себе WSS не заменяет SSH E2E.

Helper принимает только numeric loopback SSH target. Он не предоставляет произвольный TCP proxy. iPhone listeners слушают `127.0.0.1:0`; удалённые назначения ограничены явно разрешёнными numeric loopback-портами. Административные действия выполняются только внутри доверенного SSH, а не через публичный API relay.

## Сессия, отмена и восстановление

Rust actor владеет SSH, PTY и forwarding. Control messages, output buffers, channels и listeners ограничены. Epoch/generation не дают старому событию или вводу попасть в новую сессию. При отзыве/отмене прерывается и заблокированная передача. Ограничения протокола проверяются перед выделением памяти.

Начиная со сборки 12 при действующем запомненном подтверждении ORIUM сохраняет SSH и его локальные listeners в фоне. При истечении срока приложение закрывает сеанс при первой возможности выполнения кода и проверяет подтверждение до возобновления ввода. tmux сохраняет remote process, а не SSH socket. Переподключение повторяет SSH host pin, public-key authentication и создание каналов; offline input не воспроизводится. Успешный Face ID/код приложения можно запоминать на 30 минут в RAM для того же профиля; окно фиксировано, включает блокировку/сон и сбрасывается Stop/сменой профиля/новым процессом. Настройка описана в SECURITY. Browser local port/state после reconnect могут измениться.

Relay связывает две роли одного route и пересылает ограниченные binary frames. Разрыв одной стороны закрывает пару; generation защищает новую пару от cleanup старой. Revoke проверяется независимо от передачи. Relay credentials и SSH credentials имеют разные полномочия: отзыв route не заменяет отзыв SSH key на endpoint.

## Мониторинг

```mermaid
flowchart LR
    OS["Mach / libproc / IOKit or Linux APIs"] --> Collector["Shared Rust collector"]
    Collector --> Hub["Bounded subscriptions / slow-consumer policy"]
    Collector --> Rules["Local rules / bounded events"]
    Collector -->|opt-in| DB["SQLite schema 2 / retention / export"]
    Hub --> Mac["Native Host UI"]
    Hub --> SSH["Pinned SSH tool channel"]
    SSH --> Phone["iPhone charts / process views"]
    Rules -. optional paid-team delivery .-> APNs["APNs provider / Keychain"]
```

Один collector обслуживает клиентов через локальный IPC; OS adapters собирают реальные метрики. SQLite открывается/мигрируется атомарно под transaction с повторной проверкой schema version. Готовая schema 2 не запускает DDL на каждом open. История и правила не превращают короткий snapshot в доказательство постоянной доступности host.

CPU Live Activity и WidgetKit — отдельные presentation adapters. Shared App Group и APNs включаются явно; платная team и реальная доставка ещё требуют device acceptance. Постоянное фоновое SSH на iOS не реализуется через push.

## Платформы и границы модулей

| Компонент | Ответственность |
|---|---|
| `apps/ios` | UI, Keychain, LocalAuthentication, SwiftTerm, WKWebView, widgets/activity |
| `apps/macos` | Host UI, процесс helper, native process confirmation, Git/screen adapters, APNs |
| `protocol` | Typed wire data, limits, private bootstrap creation |
| `transport` | Bounded WS ↔ async byte stream |
| `core` | Pinned SSH, PTY, forwarding, reconnect, bounded tool requests |
| `mac-agent` | Host lifecycle, LAN, platform adapters, Windows DPAPI/import/install |
| `monitor` | Native collection, shared subscriptions, history, local rules |
| `relay-server` | Route store, hashed routing credentials, revocation, health/metrics |
| `ffi` / `cli` | Small C ABI / reference interactive client |

`Zvyaz` в crate/bundle/wire identifiers — совместимость существующих профилей и приложений. Переименование продукта не меняет trust identity автоматически.

## Доверие и полномочия

WKWebView использует ephemeral store и loopback top-level navigation policy. Subresource requests и код доверенного сайта остаются отдельным риском. Git helper read-only; screen helper выдаёт одиночный JPEG после разрешения ОС. Терминал намеренно даёт shell-права выбранного аккаунта. `permitopen` не ограничивает возможности самой shell.

Сроки device trust, endpoint-enforced expiry/rotation, полная replay/revoke matrix и независимый security review остаются работой из [ROADMAP](ROADMAP.md). Реализованный QR foundation не означает, что весь lifecycle доверия принят на устройствах.
