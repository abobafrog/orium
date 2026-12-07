# Сборка iPhone

Baseline — iOS 17+, arm64 iPhone; Apple Silicon Simulator. Проверены полные сборки с Xcode 27.2 / iOS SDK 27.2, UI smoke test в Simulator и установка/запуск на физическом iPhone 15 Pro. Сквозная удалённая сессия на телефоне пока требует приёмки — см. [TESTING](../TESTING.md).

1. Установите полный Xcode с iOS SDK/Simulator и компонентом Metal Toolchain для SwiftTerm shaders. Выберите его в Xcode → Settings → Locations → Command Line Tools. Проверьте `xcodebuild -version` и `xcrun --sdk iphoneos --show-sdk-path`. Недостающий компонент можно загрузить командой `xcodebuild -downloadComponent MetalToolchain`.
2. Установите Rust targets:

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
bash scripts/build-ios.sh
```

Скрипт собирает Rust static libraries, создаёт XCFramework и генерирует настоящий `apps/ios/Zvyaz.xcodeproj`. Он отказывается перезаписывать существующий XCFramework: переместите старый generated framework перед повторной сборкой. Intel Simulator slice пока не создаётся.

3. Откройте проект в Xcode, разрешите SwiftPM загрузить **SwiftTerm exact 1.19.0** и штатно подтвердите `SwiftTermBuildInfoPlugin`, затем выберите собственный Bundle Identifier и Signing Team. Генератор проекта сохраняет выбранную пользователем Team/Bundle ID. Приватные ключи подписи остаются в Keychain и не экспортируются в исходники. SwiftTerm 2.0/main имеет другой API; не меняйте пакет на main без адаптации. Package.resolved фиксирует SwiftTerm 1.19.0 и swift-argument-parser 1.8.2.
4. Сначала соберите для arm64 Simulator, затем физического iPhone. Simulator не заменяет проверку Keychain/Face ID/background/LTE. Simulator `127.0.0.1` может обращаться к машине-хосту и не воспроизводит сеть физического iPhone; удалённый профиль должен использовать настоящий `wss://` домен.

```sh
bash scripts/build-ios-app.sh simulator
bash scripts/build-ios-app.sh device
bash scripts/test-ios.sh
```

Схема автоматически готовит macOS host tool для SwiftTerm: в Xcode 27.2 наблюдалась ошибочная сборка этого generator для iOS. Исходники пакета не меняются, revision сверяется с Package.resolved, plugin validation остаётся включённой. CLI build script использует отдельный DerivedData для каждой платформы.

Для iPhone войдите в Xcode → Settings → Apple Accounts и выберите Team в Signing & Capabilities. Device-режим скрипта выполняет unsigned compile/link check; подписанная установка делается через Xcode Run. При первом запуске Personal Team может понадобиться вручную подтвердить доверие разработчику в настройках iPhone. Personal Team имеет ограничения срока действия подписи; TestFlight/App Store требуют соответствующего Apple Developer Program и review. Распространение не автоматизировано.

5. В настройках сначала нажмите «Создать ключ устройства» и вручную разрешите показанный public key на Mac. Создайте профили через `scripts/configure.py` **без `--identity`** и импортируйте `iphone-connection.secret.json` через «Импортировать профиль JSON». Этот формат версии 1 сохраняет имеющийся ключ iPhone и вообще не содержит SSH private key. Без существующего ключа импорт предложит сначала создать его; неизвестная версия и внедрённый private_key отвергаются. Проверьте host fingerprint непосредственно на Mac и список портов. Старый `client.secret.json` с private key поддерживается для совместимости, но он требует передачи более чувствительного секрета. Замена ключа на iPhone автоматически не отзывает старый ключ на Mac.
6. На главной нажмите «Подключиться», подтвердите device authentication. В терминале используются настоящий PTY и SwiftTerm. Специальные клавиши: Esc, Tab, Ctrl-C, стрелки. Проекты появляются только для реально созданных local listeners.
7. Убедитесь, что Mac запустил проект **на 127.0.0.1:8000** и SSH key допускает этот port. Раздел «Проекты» открывает WKWebView через iPhone loopback listener. Нет глобального ATS/TLS bypass; разрешена только локальная HTTP-сеть. Проверьте конкретную версию iOS и ATS loopback policy.

При фоне app закрывает сокеты и listeners, при возврате переподключается. В настройках устройства Face ID/код можно запоминать на 30 минут для того же профиля, включая блокировку телефона; при отключённой опции или истёкшем сроке потребуется новое подтверждение. Stop, смена профиля и перезапуск сбрасывают окно. Доступ после сна Mac не гарантирован. Для восстановления remote process нужен tmux. WebView пересоздаётся с новым случайным портом, cookies ephemeral; несовместимые absolute URL, redirects и HMR требуют конфигурации проекта, см. NETWORKING.

Удаление локального профиля не отзывает серверный SSH-доступ. Отдельно удалите key на Mac и route на relay. Приватные файлы импорта могут оставаться в Files/iCloud: удалите их после безопасной передачи и проверки.
