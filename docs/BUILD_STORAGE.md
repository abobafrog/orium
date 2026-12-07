# Место на диске и компактная упаковка

## Локальная сборка

В dev/test профилях Rust включён `debug=1` и выключен incremental cache. Функции и release settings сохранены. Для полного variable-level debug можно явно задать `CARGO_PROFILE_DEV_DEBUG=2` / `CARGO_PROFILE_TEST_DEBUG=2`; это увеличит размер. Release использует thin LTO, codegen-units=1 и strip debuginfo.

Mac/iOS build scripts сначала проверяют доступное место, по умолчанию требуют не менее 8 GiB. Это стартовый guard, а не гарантия достаточности всей сборки. Rust и Swift caches могут занимать несколько GiB; не дублируйте toolchains/targets без необходимости.

Rebuildable cache очищайте только после завершения процессов сборки и проверки нужных artifacts. Не удаляйте `.local`, профили, базы, ключи, signing materials, пользовательские Docker volumes или установленные приложения ради экономии места. Docker factory reset не нужен для очистки собственных compiler caches.

Hosted Linux/Windows release workflows позволяют собирать эти бинарники без локального Docker cache. Они сохраняют exact source revision и короткоживущие artifacts. Windows cross-build не означает runtime acceptance.

## Публичный macOS artifact

`ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh` включает Rust/Swift/C path remapping, удаляет только Swift debug/module path metadata и использует ad-hoc signing. Runtime functionality сохраняется. Проверка: `python3 scripts/verify-public-artifacts.py 'build/ORIUM Host.app'`. Личная установленная owner-сборка не должна заменяться автоматически; можно задать отдельный `ORIUM_MAC_APP_PATH`.

Ad-hoc не подтверждает издателя и не заменяет Developer ID/notarization. Debug symbols сохраняйте отдельно приватно, если они нужны для диагностики; не распространяйте домашние пути и личный сертификат.

## Установщики

- DMG: UDZO, zlib level 9. ZIP: deflate level 9.
- Отдельный macOS offline ZIP позволяет не скачивать Linux/Windows без необходимости. All-platform bundle остаётся дополнительным.
- Одинаковые license texts объединяются по SHA256 только после побайтной проверки. Inventory сохраняет original filename → canonical file/hash для каждого пакета; notices — все associations.
- В измеренном license sample 284 packages / 509 associations сохранены; 2 797 733 → 762 440 bytes физических texts. Это не удаление лицензий или функций.

Актуальные размеры: [PERFORMANCE](../PERFORMANCE.md) и [JSON](benchmarks/2026-12-07.json). Разный состав платформ/toolchains нельзя выдавать за чистое сравнение сжатия.

Порядок: clean committed source → prepare-release → verify-release → stage-release-downloads → review → prerelease. Скрипты packaging сами ничего не публикуют и не запускают Host.

## Сжатие старых локальных build snapshots

28 предыдущих снимков `.app`/`.xcframework` сохранены в приватных ZIP с manifest/hash. Перед удалением каждого несжатого снимка архив распакован в отдельную папку: проверены bytes, file permissions, symlink targets, extended attributes и тот же результат codesign verification. Текущие apps, iPhone builds 2/3, profiles, Keychain и working framework не затронуты.

Суммарные file bytes резервных снимков: 2 000 110 445 → 794 682 559; это около 1,2 GB меньше файлов, а не гарантированное увеличение APFS free space на ту же величину. Shared extents/snapshots и параллельная работа ОС влияют на фактическое свободное место. Restore instructions и manifests сохранены рядом с приватными архивами и не публикуются.
