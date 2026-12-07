# Транспорт и сеть

Relay-путь: iPhone WSS → Caddy → loopback Axum → Mac WSS → helper → loopback OpenSSH. Оба устройства создают исходящие соединения. Разрешены только WSS URLs без userinfo/query/fragment/path; `ws://` возможен только для numeric loopback в локальных тестах. TLS trust не подменяется. В приложении нет VPN-профиля/Network Extension и зависимости от Tailscale.

URL протокола: `/v1/stream/ROUTE/mac` либо `/phone`. Credential передаётся только в Authorization header. После аутентификации первая сторона ждёт вторую; обе получают versioned READY. Никаких SSH/VNC/HTTP plaintext payload через relay не отправляется. Ping/pong через 10 с, dead peer detection около 35–45 с, peer wait до 60 с; stalls на relay ограничены 10 с. Окончание любой стороны закрывает всю пару. Повторный role на активном route не вытесняет прежнюю сессию.

WS adapter использует bounded Tokio duplex 64 KiB, relay — очереди по восемь frames до 32 KiB. SSH window 256 KiB и channel queue depth 8. Устаревший ввод при соединении/переподключении не воспроизводится. Explicit Ctrl-] или кнопка отключения освобождают клиента; helper повторяет исходящее соединение с exponential full jitter, cap 30 с. Авторизация не зависит от IP.

Localhost: каждый approved Mac port получает случайный iPhone loopback port. Например, iPhone `http://127.0.0.1:49172` → SSH direct-tcpip → Mac `127.0.0.1:8000`. Это byte-preserving TCP forwarding, не HTML rewriting. HTTP, binary bodies и upgrades не буферизуются целиком.

Ограничения браузера:

- IP/port origin отличается от origin на Mac. CORS, CSRF, trusted origins и allowed hosts должны явно учитывать этот адрес.
- Абсолютный `localhost:8000` в JS на iPhone означает iPhone:8000, а не Mac. Используйте relative URLs или настройку dev-server/HMR с фактическим tunnel URL. Multiport проекты требуют отдельного allowlist/tunnel и настройки origin.
- HTTP loopback поддерживается как локальное исключение ATS, глобальный `NSAllowsArbitraryLoads` не задан. На физическом iPhone требуется проверить политику выбранной iOS.
- Текущий UI открывает HTTP. Для HTTPS нужны валидный сертификат/hostname mapping; self-signed trust bypass отсутствует. Ошибки сертификата не обходятся.
- Redirects за пределы того же tunnel origin блокируются navigation delegate. Это не firewall для fetch/images/WebSocket subresources. Не открывайте недоверенные локальные приложения.
- WebView ephemeral: cookies не гарантируются после его закрытия. При reconnect local port меняется; WebView нужно открыть заново. Полноценные browser controls/история/restore пока не реализованы.
- TCP tunnel listener доступен другим процессам того же iPhone в пределах системной модели доступа к loopback. Случайный порт не является аутентификацией; не открывайте через него чувствительные local admin services. Native bridge отсутствует.

VPN/network changes: NWPathMonitor и ошибки/heartbeat помогают обнаружить смену сети; приложение пересоздаёт transport и pinned SSH. Это не гарантия мгновенного восстановления. Kill switch и блокировки домена/WSS/LAN не обходятся. Базовые LTE/Wi-Fi сценарии проверены с активным VPN; универсальная VPN matrix не выполнена.

Helper не определяет, выключен ли Mac: отсутствие связи означает только недоступность. Прямой LAN transport и discovery реализованы. Discovery не заменяет проверку host key. LAN/relay используют общий async byte stream; смена доставки не меняет endpoint trust.
