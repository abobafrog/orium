# Foundation: expiring relay routes

Новые route credentials получают серверный срок 30 дней по умолчанию, admin CLI может выбрать TTL от1 s до90 дней. SQLite route_lifetimes отдельно от прежней routes, атомарное создание route+expiry. Existing legacy routes не получают внезапный срок и не ломают текущий iPhone. Это не device trust expiry/QR/rotation: SSH key и endpoint ledger ещё требуют отдельной реализации. Истечение проверяется при WSS authorize и каждым existing live authorization watchdog, включая blocked traffic. Серверное wall clock должно быть корректным; clock rollback/renewal/rotation пока не решены.

Локальные source/tests only. На пользовательский Ubuntu изменение не развёртывается без согласования backup/rollout/rollback. TLS/pin/auth/role separation/revoke сохраняются, expired/unknown route не получает новый token автоматически. Новых endpoint/admin API нет.

Ротация: `zvyaz-relay rotate DB ROUTE NEW_SECRET_FILE` атомарно заменяет hashes обоих role tokens, сохраняет expiry и не оживляет expired/revoked route. Старые sockets закрываются live watchdog. Export file открывается create_new/0600 до DB mutation, существующий файл не перезаписывается. Если запись экспорта после commit не удалась, старые tokens уже недействительны; admin должен повторно rotate в новый файл. Credentials не выдаются по публичному API. Это ручная admin rotation, не автоматический device refresh protocol.

Локальные проверки passed: migration legacy DB, TTL bounds/boundary/persistence, role separation, expired live socket closure, rotated live socket closure, private CLI export/no-overwrite и полная workspace suite. На Ubuntu не применено; legacy owner route не ротировался.
