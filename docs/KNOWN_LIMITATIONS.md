# Известные ограничения

Актуальная матрица: [README](../README.md#возможности) и [TESTING](../TESTING.md). Следующая работа: [ROADMAP](../ROADMAP.md).

- Developer alpha без независимого security review, notarization и Authenticode.
- Полная physical-device приёмка новой истории, alerts, process actions, widgets/Island/APNs не завершена. APNs требует платной team.
- iOS закрывает сокеты в фоне. tmux сохраняет процесс, а не SSH socket. Browser URL/state после reconnect могут измениться; накопленный ввод не повторяется.
- Четыре terminal tabs реализованы, но вся load/hostile-output matrix на физическом iPhone не принята.
- LAN и WSS relay реализованы; discovery не заменяет SSH pin. Relay видит metadata и может блокировать соединение.
- Routing tokens остаются bearer credentials; complete endpoint-enforced expiry/rotation/persistent trust ещё впереди.
- WKWebView top-level navigation ограничена loopback, но subresource requests не являются полностью изолированной сетью. HMR/CORS/Origin нужно проверять для конкретного проекта.
- Read-only Git и одиночный JPEG preview не являются полноценными Git client/remote desktop. SFTP UI и video/control не реализованы.
- macOS/Linux имеют collector; нативный Windows collector ещё не готов. Последние Windows/Linux installers требуют проверки на пользовательской системе.
- Короткие collector probes не доказывают whole-product RAM, energy, battery или многосуточную стабильность.
- Старейшие объявленные ОС, Intel Mac и вся VPN/network matrix не проверены.
- Некоторые внутренние identifiers сохраняют Zvyaz для совместимости. Собственные signing/profiles не входят в исходники и установщики.
