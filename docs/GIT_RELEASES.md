# Исходники и релизы

[abobafrog/orium](https://github.com/abobafrog/orium) — публичные исходники Apache-2.0. [abobafrog/orium-releases](https://github.com/abobafrog/orium-releases) — публичные готовые установщики и точные команды.

Публичная история начинается с проверенного source snapshot. Личные эксплуатационные заметки, одноразовые server rollout scripts, рабочие профили, signing settings, build/target и сырые логи в неё не входят. Generic self-host deployment templates и все runtime-компоненты сохранены.

Перед открытием проверяются tracked tree, redacted Gitleaks scan, generated signing settings, локальные ссылки и SVG. Scanner не является доказательством отсутствия любых секретов. GitHub noreply email позволяет не публиковать личный commit email.

`prepare-release.py` требует чистый committed snapshot и записывает revision, Cargo.lock SHA256, audit и платформы в manifest. `--allow-uncommitted` — только локальный осмотр, не публикация. `publicly_published=false` фиксирует упаковку до upload, а не live-состояние GitHub.

Публичный macOS build: `ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh`. Remap домашнего пути и ad-hoc signing не затрагивают установленную owner-сборку. Публичный artifact проверяется также на личные paths/certificate, а не только на отсутствие secret-файлов.

Linux release workflow собирает exact SHA нативно на Ubuntu 22.04 и выполняет read-only runtime smoke. Windows alpha cross-built; её текущий artifact и будущая native build требуют отдельных проверок. Local toolchain images из исторических Docker review recipes не публикуются автоматически; такие recipes не заявляются воспроизводимыми с чистого clone без подготовки base images.

Порядок: clean source → build → RustSec/licenses → allowlisted packaging → verify → draft release → independent checks → prerelease. SHA256 получайте из доверенного источника; `latest` не заменяет фиксированный version/hash. Offline install не обращается к relay/VPS: [OFFLINE_INSTALL](OFFLINE_INSTALL.md).

iOS distribution/signing, Developer ID/notarization, Authenticode и APNs delivery остаются отдельной работой. Не объявляйте платформу принятой по зелёному Linux job.
