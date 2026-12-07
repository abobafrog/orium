# Rust Helper → Mac UI: bounded status IPC

Версия 1, JSON-lines только {version,state}, фиксированный allowlist без route/token/URL/error dump. Coalescing watch, отдельный writer thread (блокировка pipe не блокирует transport/cancellation; main не join thread, process exit завершает его). Swift читает chunks<=1024, parser buffer<=4096, line<=256, AsyncStream newest1, один main actor consumer. generation исключает старые child events. UI завершает reader при stop/termination.

Семантика: connecting = попытка transport, relay_peer_ready = WSS+route pairing завершены, forwarding = numeric loopback SSH TCP доступен и пересылка активна. Это не SSH user authentication и не terminal session count. retrying/failed/stopped различаются. Нет fake RTT/device list. Новых listeners/system services не добавляется; stdio pipes приватны process tree.

Проверки: parser malformed/oversize/unknown/fragments, Rust watch/cancel/supervised lifecycle, existing real SSH integration, Swift/macOS build; runtime restart требует безопасной точки, т.к. действующий helper обслуживает iPhone. Не перезапускать молча при текущей активной приёмке.
