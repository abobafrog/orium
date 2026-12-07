import SwiftUI

enum ZTool: String, CaseIterable, Identifiable {
    case git = "Git Center"
    case screen = "Экран"
    case commands = "Быстрые команды", workspaces = "Рабочие пространства", processes = "Процессы Mac", docker = "Remote Docker", monitor = "Мониторинг", ports = "Порты Mac", doctor = "Server Doctor", history = "История подключений", diagnostics = "Диагностика подключения", terminal = "Терминал", projects = "Проекты", settings = "Настройки"
    var requiresMac:Bool {[ZTool.monitor,.processes,.ports,.docker].contains(self)}
    var title:String {switch self {case .processes:"Процессы";case .ports:"Порты компьютера";default:rawValue}}
    var id: String { rawValue }
    var symbol: String { switch self { case .git:"arrow.triangle.branch";case .screen:"display";case .commands: "bolt.horizontal"; case .workspaces: "square.stack.3d.up"; case .processes: "list.bullet.rectangle"; case .docker: "shippingbox"; case .monitor: "waveform.path.ecg"; case .ports: "network"; case .doctor: "stethoscope"; case .history: "clock.arrow.circlepath"; case .diagnostics: "antenna.radiowaves.left.and.right"; case .terminal: "terminal"; case .projects: "globe"; case .settings: "slider.horizontal.3" } }
}
extension ZTool {
    var category:String {switch self {
        case .screen,.monitor,.processes:return "Система"
        case .git,.commands,.workspaces,.docker,.ports,.doctor:return "Разработка"
        case .history,.diagnostics:return "Диагностика"
        case .terminal,.projects,.settings:return "Навигация"
    }}
    var detail:String {switch self {
        case .git:return "Ветка, статус, diff и история коммитов"
        case .screen:return "Снимок дисплея через защищённый SSH"
        case .commands:return "Сохранённые команды с подтверждением"
        case .workspaces:return "Контекст, tmux и заметки"
        case .processes:return "Процессы, CPU и память"
        case .docker:return "Контейнеры и их состояние"
        case .monitor:return "Системные показатели и история"
        case .ports:return "TCP listeners и разрешённые порты"
        case .doctor:return "HTTP-статус и время ответа"
        case .history:return "Хронология подключений"
        case .diagnostics:return "Состояние сети и безопасный отчёт"
        case .terminal:return "SSH и независимые вкладки"
        case .projects:return "Разрешённые локальные сайты"
        case .settings:return "Оформление и поведение приложения"
    }}
}
struct ToolsView: View {
    @ObservedObject var model: ConnectionModel
    var onNavigate: (ZDestination) -> Void
    var paletteMode=false
    @State private var search = ""
    @State private var favorites=Set<String>()
    @State private var recent:[String]=[]
    private var tools:[ZTool] {ZTool.allCases.filter{(paletteMode || $0.category != "Навигация") && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.detail.localizedCaseInsensitiveContains(search))}}
    private var favoriteTools:[ZTool] {tools.filter{favorites.contains($0.id)}}
    private var recentTools:[ZTool] {recent.compactMap(ZTool.init(rawValue:)).filter{tools.contains($0) && !favorites.contains($0.id)}}
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:22) {
                if !paletteMode {ZHero(eyebrow:"WORKSPACE",title:"Инструменты",detail:model.displayName+" · системa и разработка",symbol:"square.grid.2x2",color:.cyan)}
                section("Избранное",items:favoriteTools)
                section("Недавние",items:recentTools)
                ForEach(["Система","Разработка","Диагностика","Навигация"],id:\.self){category in
                    section(category,items:tools.filter{$0.category==category && !favoriteTools.contains($0) && !recentTools.contains($0)})
                }
                if tools.isEmpty {ZEmpty(symbol:"magnifyingglass",title:"Ничего не найдено",detail:"Попробуйте другое название инструмента.")}
            }.frame(maxWidth:720,alignment:.leading).padding(20).frame(maxWidth:.infinity)
        }.background(ZBackdrop()).foregroundStyle(ZColor.ink)
        .searchable(text:$search,prompt:"Найти инструмент").navigationTitle(paletteMode ? "Командная палитра":"Инструменты").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            favorites=Set((UserDefaults.standard.stringArray(forKey:model.scopedStorage("tools.favorites.v1")) ?? []).filter{ZTool(rawValue:$0) != nil}.prefix(12))
            recent=Array((UserDefaults.standard.stringArray(forKey:model.scopedStorage("tools.recent.v1")) ?? []).filter{ZTool(rawValue:$0) != nil}.prefix(5))
        }
    }
    @ViewBuilder private func section(_ title:String,items:[ZTool])->some View {
        if !items.isEmpty {
            VStack(alignment:.leading,spacing:10) {
                Text(title.uppercased()).font(.caption2.weight(.semibold)).tracking(1.7).foregroundStyle(ZColor.muted).padding(.leading,4)
                ForEach(items){tool in link(tool)}
            }
        }
    }
    @ViewBuilder private func link(_ tool:ZTool)->some View {
        Group {
            if tool.category=="Навигация" {
                Button {remember(tool);onNavigate(tool == .terminal ? .terminal:tool == .projects ? .projects:.settings)}label:{row(tool)}
            } else {
                NavigationLink {ToolDestination(model:model,tool:tool,onNavigate:onNavigate).onAppear{remember(tool)}}label:{row(tool)}
            }
        }.buttonStyle(.plain).accessibilityLabel(tool.title).accessibilityHint(detail(tool))
            .contextMenu {Button(favorites.contains(tool.id) ? "Убрать из избранного":"В избранное",systemImage:"star") {
                if favorites.contains(tool.id){favorites.remove(tool.id)}else{favorites.insert(tool.id)}
                UserDefaults.standard.set(Array(favorites).sorted(),forKey:model.scopedStorage("tools.favorites.v1"))
            }}
    }
    private func detail(_ tool:ZTool)->String {
        if tool.requiresMac && !model.hasPosixTools {return "Для этой системы пока недоступно"}
        if model.hostPlatform == .linux {
            switch tool {
            case .monitor:return "Память, swap, диск и uptime"
            case .processes:return "Процессы аккаунта · только чтение"
            case .ports:return "TCP listeners и доступные PID"
            case .docker:return "Локальные контейнеры · только чтение"
            default:break
            }
        }
        return tool.detail
    }
    private func color(_ tool:ZTool)->Color {switch tool {case .monitor,.processes:return .purple;case .docker,.ports,.projects:return .cyan;case .diagnostics,.doctor,.history:return .orange;default:return ZColor.accent}}
    private func row(_ tool:ZTool)->some View {
        HStack(spacing:13) {
            Image(systemName:tool.symbol).font(.system(size:19,weight:.regular)).foregroundStyle(color(tool)).frame(width:46,height:46).background(color(tool).opacity(0.09),in:RoundedRectangle(cornerRadius:15)).overlay(RoundedRectangle(cornerRadius:15).stroke(color(tool).opacity(0.12)))
            VStack(alignment:.leading,spacing:5){Text(tool.title).font(.subheadline.weight(.semibold));Text(detail(tool)).font(.caption).foregroundStyle(ZColor.muted).fixedSize(horizontal:false,vertical:true)}
            Spacer(minLength:2)
            Image(systemName:favorites.contains(tool.id) ? "star.fill":"chevron.right").font(.caption2).foregroundStyle(ZColor.muted)
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(ZColor.surface,in:RoundedRectangle(cornerRadius:18)).overlay(RoundedRectangle(cornerRadius:18).stroke(ZColor.line,lineWidth:1))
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
        if tool.requiresMac && !model.hasPosixTools {
            UnavailableHostTool(model:model,title:tool.title)
        }else{switch tool {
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
        case .terminal, .projects, .settings: Text("Выберите основной раздел приложения.")
        }}
    }
}
struct ConnectionHistoryView: View {
    @ObservedObject var store: HistoryStore
    @State private var search = ""
    @State private var confirm = false
    var body: some View {
        List {
            Section {
                Picker("Хранить историю", selection: Binding(get: { store.history.days }, set: { store.retention($0) })) {
                    Text("1 день").tag(1); Text("7 дней").tag(7); Text("30 дней").tag(30)
                }
                Text("До 128 событий только этого iPhone. Без команд, содержимого терминала, профилей и секретов.").font(.caption)
                Button("Очистить историю", role: .destructive) { confirm = true }
            }
            if let error = store.storageError { Text(error) }
            if store.history.records.isEmpty { Text("Событий пока нет") }
            ForEach(store.history.records.reversed().filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { record in
                VStack(alignment: .leading) { Text(record.title); Text(record.time.formatted(date: .abbreviated, time: .standard)).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
        }.navigationTitle("История подключений").searchable(text: $search, prompt: "Поиск событий")
            .onAppear { store.prune() }
            .confirmationDialog("Очистить локальную историю?", isPresented: $confirm) { Button("Очистить", role: .destructive) { store.clear() } }
    }
}
struct ConnectionDiagnosticsView: View {
    @ObservedObject var model: ConnectionModel
    private var report: String {
        "ORIUM — диагностический отчёт\nВремя: \(Date().formatted(date: .numeric, time: .standard))\nСтатус: \(model.statusLabel)\nАрхитектура: \(model.confirmedTransportLabel) (проверка host key обязательна)\nHost pin настроен: \(!model.profile.host_fingerprint.isEmpty)\nТуннелей: \(model.tunnels.count)\nВкладок: \(model.terminals.count)\nАвтоподключение: \(model.automaticConnection)\nВерсия приложения: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "не указана")\niOS: \(ProcessInfo.processInfo.operatingSystemVersionString)\nDNS/TCP/TLS/Relay RTT: отдельные измерения пока недоступны.\n"
    }
    var body: some View {
        List {
            Section("Подключение") {
                Label(model.statusLabel, systemImage: model.connected ? "checkmark.shield" : "network.slash")
                LabeledContent("Маршрут", value: model.confirmedTransportLabel).accessibilityIdentifier("connection.route")
                LabeledContent("Туннели", value: String(model.tunnels.count))
                LabeledContent("Вкладки", value: String(model.terminals.count))
                Text("Relay не расшифровывает SSH. Настройка pin не означает успешной проверки: успешное SSH-подключение показывается отдельно.").font(.caption)
            }
            HostInformationSection(model:model)
            Section("Доступные данные") {
                Text("Раздельные DNS/TCP/TLS стадии, RTT и время жизни серверных сеансов пока не передаются в этот экран. Ошибки подключения показываются на главной.")
                Text("Happ остаётся включённым; приложение не меняет VPN, DNS и маршруты.")
            }
            Section("Обезличенный отчёт") {
                Text("Без адреса Relay, route, токенов, аккаунта, ключей, HTTP-заголовков и вывода терминала. Получателя выбираете вы.").font(.caption)
            }
        }.navigationTitle("Диагностика")
            .toolbar {ToolbarItem(placement:.topBarTrailing){ShareLink("Экспортировать отчёт",item:report)}}
    }
}
