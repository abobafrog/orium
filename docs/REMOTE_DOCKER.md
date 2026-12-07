# Remote Docker: read-only inventory

Первый блок ограничен Docker Desktop на Mac, явный context desktop-linux; не использует случайный текущий remote context или DOCKER_HOST. Фиксированный CLI путь и команда container ls -a с Names/State/Status/Image/Ports. Только в pinned SSH, без передачи Docker socket/inspect env/mounts/secrets. Нет stop/start/restart/remove/prune/compose mutations и дополнительных привилегий. Один общий snapshot job, deadline 8 s, output 8 KiB. Ошибка CLI/отсутствие Desktop/контекста/лимит — сообщение, не пустой успешный список. Имена контейнеров/образов могут быть чувствительными; только RAM, не safe reports/history.

UI поиск и manual refresh в существующем tools index. Это не полный Remote Docker: health details/stats/logs/images/compose и операции управления требуют дальнейшей реализации. Local CLI/integration/build/UI/device acceptance отдельно; не трогать сайт/Relay/контейнеры.
