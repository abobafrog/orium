import SwiftUI
import ServiceManagement
import AppKit
import Security

@main
struct ZvyazMac: App {
    @StateObject private var helper = HelperController()
    @StateObject private var monitor = HostMonitor()
    @StateObject private var screen=ScreenPreviewController()
    @StateObject private var git=GitAccessController()
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        Window("ORIUM Host", id: "setup") {
            MacWorkspace(git:git,screen:screen,helper:helper,monitor:monitor)
                .frame(minWidth: 720, minHeight: 520)
        }.defaultSize(width: 940, height: 660)
        MenuBarExtra("ORIUM Host", image: helper.transportState == "forwarding" ? "ORIUMMenuActiveTemplate" : helper.running ? "ORIUMMenuTemplate" : "ORIUMMenuStoppedTemplate") {
            Button("Открыть ORIUM Host") {
                openWindow(id: "setup")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text("ORIUM").font(.headline).tracking(3)
                Label(helper.running ? "Помощник запущен" : "Помощник остановлен", systemImage: helper.running ? "checkmark.circle" : "pause.circle")
                Text(helper.transportLabel).font(.caption).foregroundStyle(.secondary)
                Text("TCP-туннель не подтверждает вход SSH пользователя.").font(.caption2).foregroundStyle(.secondary)
                Button(helper.running ? "Приостановить доступ" : "Запустить помощник") { if helper.running { helper.stop() } else { helper.start() } }
                if let error = helper.error { Text(error).font(.caption).foregroundStyle(.orange) }
            }.padding(18).frame(width: 300)
        }.menuBarExtraStyle(.window)
    }
}

private enum MacSection: String, CaseIterable, Identifiable {
    case overview = "Обзор", monitor = "Мониторинг", devices = "Устройства", security = "Безопасность", diagnostics = "Диагностика", settings = "Настройки"
    var id: String { rawValue }
    var symbol: String { switch self { case .overview: "square.grid.2x2"; case .monitor: "chart.xyaxis.line"; case .devices: "iphone"; case .security: "lock.shield"; case .diagnostics: "waveform.path.ecg"; case .settings: "slider.horizontal.3" } }
}
private struct MacWorkspace: View {
    @StateObject private var lan=LANHostController()
    @ObservedObject var git:GitAccessController
    @ObservedObject var screen:ScreenPreviewController
    @ObservedObject var helper: HelperController
    @ObservedObject var monitor: HostMonitor
    @State private var section: MacSection? = .overview
    @AppStorage("mac.appearance") private var appearance = "system"
    private let accent = Color(red: 0.63, green: 0.69, blue: 0.77)
    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 24) {
                Text("ORIUM").font(.title2.bold()).tracking(4).padding(.horizontal, 18).padding(.top, 24)
                List(MacSection.allCases, selection: $section) { item in Label(item.rawValue, systemImage: item.symbol).tag(item) }.listStyle(.sidebar)
                Label(helper.running ? "Процесс работает" : "Доступ приостановлен", systemImage: helper.running ? "circle.fill" : "pause.circle")
                    .font(.caption).foregroundStyle(helper.running ? .green : .secondary).padding(18)
            }.navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 250)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(section?.rawValue ?? "Обзор").font(.largeTitle.bold()).tracking(-0.7)
                    switch section ?? .overview {
                    case .overview:
                        Text("Beyond distance.").font(.title2).foregroundStyle(.secondary)
                        card {
                            Label(Host.current().localizedName ?? "Этот Mac", systemImage: "laptopcomputer").font(.title2.weight(.semibold))
                            Text(ProcessInfo.processInfo.operatingSystemVersionString).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Label(helper.running ? "Помощник запущен" : "Помощник остановлен", systemImage: helper.running ? "checkmark.shield" : "pause.circle").accessibilityIdentifier("helper.status")
                            Text(helper.transportLabel).font(.body.monospaced()).accessibilityIdentifier("helper.transport")
                            if let metrics=helper.telemetry {
                                Text("Rust Helper · uptime \(metrics.uptime_seconds) с · попыток \(metrics.connection_attempts) · сбоев \(metrics.transport_errors)").font(.caption.monospaced())
                                Text("Tokio tasks: \(metrics.active_tokio_tasks) · SSH ciphertext ↓ \(metrics.received_bytes) B / ↑ \(metrics.sent_bytes) B").font(.caption.monospaced())
                                if let rtt=metrics.relay_rtt_us {Text("Mac → Relay WSS RTT: \(Double(rtt)/1000,specifier:"%.1f") мс").font(.caption)}
                                if let queued=metrics.queued_send_bytes {Text("Send buffer: \(queued) / 65536 B").font(.caption)}
                                if let queued=metrics.queued_receive_bytes {Text("Receive buffer: \(queued) / 65536 B").font(.caption)}
                            }
                            if let date = helper.statusDate { Text("Событие: \(date.formatted(date: .omitted, time: .standard))").font(.caption) }
                            Button(helper.running ? "Приостановить удалённый доступ" : "Запустить помощник") { if helper.running { helper.stop() } else { helper.start() } }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("helper.toggle")
                        }
                        card {
                            Text("Защищённый маршрут").font(.headline)
                            Text("ORIUM  →  ORIUM Relay  →  ORIUM Host  →  SSH").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            Text("Схема архитектуры. Статус транспорта поступает из Rust Helper. TCP-туннель не подтверждает SSH-аутентификацию пользователя; число SSH-терминалов helper не определяет; WSS RTT показан отдельно при получении Pong.").foregroundStyle(.secondary)
                        }
                    case .monitor:
                        HostMonitorView(monitor: monitor)
                    case .devices:
                        MacPairingPanel(root: helper)
                    case .security:
                        card {
                            Label("Ключи остаются на устройствах", systemImage: "key.horizontal").font(.title3.bold())
                            Text("Профиль Mac хранится в Keychain. SSH проверяется по закреплённому ключу Mac; Relay передаёт зашифрованный поток.")
                            Text("Остановка помощника прекращает доступ по текущему маршруту, но не отзывает SSH-ключ или доверие. QR-приглашения и выделенные устройства управляются в разделе «Устройства». Полный отзыв требует удаления выделенного SSH-ключа и маршрута Relay.").foregroundStyle(.secondary)
                            Button("Остановить удалённый доступ", role: .destructive) { helper.stop() }.disabled(!helper.running)
                        }
                    case .diagnostics:
                        card {
                            Text("Наблюдаемое состояние").font(.headline)
                            Text(helper.running ? "Дочерний процесс помощника запущен." : "Дочерний процесс помощника не запущен.")
                            if let error = helper.error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                            Text(helper.transportLabel).font(.body.monospaced())
                            Text("Состояния pairing/forwarding/retry, WSS RTT, трафик и очереди поступают из Rust Helper. Подробные DNS/TLS stages и SSH user authentication здесь не подтверждаются. Терминал доступен на iPhone.").foregroundStyle(.secondary)
                            Text("Happ и системная маршрутизация не изменяются. Новые публичные SSH/VNC-порты не создаются.").font(.caption)
                        }
                    case .settings:
                        card {
                            Picker("Оформление", selection: $appearance) { Text("Системное").tag("system"); Text("Тёмное").tag("dark"); Text("Светлое").tag("light") }.pickerStyle(.segmented)
                        }
                        HelperPanel(helper: helper)
                        LANHostPanel(controller:lan)
                        ScreenPreviewPanel(controller:screen)
                        GitAccessPanel(controller:git)
                    }
                    if section != .diagnostics, let error = helper.error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
                    Spacer(minLength: 16)
                }.padding(32).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }.background(Color(nsColor: .windowBackgroundColor))
        }.onReceive(NotificationCenter.default.publisher(for:.oriumLANPermissionChanged)) { _ in lan.stopForPermissionChange() }
        .tint(accent).preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
    }
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16, content: content).padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)).overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.06)))
    }
}

private struct HelperPanel: View {
    @ObservedObject var helper: HelperController
    @State private var confirmErase = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Color.accentColor)
                Text("ORIUM").font(.caption.weight(.bold)).tracking(3)
                Spacer()
                Text("ORIUM HOST").font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Beyond distance.").font(.title.bold()).tracking(-0.5)
                Text("Рабочая среда — рядом, даже когда вы далеко.").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                Image(systemName: "laptopcomputer").font(.system(size: 34, weight: .light)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 5) {
                    Text(Host.current().localizedName ?? "Этот Mac").font(.headline)
                    Label(helper.running ? "Помощник запущен" : "Помощник остановлен", systemImage: helper.running ? "checkmark.shield" : "pause.circle")
                        .foregroundStyle(helper.running ? Color.green : .secondary).accessibilityIdentifier("helper.status")
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
            if let error = helper.error { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange).accessibilityIdentifier("helper.error") }
            Button(helper.running ? "Остановить помощник" : "Запустить помощник") {
                if helper.running { helper.stop() } else { helper.start() }
            }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("helper.toggle")
            Text("Подключение и терминал открываются на iPhone. Индикатор выше показывает процесс помощника; состояние SSH видно на телефоне.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button { helper.importConfiguration() } label: { Label("Импортировать профиль Mac…", systemImage: "square.and.arrow.down") }
                .disabled(helper.running).accessibilityIdentifier("helper.import")
            Toggle("Открывать при входе", isOn: Binding(get: { SMAppService.mainApp.status == .enabled }, set: { enabled in
                do { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { helper.error = "Не удалось изменить автозапуск. Проверьте Системные настройки → Основные → Объекты входа." }
            }))
            HStack {
                Button("Удалить профиль", role: .destructive) { confirmErase = true }
                Spacer()
                Button("Завершить") { helper.stop(); NSApplication.shared.terminate(nil) }
            }.font(.caption)
        }.tint(Color(red: 0.40, green: 0.59, blue: 0.94))
        .confirmationDialog("Удалить локальный профиль?", isPresented: $confirmErase) {
            Button("Удалить и остановить помощник", role: .destructive) { helper.erase() }
        } message: { Text("Профиль удаляется из Keychain этого Mac. Для отзыва доступа дополнительно отзовите route и SSH-ключ iPhone.") }
    }
}

@MainActor
final class HelperController: ObservableObject {
    @Published var running = false
    @Published var error: String?
    @Published var transportState = "stopped"
    @Published var statusDate: Date?
    private var statusReader: FileHandle?
    private var statusTask: Task<Void, Never>?
    var transportLabel: String {
        switch transportState {
        case "connecting": "Соединение с Relay / ожидание пары"
        case "relay_peer_ready": "Relay связал пару устройств"
        case "forwarding": "SSH TCP-туннель активен"
        case "retrying": "Переподключение к Relay"
        case "failed": "Соединение отклонено"
        default: "Транспорт остановлен"
        }
    }
    private var process: Process?
    private var control: FileHandle?
    private var generation = UUID()
    @Published var telemetry:HelperMetrics?
    private let service = "app.zvyaz.mac-agent"
    private var activeRoute: String?
    private var activeRelayOrigin:String?
    var pairingRelayOrigin:String? {activeRelayOrigin}
    func routeInUse(_ route: String) -> Bool { activeRoute == route || deviceHelpers[route] != nil }
    private let accountName: String
    private var deviceHelpers: [String: (HelperController, Date)] = [:]
    private var deviceExpiryTasks: [String: Task<Void, Never>] = [:]
    init(account: String = "relay") { accountName = account }
    func attachDevice(route: String, expires: Date, data: Data? = nil) throws {
        guard expires > Date(), route.count == 32, activeRoute != route else { throw ConfigError.invalid }
        if deviceHelpers[route] != nil { return }
        let child = HelperController(account: "relay-device-" + route)
        if let data { try child.saveProfile(data) }
        guard deviceHelpers.count < 3 else { throw ConfigError.invalid }
        deviceHelpers[route] = (child, expires)
        NotificationCenter.default.post(name:.oriumLANPermissionChanged,object:nil)
        deviceExpiryTasks[route] = Task { [weak child] in
            try? await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }; child?.stop()
            NotificationCenter.default.post(name:.oriumLANPermissionChanged,object:nil)
        }
        if running { child.start() }
    }
    func detachDevice(route:String) {
        deviceExpiryTasks.removeValue(forKey:route)?.cancel()
        if let (child,_)=deviceHelpers.removeValue(forKey:route) {child.erase()}
    }
    private func saveProfile(_ data: Data) throws {
        guard data.count <= 65536 else { throw ConfigError.invalid }
        let result = SecItemUpdate(keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecItemNotFound {
            var item = keychainQuery; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ConfigError.invalid }
        } else if result != errSecSuccess { throw ConfigError.invalid }
    }
    // Imported configuration is stored in Keychain, never argv or UserDefaults.
    func importConfiguration() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65536 else { throw ConfigError.invalid }
            let data = try Data(contentsOf: url)
            guard let config = try JSONSerialization.jsonObject(with: data) as? [String: String],
                  config["relay_url"]?.hasPrefix("wss://") == true || config["relay_url"]?.hasPrefix("ws://127.0.0.1:") == true,
                  config["route"]?.count == 32, config["token"]?.count == 64 else { throw ConfigError.invalid }
            let query = keychainQuery
            let result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if result == errSecItemNotFound {
                var item = query; item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ConfigError.invalid }
            } else if result != errSecSuccess { throw ConfigError.invalid }
            error = nil
        } catch { self.error = "Не удалось импортировать конфигурацию помощника." }
    }
    private var keychainQuery: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: accountName] }
    func start() {
        guard process == nil else { return }
        do {
            var query = keychainQuery; query[kSecReturnData as String] = true
            var item: CFTypeRef?
            let keychainStatus = SecItemCopyMatching(query as CFDictionary, &item)
            guard keychainStatus == errSecSuccess else { throw ConfigError.keychain(keychainStatus) }
            guard let data = item as? Data else { throw ConfigError.invalid }
            guard let profile = try JSONSerialization.jsonObject(with: data) as? [String: String], let route = profile["route"] else { throw ConfigError.invalid }
            activeRoute = route
            activeRelayOrigin=profile["relay_url"]
            if accountName == "relay" { try restorePairedDeviceRoutes(root:self) }
            guard let executable = Bundle.main.url(forAuxiliaryExecutable: "zvyaz-mac-agent") else { self.error = "В bundle отсутствует zvyaz-mac-agent. Соберите приложение через scripts/build-macos.sh."; return }
            let child = Process(); let input = Pipe(); let output = Pipe()
            child.executableURL = executable; child.arguments = ["--supervised"]
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            let current = UUID(); generation = current
            let parser = HelperStatusParser()
            let (updates, continuation) = AsyncStream<HelperUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
            statusReader = output.fileHandleForReading
            output.fileHandleForReading.readabilityHandler = { handle in
                guard let data = try? handle.read(upToCount: 1024), !data.isEmpty else { handle.readabilityHandler = nil; continuation.finish(); return }
                if let update = parser.feedUpdate(data) { continuation.yield(update) }
            }
            statusTask = Task { [weak self] in
                for await update in updates {
                    guard let self, !Task.isCancelled, self.generation == current else { return }
                    self.transportState = update.state;self.telemetry=update.metrics; self.statusDate = Date()
                }
            }
            child.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == current else { return }
                    for (device, _) in self.deviceHelpers.values { device.stop() }
                    self.running = false; self.process = nil; self.transportState = "stopped"
                    self.statusReader?.readabilityHandler = nil; try? self.statusReader?.close(); self.statusReader = nil
                    self.statusTask?.cancel(); self.statusTask = nil
                    try? self.control?.close(); self.control = nil
                    self.error = "Помощник завершился. Проверьте конфигурацию."
                }
            }
            try child.run()
            process = child; running = true; error = nil; transportState = "connecting"
            for (device, expiry) in deviceHelpers.values { if expiry > Date() { device.start() } }
            control = input.fileHandleForWriting
            var length = UInt32(data.count).littleEndian
            var payload = withUnsafeBytes(of: &length) { Data($0) }
            payload.append(data)
            let writer = input.fileHandleForWriting
            Task.detached { [weak self, payload] in
                do { try writer.write(contentsOf: payload) }
                catch { await MainActor.run {
                    guard let self, self.generation == current else { return }
                    self.stop(); self.error = "Не удалось передать настройки помощнику."
                } }
            }
        } catch ConfigError.keychain(let status) {
            stop()
            self.error = status == errSecItemNotFound ? "Сохранённый профиль Keychain не найден. Существующий профиль не удалялся." : "Keychain не разрешил прочитать сохранённый профиль (код \(status)). После обновления подписи может потребоваться подтверждение в системном окне. Профиль не удалялся."
        } catch { stop(); self.error = "Помощник не запущен. Проверьте импортированные настройки и сборку." }
    }
    func stop() {
        if accountName == "relay" { NotificationCenter.default.post(name:.oriumLANPermissionChanged,object:nil) }
        for (device, _) in deviceHelpers.values { device.stop() }
        generation = UUID()
        statusReader?.readabilityHandler = nil; try? statusReader?.close(); statusReader = nil
        statusTask?.cancel(); statusTask = nil; transportState = "stopped";telemetry=nil
        if let process, process.isRunning { process.terminate() }
        try? control?.close(); control = nil; process = nil; running = false
    }
    func erase() { stop(); let result = SecItemDelete(keychainQuery as CFDictionary); if result != errSecSuccess && result != errSecItemNotFound { error = "Не удалось удалить настройки из Keychain." } }
    enum ConfigError: Error { case invalid; case keychain(OSStatus) }
}
