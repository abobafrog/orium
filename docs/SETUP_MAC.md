# Настройка Mac

Нативный Host собирается через `bash scripts/build-macos.sh`. Публичный обезличенный вариант — `ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh`. Build не включает Remote Login, Screen Sharing или login item автоматически.

Установщик: [OFFLINE_INSTALL](OFFLINE_INSTALL.md). Для удалённой сессии отдельно нужны SSH endpoint, выделенный public key телефона, независимо проверенный host pin и host profile.

## Только явная настройка владельцем

Предпочтительный изолированный вариант — отдельный stock OpenSSH на numeric loopback, не системный Remote Login. Review tools: `scripts/prepare-mac-loopback-ssh.py`, `scripts/install-mac-loopback-ssh.py`, `scripts/remove-mac-loopback-ssh.py`. Сначала прочтите `--help` и сформированный план. Не запускайте install автоматически и не меняйте существующие ключи/службы без согласия владельца.

Перед удалением выделенной службы отзовите все выданные через QR разрешения. Скрипт удаления сверяет хеши первоначальной установки и останавливается при расхождении, включая изменённый вручную sshd_config. Допускаются только служебная блокировка и проверенные резервные копии регистрации. Скрипт переносит их в закрытый каталог `/etc/ssh/.zvyaz-enrollment-…` и сообщает путь. Владелец решает отдельно, сколько хранить эти копии. Не публикуйте их.

Helper принимает только явно настроенный numeric loopback SSH target. Проекты должны слушать разрешённый loopback-порт, например `127.0.0.1:8000`; forwarding разрешается отдельно. Не создавайте wildcard listener ради телефона.

Создайте ключ на iPhone и сравните его public key. Profile v1 можно подготовить через `scripts/configure.py` без передачи SSH private key. Host fingerprint получите непосредственно у выбранного SSH daemon. Обычный системный Remote Login может слушать LAN/IPv6/VPN; отсутствие port forwarding на роутере не означает изоляцию.

Для screen preview macOS отдельно запросит Screen Recording permission; preview — одиночный JPEG, не remote desktop. Git access также остаётся отдельным read-only helper.

Happ оставляйте включённым. Не меняйте firewall, DNS, маршруты, sleep или login items для устранения сетевой ошибки. [Модель угроз](../SECURITY.md), [первое подключение](FIRST_CONNECTION.md).
