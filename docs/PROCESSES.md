# Процессы Mac: read-only snapshot

До 40 процессов текущего SSH account, отсортированных штатным ps по CPU. PID/%CPU/RSS KiB/comm, без argv/environment, root и глобальных привилегий. Фиксированная shell-команда (id -u — numeric UID текущего SSH user), user input не интерполируется. Имя/путь executable может содержать персональные данные: только RAM, не safe reports/history. CPU ps — оценка системного ps, не обещание instantaneous sampler. RSS — resident memory, не Memory Pressure. Снимок по кнопке, поиск в полученных 40 строках, timestamp; disconnected/stale обозначены. Kill не реализован: потребуется PID start-time verification, policy protected processes и confirmation.

Общий snapshot worker 8 s/8 KiB/один job, нужен один свободный SSH channel из4. Никаких изменений системных служб/VPN. Проверки local ps и real SSH fixture, Rust checks, Swift builds/Simulator и физическая приёмка отдельно.
