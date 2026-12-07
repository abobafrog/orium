# Собственный relay

Relay доставляет непрозрачный SSH stream. Он не завершает SSH, не выдаёт доверенный host pin и не является публичным TCP proxy. Credentials двух ролей и SSH keys разделены. [Модель угроз](../SECURITY.md).

## Локальная проверка

`deploy/Dockerfile` собирает relay с Rust 1.95.0 и Cargo.lock. `deploy/compose.test.yaml`, `deploy/Caddyfile.test` и `scripts/test-relay-deployment.py` предназначены для ограниченной локальной fixture. Test CA не следует устанавливать в системное доверие. Не отключайте TLS verification или VPN.

## Linux host с существующим Caddy

`deploy/compose.host-caddy.yaml` запускает только relay на numeric `127.0.0.1:19230` через native Linux host networking. Public ports не публикуются, rootfs read-only, capabilities сняты, ресурсы/logs ограничены. Host networking разделяет namespace с host — это явная граница изоляции.

`deploy/relay.example.com.caddy` — пример отдельного hostname snippet. Замените `relay.example.com` своим именем и отдельно проверьте существующий Caddy config, DNS, ACME и rollback. Эти файлы ничего не развёртывают сами. Не меняйте live server, firewall или службу без отдельного согласия её владельца.

## Отдельная Compose/systemd конфигурация

`deploy/compose.yaml`, `deploy/Caddyfile` и `deploy/zvyaz-relay.service` — шаблоны для собственной инфраструктуры. У них могут отличаться внутренние порты; согласуйте endpoint Caddy с фактическим bind relay. Admin interface не выставляется наружу. `serve` принимает numeric loopback bind, не wildcard.

Сначала изучите CLI usage в `crates/relay-server/src/main.rs`: `serve`, `provision`, `rotate`, `revoke`; дополнительные операции backup описаны в коде store. Выполняйте admin операции только внутри доверенного SSH. Bootstrap files создавайте с `0600`/create-new; не передавайте tokens через URL и не публикуйте их в логах.

## Приёмка

Нужны TLS chain/hostname, отсутствие публичного relay HTTP/admin bind, разделение ролей, SSH host pin, reconnect, revoke при заблокированной передаче, restart/persistence, bounded memory/queues и backup/restore. Local fixture не заменяет production нагрузку. Старые owner-specific rollout scripts в публичное дерево не входят; общие runtime/build/deploy templates сохранены.
