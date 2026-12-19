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
    @AppStorage(AppLanguage.key) private var language = "system"
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        Window("ORIUM Host", id: "setup") {
            MacWorkspace(git:git,screen:screen,helper:helper,monitor:monitor)
                .environment(\.locale, Locale(identifier: AppLanguage.resolve(language)))
                .frame(minWidth: 720, minHeight: 520)
        }.defaultSize(width: 940, height: 660)
        MenuBarExtra("ORIUM Host", image: helper.transportState == "forwarding" ? "ORIUMMenuActiveTemplate" : helper.running ? "ORIUMMenuTemplate" : "ORIUMMenuStoppedTemplate") {
            Button(L("Open ORIUM Host")) {
                openWindow(id: "setup")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text("ORIUM").font(.headline).tracking(3)
                Label(helper.running ? L("Helper Running") : L("Helper Stopped"), systemImage: helper.running ? "checkmark.circle" : "pause.circle")
                Text(helper.transportLabel).font(.caption).foregroundStyle(.secondary)
                Text(L("A TCP tunnel doesn’t confirm SSH sign-in.")).font(.caption2).foregroundStyle(.secondary)
                Button(helper.running ? L("Pause Access") : L("Start Helper")) { if helper.running { helper.stop() } else { helper.start() } }
                if let error = helper.error { Text(error).font(.caption).foregroundStyle(.orange) }
            }.padding(18).frame(width: 300)
        }.menuBarExtraStyle(.window)
    }
}

private enum MacSection: String, CaseIterable, Identifiable {
    case overview = "Overview", monitor = "Monitoring", devices = "Devices", security = "Security", diagnostics = "Diagnostics", settings = "Settings"
    var id: String { rawValue }
    var symbol: String { switch self { case .overview: "square.grid.2x2"; case .monitor: "chart.xyaxis.line"; case .devices: "iphone"; case .security: "lock.shield"; case .diagnostics: "waveform.path.ecg"; case .settings: "slider.horizontal.3" } }
}
private struct MacWorkspace: View {
    @Environment(\.locale) private var locale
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
                List(MacSection.allCases, selection: $section) { item in Label(L(item.rawValue), systemImage: item.symbol).foregroundStyle(.primary).tag(item) }.listStyle(.sidebar)
                Label(helper.running ? L("Process Running") : L("Access Paused"), systemImage: helper.running ? "circle.fill" : "pause.circle")
                    .font(.caption).foregroundStyle(helper.running ? .green : .secondary).padding(18)
            }.navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 250)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(section.map { L($0.rawValue) } ?? L("Overview")).font(.largeTitle.bold()).tracking(-0.7)
                    switch section ?? .overview {
                    case .overview:
                        card {
                            Label(Host.current().localizedName ?? L("This Mac"), systemImage: "laptopcomputer").font(.title2.weight(.semibold))
                            Text(verbatim: "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.patchVersion)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            Label(helper.running ? L("Helper Running") : L("Helper Stopped"), systemImage: helper.running ? "checkmark.shield" : "pause.circle").accessibilityIdentifier("helper.status")
                            if helper.running { Text(helper.transportLabel).accessibilityIdentifier("helper.transport") }
                            Button(helper.running ? L("Pause Remote Access") : L("Start Helper")) { if helper.running { helper.stop() } else { helper.start() } }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("helper.toggle")
                        }
                        card {
                            Text(L("Secure Route")).font(.headline)
                            Text("ORIUM  →  ORIUM Relay  →  ORIUM Host  →  SSH").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            Text(L("Connect from your iPhone to check SSH sign-in status.")).foregroundStyle(.secondary)
                        }
                    case .monitor:
                        HostMonitorView(monitor: monitor)
                    case .devices:
                        MacPairingPanel(root: helper)
                    case .security:
                        card {
                            Label(L("Keys Stay on Your Devices"), systemImage: "key.horizontal").font(.title3.bold())
                            Text(L("Your Mac profile is stored in Keychain. SSH verifies the pinned Mac key. The relay forwards the encrypted stream."))
                            Text(L("Stopping the helper closes this route without revoking SSH keys or trust. Manage QR invitations and paired devices in Devices. To fully revoke access, remove both the dedicated SSH key and the relay route.")).foregroundStyle(.secondary)
                            Button(L("Stop Remote Access"), role: .destructive) { helper.stop() }.disabled(!helper.running)
                        }
                    case .diagnostics:
                        card {
                            Text(L("Connection Status")).font(.headline)
                            Text(helper.running ? L("Helper Running") : L("Helper Stopped"))
                            if let error = helper.error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                            Text(helper.transportLabel).font(.body.monospaced())
                            if let metrics=helper.telemetry {
                                Text(L("Uptime %@ sec · Attempts %@ · Errors %@", "\(metrics.uptime_seconds)", "\(metrics.connection_attempts)", "\(metrics.transport_errors)")).font(.caption.monospaced())
                                Text(L("Tokio tasks: %@ · SSH traffic ↓ %@ B / ↑ %@ B", "\(metrics.active_tokio_tasks)", "\(metrics.received_bytes)", "\(metrics.sent_bytes)")).font(.caption.monospaced())
                                if let rtt=metrics.relay_rtt_us {Text(L("Mac → Relay WSS RTT: %@ ms", String(format: "%.1f", Double(rtt)/1000))).font(.caption)}
                                if let queued=metrics.queued_send_bytes {Text(L("Send buffer: %@ / 65536 B", "\(queued)")).font(.caption)}
                                if let queued=metrics.queued_receive_bytes {Text(L("Receive buffer: %@ / 65536 B", "\(queued)")).font(.caption)}
                            }
                            if let date = helper.statusDate { Text(L("Event: %@", "\(date.formatted(date: .omitted, time: .standard))")).font(.caption) }
                            Text(L("Relay latency is measured using Pong responses. The tunnel doesn’t confirm SSH sign-in. Check sign-in status and the terminal on your iPhone.")).foregroundStyle(.secondary)
                            Text(L("Happ and system routing remain unchanged. No new public SSH or VNC ports are opened.")).font(.caption)
                        }
                    case .settings:
                        card {
                            LanguagePicker()
                            Picker(L("Appearance (alternate)"), selection: $appearance) { Text(L("System (alternate) (alternate)")).tag("system"); Text(L("Dark (alternate)")).tag("dark"); Text(L("Light (alternate)")).tag("light") }.pickerStyle(.segmented).id(locale.identifier)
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
            Text(L("Remote Access")).font(.title2.bold())
            HStack(spacing: 16) {
                Image(systemName: "laptopcomputer").font(.system(size: 34, weight: .light)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 5) {
                    Text(Host.current().localizedName ?? L("This Mac")).font(.headline)
                    Label(helper.running ? L("Helper Running") : L("Helper Stopped"), systemImage: helper.running ? "checkmark.shield" : "pause.circle")
                        .foregroundStyle(helper.running ? Color.green : .secondary).accessibilityIdentifier("helper.status")
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
            if let error = helper.error { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange).accessibilityIdentifier("helper.error") }
            Button(helper.running ? L("Stop Helper") : L("Start Helper")) {
                if helper.running { helper.stop() } else { helper.start() }
            }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("helper.toggle")
            Text(L("Check SSH sign-in status on your iPhone."))
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button { helper.importConfiguration() } label: { Label(L("Import Mac Profile…"), systemImage: "square.and.arrow.down") }
                .disabled(helper.running).accessibilityIdentifier("helper.import")
            Toggle(L("Open at Login"), isOn: Binding(get: { SMAppService.mainApp.status == .enabled }, set: { enabled in
                do { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { helper.error = L("Couldn’t update login settings. Check System Settings → General → Login Items.") }
            }))
            HStack {
                Button(L("Delete Profile"), role: .destructive) { confirmErase = true }
                Spacer()
                Button(L("End Process (alternate)")) { helper.stop(); NSApplication.shared.terminate(nil) }
            }.font(.caption)
        }.tint(Color(red: 0.40, green: 0.59, blue: 0.94))
        .confirmationDialog(L("Delete Local Profile?"), isPresented: $confirmErase) {
            Button(L("Delete and Stop Helper"), role: .destructive) { helper.erase() }
        } message: { Text(L("This removes the profile from this Mac’s Keychain. To revoke access, also revoke the relay route and the iPhone’s SSH key.")) }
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
        case "connecting": L("Connecting to Relay / Waiting for Peer")
        case "relay_peer_ready": L("Relay Connected Both Devices")
        case "forwarding": L("SSH TCP Tunnel Active")
        case "retrying": L("Reconnecting to Relay")
        case "failed": L("Connection Rejected")
        default: L("Transport Stopped")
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
    func stageDevice(route: String, data: Data) throws {
        guard route.count == 32, activeRoute != route, deviceHelpers[route] == nil,
              deviceHelpers.count < 3 else { throw ConfigError.invalid }
        try HelperController(account: "relay-device-" + route).saveProfile(data)
    }
    func attachDevice(route: String, expires: Date) throws {
        guard expires > Date(), route.count == 32, activeRoute != route else { throw ConfigError.invalid }
        if deviceHelpers[route] != nil { return }
        let child = HelperController(account: "relay-device-" + route)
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
    func retainVerifiedRoutes(_ routes: Set<String>) {
        // A stopped Host may still cache child controllers. Never restart one
        // just because it ran previously. Preserve credentials on read errors.
        for route in Set(deviceHelpers.keys).subtracting(routes) {
            deviceExpiryTasks.removeValue(forKey: route)?.cancel()
            deviceHelpers.removeValue(forKey: route)?.0.stop()
        }
    }

    @discardableResult func detachDevice(route: String) -> Bool {
        guard route.count == 32, activeRoute != route else { return false }
        deviceExpiryTasks.removeValue(forKey: route)?.cancel()
        let child = deviceHelpers.removeValue(forKey: route)?.0 ?? HelperController(account: "relay-device-" + route)
        return child.erase()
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
        } catch { self.error = L("Couldn’t import the helper configuration.") }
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
            guard let executable = Bundle.main.url(forAuxiliaryExecutable: "zvyaz-mac-agent") else { self.error = L("The Host helper is missing. Build with scripts/build-macos.sh."); return }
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
                    self.error = L("The helper quit. Check your configuration.")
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
                    self.stop(); self.error = L("Couldn’t send settings to the helper.")
                } }
            }
        } catch ConfigError.keychain(let status) {
            stop()
            self.error = status == errSecItemNotFound ? L("Saved Keychain profile not found. No profile was deleted.") : L("Keychain denied access to the saved profile (code %@). After a signing change, you may need to approve access in the system dialog. The profile wasn’t deleted.", "\(status)")
        } catch { stop(); self.error = L("Couldn’t start the helper. Check the imported settings and build.") }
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
    @discardableResult func erase() -> Bool {
        stop()
        let result = SecItemDelete(keychainQuery as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            error = L("Couldn’t remove settings from Keychain.")
            return false
        }
        return true
    }
    enum ConfigError: Error { case invalid; case keychain(OSStatus) }
}
