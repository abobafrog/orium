# Проверки и приёмка

Статус на 7 декабря 2026. Результаты до открытия репозитория — локальные наблюдения, а не автоматическое подтверждение каждого нового commit. Текущие Rust checks видны в [GitHub Actions](https://github.com/abobafrog/orium/actions/workflows/checks.yml).

| Область | Что проверено | Что ещё не принято |
|---|---|---|
| Rust workspace | fmt, Clippy `-D warnings`, workspace tests; loopback SSH/transport/revoke fixtures | Все production-сети и нагрузка |
| macOS Swift | Локальный Apple Silicon и macOS 26 Intel CI: release build, 9 executed / 1 skip / 0 failures | Полный Intel app, старейшая macOS и вся UI matrix |
| iOS | Полная сборка, Simulator UI/Keychain checks; полный набор 39/0, последующий subset 24/0, CPU Live Activity smoke 1/0 | Эти разные прогоны нельзя суммировать как coverage; новая физическая matrix ниже |
| Физический iPhone | Установка/запуск; базовые SSH, две вкладки, tmux reattach, localhost, LAN/relay, LTE/Wi-Fi с VPN, основные live metrics, basic Git, one-shot screen | Новая история/alerts/process actions, WidgetKit/Island/APNs, полный lock/background lifecycle |
| Linux | Native Ubuntu 22.04 x86_64 build и read-only `information` smoke в CI; локальные collector/history tests | Последний installer на пользовательской Ubuntu |
| Windows | Public alpha.3: native Windows 2025 CI, семь runtime scenarios в PowerShell 5.1 и 7 | Последняя сборка installer/GUI/SSH на физической Windows |
| Ресурсы | Отдельный collector: 20-minute baseline и 4-minute regression на разных бинарниках | Многосуточная работа всего приложения, battery/energy/frame metrics |
| Supply chain | Cargo.lock, RustSec: 0 известных уязвимостей на дату прогона, видимое chrono warning | Независимый security audit |
| Упаковка | Hashes, allowlisted contents, license associations, локальная offline установка без запуска | Notarization, Authenticode, широкая установка на пользовательских ОС |

## Обязательные Rust проверки

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
```

Тестам нужен loopback bind. Privileged/external OpenSSH integration tests запускаются отдельно и могут быть явно ignored в обычном CI. Зелёный workspace job не означает, что эти ignored scenarios прошли.

Для диагностики сети используйте ограниченные test fixtures/proxy. Не отключайте Happ, не меняйте DNS, системные маршруты или firewall.

## Swift и устройства

```sh
swift test --package-path apps/macos
bash scripts/build-macos.sh
bash scripts/build-ios.sh
bash scripts/build-ios-app.sh simulator
bash scripts/test-ios.sh
```

Проверьте доступные SDK/simulator IDs перед запуском. Без полного Xcode iOS build не считается пройденным. Изменения iOS требуют Simulator и физический iPhone; typecheck сам по себе их не заменяет. Подпись и разрешения владелец выбирает отдельно.

## Документация и публичное дерево

```sh
python3 scripts/check-public-tree.py
```

Проверяются локальные ссылки Markdown, безопасность SVG, отсутствие подписывающей team в generated project и согласованность графиков с JSON. Дополнительно перед публикацией используется Gitleaks с redacted report. Ни один scanner не доказывает отсутствие любых персональных данных или секретов.

Методика ресурсных проб: [PERFORMANCE](PERFORMANCE.md). Сборки требуют свободного места: [BUILD_STORAGE](docs/BUILD_STORAGE.md).

## Открытие репозитория и public alpha

- Публичная история начинается с чистого snapshot; author/committer используют GitHub noreply. Старые owner-specific records сохранены в закрытом архиве.
- Локальный Gitleaks scan публичного дерева и новой reachable history: 0 findings; GitHub secret scanning/push protection включены. Это не доказательство отсутствия любых секретов.
- Старые commit/raw/release URLs и закрытые архивы при анонимной HTTP-проверке вернули 404. Чужие клоны и внешние caches этим не удаляются.
- Alpha.20261207.3: macOS public build, ad-hoc подписи всех executables и app проверены; текущий home path отсутствует во всех 14 app files. Read-only DMG verification и offline install в отдельную локальную папку прошли; приложение не запускалось.
- Linux и Windows artifacts собраны в GitHub Actions из exact public source revision, SOURCE_REVISION/Cargo.lock/SHA256 сверены. Windows install build ID совпадает с версией пакета; последующая native runtime проверка описана ниже.
- Для документации отдельный workflow проверяет Markdown links, безопасные SVG, signing hygiene и dataset.

## Face ID: окно 30 минут

Новая per-profile policy использует in-memory approval и ContinuousClock. Локальные policy checks прошли: отсутствие разрешения до Face ID, разные scope, точное истечение 1800 секунд, отсутствие sliding extension, отзыв, новый process state и все поля authority профиля. Метаданные host OS исключены из authority. Resume policy и bootstrap import compatibility также прошли.

macOS app build прошёл; Swift package: 9 tests executed, 1 explicitly skipped, 0 failures. iOS Simulator build и signed iphoneos build 3 прошли. Первый Simulator прогон: 26 tests, 24 passed, 2 failed (WebKit process signal kill и UI test tap по частично видимому switch). UI test исправлен: прокрутка до полного появления switch. Targeted повтор WebKit + двух auth unit checks + UI persistence: 4/4 passed, 0 failures. Остальные 22 test cases не повторялись после изменения только UI test scroll.

После подключения ранее сопряжённого физического iPhone build 3 установлен поверх приложения и запущен. Bundle version сверена через device API; application identity и Keychain groups совпадают с build 2. Приложение не удалялось, профили не редактировались. Владелец подтвердил, что возврат без повторного Face ID работает. Ранее ошибочная попытка installation в Simulator отклонена по platform mismatch и телефон не меняла. Полная физическая проверка точного 30-минутного expiry, Stop, смены профиля и rejection ещё pending; короткое подтверждение владельца и ускоренный clock-policy test их не заменяют.

## Повторная локальная проверка восстановления

После build 3 прошли: Core end-to-end 15/15, transport unit tests 12/12 и два opt-in integration tests со stock OpenSSH/tmux. Они используют временные numeric loopback endpoints, отдельные ключи/authorized_keys/tmux socket и не меняют системный SSH или VPN. Внешний relay fixture env отключён только для этих subprocess tests.

Добавлен workflow `swift-tools.yml`: Python packaging/resource/parser/bootstrap/QR tests на Ubuntu и macOS Swift build/package tests + iOS-independent authorization/resume/startup policies на macOS 26. Этот job не является iOS/Simulator build и не заменяет физический iPhone. Ресурсные пробы запускаются отдельно по [методике](docs/RESOURCE_TESTING.md).


## Windows: native runtime public alpha.3

[Windows smoke run](https://github.com/abobafrog/orium/actions/runs/47856539700): оба jobs прошли на Windows 2025, PowerShell 5.1.26100.33822 и 7.6.10. В каждом проверены семь сценариев: публичный HTTPS download с фиксированным SHA256, information/build ID, DPAPI current-user roundtrip, повторная per-user установка и запуск установленного exe, отказ перезаписи отличающегося exe, защищённый keyless profile import/check без перезаписи, отказ повреждённого DPAPI ciphertext. ZIP/exe hashes совпадают с опубликованной alpha.3.

Тесты работают во временном LOCALAPPDATA, очищают fixture и не запускают GUI, SSH connection, listeners или services. Hosted Windows runner имеет административный аккаунт; per-user paths и отсутствие elevation в установщике не заменяют проверку обычного пользователя на физической Windows. GUI/SSH и пользовательская установка остаются pending.


## Освобождение памяти

Реализован новый bounded RSS review: до 50 процессов своего аккаунта, защищённые PID, fresh snapshot и отдельное подтверждение одного действия. Проверки UID/PID birth/audit token остаются на Mac; Happ, VPN/SSH/ORIUM и их критические descendants защищены. Новый local collector query ограничен 32 KiB и 8 секундами; standalone Swift test проверил output overflow и отмену заблокированного чтения. Тест SIGTERM выполняется только на собственном одноразовом `/bin/sleep`, пользовательские приложения проверками не завершаются.

macOS Swift release build/package tests прошли (9 executed, 1 explicit skip, 0 failures). iOS Simulator: первый targeted набор 3 passed / 1 failed из-за округления тестовой метки времени до миллисекунд на границе ровно -60 секунд; clock assertion исправлен относительно декодированной даты, повтор этого test 1/1 passed. Три остальных успешно прошедших cases включали empty UI без действий, память с неизвестным pressure и disconnected Monitor. Это targeted набор, не полный iOS regression.

Signed iphoneos build 4 установлен поверх build 3 и запущен на том же физическом iPhone, version 4 прочитана device API. Application identifier, team и Keychain groups сохранены; приложение не удалялось. Физическое открытие нового экрана и подтверждённое process action через iPhone ещё pending. Public alpha.3 не содержит новую функцию; [описание](docs/MEMORY_RECOVERY.md).


[Native Swift/tooling run](https://github.com/abobafrog/orium/actions/runs/47859880869) прошёл на macOS 26 Intel. Cold release/test builds и authorization/resume/startup policies проверены с Xcode 26.6. Это Swift package CI, без Rust macOS Intel packaging и без iOS. Default LFS filters удалены только из глобальной конфигурации одноразового hosted runner для изоляции Git fixtures; production продолжает учитывать effective Git configuration и отказывать при external filters.
