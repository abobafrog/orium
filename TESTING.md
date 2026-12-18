# Проверки и приёмка

## Сообщения и мониторинг · сборка 16 · 18 декабря 2026

Симулятор — 39 проверок прошли, включая локализацию сетевых ошибок, раскрытие снимка процессов без подключения и ещё шесть сценариев интерфейса. Проверен снимок пустого экрана мониторинга. Сборка macOS, форматирование и Clippy прошли. Rust — 121 тест пройден, 12 пропущены.

На iPhone 15 Pro приложение установлено. После ошибки проверки iOS повторный запуск подтверждён через devicectl. Причина первоначального отказа неизвестна. Отображение ошибок и мониторинг с подключённым компьютером на телефоне в этом прогоне не проверялись.

## Первый вход и повседневные действия · сборка 9 · 14 декабря 2026

**На iPhone 15 Pro** сборка 9 установлена поверх восьмой. Проверены подпись, версия приложения и расширения, срок профилей до 21 декабря 2026 в 00:06 МСК, запуск и наличие того же процесса при повторной проверке. Новый вход с QR-кодом, SSH, возврат из фона, действия после подключения и сохранение скачанного файла на физическом телефоне пока не приняты. Для проверки QR нужен отдельный тестовый профиль без замены рабочего ключа.

**Simulator, iPhone 17e.** Сборка 9 прошла 7 целевых сценариев из 7. Проверены отдельные настройки приложения и компьютера, первый экран и переход к QR без сканирования, доступ к списку компьютеров, пустые экраны файлов и мониторинга, навигация в светлой и тёмной темах и с увеличенным шрифтом, история и поиск инструментов. Это подмножество тестов. Ранее в сборке 8 тест автоподключения искал переключатель за границами видимой области, а кнопка закрытия поиска скрывалась при вводе. В сборке 9 проверяется доступность переключателя после прокрутки, закрытие поиска вынесено за пределы панели навигации. Отдельная попытка теста ключа прервалась при пересечении двух запусков Simulator, повтор на сборке 8 подтвердил сохранение публичного ключа после перезапуска.

**Мониторинг Mac.** Два локальных теста воспроизводимо падали и при последовательном запуске. У одного из томов UUID начинался с цифры. Проверка полного имени метрики ошибочно применялась к отдельному UUID и прерывала сохранение данных по всему замеру. Новый тест воспроизвёл ошибку `invalid volume identity` на синтетическом UUID, после отдельной проверки формата UUID прошли и он, и оба нативных теста истории и оповещений. Правило для полных имён метрик сохранено. Работающий Host на Mac не заменялся. Итоговый полный Rust workspace с последовательным исполнением тестов прошёл, 118 успешных, 9 пропущенных, 0 ошибок. Форматирование и Clippy с запретом предупреждений прошли.

## Интерфейс iPhone · сборка 8 · 14 декабря 2026

Обновлены пять основных вкладок. Состояние связи, настройка и действия выбранного компьютера собраны на экране устройств. В мониторинге текущий снимок идёт перед раскрываемой историей. Команды SSH, права, маршруты и формат профиля не менялись.

**Физический iPhone 15 Pro.** Проверены подпись сборки, идентификаторы приложения и расширения, номер сборки и применимость обоих профилей к парному телефону. Установка поверх сборки 7 без удаления прошла. На телефоне подтверждена версия 8, iOS разрешила запуск и тот же процесс оставался запущен при повторной проверке. Предыдущий отказ из-за доверия разработчику при этом запуске не повторился. Профили действуют до 21 декабря 2026 в 00:06 МСК. Подключение по SSH, возврат из фона, экспорт файла и визуальная приёмка владельцем этой сборки отдельно не подтверждены.

**Локально.** Swift build macOS и сборки для Simulator и iPhone прошли. Первый запуск FFI с устаревшей macOS-библиотекой от 7 декабря не прошёл. После сборки текущего `zvyaz-ffi` с Cargo.lock Swift → C ABI → Rust smoke прошёл, включая запрос Windows.

## Восстановление подписи iPhone · 14 декабря 2026

Причина сообщения владельца о недоступном приложении подтверждена: сохранённый профиль `app.zvyaz.ios` истёк 12 декабря 2026 в 06:32 МСК, профиль расширения — 13 декабря в 15:49 МСК. Через automatic signing Xcode обновлены профили прежней Team; оба новых профиля проверены и действуют до 21 декабря 2026, 00:06 МСК. Build 7 собран, подпись проверена и приложение установлено поверх существующего на прежний физический iPhone; удаления приложения, смены bundle ID или SSH-ключей не выполнялось.

Проверочный запуск iOS пока отклонён Security/Trust. Владелец подтвердил сообщение «Недоверенный разработчик»; для завершения требуется ручное доверие разработчику на iPhone. Успешный запуск и SSH после этого пока НЕ подтверждены. Обычный настроенный помощник Mac запущен через UI; это не является подтверждением SSH-аутентификации. Код приложения и зависимости не менялись.


## Достоверность карточки устройства Mac · 10 декабря 2026

Карточка использует заданный владельцем тип вместо предположений по fingerprint. Проверки Swift покрывают iPhone/unknown, старую запись без поля типа, сохранение типа, совпадение OS key record, закомментированные строки и отсутствие неподтверждённых заявлений о разрешении/остановке маршрута. macOS release build и отдельные policy checks прошли; package tests: 9 executed / 1 skipped / 0 failures. iOS и Rust в этом уточнении не менялись. Визуально на Mac подтверждены открытие редактора, выбор iPhone, сохранение в Keychain и обновлённая карточка с источником срока и временем проверки. Тип iPhone указан по явному уточнению владельца; SSH-доступ и срок не менялись.



## Windows snapshot · 10 декабря 2026

Нативный Win32 collector CPU/RAM/system volume/uptime и отдельный Windows экран iPhone реализованы в исходниках. `cargo check` и Clippy `-D warnings` для `orium-monitor --no-default-features --target x86_64-pc-windows-gnu` прошли. Полная cross-проверка Windows Host на этом Mac остановилась на отсутствии `x86_64-w64-mingw32-windres`; это ограничение среды, а не пройденная сборка Host. Новые native Windows tests и workflow подготовлены, но удалённый CI и физическая Windows здесь НЕ запускались.

Rust fmt/Clippy workspace прошли; оба полных workspace прогона: 117 passed / 9 ignored / 0 failures. Swift Windows decoder tests проверяют реальные формы схемы, отсутствие метрик, недопустимые счётчики и предел входа. Swift → C ABI → Rust smoke проходит с новым фиксированным запросом и отказом произвольному command field.

Обе iOS Rust библиотеки собраны с целевым deployment target 17.0 и соответствующим SDKROOT. Предварительный ручной прогон без этих параметров дал SDK deployment warnings в Simulator и ошибку linker у device cdylib; этот прогон не считается прошедшим. Исправленная пересборка обеих библиотек прошла. Simulator app и подписанный device app собраны; build 7 установлен и запущен на парном физическом iPhone, без удаления приложения и Keychain. Это проверка сборки/установки/старта, а не Windows SSH runtime или новой физической UX-приёмки.

Targeted Simulator UI: мониторинг без фиктивных данных и инструменты прошли. Прежний `testNativeNavigationAndKeychainIdentitySurvivesRelaunch` НЕ прошёл: публичный ключ не появляется в ожидаемой строке после UI confirmation. Повтор и эксперименты с прокруткой не устранили сбой; изменения этих экспериментов в тесте отменены. Прямой вызов `zvyaz_generate_identity` в отдельном executable внутри того же Simulator прошёл; это проверяет Rust/FFI, но не закрывает сбой UI-сценария/Keychain. Полностью зелёный Simulator suite не заявляется. Первоначальный probe из Desktop остановился в dyld до main; отдельный test executable из временного каталога запустился и проверил фактическую генерацию ключа. Приватный ключ не выводился и не сохранялся.

## Менеджер доверенных устройств Mac · 10 декабря 2026

Имена устройств сохраняются в Keychain с backward-compatible optional field. Policy tests проходят: имена, границы/control characters, старые записи, `revoking` persistence, expiry и проверка точного OS grant. Отдельный LAN grant test проходит и проверяет отказ reopening при незавершённом отзыве. macOS Swift build, пакетирование с обычной локальной подписью и package tests прошли: 9 executed / 1 skipped / 0 failures. Новые policy tests выполняются отдельно, они не включены в эти 9.

После разблокировки владельцем визуальная проверка Mac выполнена: список одного реального устройства, срок и точный OS grant; открытие/отмена rename alert и revoke confirmation. Реальные ключи при проверке не отзывались и sudo-команда не выполнялась. Физическая приёмка rename/re-issue/expiry/revoke/restart и blocked transfer остаётся открытой. [Реализованное поведение и ограничения](docs/WINDOWS_MONITOR_AND_TRUST.md).


## SFTP · builds 5–6 · 8 декабря 2026

Реализован iOS файловый экран поверх отдельного канала существующего pinned SSH, без второго relay role. Локальные новые Rust tests: 4/4 (stock OpenSSH listing/stream upload/download, no-overwrite/race, empty file, symlink rejection, directory bound, cancellation, oversized packet) и 1/1 integration через настоящий pinned SSH workspace с повторным листингом после отмены. Итоговый workspace: 114 passed / 9 explicitly ignored / 0 failures; fmt и Clippy `-D warnings` прошли. Один параллельный прогон до итогового serial repeat дал две ошибки старта shared collector под нагрузкой сборок; повторный полный прогон прошёл. Эти failures не скрыты и не считаются прохождением первого прогона.

macOS Swift tests/build прошли; Swift → C ABI → Rust smoke прошёл. Обе Rust iOS release targets собраны, XCFramework обновлён, generated project обновлён штатным generator с clean signing. iOS Simulator build прошёл. Новый targeted набор 3/3 (cancel/stale response, local streamed temporary file cleanup, disconnected Files UI) прошёл дважды; последний после финальных Swift изменений. Это не полный iOS regression. Во время первого запуска Simulator его системный MobileCal был завершён watchdog; это не процесс Mac Calendar и не ORIUM.

Signed iphoneos build 5 собран, подпись проверена; application identity и Keychain groups совпадают с build 4. Установлен поверх предыдущей версии и запущен на ранее сопряжённом физическом iPhone, bundleVersion 5 сверена через device API. Приложение не удалялось. Владелец отдельно разрешил включить SFTP в действующем выделенном SSH на Mac: добавлена только Subsystem-директива, сохранена приватная backup и выполнен контролируемый restart. Read-only effective policy сохранила numeric loopback, public-key-only и прежний PermitOpen; host keys, authorized_keys и Happ не менялись.

После build 5 владелец сообщил, что файл «загрузился вроде», и указал на непонятные открытый путь, назначение upload и download flow. Это предварительное наблюдение, без byte/export verification. По обратной связи в build 6 переделан экран: полный открытый путь, upload result с точным назначением и auto-refresh, явный download и закреплённый save action. Targeted Simulator набор 5/5 прошёл: прежние три tests плюс explicit destination и controller download исходного upload из другой открытой папки. Signed device build 6 прошёл; установлен поверх build 5 и запущен, version 6 сверена device API, Keychain identity сохранена. Физическая оценка обновлённого UI пока pending. Полный физический цикл listing/upload/download/export и отмена пока не принят; установка и запуск его не заменяют. iCloud providers, большие файлы, Windows SFTP и полная background/revoke matrix не приняты. Published alpha.3 не содержит эту функцию.

Добавлена `russh-sftp = 4.0.0` (Apache-2.0); API сверены по official source package, новые лицензии проверены, Cargo.lock сохранён, multi-platform release notice inventory сгенерирован успешно. Для optional wasm dependency gloo-timers добавлены license texts из exact upstream revision и SHA256. RustSec scan новой lockfile: 0 known vulnerabilities, прежнее chrono unmaintained warning остаётся видимым. [Поведение и ограничения](docs/SFTP.md).

## Relay heartbeat · локальная проверка 8 декабря 2026

Воспроизведён ложный timeout при задержке pong дольше интервала ping: новый probe затирал предыдущий. Regression test до исправления падал с `Stream/Timeout`; после исправления проходят задержанные ответы и последующая передача данных. Неподходящие pong не продлевают соединение. Transport tests: 14/14; workspace tests, fmt и Clippy `-D warnings` прошли. Сохранены проверки silent route loss, отмены заблокированной передачи, TLS trust, SSH pin и reconnect без повтора ввода.

Это локальные fixtures, без изменения VPN или системных маршрутов. Исправление находится в исходниках; установленный iPhone/Mac и public alpha.3 не обновлены. Обрыв владельца с окончательным состоянием «отключено» пока не сопоставлен с конкретным сообщением об ошибке; физическая проверка исправления ещё не выполнена.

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


Дополнительно `tests/memory-recovery.py` прошёл на macOS с новым collector: создан только собственный disposable Python child с 128 MiB allocation, он найден в реальном RSS review, подтверждён по PID/start и завершён через audit-bound SIGTERM; child exit/reap проверены. Измеренный RSS child — 147 619 840 bytes, включая runtime, не обещание такого же прироста свободной системной RAM. Пользовательские приложения не сигналились.
