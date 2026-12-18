# QR и сопряжение

Реализованы Core enrollment/serve/receive, restricted SSH subsystem, one-shot gate, owner decision, supervised pairing broker с bounded private IPC, C FFI, iOS camera/scanner UI и Mac device records. Relay передаёт непрозрачный SSH, не расшифровывает bootstrap.

Текущий product flow использует заранее подготовленные temporary/permanent routes и приватный provisioning manifest; публичного произвольного provisioning API нет. `scripts/prepare-qr-invitation.py` проверяет owner-only regular inputs, отдельные роли/routes, реальные expires_at и independently verified host pin; создаёт новый 0600 output. Issuer credentials хранятся в Keychain.

Новый OS SSH public key разрешает владелец endpoint отдельно. `scripts/approve-ssh-device.py` — owner-run инструмент для одной request-bound помеченной записи с backup/expiry; приложение не запускает root daemon и не редактирует system authorized_keys автоматически. Не выполняйте его без отдельного согласия.

Локальные tests проверяют подпись/host pin, TTL/reject, запрет shell/forward в restricted subsystem, one-shot, keyless bootstrap и broker IPC. Базовое получение/сохранение профиля и SSH с ранее разрешённым ключом проверялись на устройстве. Полная физическая matrix нового ключа/camera/approve/install/connect/replay/restart/revoke ещё не принята.

Приостановка route не заменяет отзыв SSH key. Complete endpoint/relay persistent trust и rotation остаются отдельным этапом [ROADMAP](../ROADMAP.md). VPN остаётся включённым; live relay/system settings нельзя менять автоматически.

## Сбой записи или повторная выдача

Host сначала сохраняет незавершённую запись в Keychain. После проверки записи SSH и сохранения данных маршрута Host фиксирует ожидание подтверждения от телефона. Только тогда разрешается запуск помощника. При запуске Host сверяет известные разрешения с ключом, идентификатором выдачи и сроком в authorized_keys. Записи в процессе подготовки или отзыва не запускаются. Старые записи без метаданных выдачи требуют отдельной проверки владельцем.

При прерывании повторите сопряжение с тем же ключом в пределах исходного срока либо завершите отзыв. Повторная выдача сохраняет предыдущий маршрут до подтверждения доставки. Несколько маршрутов одного ключа с одним идентификатором выдачи отзываются вместе. Закрытие маршрута Host, удаление SSH-ключа и отмена на сервере Relay подтверждаются независимо. Если Relay недоступен, проверьте его отдельно. Ручная установка ключа и запись в Keychain не составляют общей транзакции.

iPhone хранит профиль и соответствующий публичный ключ в одной записи Keychain. При чтении прежнего формата отдельная запись identity используется только при совпадении приватного ключа. Обновление не удаляет старую запись автоматически. Сгенерированный ключ становится текущим только после успешной записи.
