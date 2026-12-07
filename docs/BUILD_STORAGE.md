# Компактные сборки и установщики

Оптимизация7декабря сохраняет функции приложения, протокол, проверки доверия,
количество компонентов и тексты лицензий. Runtime release settings не менялись.

## Место на Mac

Dev/test Rust собираются с `debug=1` и `incremental=false`: сохраняются строки и
стек, меньше постоянных промежуточных данных. Сборка после правок может занимать
больше времени. Полная variable-level отладка остаётся доступной:

```sh
CARGO_PROFILE_DEV_DEBUG=2 CARGO_PROFILE_TEST_DEBUG=2 cargo test --workspace --locked
```

При необходимости incremental можно явно включить через
`CARGO_PROFILE_DEV_INCREMENTAL=true` / `CARGO_PROFILE_TEST_INCREMENTAL=true`.
Эти параметры относятся к разработке, не к функциям установленного приложения.

Mac/iOS build scripts до начала проверяют свободное место через
`check-build-space.py`: по умолчанию минимум8GiB на файловых системах назначения.
Они отказываются начинать большую сборку на заполненном диске; автоматического
удаления пользовательских данных нет. Явный порог задаётся `ORIUM_MIN_FREE_GIB`.
Используйте постоянные build paths вместо новых DerivedData на каждую попытку.

Linux release собирается в GitHub Actions по точному SHA исходников:
`.github/workflows/linux-release.yml`. Артефакт содержит два бинарника, Cargo.lock,
SOURCE_REVISION и SHA256SUMS; выполняется настоящий read-only runtime smoke. Хранение
промежуточного GitHub artifact —3дня. Установщики публикуются отдельно в Releases.
Это позволяет собирать Linux без локального Docker cache и без обращения к VPS.

После сбоя места были удалены только rebuildable Rust dependency/incremental
cache и созданные этим заданием Xcode derived data. Подписанная iPhone app сохранена
отдельно, исходники/профили/ключи/отчёты и старые пользовательские контейнеры не
удалялись. Доступно около15GiB вместо125MiB; это моментальный снимок, не обещание
постоянного запаса. Docker factory reset не применялся.

## Размер установщиков

- DMG остаётся UDZO с zlib level9: совместимая упаковка без изменения app payload.
- ZIP использует deflate level9. Для macOS есть отдельный полный offline ZIP с DMG,
  installer, лицензиями и metadata. Общий all-platforms ZIP остаётся дополнительным.
- Одинаковые license texts объединяются по SHA256. `inventory.json` сохраняет
  соответствие original filename → canonical file/hash для каждого пакета.
  Combined notices перечисляют все применимые пакеты перед дословным текстом.
  Проверено284пакета/509привязок: каждый исходный текст byte-identical.
- `stage-release-downloads.py` проверяет candidate и strict public allowlist,
  создаёт native assets/macOS offline ZIP/checksums; upload не выполняет.

Измерено на текущем кандидате: license directory2,797,733→762,440B, без потери
текстов; macOS DMG13,193,576→12,038,177B; полный macOS offline ZIP12,071,712B вместо
прежнего общего20,835,796B. Разные Linux builds используют разные toolchains,
поэтому их размеры не выдаются за чистое сравнение эффективности сжатия.
Все14 файлов app bundle и проверки codesign сохраняются; EXE payload SHA неизменен.

Порядок: committed source → prepare-release.py → verify-release.py --mount-dmg →
stage-release-downloads.py. Опция `--all-platforms` сохраняет общий offline bundle.
Развёртывание/запуск Host и изменение SSH остаются отдельными явными действиями.
