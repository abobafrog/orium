# Первое подключение

1. Установите Host локально: [offline install](OFFLINE_INSTALL.md). Запуск приложения — отдельное действие владельца.
2. Подготовьте изолированный numeric loopback SSH endpoint на своём компьютере. Не включайте системные службы автоматически. [Mac setup](SETUP_MAC.md).
3. На iPhone создайте собственный ключ; вручную разрешите его public key на endpoint. Сверьте host pin непосредственно на компьютере.
4. Выберите direct LAN или собственный relay. Примеры используют `relay.example.com` — это reserved placeholder, не готовый публичный сервис. [Relay setup](SETUP_RELAY.md).
5. Создайте/импортируйте profile v1 без private key телефона, проверьте SSH user/pin и явный список loopback-портов. Не публикуйте profile и удалите bootstrap export после безопасной передачи.
6. Подключитесь с device authentication, проверьте PTY и tmux. Запустите собственный проект на разрешённом loopback-порту и откройте его в «Проектах».
7. Отдельно проверьте Stop/background/reconnect и отзыв. Удаление профиля телефона не отзывает SSH key на host.

VPN остаётся включённым; не меняйте маршруты/DNS/firewall ради теста. Для диагностики используйте bounded local fixtures. Наличие UI не означает, что APNs, widgets или вся platform matrix уже приняты: [TESTING](../TESTING.md).
