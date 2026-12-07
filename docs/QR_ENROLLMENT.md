# ORIUM: QR-сопряжение новых устройств

Статус: локальная реализация и тесты, не завершённое публичное сопряжение. Рабочий Relay ещё не обновлён под TTL/rotation. Реальное новое устройство не прошло scan → owner approve → постоянный SSH → revoke. Старые подтверждённые профили остаются рабочими.

Временный отдельный route TTL<=5min, одноразовый gate и restricted SSH: телефон проверяет QR pin временного SSH host key и доказывает владение собственным Ed25519 key стандартной SSH public-key auth. Owner сверяет fingerprint телефона на двух устройствах. Restricted endpoint не принимает shell/forward/admin exec, выдаёт keyless bootstrap только после approval. Постоянный Mac host pin проверяется отдельно на Mac. Приватный ключ iPhone не передаётся. Prefix `ZVYAZ-PAIR-1:` сохранён для wire compatibility при ребрендинге.

Реализованы Core enrollment/serve/receive, отдельный supervised pairing broker с bounded private IPC, C FFI, iOS camera scanner/pairing UI, Mac «Устройства» с QR/owner fingerprint, bounded Keychain device records и несколькими child helper routes. Одноразовые invitations нельзя повторно импортировать на Mac. Product UI пока требует заранее подготовленный private provisioning manifest; автоматического Relay provisioning endpoint нет. Новые temp/permanent routes на пользовательском сервере ещё не подготовлены.

`/etc/ssh/zvyaz/authorized_keys` остаётся root-owned. Приложение не меняет его автоматически и не запускает root daemon. Подготовлен owner-run одноразовый `scripts/approve-ssh-device.py`: request-bound public key/fingerprint/expiry, backup, append/revoke только отдельной помеченной записи, сохранение owner key. Он **не выполнялся на реальном Mac**. Установка нового ключа требует согласия владельца и ручного sudo в Терминале. Приостановка child route не заменяет отзыв SSH key; полного UI revoke и физической проверки ещё нет.

Локальные реальные SSH/Relay тесты подтвердили проверку подписи/host pin, ожидание owner decision, запрет shell/forward, one-shot/TTL/reject, keyless bootstrap через restricted subsystem и broker subprocess IPC. Это не доказывает camera/Keychain/OS key installation на втором физическом iPhone.

Перед публичной проверкой нужны: review expiry/rotation Relay upgrade с private backup/rollback и отдельное согласие, проверка WSS/site/listen/auth/restart без изменения Caddy/domain, private временные routes/manifest, затем физический scan/compare/approve/install/connect/revoke. Не обновлять Relay/системные настройки автоматически. Happ всегда включён.


Дополнение6декабря: `scripts/prepare-qr-invitation.py` создаёт ready-to-import приватную подготовку из ужеprovisionedtemp/permanentroutes. Требует0600ownerregular/noSymlink, независимыйhostpin, разныероли/route и реальныеexpires_at (не подставляетсроки за старыйRelay). Pythonnegativeexpiry/privacytests passed. iOSпоказывает подтверждение сохранения полученногопрофиля; прежнийпрофиль не заменяется автоматически. BrokerownerRejectnegativeintegrationпройден, bootstrapневыдаётся.

КандидатновогоRelay `orium-relay:qr-review-20261206` собранлокально изпроверенногоLinuxadminbinary иизолированнопроверенTLS/WSS/revoke/restart/0600. НиimageрабочегоRelay, ниегоcontainer/Caddy не обновлялись. НовыйLinuxHostиспользует отдельноразрешённыймаршрут иendpointdeadline, это НЕявляетсяполнойQRприёмкой. ПубличныйRelayTTLupgrade/backup/rollback/physicalcamera/newdevice/revoke остаютсяотдельнымсогласуемымэтапом.
