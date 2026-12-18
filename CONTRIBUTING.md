# Участие в ORIUM

Спасибо за интерес к проекту. Начните с [архитектуры](ARCHITECTURE.md), [модели угроз](SECURITY.md), [плана](ROADMAP.md) и [проверок](TESTING.md). Основной [README](README.md) написан на английском. Обновляйте [русскую версию](README.ru.md) вместе с ним.

Для небольшой ошибки присылайте сфокусированный PR с описанием наблюдаемого поведения, изменения и проверки. Большие архитектурные изменения сначала обсудите в issue. Об уязвимости сообщайте приватно по SECURITY, без деталей в публичном issue.

## Разработка

1. Используйте Rust 1.95.0 и сохранённый Cargo.lock. Не обновляйте зависимости попутно.
2. Выполните fmt, Clippy и workspace tests из TESTING; тестам нужен loopback bind.
3. Для Swift проверьте macOS build и доступные typecheck/FFI checks. Для iOS дополнительно нужны Simulator и физический iPhone; явно укажите непроверенное.
4. Xcode project обновляйте через `scripts/generate-xcode-project.py`. Перед публикацией используйте `--clean-signing`, не коммитьте personal team.
5. Перед dependency update проверьте официальные API, лицензию, RustSec и платформы. Advisory нельзя скрывать ignore.

Сохраняйте bounded очереди/вывод/listeners/tasks и cancellation заблокированной передачи. Не меняйте SSH pin, TLS trust или numeric loopback policy. Не добавляйте production fixtures, собственную криптографию или публичный произвольный proxy.

Не меняйте VPN, маршруты, firewall, SSH, authorized_keys, login items или сон ради теста. Happ остаётся включённым; используйте ограниченные тестовые fixtures. Изменения пользовательской системы требуют её владельца.

## Публичные данные

Не включайте credentials, `.env`, профили, базы, exports, сырые логи, UDID, team ID, реальные адреса и домашние paths. Используйте reserved `example.com` и документационные IP в примерах. Не публикуйте диагностический архив без ручного просмотра. Перед PR выполните `python3 scripts/check-public-tree.py` и secret scan.

Коммиты можно подписывать GitHub noreply email. Вклад распространяется по [Apache-2.0](LICENSE). Сторонние материалы должны иметь совместимую лицензию и attribution.
