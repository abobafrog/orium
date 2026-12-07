# Ресурсы и размеры

Измерения от 7 декабря 2026. Публичные числа: [JSON](docs/benchmarks/2026-12-07.json). Графики строит [render-readme-charts.py](scripts/render-readme-charts.py), без синтетической телеметрии.

## Collector regression

Отдельный release collector на macOS Apple Silicon после исправления atomic history. Четыре новых процесса, каждый работает 60 секунд; RSS измеряется периодическими выборками `ps`. `peak_rss_kib` — максимум наблюдавшихся выборок, не верхняя граница потребления. Начальные значения до прогрева не используются для обещаний.

| Фаза | Наблюдавшийся пик RSS, KiB | Завершение после parent EOF, ms | SQLite, bytes |
|---|---:|---:|---:|
| idle | 6032 | 2 | 0 |
| stream | 7680 | 8 | 0 |
| record | 8848 | 8 | 90112 |
| blocked consumer | 7744 | 4 | 0 |

![Collector RSS](docs/assets/collector-rss.svg)

В blocked phase два медленных consumer отключены. Проверка cancellation и история прошли. Hash измеренного бинарника и длительности находятся в JSON; это исторический measurement binary, не обещание совпадения с каждым последующим пакетом.

## Более длинный baseline

До atomic-history fix проведено четыре фазы по 300 секунд: суммарно 20 минут, **другой binary hash**. Пики по фазам: 6032 / 7584 / 9168 / 7840 KiB, EOF 4 / 3 / 8 / 4 ms. Это отдельный baseline, а не продолжение одной временной серии и не доказательство улучшения RAM новым исправлением.

Collector-only probes не измеряют SwiftUI, SSH, терминальные renderer, battery/energy, frame latency или многосуточную стабильность. Lifetime CPU в старом `ps` report не выдаётся за instantaneous CPU/energy. Долгие whole-product tests остаются в [ROADMAP](ROADMAP.md).

## Пакеты

![Download sizes](docs/assets/packages.svg)

Размеры — фактические bytes отдельных подготовленных release downloads; десятичные MB. Разный состав платформ не позволяет сравнивать эффективность ОС. macOS offline ZIP включает installer и DMG.

Экономия без удаления функций: release thin LTO/debuginfo stripping, сжатие DMG/ZIP, отдельный macOS download вместо обязательного all-platform bundle, дедупликация только побайтно одинаковых лицензий. Все 509 license associations для 284 пакетов сохранены. Физические license texts: 2 797 733 → 762 440 bytes в сравнивавшихся кандидатах.

## Воспроизведение графиков

Готовые SVG включены в репозиторий; Matplotlib нужен только для их обновления, не для приложения.

```sh
python3 -m venv .local/charts
.local/charts/bin/pip install -r docs/benchmarks/requirements.txt
.local/charts/bin/python scripts/render-readme-charts.py
```

Генератор не запускает benchmarks и не подменяет измерения. Изолированные и пассивные ресурсные пробы описаны в [RESOURCE_TESTING](docs/RESOURCE_TESTING.md). Для новой пробы используйте `scripts/measure-native-monitor.py --help`, сохраните hash бинарника, OS/архитектуру, длительность и ограничения. Не публикуйте сырые paths, device IDs или профили.
