# Безопасность

ORIUM — developer alpha без независимого security review. Не используйте её как готовую инфраструктуру для недоверенных пользователей. Обычный SSH shell предоставляет полномочия выбранного аккаунта компьютера.

## Сообщить об уязвимости

Используйте [приватный security advisory GitHub](https://github.com/abobafrog/orium/security/advisories/new). Не публикуйте ключи, tokens, профили, реальные адреса или необезличенные логи в issue. Если private reporting недоступен, сначала создайте issue только с просьбой о безопасном канале связи, без деталей уязвимости.

Поддерживается текущая developer alpha. Срок исправления и SLA пока не установлены.

## Модель угроз

| Угроза | Реализованная защита | Остаточный риск |
|---|---|---|
| Подмена host / relay | End-to-end SSH, обязательный SHA256 host pin, public-key authentication | Первичный pin нужно получить независимо; relay видит IP/route/объём/время и может блокировать связь |
| Кража телефона | Keychain, Face ID/код при новом подтверждении, закрытие сокетов в фоне | При включённом запоминании подтверждение действует 30 минут для того же профиля, включая блокировку телефона; разблокированное устройство в это окно может подключиться без нового prompt. Нужен отзыв SSH key на host |
| Кража routing token | Раздельные роли, hash в SQLite, revoke и bounded routing | Token остаётся bearer credential; complete endpoint-enforced expiry/rotation не завершены |
| Перехват bootstrap | `0600` / create-new, профиль v1 без private key устройства | Передача требует доверенного канала; legacy import с private key поддерживается явно |
| DoS / malformed data | Ограничения кадров, очередей, задач, listeners, вывода, deadlines и cancellation | Нужны внешние quotas; короткие тесты не доказывают устойчивость к любой нагрузке |
| Вредоносный сайт | WKWebView без native bridge, ephemeral store, loopback navigation policy | Subresources могут обращаться наружу; открывайте доверенные проекты |
| Shell / process control | Allowlisted tmux names, bounded tool requests, подтверждение native process action | Терминал намеренно имеет shell-права; forwarding allowlist не ограничивает shell |
| Supply chain | Cargo.lock, pinned CI actions, RustSec без ignored advisories, release checksums и notices | Advisory scan не доказывает отсутствие ошибок; release signing/independent review ещё впереди |

## Инварианты

- Relay не завершает SSH и не хранит экран, ввод, файлы, private keys или HTTP bodies. TLS trust не отключается; tokens не помещаются в URL и не логируются.
- Helper подключается только к numeric loopback SSH; tunnels — только к явно разрешённым numeric loopback-портам. Публичный произвольный proxy отсутствует.
- Административные команды выполняются только внутри доверенного SSH. OS SSH, firewall, sleep, VPN и login items не меняются автоматически. Happ остаётся включённым при диагностике.
- Секреты приложений находятся в Keychain; Windows profiles — в DPAPI текущего пользователя. Bootstrap создаётся исключительно приватно и без перезаписи существующего файла.
- Отмена/отзыв должны прерывать заблокированную передачу. Старый терминальный ввод после reconnect не воспроизводится. tmux сохраняет процесс, а не соединение.
- Test fixtures используются только в тестах. Production не выдаёт фиктивную телеметрию.

## Повторное подключение и Face ID

По выбору владельца iOS запоминает успешный Face ID/код на **30 минут** для одного компьютера и неизменившегося профиля. Переключатель «Запоминать на 30 минут» доступен в настройках устройства; отключение возвращает проверку при каждом новом соединении. По умолчанию окно включено.

Подтверждение хранится только в RAM, без credentials/LAContext в preferences. Срок фиксирован от последнего успешного evaluatePolicy, не продлевается reconnect и считается ContinuousClock, включая сон/блокировку телефона. Проверяется при следующем подключении; истечение срока не прерывает уже открытую SSH-сессию.

Manual Stop, смена выбранного компьютера, изменение параметров доступа/host pin/ключа/портов, отказ аутентификации и новый процесс приложения сбрасывают подтверждение. Метаданные ОС, полученные после SSH authentication, не дают новых полномочий и не сбрасывают окно. Устаревший callback после cancellation/смены профиля не может выдать новое разрешение. SSH host pin/public-key authentication выполняются при каждом reconnect независимо от окна.

Это сознательный компромисс удобства: блокировка телефона сама по себе **не** сбрасывает 30-минутное окно приложения. Локальные policy tests, Simulator и сборка для iPhone прошли; полная физическая проверка expiry/lock/rejection ещё ожидается и отмечается отдельно в TESTING.

## Отзыв и lifecycle

Удаление профиля с iPhone не отзывает доступ на host. Для окончательного отзыва удалите выделенный SSH public key на endpoint; отдельно отзовите route. Злонамеренный relay не обязан соблюдать собственную БД, но не может пройти endpoint SSH с отозванным ключом.

QR enrollment foundation включает одноразовые gates, owner approval и ограниченный issuer. Полная физическая matrix нового ключа, replay, restart, expiry и revoke ещё не принята. Это не готовая система долгоживущего device trust.

Никакие системные службы не следует включать автоматически. Remote Login/Screen Sharing способны слушать внешние интерфейсы; отдельно проверьте IPv4/IPv6, LAN и VPN. Отсутствие router port forwarding само по себе не изолирует службу.

## Проверки и публикация

На 7 декабря 2026 локальный Cargo.lock не содержит известных уязвимостей по выполненному RustSec scan; предупреждение об unmaintained `chrono` остаётся видимым. Актуальный scan выполняется CI; его результат зависит от даты advisory database.

Публичные сборки не должны включать личный сертификат разработчика, домашние пути, профили или логи. `ORIUM_PUBLIC_BUILD=1` включает remap путей и ad-hoc подпись macOS. Ad-hoc не подтверждает личность издателя и не заменяет notarization. Контрольные суммы нужно получать из доверенного источника.

При утечке credentials сначала отзовите/замените их. Переписывание Git не удаляет чужие клоны и кэши; для старых cached views может понадобиться [GitHub Support](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository).
