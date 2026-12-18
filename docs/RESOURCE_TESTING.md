# Ресурсные проверки

Пробы ниже не меняют VPN, маршруты, firewall, SSH, sleep или рабочие профили. Не используйте `caffeinate`/powermetrics/root helper без отдельного согласия владельца. Тесты не должны мешать работе Happ.

## Изолированный collector

```sh
python3 scripts/measure-native-monitor.py \
  --seconds 900 --interval 15 \
  --binary target/release/orium-monitor \
  --output build/checks/collector-soak-1h.json
```

Это четыре независимых процесса по 15 минут: idle, stream, record и blocked reader. Временный HOME/socket/SQLite отделены от работающего Host. Используется неизменная копия бинарника с SHA256. Проверяются ранний выход, медленный consumer, EOF/cancellation, RSS после прогрева и размер БД. Темп записи и telemetry настоящие, test fixtures в production не внедряются.

`--seconds` — длительность **каждой** фазы. Отчёт обновляется атомарно с 0600; содержит только численные результаты и hash, без child output/credentials. Прошедший короткий прогон не означает многосуточную стабильность. `ps_lifetime_cpu_percent` не является interval CPU или energy.

## Работающий Mac Host

```sh
python3 scripts/measure-host-resources.py \
  --app 'build/ORIUM Host.app' \
  --seconds 3600 --interval 15 \
  --output build/checks/host-passive-1h.json
```

Приложение должно уже работать. Скрипт ничего не запускает/останавливает и не читает profiles/Keychain/history. Он выбирает ровно один Host текущего пользователя, сверяет executable и время старта, обходит не более 64 descendants и измеряет известные роли UI/transport/host/collector/pairing/Git/screen. Остановка/перезапуск выбранного UI завершает наблюдение с failure, а не незаметно подменяет процесс.

CPU вычисляется из разницы накопленного process CPU time между выборками. 100% — один логический core; на multicore значение может превышать 100%. Для первого sample и неизвестного/перезапущенного процесса CPU отмечается null, а не выдуманным нулём. Память — sampled RSS: shared pages могут считаться несколько раз, это не physical footprint и не доказательство отсутствия утечки.

Отчёт содержит роли, hashes и численные counters, без arguments/paths/профилей/имён других приложений. Ограничены descendants, sample count, subprocess timeout и размер вывода. Приватный файл обновляется атомарно.

Это пассивное наблюдение development session. Пользовательская активность и параллельные сборки/тесты не стандартизованы. iPhone, energy/battery, frame latency, системный OpenSSH/tmux и OS-managed helpers вне выбранного дерева не измеряются. Результаты нельзя выдавать за controlled idle benchmark всего продукта.

## Локальные проверки измерителя

```sh
python3 -m unittest discover -s scripts/tests -p 'test_measure_host_resources.py'
```

Проверяются единицы CPU time, long-running process format, rejection NaN/Inf, пути с пробелами и ограничение дерева процессов. Fixtures существуют только в unit tests.

Публикуйте только завершённый отчёт с точной длительностью, binary/script hash, условиями и ограничениями. `status=running` или `interrupted` не считается пройденным тестом. Сводные наблюдения — в [PERFORMANCE](../PERFORMANCE.md).
