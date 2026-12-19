import SwiftUI

enum ZTool: String, CaseIterable, Identifiable {
    case files = "Файлы"
    case git = "Git Center"
    case screen = "Экран"
    case commands = "Быстрые команды", workspaces = "Рабочие пространства", processes = "Процессы Mac", docker = "Remote Docker", monitor = "Мониторинг", ports = "Порты Mac", doctor = "Server Doctor", history = "История подключений", diagnostics = "Диагностика подключения", terminal = "Терминал", projects = "Проекты", settings = "Настройки"
    var requiresMac:Bool {[ZTool.monitor,.processes,.ports,.docker].contains(self)}
    var title:String {switch self {case .processes:L("Processes");case .ports:L("Computer Ports");case .monitor:L("System Status");case .screen:L("Screenshot");default:localizedName}}
    // The original raw values are persistent favorites and recent-tool IDs.
    private var localizedName: String {
        switch self {
        case .files: L("Files")
        case .screen: L("Screen")
        case .commands: L("Quick Commands")
        case .workspaces: L("Workspaces")
        case .processes: L("Mac Processes")
        case .monitor: L("Monitoring")
        case .ports: L("Mac Ports")
        case .history: L("Connection History")
        case .diagnostics: L("Connection Diagnostics")
        case .terminal: L("Terminal")
        case .projects: L("Projects")
        case .settings: L("Settings")
        default: rawValue
        }
    }
    var id: String { rawValue }
    var symbol: String { switch self { case .files:"folder";case .git:"arrow.triangle.branch";case .screen:"display";case .commands: "bolt.horizontal"; case .workspaces: "square.stack.3d.up"; case .processes: "list.bullet.rectangle"; case .docker: "shippingbox"; case .monitor: "waveform.path.ecg"; case .ports: "network"; case .doctor: "stethoscope"; case .history: "clock.arrow.circlepath"; case .diagnostics: "antenna.radiowaves.left.and.right"; case .terminal: "terminal"; case .projects: "globe"; case .settings: "slider.horizontal.3" } }
}
extension ZTool {
    var category:String {switch self {
        case .screen,.monitor,.processes,.files:return L("Computer")
        case .git,.commands,.workspaces,.docker,.ports,.doctor:return L("Developer Tools")
        case .history,.diagnostics:return L("Diagnostics")
        case .terminal,.projects,.settings:return L("Navigation")
    }}
    var detail:String {switch self {
        case .files:return L("Browse, upload and download over SFTP")
        case .git:return L("Branch, status, diff and commit history")
        case .screen:return L("Capture the display over SSH")
        case .commands:return L("Saved commands with confirmation")
        case .workspaces:return L("Context, tmux and notes")
        case .processes:return L("Processes, CPU and memory")
        case .docker:return L("Containers and their status")
        case .monitor:return L("System metrics and history")
        case .ports:return L("TCP listeners and approved ports")
        case .doctor:return L("HTTP status and response time")
        case .history:return L("Connection timeline")
        case .diagnostics:return L("Network status and a redacted report")
        case .terminal:return L("SSH and independent tabs")
        case .projects:return L("Approved local websites")
        case .settings:return L("App appearance and behavior")
    }}
}
struct ToolsView: View {
    @ObservedObject var model: ConnectionModel
    var onNavigate: (ZDestination) -> Void
    var paletteMode=false
    var openPalette: (() -> Void)? = nil
    @State private var search = ""
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var favorites=Set<String>()
    @State private var recent:[String]=[]
    private var tools:[ZTool] {ZTool.allCases.filter{(paletteMode || $0.category != L("Navigation")) && (search.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(search) || $0.title.localizedCaseInsensitiveContains(search) || $0.detail.localizedCaseInsensitiveContains(search))}}
    private var favoriteTools:[ZTool] {tools.filter{favorites.contains($0.id)}}
    private var recentTools:[ZTool] {recent.compactMap(ZTool.init(rawValue:)).filter{tools.contains($0) && !favorites.contains($0.id)}}
    var body: some View {
        List {
            section(L("Favorites"),items:favoriteTools)
            section(L("Recent"),items:recentTools)
            ForEach([L("Computer"),L("Diagnostics"),L("Developer Tools"),L("Navigation")],id:\.self){category in
                section(category,items:tools.filter{$0.category==category && !favoriteTools.contains($0) && !recentTools.contains($0)})
            }
            if tools.isEmpty {ZEmpty(symbol:"magnifyingglass",title:L("No Results"),detail:L("Try a different tool name."))}
        }
        .searchable(text: $search, prompt: L("Find a tool"))
        .navigationTitle(paletteMode ? L("Search") : L("Tools"))
        .navigationBarTitleDisplayMode(paletteMode ? .inline : .large)
        .onAppear {
            favorites=Set((UserDefaults.standard.stringArray(forKey:model.scopedStorage("tools.favorites.v1")) ?? []).filter{ZTool(rawValue:$0) != nil}.prefix(12))
            recent=Array((UserDefaults.standard.stringArray(forKey:model.scopedStorage("tools.recent.v1")) ?? []).filter{ZTool(rawValue:$0) != nil}.prefix(5))
        }
    }
    @ViewBuilder private func section(_ title:String,items:[ZTool])->some View {
        if !items.isEmpty {
            Section(title) { ForEach(items) { tool in link(tool) } }
        }
    }
    @ViewBuilder private func link(_ tool:ZTool)->some View {
        Group {
            if tool.category==L("Navigation") {
                Button {remember(tool);onNavigate(tool == .terminal ? .terminal:tool == .projects ? .projects:.settings)}label:{row(tool)}
            } else {
                NavigationLink {
                    ToolDestination(model: model, tool: tool, onNavigate: onNavigate)
                        .onAppear { remember(tool) }
                        .toolbar {
                            if let openPalette {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button(action: openPalette) { Image(systemName: "magnifyingglass") }
                                        .accessibilityLabel(L("Command Palette")).keyboardShortcut("k", modifiers: .command)
                                }
                            }
                        }
                } label: { row(tool) }
            }
        }.accessibilityLabel(tool.title).accessibilityHint(detail(tool))
            .swipeActions(edge: .leading) { favoriteAction(tool).tint(ZColor.accent) }
            .contextMenu { favoriteAction(tool) }
    }
    private func favoriteAction(_ tool: ZTool) -> some View {
        let saved = favorites.contains(tool.id)
        return Button(saved ? L("Remove from Favorites") : L("Add to Favorites"), systemImage: saved ? "star.slash" : "star") {
            withAnimation(reducedMotion ? nil : .easeInOut(duration: 0.22)) {
                if saved { favorites.remove(tool.id) } else { favorites.insert(tool.id) }
            }
            UserDefaults.standard.set(Array(favorites).sorted(), forKey: model.scopedStorage("tools.favorites.v1"))
        }
    }
    private func detail(_ tool:ZTool)->String {
        if tool == .monitor && model.hostPlatform == .windows {return L("CPU, RAM, system drive and uptime")}
        if tool.requiresMac && !model.hasPosixTools && !(tool == .monitor && model.hostPlatform == .windows) {return L("Unavailable on This System")}
        if model.hostPlatform == .linux {
            switch tool {
            case .monitor:return L("Memory, swap, disk and uptime")
            case .processes:return L("Account processes · read only")
            case .ports:return L("TCP listeners and available PIDs")
            case .docker:return L("Local containers · read only")
            default:break
            }
        }
        return tool.detail
    }
    private func row(_ tool: ZTool) -> some View {
        Label {
            HStack {
                Text(tool.title).foregroundStyle(ZColor.ink)
                if favorites.contains(tool.id) {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: tool.symbol).foregroundStyle(ZColor.accent)
        }.frame(minHeight: 32).contentShape(Rectangle())
    }
    private func remember(_ tool:ZTool) {
        let key=model.scopedStorage("tools.recent.v1")
        let previous=UserDefaults.standard.stringArray(forKey:key) ?? []
        UserDefaults.standard.set(Array(([tool.id]+previous.filter{$0 != tool.id && ZTool(rawValue:$0) != nil}).prefix(5)),forKey:key)
    }
}
struct ToolDestination: View {
    @ObservedObject var model: ConnectionModel
    let tool: ZTool
    var onNavigate: (ZDestination) -> Void
    var body: some View {
        if tool.requiresMac && !model.hasPosixTools && !(tool == .monitor && model.hostPlatform == .windows) {
            UnavailableHostTool(model:model,title:tool.title)
        }else{switch tool {
        case .files: FilesView(model:model)
        case .git: GitView(model:model)
        case .screen: ScreenPreviewView(model:model)
        case .commands: QuickCommandsView(model: model, onNavigate: onNavigate)
        case .workspaces: WorkspacesView(model: model, onNavigate: onNavigate)
        case .processes: ProcessesView(model: model)
        case .docker: DockerView(model: model)
        case .monitor: MonitorView(model: model)
        case .ports: PortInspectorView(model: model)
        case .doctor: ServerDoctorView(model: model)
        case .history: ConnectionHistoryView(store: model.history)
        case .diagnostics: ConnectionDiagnosticsView(model: model)
        case .terminal, .projects, .settings: Text(L("Choose a main section of the app."))
        }}
    }
}
struct ConnectionHistoryView: View {
    @Environment(\.locale) private var locale
    @ObservedObject var store: HistoryStore
    @State private var search = ""
    @State private var confirm = false
    var body: some View {
        List {
            Section {
                Picker(L("Keep History"), selection: Binding(get: { store.history.days }, set: { store.retention($0) })) {
                    Text(L("1 Day")).tag(1); Text(L("7 Days")).tag(7); Text(L("30 Days")).tag(30)
                }
                Button(L("Clear History"), role: .destructive) { confirm = true }
            }
            if let error = store.storageError { Text(error) }
            if store.history.records.isEmpty { Text(L("No Events Yet")) }
            ForEach(store.history.records.reversed().filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { record in
                VStack(alignment: .leading) { Text(record.title); Text(record.time.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(locale))).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
        }.navigationTitle(L("Connection History")).navigationBarTitleDisplayMode(.inline).searchable(text: $search, prompt: L("Search events"))
            .onAppear { store.prune() }
            .confirmationDialog(L("Clear Local History?"), isPresented: $confirm, titleVisibility: .visible) { Button(L("Clear"), role: .destructive) { store.clear() } }
    }
}
struct ConnectionDiagnosticsView: View {
    @ObservedObject var model: ConnectionModel
    private var report: String {
        L("ORIUM — Diagnostic Report\nTime: %@\nStatus: %@\nArchitecture: %@ (host key verification required)\nHost key pinned: %@\nTunnels: %@\nTabs: %@\nAuto-connect: %@\nApp version: %@\niOS: %@\nDNS/TCP/TLS/Relay RTT: separate measurements unavailable.\n", "\(Date().formatted(date: .numeric, time: .standard))", "\(model.statusLabel)", "\(model.confirmedTransportLabel)", "\(!model.profile.host_fingerprint.isEmpty)", "\(model.tunnels.count)", "\(model.terminals.count)", "\(model.automaticConnection)", "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("unspecified"))", "\(ProcessInfo.processInfo.operatingSystemVersionString)")
    }
    var body: some View {
        List {
            Section(L("Connection")) {
                Label(model.statusLabel, systemImage: model.connected ? "checkmark.shield" : "network.slash")
                LabeledContent(L("Route"), value: model.confirmedTransportLabel).accessibilityIdentifier("connection.route")
                LabeledContent(L("Tunnels"), value: String(model.tunnels.count))
                LabeledContent(L("Tabs"), value: String(model.terminals.count))
            }
            HostInformationSection(model:model)
            Section(L("Redacted Report")) {
                Text(L("Excludes relay address, route, tokens, account, keys, HTTP headers and terminal output. You choose the recipient.")).font(.caption)
            }
        }.navigationTitle(L("Diagnostics"))
            .toolbar {ToolbarItem(placement:.topBarTrailing){ShareLink(L("Export Report"),item:report)}}
    }
}
