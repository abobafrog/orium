# Процессы

macOS native collector возвращает ограниченный список процессов текущего аккаунта с PID, start time, CPU/RSS и именем, без произвольного argv/environment. Native UI поддерживает страницы/обновление; stale snapshots помечаются временем.

Подтверждённое завершение использует SIGTERM и kernel audit-token PID-version matching. Перед сигналом повторно проверяются UID, PID/start time и защищённые процессы/предки. Нет plain kill(pid), force kill, process-group или root/private-API fallback. На iPhone подтверждение связано с epoch текущей сессии и свежим снимком.

Старый bounded SSH snapshot остаётся отдельным read-only adapter; Linux process view использует соответствующий OS adapter. Наличие списка не означает наличие native process control на каждой платформе.

Локальные negative/stale/permission tests выполнены. Новая физическая device matrix process actions ещё не принята; [TESTING](../TESTING.md). Терминал сам по себе обладает shell-правами аккаунта, которые этот UI не ограничивает.
