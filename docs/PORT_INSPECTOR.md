# Port Inspector: первый блок

Цель: read-only snapshot слушающих TCP sockets Mac, доступных текущему SSH account. Фиксированный `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN` внутри существующего pinned SSH exec; без root, сканирования сети, новых listeners и изменений firewall/port allowlist. Список включает COMMAND/PID/NAME; не собираются argv, environment или содержимое файлов. Первый интерфейс — достоверная текстовая таблица с поиском; structured grouping/project links/создание туннеля остаются продолжением.

Бюджет: общий с мониторингом один exec, один свободный slot из MaxSessions=4, output 8 KiB, deadline 8 s. Ошибка/превышение лимита не превращается в «портов нет». Это видимость текущего account, не полный root inventory. Wildcard listener не доказывает публичную доступность. Обновление вручную, snapshot только RAM. Проверки: lsof на реальном Mac и через isolated OpenSSH; Rust tests/Clippy/fmt; Swift Simulator/device/macOS build; физическая приёмка отдельно.
