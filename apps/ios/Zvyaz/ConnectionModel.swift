import Foundation
import UIKit
import Combine
import LocalAuthentication
import Network
import ZvyazFFI

enum ConnectionNotice {
    // Match only complete, known core diagnostics. Never translate shell output.
    static func diagnostic(_ text: String?) -> String? {
        switch text {
        case "Нужен свободный SSH-канал.": L("An SSH channel must be available.")
        case "Некорректный запрос.": L("Invalid request.")
        case "Освободите одну терминальную вкладку или дождитесь предыдущего запроса.": L("Detach a terminal tab or wait for the previous request to finish.")
        case "Docker Desktop недоступен, context desktop-linux отсутствует либо ответ превысил лимит. Проверьте Docker Desktop на Mac; конфигурация не изменена.": L("Docker Desktop is unavailable, the desktop-linux context is missing or the response was too large. Check Docker Desktop on your Mac. Settings are unchanged.")
        case "Запрос недоступен: проверьте поддержку инструмента и свободный SSH-канал.": L("Check that the tool is supported and an SSH channel is available.")
        case "Нативный монитор недоступен. Проверьте ORIUM Host и свободный SSH-канал.": L("Native metrics unavailable. Check ORIUM Host and SSH channel availability.")
        case "Наблюдение остановлено.": L("Observation stopped.")
        default: text
        }
    }


    static func message(_ raw: String?) -> String {
        switch raw ?? "" {
        case "SSH channel operation timed out": return L("The terminal didn’t respond in time.")
        case "SSH channel operation failed": return L("Lost contact with the terminal.")
        case "Mac rejected PTY/tmux request; check tmux availability": return L("Couldn’t open the terminal. Check that tmux is installed on the computer.")
        case "Terminal request rejected", "Terminal request rejected: check slot, size and unique tmux name",
             "Terminal slot busy, limit exceeded or invalid/duplicate tmux name":
            return L("Check the tab name and the number of open terminals.")
        case "Input entered while disconnected was discarded; enter it again after connection":
            return L("Input wasn’t sent. Try again after reconnecting.")
        case "Remote session closed": return L("The computer ended the session.")
        case "SSH connection ended; reconnecting named terminals": return L("Connection interrupted.")
        case "Connection failed: verify relay, pinned host key and SSH authorization":
            return L("Check access to the computer and verify its key.")
        case let text where text.hasPrefix("transport "):
            let parts = text.components(separatedBy: ": ")
            switch parts.last {
            case "Timeout": return L("Connection timed out. Check your network.")
            case "Network": return parts.first == "transport Dns" ? L("Couldn’t resolve the server name.") : L("Network unavailable. Check your connection.")
            case "Certificate": return L("Couldn’t verify the server certificate.")
            case "Protocol": return L("Invalid server response.")
            case "Unauthorized": return L("Access denied. Check your connection settings.")
            case "Busy": return L("Server busy. Try again later.")
            case "RateLimited": return L("Too many attempts. Wait a moment.")
            case "Closed": return L("Connection closed.")
            default: if text.contains(": TlsAlert(") { return L("The server rejected the secure connection.") }
            }
        default: break
        }
        return L("Couldn’t connect. Check your network and ORIUM Host.")
    }
}

struct CoreEvent: Decodable {
    var response: RemoteFileResponse?
    var type: String
    var value: String?
    var data: String?
    var message: String?
    var remote_port: UInt16?
    var local_port: UInt16?
    var id: UInt8?
    var epoch: UInt64?
    var text: String?
    var request_id:UInt64?
}

@MainActor
final class ConnectionModel: ObservableObject {
    let files = RemoteFilesController()
    let history:HistoryStore
    let deviceID:UUID
    @Published var displayName:String
    private let storagePrefix:String
    private var didLoad=false
    private var generatingIdentity = false
    private let writeClient: (Data, String) throws -> Void
    func scopedStorage(_ base:String)->String {storagePrefix+base}
    private func preference(_ base:String)->String {storagePrefix+base}
    init(deviceID:UUID=UUID(),legacyStorage:Bool=true,displayName:String=L("Computer"), writeClient: @escaping (Data, String) throws -> Void = KeychainStore.save) {
        self.writeClient = writeClient
        self.displayName=displayName
        self.deviceID=deviceID
        self.storagePrefix=legacyStorage ? "" : "device.\(deviceID.uuidString.lowercased())."
        self.history=HistoryStore(scope:legacyStorage ? nil : deviceID)
        self.automaticConnection=UserDefaults.standard.bool(forKey:storagePrefix+"connection.automatic")
        self.remembersDeviceAuthorization = UserDefaults.standard.object(forKey: storagePrefix+"connection.rememberAuthorization") as? Bool ?? true
        files.send = { [weak self] command in self?.sendFiles(command) ?? false }
    }
    @Published private(set) var clipboardBusy = false
    @Published private(set) var clipboardNotice: String?
    private var clipboardRequest: UInt64 = 0
    private var receivingClipboard = false
    private var clipboardTimer: Task<Void, Never>?

    func clearClipboardRequest() {
        clipboardTimer?.cancel()
        clipboardTimer = nil
        clipboardRequest &+= 1
        clipboardBusy = false
        clipboardNotice = nil
    }

    func transferText(toMac text: String? = nil) {
        guard connected, workspaceMode, hasNativeMacTools, !clipboardBusy else { return }
        clearClipboardRequest()
        receivingClipboard = text == nil
        let requestID = clipboardRequest
        var command: [String: Any] = ["type": receivingClipboard ? "clipboard_get" : "clipboard_put",
                                      "request_id": requestID]
        if let text {
            guard !text.isEmpty, text.utf8.count <= 16384, !text.utf8.contains(0) else {
                clipboardNotice = L("Choose up to 16 KB of plain text.")
                return
            }
            command["data"] = Data(text.utf8).base64EncodedString()
        }
        guard sendFiles(command) else { clipboardNotice = L("Try again in a few seconds."); return }
        clipboardBusy = true
        clipboardTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.clipboardRequest == requestID else { return }
            self.clearClipboardRequest()
            self.clipboardNotice = L("No response from your Mac.")
        }
    }

    private func finishClipboard(_ event: CoreEvent) {
        guard connected, clipboardBusy, event.request_id == clipboardRequest else { return }
        clearClipboardRequest()
        switch event.value {
        case "received" where receivingClipboard:
            guard let encoded = event.data, let bytes = Data(base64Encoded: encoded),
                  !bytes.isEmpty, bytes.count <= 16384, let text = String(data: bytes, encoding: .utf8),
                  UIApplication.shared.applicationState == .active else { return }
            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]], options: [.localOnly: true])
            clipboardNotice = L("Copied to iPhone")
        case "sent" where !receivingClipboard: clipboardNotice = L("Copied to Mac")
        case "empty": clipboardNotice = L("There’s no text on your Mac’s clipboard.")
        case "too_large": clipboardNotice = L("Choose up to 16 KB of text.")
        case "busy": clipboardNotice = L("Your Mac is busy. Try again shortly.")
        default: clipboardNotice = L("Couldn’t transfer text.")
        }
    }

    var filesAvailable: Bool { connected && workspaceMode }
    func sendFiles(_ command: [String: Any]) -> Bool {
        guard connected, workspaceMode, let data = try? JSONSerialization.data(withJSONObject: command) else { return false }
        return data.withUnsafeBytes { bytes in zvyaz_send(handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count) } == 0
    }
    var hostPlatform:HostPlatform {
        if !profile.host_fingerprint.isEmpty,profile.host_platform_pin==profile.host_fingerprint,let platform=HostPlatform(rawValue:profile.host_platform ?? "") {return platform}
        return storagePrefix.isEmpty ? .macos:.unknown
    }
    var activeDirect:Bool {connectionObservation?.direct ?? (profile.direct_address != nil && profile.relay_fallback != true)}
    var confirmedTransportLabel:String {
        guard connected else { return L("No active connection") }
        guard let direct = connectionObservation?.direct else { return L("Checking route…") }
        return direct ? "LAN → SSH" : "Relay → SSH"
    }
    var hasNativeLinuxMonitor:Bool {hostPlatform == .linux && profile.native_linux_monitor == true}
    var hasNativeMacTools:Bool {hostPlatform == .macos}
    var hasPosixTools:Bool {hostPlatform == .macos || hostPlatform == .linux}
    var hostSystemName:String {hostPlatform.title}
    @Published var profile = ClientProfile() {
        didSet {
            if !profile.hasSameAuthorization(as: oldValue) { forgetDeviceAuthorization() }
        }
    }
    @Published var publicKey = ""
    @Published var processText = ""
    @Published var processDate: Date?
    func inspectProcesses() {
        guard connected, workspaceMode, hasPosixTools, !monitorBusy else { return }
        monitorBusy = true; submit(hostPlatform == .linux ? ["type":"linux_inspect","kind":"processes"]:["type":"inspect_processes"])
    }
    @Published var dockerText = ""
    @Published var dockerDate: Date?
    func inspectDocker() {
        guard connected, workspaceMode, hasPosixTools, !monitorBusy else { return }
        monitorBusy = true; submit(hostPlatform == .linux ? ["type":"linux_inspect","kind":"docker"]:["type":"inspect_docker"])
    }
    @Published var portText = ""
    @Published var portDate: Date?
    func inspectPorts() {
        guard connected, workspaceMode, hasPosixTools, !monitorBusy else { return }
        monitorBusy = true; submit(hostPlatform == .linux ? ["type":"linux_inspect","kind":"ports"]:["type":"inspect_ports"])
    }
    @Published var metricHistory: [SystemHistoryPoint] = []
    @Published var metricHistoryError: String?
    @Published var metricHistoryBusy = false
    func loadMetricHistory(_ range: String) {
        guard connected, workspaceMode, !metricHistoryBusy, ["hour","day","week","month"].contains(range) else {return}
        metricHistoryBusy = true;metricHistoryError = nil
        submit(["type":"metric_history","range":range])
    }
    @Published var connectionObservation:ConnectionObservation?
    @Published var connectionObservationDate:Date?
    @Published private(set) var processConsentEpoch = UUID()
    @Published var processControlMessage:String?
    @Published var monitorEvents:[MonitorEvent] = []
    @Published var metricSeries:[NumericSeriesPoint] = []
    @Published var metricSeriesKey = ""
    @Published var metricSeriesRange = ""
    @Published var metricSeriesError:String?
    @Published var monitorEventsBusy=false
    @Published var monitorEventsError:String?
    @Published var metricSeriesBusy = false
    func loadMonitorEvents(){guard connected,workspaceMode,!monitorEventsBusy else{return};monitorEventsBusy=true;monitorEventsError=nil;submit(["type":"native_events"])}
    func loadSeries(_ key:String,_ range:String){guard connected,workspaceMode,!metricSeriesBusy,["hour","day","week","month"].contains(range) else{return};metricSeries=[];metricSeriesKey=key;metricSeriesRange=range;metricSeriesError=nil;metricSeriesBusy=true;submit(["type":"metric_series","metric":key,"range":range])}
    func terminateProcess(_ process:NativeProcess,consent:UUID) {
        guard connected,workspaceMode,!nativeProcessBusy,consent==processConsentEpoch,nativeProcesses?.protected_pids?.contains(process.pid) != true,nativeProcesses?.processes.contains(where:{$0.id==process.id})==true,let date=nativeProcesses?.date,abs(Date().timeIntervalSince(date))<60 else {processControlMessage=L("Confirmation expired. Refresh the process list.");return}
        nativeProcessBusy=true;processControlMessage=nil;submit(["type":"terminate_process","pid":process.pid,"start_time_us":process.start_time_us])
    }
    @Published var nativeProcesses: NativeProcessInventory?
    @Published var nativeProcessError: String?
    @Published var nativeProcessBusy = false
    func inspectNativeProcesses(after:UInt32=0) {
        guard connected, workspaceMode, !nativeProcessBusy else {return}
        nativeProcessBusy = true;nativeProcessError = nil
        submit(["type":"native_processes","after_pid":after])
    }
    func inspectMemoryProcesses() {
        guard connected, workspaceMode, hasNativeMacTools, !nativeProcessBusy else { return }
        nativeProcessBusy = true; nativeProcessError = nil; processControlMessage = nil
        nativeProcesses = nil; processConsentEpoch = UUID()
        submit(["type":"memory_processes"])
    }
    @Published private(set) var hostInformation:HostInformation?
    @Published private(set) var hostInformationDate:Date?
    @Published private(set) var hostInformationError:String?
    @Published private(set) var hostInformationBusy=false
    func inspectHostInformation() {
        guard connected,workspaceMode,hasNativeMacTools,!hostInformationBusy else {return}
        hostInformationBusy=true;hostInformationError=nil
        submit(["type":"host_information"])
    }
    @Published var systemSamples: [SystemMetrics] = []
    @Published var systemMonitorError: String?
    private var systemMonitorWanted = false
    private var homeMonitorWanted = false
    private var fleetMonitorWanted = false
    var requestedMonitorMode:String? {systemMonitorWanted ? systemMonitorMode : (homeMonitorWanted || fleetMonitorWanted) ? "home" : nil}
    private func reconcileMonitor() {
        guard connected,workspaceMode,(hasNativeMacTools || hasNativeLinuxMonitor) else{return}
        let mode = resumePolicy.monitorMode(requestedMonitorMode)
        submit(["type":"system_monitor","enabled":mode != nil,"mode":mode ?? "auto"])
    }
    func observeFleet(_ enabled:Bool) {fleetMonitorWanted=enabled;reconcileMonitor()}
    func observeHome(_ enabled:Bool) {homeMonitorWanted=enabled;reconcileMonitor()}
    @Published var systemMonitorMode="auto"
    func setSystemMonitorMode(_ mode:String) {
        guard ["auto","live","home","emergency"].contains(mode) else{return};systemMonitorMode=mode
        if systemMonitorWanted {reconcileMonitor()}
    }
    func observeSystem(_ enabled: Bool) {
        systemMonitorWanted = enabled
        if enabled { systemMonitorError = nil }
        reconcileMonitor()
    }
    @Published var gitStatus:GitReport?
    @Published var gitHistory:GitReport?
    @Published var gitDiff:GitReport?
    @Published var gitBusy=false
    @Published var gitError:String?
    private var gitRequest:UInt64=0
    private var gitPath=""
    private var gitKind=""
    private var gitAccount:String {scopedStorage("git.repository.v1."+profile.host_fingerprint+"."+profile.username)}
    func savedGitPath()->String {guard let data=try? KeychainStore.load(account:gitAccount),data.count<=4096,let value=String(data:data,encoding:.utf8) else{return ""};return value}
    @discardableResult func rememberGitPath(_ path:String)->Bool {guard path.hasPrefix("/"),path.utf8.count<=1024,!path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),!path.split(separator:"/").contains("..") else {gitError=L("Enter an absolute path without control characters or .. components.");return false};do{try KeychainStore.save(Data(path.utf8),account:gitAccount);return true}catch{gitError=L("Couldn’t save the folder to Keychain.");return false}}
    func forgetGitPath(){cancelGit(clear:true);try? KeychainStore.delete(account:gitAccount);gitPath=""}
    func inspectGit(path:String,kind:String,file:String?=nil) {
        guard connected,workspaceMode,hasPosixTools,!gitBusy,["status","history","diff","staged_diff"].contains(kind),path.hasPrefix("/"),path.utf8.count<=1024,!path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),!path.split(separator:"/").contains("..") else {gitError=L("Enter the full path to a trusted repository and connect to the computer.");return}
        guard rememberGitPath(path) else{return}
        if gitPath != path {gitStatus=nil;gitHistory=nil;gitDiff=nil;gitPath=path}
        gitRequest &+= 1;if gitRequest==0 {gitRequest=1};gitKind=kind;gitBusy=true;gitError=nil
        var query:[String:Any]=["path":path,"kind":kind];if let file {query["file"]=file}
        submit(["type":"git_inspect","request_id":gitRequest,"query":query])
    }
    func cancelGit(clear:Bool=false) {if gitBusy {submit(["type":"git_cancel","request_id":gitRequest])};gitRequest &+= 1;gitBusy=false;gitDiff=nil;gitError=nil;if clear {gitStatus=nil;gitHistory=nil}}
    @Published var screenPreviewFrame:ScreenPreviewFrame?
    @Published var screenPreviewBusy=false
    @Published var screenPreviewError:String?
    private var screenPreviewRequest:UInt64=0
    func requestScreenPreview() {
        guard connected,workspaceMode,hasNativeMacTools,!screenPreviewBusy else{return}
        screenPreviewRequest &+= 1;if screenPreviewRequest==0 {screenPreviewRequest=1}
        screenPreviewBusy=true;screenPreviewError=nil
        submit(["type":"screen_preview","request_id":screenPreviewRequest])
    }
    func cancelScreenPreview() {
        if screenPreviewBusy {submit(["type":"screen_preview_cancel","request_id":screenPreviewRequest])}
        screenPreviewRequest &+= 1;screenPreviewBusy=false;screenPreviewFrame=nil;screenPreviewError=nil
    }
    @Published var windowsSamples:[WindowsMetrics]=[]
    @Published var windowsMetricsBusy=false
    @Published var windowsMetricsError:String?
    func refreshWindowsMetrics() {
        guard connected,workspaceMode,hostPlatform == .windows,!windowsMetricsBusy,!monitorBusy else{return}
        windowsMetricsBusy=true
        submit(["type":"windows_metrics"])
    }
    @Published var linuxSamples:[LinuxMetrics]=[]
    @Published var linuxMetricsBusy=false
    @Published var linuxMetricsError:String?
    func refreshLinuxMetrics() {
        guard connected,workspaceMode,hostPlatform == .linux,!linuxMetricsBusy,!monitorBusy else{return}
        linuxMetricsBusy=true
        submit(["type":"linux_inspect","kind":"metrics"])
    }
    @Published var monitorText = ""
    @Published var monitorBusy = false
    @Published var monitorDate: Date?
    func refreshMonitor() {
        guard connected, workspaceMode, hasPosixTools, !monitorBusy else { return }
        monitorBusy = true; submit(hostPlatform == .linux ? ["type":"linux_inspect","kind":"summary"]:["type":"monitor"])
    }
    @Published var status = "disconnected"
    @Published var error: String?
    @Published var tunnels: [UInt16: UInt16] = [:]
    @Published private var resumePolicy = ForegroundResumePolicy()
    @Published var terminalGeneration = 0
    @Published private(set) var connectionEpoch: UInt64 = 0
    @Published var terminals: [TerminalSession] = [TerminalSession(TerminalDefinition(id: 0, name: "zvyaz"))]
    @Published var selectedTerminal: UInt8 = 0
    @Published private var closingTerminals: Set<UInt8> = []
    private var workspaceMode = false
    private var autoPolicy = AutoConnectionPolicy()
    @Published private(set) var remembersDeviceAuthorization = true
    private var deviceAuthorization = DeviceAuthorizationLease()
    private var authorizationScope = UUID()
    func setRemembersDeviceAuthorization(_ enabled: Bool) {
        guard remembersDeviceAuthorization != enabled else { return }
        remembersDeviceAuthorization = enabled
        UserDefaults.standard.set(enabled, forKey: preference("connection.rememberAuthorization"))
        forgetDeviceAuthorization()
    }
    func forgetDeviceAuthorization() {
        deviceAuthorization.invalidate()
        authorizationScope = UUID()
        authenticationContext?.invalidate()
    }
    @Published var automaticConnection = false
    func setAutomaticConnection(_ enabled: Bool) {
        automaticConnection = enabled
        UserDefaults.standard.set(enabled, forKey: preference("connection.automatic"))
        UserDefaults.standard.set(false, forKey: preference("connection.autoPaused"))
        if !enabled, !active, !starting { pathTask?.cancel(); pathTask = nil; resumePolicy.stop() }
        if enabled, hasConnectionProfile {
            resumePolicy.requestConnection()
            apply(resumePolicy.resumeAction(active: active, starting: starting))
        }
    }
    var hasConnectionProfile: Bool {
        !profile.private_key.isEmpty && (profile.direct_address != nil || (!profile.relay.route.isEmpty && !profile.relay.token.isEmpty)) && !profile.username.isEmpty && !profile.host_fingerprint.isEmpty
    }
    private func pauseAutomaticConnection() { UserDefaults.standard.set(true, forKey: preference("connection.autoPaused")) }
    var selectedSession: TerminalSession? { terminals.first { $0.id == selectedTerminal } }
    var canAddTerminal: Bool { profile.tmux_session != nil && terminals.count + closingTerminals.count < 4 }
    private func layout(for candidate: ClientProfile) throws -> TerminalLayout? {
        guard candidate.tmux_session != nil,
              let data = try KeychainStore.load(account: scopedStorage("terminal-layout")),
              let layout = try? JSONDecoder().decode(TerminalLayout.self, from: data),
              layout.valid, layout.matches(candidate) else { return nil }
        return layout
    }

    private func applyLayout(_ layout: TerminalLayout?) {
        let fallback = TerminalDefinition(id: 0, name: profile.tmux_session ?? "Shell")
        terminals = (layout?.terminals ?? [fallback]).map(TerminalSession.init)
        selectedTerminal = layout?.selected ?? 0
    }

    private func restoreTerminals() throws {
        applyLayout(try layout(for: profile))
    }

    private func persist(_ candidate: ClientProfile, key: String) throws {
        try writeClient(StoredProfile(profile: candidate, publicKey: key).encoded(), scopedStorage("client"))
    }

    private func commitProfile(_ candidate: ClientProfile, key: String) throws {
        let saved = try layout(for: candidate)
        try persist(candidate, key: key)
        profile = candidate
        publicKey = key
        applyLayout(saved)
        error = nil
    }
    private func saveTerminals() -> Bool {
        do {
            let saved = TerminalLayout(route: profile.relay.route, host: profile.host_fingerprint, username: profile.username, base: profile.tmux_session,
                                       terminals: terminals.map(\.definition), selected: selectedTerminal)
            guard saved.valid || profile.tmux_session == nil else { return false }
            try KeychainStore.save(JSONEncoder().encode(saved), account: scopedStorage("terminal-layout")); return true
        } catch { self.error = L("Couldn’t save tabs to Keychain."); return false }
    }
    func selectTerminal(_ id: UInt8) {
        guard terminals.contains(where: { $0.id == id }) else { return }
        selectedSession?.controls.dismissKeyboard(); selectedSession?.controls.pendingPaste = nil
        selectedTerminal = id; _ = saveTerminals()
    }
    func addTerminal(name: String) {
        guard canAddTerminal, let id = (UInt8(0)...3).first(where: { slot in !terminals.contains { $0.id == slot } && !closingTerminals.contains(slot) }) else { return }
        let definition = TerminalDefinition(id: id, name: name)
        guard definition.valid, !terminals.contains(where: { $0.definition.name == name }) else { error = L("Use a unique tmux name of up to 48 letters (A–Z), digits, underscores or hyphens. Don’t start with a hyphen."); return }
        let previous = selectedTerminal
        selectedSession?.controls.dismissKeyboard(); selectedSession?.controls.pendingPaste = nil
        terminals.append(TerminalSession(definition)); selectedTerminal = id
        guard saveTerminals() else { terminals.removeAll { $0.id == id }; selectedTerminal = previous; return }
        if active { submit(["type":"terminal_open", "id":id, "name":name, "cols":80, "rows":24]) }
    }
    func closeTerminal(_ tab: TerminalSession) {
        guard terminals.contains(where: { $0 === tab }) else { return }
        tab.controls.dismissKeyboard(); tab.controls.pendingPaste = nil
        let previous = terminals
        terminals.removeAll { $0 === tab }
        if selectedTerminal == tab.id { selectedTerminal = terminals.first?.id ?? 0 }
        guard saveTerminals() else { terminals = previous; selectedTerminal = tab.id; return }
        if active, workspaceMode {
            if connected { closingTerminals.insert(tab.id) }
            submit(["type":"terminal_close", "id":tab.id])
        }
    }
    private var handle: UInt64 = 0
    private var starting = false
    private let pathMonitor = NWPathMonitor()
    private var monitoring = false
    #if DEBUG
    private var debugConnectedAt: TimeInterval?
    private func logNetwork(_ state: String, sample: ConnectionObservation? = nil) {
        let age = debugConnectedAt.map { Int((ProcessInfo.processInfo.systemUptime - $0) * 1000) } ?? 0
        let transport = sample?.direct.map { $0 ? "lan" : "relay" } ?? "pending"
        var fields: [String: Any] = ["event": "ios_network", "session_id": handle,
            "generation": connectionEpoch, "transport": transport, "state": state,
            "lifetime_ms": age]
        if let sample {
            fields["tasks"] = sample.active_tasks
            fields["reconnects"] = sample.reconnects
            fields["monitor_bytes"] = sample.feature_traffic?.monitoring_received_bytes
            fields["terminal_bytes"] = sample.feature_traffic?.terminal_received_bytes
        }
        if let data = try? JSONSerialization.data(withJSONObject: fields) {
            print(String(decoding: data, as: UTF8.self))
        }
    }
    #endif
    private var observedPath: SessionPath?
    private var deliveredPath: SessionPath?
    private var monitoringTask: Task<Void, Never>?
    private var pathTask: Task<Void, Never>?
    private var authenticationContext: LAContext?
    private var request = UUID()
    private var polling: Task<Void, Never>?
    private var buffer = [UInt8](repeating: 0, count: 65536)
    var connected: Bool { status == "connected" }
    var active: Bool { handle != 0 }
    var connectionRequested: Bool { resumePolicy.wantsConnection || active || starting }
    var statusLabel: String {
        switch status { case "connected": L("Connected"); case "connecting": L("Connecting…"); case "reconnecting": L("Reconnecting…"); case "waiting_network": L("Waiting for network…"); default: L("Not connected") }
    }
    func load(allowAutomaticStartup:Bool=true) {
        guard !didLoad else {return};didLoad=true
        if !monitoring {
            monitoring = true
            let (updates, continuation) = AsyncStream<SessionPath>.makeStream(bufferingPolicy: .bufferingNewest(1))
            pathMonitor.pathUpdateHandler = { path in
                continuation.yield(SessionPath(available: path.status == .satisfied,
                    wifi: path.usesInterfaceType(.wifi), cellular: path.usesInterfaceType(.cellular),
                    wired: path.usesInterfaceType(.wiredEthernet)))
            }
            monitoringTask = Task { [weak self] in
                for await snapshot in updates {
                    guard !Task.isCancelled else { return }
                    self?.pathUpdated(snapshot)
                }
            }
            pathMonitor.start(queue: DispatchQueue(label: "app.zvyaz.network-observer"))
        }
        do {
            if let data = try KeychainStore.load(account: scopedStorage("client")) {
                let saved = try StoredProfile.decode(data) {
                    try KeychainStore.load(account: scopedStorage("identity"))
                }
                profile = saved.profile
                publicKey = saved.publicKey
            }
            try restoreTerminals()
            if allowAutomaticStartup && autoPolicy.startup(enabled: automaticConnection, paused: UserDefaults.standard.bool(forKey: preference("connection.autoPaused")), configured: hasConnectionProfile) { resumePolicy.requestConnection() }
        } catch { self.error = L("Couldn’t read the profile from Keychain.") }
    }
    func save() {
        do {
            if active { try persist(profile, key: publicKey); error = nil }
            else { try commitProfile(profile, key: publicKey) }
        }
        catch { self.error = L("Couldn’t save the profile to Keychain.") }
    }
    func importProfile(_ data: Data) {
        guard !active, !starting else { error = L("Disconnect from the computer first."); return }
        do {
            let imported = try ProfileImport.decode(data, localPrivateKey: profile.private_key)
            try commitProfile(imported, key: imported.private_key == profile.private_key ? publicKey : "")
        } catch ProfileImport.Failure.createDeviceKeyFirst {
            error = L("Tap Create Device Key, then import again. The private key stays on your iPhone.")
        } catch ProfileImport.Failure.unsupportedVersion {
            error = L("Unsupported pairing profile version.")
        } catch { self.error = L("Couldn’t import the profile. Saved settings are unchanged.") }
    }
    func reusePhoneIdentity(identityAccount:String="identity",profileAccount:String="client") {
        guard !active,!starting,profile.private_key.isEmpty,scopedStorage("identity") != identityAccount else {return}
        do {
            guard let data = try KeychainStore.load(account: profileAccount), data.count <= 131072 else {
                throw ProfileImport.Failure.invalid
            }
            let source = try StoredProfile.decode(data) { try KeychainStore.load(account: identityAccount) }
            guard !source.profile.private_key.isEmpty, source.profile.private_key.utf8.count <= 16384,
                  source.publicKey.hasPrefix("ssh-ed25519 ") else { throw ProfileImport.Failure.invalid }
            if let bytes = try KeychainStore.load(account: scopedStorage("identity")) {
                let legacy = try JSONDecoder().decode(DeviceIdentity.self, from: bytes)
                guard legacy.private_key == source.profile.private_key else { throw ProfileImport.Failure.invalid }
            }
            var updated = profile
            updated.private_key = source.profile.private_key
            try commitProfile(updated, key: source.publicKey)
        }catch{self.error=L("Couldn’t use the saved iPhone key. The original profile is unchanged.")}
    }
    func generateIdentity() async {
        guard !active, !starting, !generatingIdentity else { return }
        generatingIdentity = true
        defer { generatingIdentity = false }
        let scope = authorizationScope
        let data: Data? = await Task.detached {
            var bytes = [UInt8](repeating: 0, count: 65536)
            defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
            let capacity = bytes.count
            let count = zvyaz_generate_identity(&bytes, capacity)
            return count > 0 ? Data(bytes.prefix(Int(count))) : nil
        }.value
        guard !active, !starting, authorizationScope == scope, !Task.isCancelled else { return }
        guard let data else { error = L("Couldn’t create a device key."); return }
        do {
            let identity = try JSONDecoder().decode(DeviceIdentity.self, from: data)
            var candidate = profile
            candidate.private_key = identity.private_key
            try commitProfile(candidate, key: identity.public_key)
        } catch { self.error = L("Couldn’t save the new key.") }
    }
    deinit { clipboardTimer?.cancel(); pathMonitor.cancel(); monitoringTask?.cancel(); pathTask?.cancel() }

    private var canKeepSession: Bool {
        resumePolicy.canKeepSession(active: active, approved:
            remembersDeviceAuthorization && deviceAuthorization.allows(authorizationScope))
    }

    func setForeground(_ value: Bool) {
        guard resumePolicy.foreground != value else { return }
        // ContinuousClock counts sleep. Check before allowing input or resuming
        // the existing handle, even if iOS suspended every task while locked.
        if value, active, !canKeepSession { disconnect(keepResume: true) }
        let action = resumePolicy.foregroundChanged(value, active: active, starting: starting)
        if !value {
            guard canKeepSession else { disconnect(keepResume: true); return }
            pathTask?.cancel(); pathTask = nil
            // Preserve a subscribed channel across scene changes. The view's
            // onDisappear still releases it when the user navigates away.
            if requestedMonitorMode != nil { reconcileMonitor() }
            clearClipboardRequest()
            files.cancel(message: files.busy ? L("Transfer stopped.") : nil)
            cancelGit(clear: true)
            cancelScreenPreview()
            for tab in terminals {
                tab.controls.pendingPaste = nil
                tab.controls.resetModifiers()
            }
            #if DEBUG
            logNetwork("background_retained", sample: connectionObservation)
            #endif
            return
        }
        if active {
            #if DEBUG
            logNetwork("foreground_retained", sample: connectionObservation)
            #endif
            if requestedMonitorMode != nil { reconcileMonitor() }
            // A path notification may have been coalesced during suspension.
            if let path = observedPath, path.requiresNotification(after: deliveredPath) {
                apply(.notifyCore(path.available))
            }
        } else {
            apply(action)
        }
    }

    private func pollSession() {
        if !resumePolicy.foreground && !canKeepSession {
            disconnect(keepResume: true)
            return
        }
        drain()
    }
    private func pathUpdated(_ path: SessionPath) {
        guard observedPath != path else { return }
        observedPath = path
        if deliveredPath == nil && path.available { deliveredPath = path }
        let changed = path.requiresNotification(after: deliveredPath)
        let action = resumePolicy.pathChanged(available: path.available, changed: changed,
                                              active: active, starting: starting)
        if active && !changed { pathTask?.cancel(); pathTask = nil; return }
        apply(action)
    }
    private func apply(_ action: ForegroundResumePolicy.Action) {
        guard action != .none else { return }
        pathTask?.cancel()
        let expectedHandle = handle
        pathTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self, !Task.isCancelled, self.resumePolicy.foreground,
                  self.resumePolicy.wantsConnection, self.handle == expectedHandle else { return }
            self.pathTask = nil
            if case .notifyCore = action, self.active, let path = self.observedPath {
                if zvyaz_network_changed(self.handle, path.available ? 1 : 0) == 0 {
                    self.deliveredPath = path
                }
            } else if self.resumePolicy.resumeAction(active: false, starting: self.starting) == .resumeAuthentication {
                await self.beginConnection()
            }
        }
    }
    func connect() async {
        guard !active, !starting else { return }
        UserDefaults.standard.set(false, forKey: preference("connection.autoPaused"))
        resumePolicy.requestConnection()
        pathTask?.cancel(); pathTask = nil
        await beginConnection()
    }
    private func beginConnection() async {
        guard resumePolicy.foreground, !active, !starting else { return }
        guard resumePolicy.networkAvailable else { status = "waiting_network"; return }
        guard !profile.private_key.isEmpty else {
            error = L("Create a device key in Settings and authorize its public key on the computer.")
            resumePolicy.stop(); return
        }
        guard (profile.direct_address != nil || (!profile.relay.route.isEmpty && !profile.relay.token.isEmpty)),
              !profile.username.isEmpty, !profile.host_fingerprint.isEmpty else {
            error = L("Import a connection profile in Settings and verify the computer’s SHA256 fingerprint.")
            resumePolicy.stop(); return
        }
        processText = ""; processDate = nil
        dockerText = ""; dockerDate = nil
        portText = ""; portDate = nil
        cancelGit(clear:true)
        cancelScreenPreview()
        windowsSamples=[];windowsMetricsBusy=false;windowsMetricsError=nil
        linuxSamples=[];linuxMetricsBusy=false;linuxMetricsError=nil
        monitorText = ""; monitorDate = nil; monitorBusy = false
        connectionObservation=nil;connectionObservationDate=nil
        monitorEvents=[];monitorEventsBusy=false;monitorEventsError=nil;metricSeriesRange="";metricSeriesError=nil;metricSeries=[];metricSeriesKey="";metricSeriesBusy=false;processControlMessage=nil;processConsentEpoch=UUID()
        nativeProcesses = nil; nativeProcessBusy = false; nativeProcessError = nil
        systemSamples = []; systemMonitorError = nil; metricHistory = []; metricHistoryError = nil; metricHistoryBusy = false
        starting = true
        let current = UUID(); request = current
        let scope = authorizationScope
        defer {
            if request == current {
                starting = false
                authenticationContext?.invalidate(); authenticationContext = nil
            }
        }
        guard await DeviceAuthenticationQueue.acquire(current) else {return}
        defer {DeviceAuthenticationQueue.release(current)}
        guard request == current, scope == authorizationScope, resumePolicy.foreground,
              !Task.isCancelled else { return }
        do {
            if !remembersDeviceAuthorization || !deviceAuthorization.allows(scope) {
                let context = LAContext(); authenticationContext = context
                let approved = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("Connect to %@ · %@", "\(displayName)", "\(deviceID.uuidString.prefix(8))"))
                guard request == current, scope == authorizationScope, resumePolicy.foreground,
                      !Task.isCancelled else { return }
                guard approved else {
                    forgetDeviceAuthorization(); pauseAutomaticConnection(); resumePolicy.stop(); return
                }
                if remembersDeviceAuthorization { deviceAuthorization.approve(scope) }
            }
            workspaceMode = profile.tmux_session != nil
            let data: Data
            if workspaceMode {
                struct Open: Encodable { let version = 1; let config: ClientProfile; let terminals: [TerminalDefinition] }
                data = try JSONEncoder().encode(Open(config: profile, terminals: terminals.map(\.definition)))
            } else { data = try JSONEncoder().encode(profile) }
            handle = data.withUnsafeBytes { bytes in
                workspaceMode ? zvyaz_workspace_open(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count) : zvyaz_open(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
            guard handle != 0 else {
                error = L("Check the WSS address, route, token, username, SHA256 host fingerprint and device key.")
                resumePolicy.stop(); return
            }
            deliveredPath = observedPath
            if !resumePolicy.networkAvailable { _ = zvyaz_network_changed(handle, 0) }
            status = "connecting"; error = nil; tunnels = [:]
            terminals.forEach { $0.reset() }; closingTerminals = []
            terminalGeneration += 1
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    guard self?.active == true else { return }
                    self?.pollSession()
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        } catch {
            guard request == current else { return }
            self.error = L("Connection wasn’t approved on this device.")
            forgetDeviceAuthorization()
            pauseAutomaticConnection(); resumePolicy.stop() // Never repeat an authentication prompt after rejection.
        }
    }
    private func drain() {
        // A bounded batch keeps SwiftUI responsive under high output volume.
        for _ in 0..<8 {
            let capacity = buffer.count
            let count = zvyaz_poll(handle, &buffer, capacity)
            guard count > 0 else { break }
            guard let event = try? JSONDecoder().decode(CoreEvent.self, from: Data(buffer.prefix(Int(count)))) else { continue }
            switch event.type {
            case "files": if let response = event.response { files.receive(response) }
            case "host_platform":
                if let value=event.text,let platform=HostPlatform(rawValue:value),platform != .unknown {
                    profile.host_platform=platform.rawValue;profile.host_platform_pin=profile.host_fingerprint
                    do {try persist(profile,key:publicKey)}catch{}
                    reconcileMonitor()
                }
            case "host_information":
                hostInformationBusy=false
                if let text=event.text,let info=HostInformation.parse(text) {hostInformation=info;hostInformationDate=Date();hostInformationError=nil}
                else {hostInformationError=L("Details unavailable. Update ORIUM Host or free up an SSH channel.")}
            case "clipboard": finishClipboard(event)
            case "connectivity":
                if let value=try? JSONDecoder().decode(ConnectionObservation.self,from:Data(buffer.prefix(Int(count)))) {
                    connectionObservation=value;connectionObservationDate=Date()
                    #if DEBUG
                    logNetwork("sample", sample: value)
                    #endif
                }
            case "process_control":
                nativeProcessBusy=false
                if let text=event.text,let data=text.data(using:.utf8),let result=try? JSONSerialization.jsonObject(with:data) as? [String:Any],result["success"] as? Bool == true {processControlMessage=L("Sent SIGTERM to the verified process instance. Refresh the list.")}
                else {processControlMessage=L("Request denied. The process is protected, has changed or is unavailable. No privileges were elevated.")}
            case "native_events":
                monitorEventsBusy=false
                if let text=event.text,let data=text.data(using:.utf8),let events=try? JSONDecoder().decode([MonitorEvent].self,from:data),events.count<=128 {monitorEvents=events;monitorEventsError=nil}
                else {monitorEventsError=L("Events unavailable. Check rule monitoring on the host and make sure an SSH channel is available.")}
            case "metric_series":
                metricSeriesBusy=false
                if let text=event.text,let data=text.data(using:.utf8),let points=try? JSONDecoder().decode([NumericSeriesPoint].self,from:data),points.count<=128,points.allSatisfy(\.valid) {metricSeries=points;metricSeriesError=nil}
                else {metricSeriesError=L("Enable history recording in ORIUM Host.")}
            case "native_processes":
                nativeProcessBusy = false
                if let text = event.text, let data = text.data(using:.utf8), let value = try? JSONDecoder().decode(NativeProcessInventory.self,from:data), value.version == 1, value.processes.count <= 128 {nativeProcesses = value;nativeProcessError = nil}
                else {nativeProcessError = L("Couldn’t load processes. Check ORIUM Host.")}
            case "metric_history":
                metricHistoryBusy = false
                if let text = event.text, let data = text.data(using:.utf8), let points = try? JSONDecoder().decode([SystemHistoryPoint].self,from:data),points.count <= 128 {metricHistory = points;metricHistoryError = nil}
                else {metricHistoryError = L("Enable history recording in ORIUM Host.")}
            case "metrics":
                if requestedMonitorMode != nil,hasNativeLinuxMonitor,let text=event.text,let data=text.data(using:.utf8),let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let linux=root["linux"] as? [String:Any],let bytes=try? JSONSerialization.data(withJSONObject:linux),let sample=LinuxMetrics.parse(String(decoding:bytes,as:UTF8.self)) {
                    linuxSamples.append(sample);if linuxSamples.count>120 {linuxSamples.removeFirst(linuxSamples.count-120)};linuxMetricsError=nil;systemMonitorError=nil
                }
                else if requestedMonitorMode != nil, let text = event.text, let data = text.data(using: .utf8), let point = try? JSONDecoder().decode(SystemMetrics.self, from: data), point.version == 1 {
                    systemMonitorError = nil; systemSamples.append(point)
                    if systemSamples.count > 120 { systemSamples.removeFirst(systemSamples.count-120) }
                }
            case "metrics_ended": if requestedMonitorMode != nil { switch event.text {
                case "Нужен свободный SSH-канал.": systemMonitorError = L("Close a terminal tab and try again.")
                case "Наблюдение остановлено.": systemMonitorError = L("Monitoring stopped.")
                default: systemMonitorError = L("No data. Check ORIUM Host.")
                } }
            case "processes": processText = ConnectionNotice.diagnostic(event.text) ?? L("No response"); processDate = Date(); monitorBusy = false
            case "docker": dockerText = ConnectionNotice.diagnostic(event.text) ?? L("No response"); dockerDate = Date(); monitorBusy = false
            case "ports": portText = ConnectionNotice.diagnostic(event.text) ?? L("No response"); portDate = Date(); monitorBusy = false
            case "git_report":
                guard event.request_id==gitRequest,gitBusy else {continue};gitBusy=false
                if let text=event.text,let report=GitReport.parse(text),report.kind==gitKind {
                    if let code=report.error_code {
                        switch code {
                        case "repository_not_allowed":gitError=L("On your Mac, go to ORIUM Host → Settings → Git Repositories → Add Repository. Only the selected folder is shared.")
                        case "host_access_unavailable":gitError=L("Couldn’t verify the local Git connection. The helper may be running but refusing requests. Check Git Repositories in ORIUM Host.")
                        case "permission_denied":gitError=L("Folder access denied. macOS may restrict access to Desktop. Permissions are unchanged.")
                        case "path_missing":gitError=L("Folder not found. Check the selected computer and the full path.")
                        case "not_repository":gitError=L("No accessible Git repository in this folder.")
                        case "ownership_refused":gitError=L("Git rejected the repository owner. The safe.directory check remains in effect.")
                        case "empty_history":gitError=L("This repository has no commits yet.")
                        case "developer_tools","command_missing":gitError=L("Git or developer tools are unavailable on this computer.")
                        case "channel_busy":gitError=L("Wait for another request to finish or disconnect a terminal tab to free an SSH channel.")
                        case "output_limit":gitError=L("Git output exceeded the size limit. No partial result was returned.")
                        case "timeout":gitError=L("The Git request timed out.")
                        default:gitError=L("Git couldn’t complete the request. Files and folders are unchanged.")
                        }
                    }else{switch report.kind {case "status":gitStatus=report;case "history":gitHistory=report;default:gitDiff=report}}}
                else {gitError=L("Check the path, Git installation, SSH channel availability and response size. History requires at least one commit.")}
            case "screen_preview":
                guard event.request_id==screenPreviewRequest,screenPreviewBusy else {continue}
                screenPreviewBusy=false
                if let text=event.text,let frame=ScreenPreviewFrame.parse(text) {screenPreviewFrame=frame;screenPreviewError=nil}
                else {
                    let code=event.text.flatMap{$0.data(using:.utf8)}.flatMap{try? JSONSerialization.jsonObject(with:$0) as? [String:Any]}?["error"] as? String
                    switch code {
                    case "owner_disabled":screenPreviewError=L("Screen preview is off. Enable it in ORIUM Host on your Mac.")
                    case "permission_denied":screenPreviewError=L("macOS blocked screen recording for orium-screen. Grant permission on your Mac.")
                    case "no_display":screenPreviewError=L("Main display unavailable.")
                    default:screenPreviewError=L("Check screen recording permissions on your Mac.")
                    }
                }
            case "windows_metrics":
                windowsMetricsBusy=false
                if let text=event.text,let sample=WindowsMetrics.parse(text) {windowsSamples.append(sample);if windowsSamples.count>120 {windowsSamples.removeFirst(windowsSamples.count-120)};windowsMetricsError=nil}
                else {windowsMetricsError=L("Check ORIUM Host on the Windows computer.")}
            case "linux_metrics":
                linuxMetricsBusy=false
                if let text=event.text,let sample=LinuxMetrics.parse(text) {linuxSamples.append(sample);if linuxSamples.count>120 {linuxSamples.removeFirst(linuxSamples.count-120)};linuxMetricsError=nil}
                else {linuxMetricsError=L("System metrics unavailable. The last sample may be out of date.")}
            case "monitor": monitorText = ConnectionNotice.diagnostic(event.text) ?? L("No data"); monitorDate = Date(); monitorBusy = false
            case "state":
                status = event.value ?? "disconnected"
                #if DEBUG
                if status == "connected" { debugConnectedAt = ProcessInfo.processInfo.systemUptime }
                else {
                    logNetwork(status)
                    debugConnectedAt = nil
                }
                #endif
                history.record(status)
                if status != "connected" { clearClipboardRequest(); files.connectionLost(); cancelGit(clear:true);cancelScreenPreview();windowsMetricsBusy=false;linuxMetricsBusy=false;hostInformationBusy=false;monitorBusy = false; metricHistoryBusy = false; nativeProcessBusy = false; metricSeriesBusy=false;monitorEventsBusy=false;processConsentEpoch=UUID() }
                if status == "connected" {
                    error = nil; connectionEpoch &+= 1;processConsentEpoch=UUID()
                    if workspaceMode {submit(["type":"identify_host"])}
                    reconcileMonitor()
                    if !workspaceMode { selectedSession?.epoch = connectionEpoch; selectedSession?.state = "connected" }
                } else {
                    tunnels = [:]; closingTerminals = []
                    for tab in terminals { tab.state = status; tab.controls.pendingPaste = nil; tab.controls.resetModifiers() }
                }
                if status == "disconnected" { disconnect(keepResume: false) }
            case "output", "terminal_output":
                let tab = event.id.flatMap { id in terminals.first { $0.id == id } } ?? (workspaceMode ? nil : selectedSession)
                if let tab, let value = event.data, let data = Data(base64Encoded: value),
                   !workspaceMode || tab.epoch == event.epoch {
                    TerminalPane.prepareRenderer(model:self,tab:tab)
                    if !tab.receive(data) { error = L("Tab buffer full. Connection closed without replaying input."); disconnect(); return }
                }
            case "terminal_state":
                guard let id = event.id else { continue }
                if event.value == "closed" { closingTerminals.remove(id) }
                if let tab = terminals.first(where: { $0.id == id }) {
                    tab.epoch = event.epoch ?? 0; tab.state = event.value ?? "closed"
                    tab.controls.pendingPaste = nil; tab.controls.resetModifiers()
                }
            case "terminal_error":
                error = ConnectionNotice.message(event.message)
                if let tab = terminals.first(where: { $0.id == event.id }) { tab.error = error; tab.state = "closed" }
            case "tunnel": if let remote = event.remote_port, let local = event.local_port { tunnels[remote] = local }
            case "error": windowsMetricsBusy=false;linuxMetricsBusy=false;error = ConnectionNotice.message(event.message); tunnels = [:]
            default: break
            }
        }
    }
    func terminalReady(_ tab: TerminalSession) -> Bool {
        resumePolicy.foreground && connected && tab.state == "connected" && terminals.contains { $0 === tab }
    }
    func send(_ data: Data, to tab: TerminalSession) {
        guard terminalReady(tab), selectedTerminal == tab.id else { return }
        guard data.count <= 16 * 1024 else { error = L("Paste up to 16 KB at a time."); return }
        if workspaceMode { submit(["type":"terminal_input", "id":tab.id, "epoch":tab.epoch, "data":data.base64EncodedString()]) }
        else { submit(["type":"input", "data":data.base64EncodedString()]) }
    }
    // Replies belong to the originating PTY, including a hidden tab. They are
    // never rerouted to the selected tab or retained for the next SSH epoch.
    func sendTerminalReply(_ data: Data, to tab: TerminalSession) {
        guard terminalReady(tab), data.count <= 4096 else {return}
        if workspaceMode {submit(["type":"terminal_input","id":tab.id,"epoch":tab.epoch,"data":data.base64EncodedString()])}
        else {submit(["type":"input","data":data.base64EncodedString()])}
    }
    func resize(_ tab: TerminalSession, cols: Int, rows: Int) {
        guard active, cols > 0, rows > 0, cols <= 500, rows <= 300,
              terminals.contains(where: { $0 === tab }), tab.definition.cols != cols || tab.definition.rows != rows else { return }
        tab.definition.cols = UInt32(cols); tab.definition.rows = UInt32(rows)
        if workspaceMode { submit(["type":"terminal_resize", "id":tab.id, "cols":cols, "rows":rows]) }
        else { submit(["type":"resize", "cols":cols, "rows":rows]) }
    }
    private func submit(_ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return }
        let result = data.withUnsafeBytes { bytes in zvyaz_send(handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count) }
        if result != 0 { error = L("Input queue unavailable. Session closed to prevent lost or duplicate commands."); disconnect(keepResume: false) }
    }
    func disconnect(keepResume: Bool = false) {
        clearClipboardRequest()
        files.connectionLost()
        request = UUID(); starting = false
        authenticationContext?.invalidate(); authenticationContext = nil
        pathTask?.cancel(); pathTask = nil
        polling?.cancel(); polling = nil
        #if DEBUG
        if handle != 0 {
            logNetwork(keepResume ? "background" : "local_stop", sample: connectionObservation)
        }
        debugConnectedAt = nil
        #endif
        if handle != 0 { zvyaz_close(handle); handle = 0 }
        monitorBusy = false;hostInformationBusy=false
        history.record("disconnected")
        if !keepResume { forgetDeviceAuthorization(); pauseAutomaticConnection(); resumePolicy.stop() }
        status = "disconnected"; tunnels = [:]; closingTerminals = []
        for tab in terminals { tab.state = "disconnected"; tab.controls.pendingPaste = nil; tab.controls.resetModifiers() }
    }
    func erase() {
        disconnect()
        do { try KeychainStore.delete(account: scopedStorage("terminal-layout")); try KeychainStore.delete(account: scopedStorage("client")); try KeychainStore.delete(account: scopedStorage("identity")); profile = ClientProfile(); publicKey = ""; try restoreTerminals() }
        catch { self.error = L("Couldn’t remove the profile. Unlock your device and try again.") }
    }
}
