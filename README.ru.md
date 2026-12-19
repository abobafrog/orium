[English](./README.md) · **Русский**

<h1 align="center">
  <img src="./assets/brand/ORIUM-master.png" width="100" alt=""><br>
  ORIUM
</h1>
<p align="center"><strong>Ваш Mac всегда под рукой.</strong></p>
<p align="center">
  <img alt="Developer alpha" src="https://img.shields.io/badge/status-developer_alpha-995B19">
  <img alt="iOS 17+" src="https://img.shields.io/badge/iOS-17%2B-345784">
  <a href="./LICENSE"><img alt="Apache 2.0" src="https://img.shields.io/badge/license-Apache_2.0-405B58"></a>
</p>

ORIUM — нативное приложение с открытым исходным кодом для удалённой работы с Mac через iPhone. Вернитесь в терминал, передайте файлы по SFTP, проверьте расход памяти или откройте локальный сайт, не выставляя его порт в интернет.

**[Начало работы](#начало-работы)** · [Архитектура](#архитектура) · [Свой сервер](#свой-сервер) · [Ограничения](#ограничения)

## Интерфейс

**Русский** · [Посмотреть интерфейс на английском](./README.md#screenshots)

<p align="center">
  <a href="./docs/assets/screenshots/home.png"><img width="31%" src="./docs/assets/screenshots/home.png" alt="Подключение компьютера"></a>
  <a href="./docs/assets/screenshots/terminal.png"><img width="31%" src="./docs/assets/screenshots/terminal.png" alt="Настройки терминала"></a>
  <a href="./docs/assets/screenshots/files.png"><img width="31%" src="./docs/assets/screenshots/files.png" alt="Файлы SFTP"></a>
</p>

<p align="center">Подключение компьютера · Настройки терминала · Файлы SFTP</p>

<p align="center">
  <a href="./docs/assets/screenshots/projects.png"><img width="31%" src="./docs/assets/screenshots/projects.png" alt="Локальные проекты"></a>
  <a href="./docs/assets/screenshots/tools.png"><img width="31%" src="./docs/assets/screenshots/tools.png" alt="Инструменты"></a>
  <a href="./docs/assets/screenshots/settings.png"><img width="31%" src="./docs/assets/screenshots/settings.png" alt="Язык и оформление"></a>
</p>

<p align="center">Локальные проекты · Инструменты · Язык и оформление</p>

<details>
<summary>ORIUM Host на macOS</summary>

![ORIUM Host](./docs/assets/screenshots/host.png)

</details>

*Снимки сделаны в симуляторе iOS и в изолированном окне Host на macOS.*

### Язык

На iPhone и Mac откройте **Настройки → Язык** и выберите **Системный**, **English** или **Русский**. ORIUM запомнит выбор. Если язык системы не поддерживается, приложение откроется на английском.

Окно Host в Windows и сообщения командной строки в Linux используют язык системы. Чтобы изменить его для ORIUM, перед запуском задайте `ORIUM_LANGUAGE=ru` или `ORIUM_LANGUAGE=en`. Часть технических сообщений остаётся на английском.

## Возможности

- **[Терминал](./docs/TERMINAL_SESSIONS.md)** — работайте в нескольких вкладках SwiftTerm. После обрыва можно вернуться к запущенному процессу в tmux.
- **[Файлы](./docs/SFTP.md)** — просматривайте папки, загружайте файлы с iPhone и сохраняйте их с Mac в «Файлы». Текст можно передавать через буфер обмена в обе стороны по кнопке.
- **Локальные проекты** — откройте сайт на разрешённом локальном порту в WKWebView и изучите страницу через [Pocket DevTools](./docs/POCKET_DEVTOOLS.md).
- **Мониторинг** — следите за нагрузкой на процессор, памятью, историей и [процессами](./docs/PROCESSES.md). Проверяйте [Git](./docs/GIT_CENTER.md), [порты](./docs/PORT_INSPECTOR.md) и [Docker](./docs/REMOTE_DOCKER.md) прямо в приложении.
- **Экран Mac** — с разрешения macOS можно получить отдельный снимок экрана. Видеотрансляции и управления мышью нет.

## Архитектура

Оболочка, файлы и веб-серверы остаются на Mac. За интерфейс и жизненный цикл отвечает SwiftUI. Ядро на Rust устанавливает SSH по одному из двух маршрутов и при каждом подключении сверяет ключ компьютера с сохранённым.

```mermaid
flowchart TD
    Phone["iPhone · SwiftUI + Rust SSH"] <-->|LAN| Host["ORIUM Host · macOS"]
    Phone <-->|WSS| Relay["Self-hosted relay"]
    Relay <-->|WSS| Host
    Host <-->|loopback| SSH["OpenSSH"]
    SSH --> Shell["PTY / tmux"]
    SSH --> Files["SFTP"]
    SSH --> Web["localhost"]
```

Host передаёт поток локальному SSH-серверу по заданному loopback-адресу. SSH заканчивается на OpenSSH вашего Mac. Ретранслятор видит метаданные соединения и может прервать передачу, но не получает сеансовых ключей SSH. [Устройство проекта](./ARCHITECTURE.md) · [Транспорт](./docs/NETWORKING.md)

## Начало работы

> **Альфа-версия для разработчиков.** Начните в доверенной локальной сети со своего Mac. Для этого внешний сервер не нужен. Версия из этой ветки собирается из исходников. Большинство подробных инструкций на русском языке.

Понадобятся Mac на Apple Silicon с macOS 13 или новее, Git, rustup и полный Xcode со Swift 6, iOS SDK, Simulator и Metal Toolchain. Для установки на телефон нужен iPhone с iOS 17 или новее. Это минимальные версии для сборки. Не все версии ОС проверены.

### 1. Соберите приложения для Mac и iPhone

```sh
git clone https://github.com/abobafrog/orium.git
cd orium
rustup toolchain install 1.95.0 --profile minimal
rustup override set 1.95.0
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh
bash scripts/build-ios.sh
open apps/ios/*.xcodeproj
```

Выполняйте команды в свежей копии репозитория. Скрипт iOS собирает Rust XCFramework и не перезаписывает существующий. Для Mac используется локальная подпись ad hoc. Перенесите `build/ORIUM Host.app` в «Программы» и откройте. При сборке SSH не включается. [Настройка Mac](./docs/SETUP_MAC.md) · [Офлайн-пакеты](./docs/OFFLINE_INSTALL.md)

### 2. Установите приложение на iPhone

В Xcode дождитесь загрузки SwiftTerm. Выберите свою команду Apple для приложения и ORIUMActivity. Задайте уникальные Bundle ID так, чтобы идентификатор расширения начинался с идентификатора приложения. Выберите iPhone и запустите схему приложения iOS. Подпись Personal Team нужно периодически обновлять. При обновлении сохраняйте команду и идентификаторы. Установки этой версии через App Store или TestFlight нет. [Сборка и подпись](./docs/SETUP_IPHONE.md)

### 3. Подключитесь к Mac

1. По [инструкции для Mac](./docs/SETUP_MAC.md) подготовьте отдельный OpenSSH на числовом loopback-адресе. Установите tmux и включите подсистему SFTP, если нужна передача файлов.
2. В Host выберите локальный адрес Mac и нажмите **Включить LAN**. На iPhone выберите **Другие способы** для ручной настройки. Создайте ключ устройства, разрешите на Mac только его открытую часть и сверьте отпечаток ключа сервера на самом Mac. Если настроена [выдача QR-приглашений](./docs/QR_ENROLLMENT.md), можно воспользоваться приглашением.
3. Выберите компьютер, подключитесь и откройте терминал. Попробуйте выполнить `pwd`. Для просмотра локального сайта сначала разрешите его конкретный loopback-порт. [Первое подключение](./docs/FIRST_CONNECTION.md)

## Свой сервер

Если iPhone не видит Mac напрямую, разверните [ORIUM Relay](./crates/relay-server) на своём сервере. Настройте TLS, выдайте отдельные учётные данные телефону и Host и запустите помощник на Mac. Обе стороны подключаются к серверу по WSS. Домен в [инструкции по развёртыванию](./docs/SETUP_RELAY.md) приведён для примера.

## Безопасность и приватность

На iPhone секреты хранятся в Keychain. Обнаружение компьютера в сети не подтверждает его подлинность. Терминал и SFTP получают права SSH-пользователя. Домашняя папка открывается первой, но не ограничивает доступ. При потере телефона отзовите доступ на компьютере. Одного удаления локального профиля недостаточно.

Независимый аудит безопасности ORIUM пока не проводился. Не публикуйте ключи, QR-приглашения, профили и вывод терминала в обсуждениях. [Модель угроз и отправка отчёта об уязвимости](./SECURITY.md)

## Ограничения

- **iPhone и Mac** — основные платформы. Базовый сценарий SSH и tmux проверен на физических устройствах. Блокировка телефона или смена сети может прервать SSH. tmux сохраняет процесс. ORIUM не отправляет старый ввод повторно.
- **[SFTP](./docs/SFTP.md)** требует рабочего пространства с tmux и одного свободного канала из четырёх, общих для терминалов, мониторинга и файлов. В фоне передача останавливается. При обрыве может остаться скрытый файл `.part`. Лимит на файл — 1 ГиБ.
- **Экспериментальные возможности.** Набор функций [Host для Linux и Windows](./docs/PORTABLE_HOST.md) различается. [Снимки метрик Windows и управление доверием](./docs/WINDOWS_MONITOR_AND_TRUST.md), виджеты, Live Activities и доставка уведомлений требуют дополнительных проверок на устройствах. Для APNs нужна подходящая платная команда Apple.

## Планы и участие

В приоритете восстановление после сна, передача файлов при нестабильной связи и воспроизводимая установка. См. [план развития](./ROADMAP.md), [известные ограничения](./docs/KNOWN_LIMITATIONS.md), [матрицу проверок](./TESTING.md) и [замеры производительности](./PERFORMANCE.md).

Перед отправкой изменений прочитайте [руководство для участников](./CONTRIBUTING.md). В отчёте об ошибке укажите версию ОС, способ подключения, шаги воспроизведения и результат. Уточните, где проверяли — на симуляторе или на устройстве.

## Лицензия

[Apache License 2.0](./LICENSE)
