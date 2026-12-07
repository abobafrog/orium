import SwiftUI

enum ZDestination: Hashable { case home, terminal, projects, tools, settings }

struct RootView: View {
    @ObservedObject var model: ConnectionModel
    var hub:DeviceHub? = nil
    @State private var selection = ZDestination.home
    @State private var palette = false
    @State private var terminalFullscreen=false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(spacing:0) {
            if selection != .settings && !(selection == .terminal && terminalFullscreen) {
                HStack {
                    if let hub {
                        Menu {ForEach(hub.registry.devices){record in Button(record.name){hub.select(record.id)}}}label:{if typeSize.isAccessibilitySize {Text(hub.selectedRecord.name).lineLimit(2)}else{Label(hub.selectedRecord.name,systemImage:model.hostPlatform.symbol).lineLimit(1)}}.accessibilityIdentifier("device.switcher")
                    } else {Text("ORIUM").font(.caption.weight(.semibold)).tracking(2)}
                    Spacer();if !typeSize.isAccessibilitySize {Text(model.statusLabel).font(.caption).foregroundStyle(ZColor.muted).lineLimit(1)}
                    Button {palette=true}label:{Image(systemName:"command").padding(8)}.accessibilityLabel("Командная палитра").keyboardShortcut("k",modifiers:.command)
                }.padding(.horizontal,16).padding(.vertical,4).background(ZColor.canvas).overlay(alignment:.bottom){Rectangle().fill(ZColor.line.opacity(0.65)).frame(height:0.5)}
            }
        TabView(selection: $selection) {
            NavigationStack {if let hub {DeviceHubView(hub:hub,model:model,selection:$selection)}else{DashboardView(model:model,selection:$selection)}}
                .tabItem { Label(hub == nil ? "Главная" : "Устройства", systemImage: "desktopcomputer") }.tag(ZDestination.home)
            NavigationStack { TerminalScreen(model: model,fullscreen:$terminalFullscreen) }
                .tabItem { Label("Терминал", systemImage: "terminal") }.tag(ZDestination.terminal)
            NavigationStack { ProjectsView(model: model) }
                .tabItem { Label("Проекты", systemImage: "square.stack.3d.up") }.tag(ZDestination.projects)
            NavigationStack { ToolsView(model: model, onNavigate: { selection = $0; palette = false }) }
                .tabItem { Label("Инструменты", systemImage: "square.grid.3x3") }.tag(ZDestination.tools)
            NavigationStack { AppSettingsView() }
                .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }.tag(ZDestination.settings)
        }
        }.background(ZColor.canvas)
        .sheet(isPresented: $palette) {
            NavigationStack { ToolsView(model: model, onNavigate: { selection = $0; palette = false }, paletteMode:true) }
                .safeAreaInset(edge: .top) {
                    HStack { Text("Командная палитра").font(.headline); Spacer(); Button("Закрыть") { palette = false } }
                        .padding(16).background(.bar)
                }
        }
    }
}

struct DashboardView: View {
    @ObservedObject var model: ConnectionModel
    @Binding var selection: ZDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        ZPage {
            HStack {
                HStack(spacing: 9) {
                    ZMark().frame(width: 26, height: 26)
                    Text("ORIUM").tracking(3).font(.subheadline.weight(.bold)).fixedSize(horizontal: true, vertical: false)
                }
                Spacer()
                if !typeSize.isAccessibilitySize { Text("BEYOND DISTANCE").font(.caption2.weight(.semibold)).tracking(1).foregroundStyle(ZColor.muted) }
            }.accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 16) {
                Text(model.connected ? "Компьютер.\nНа связи." : "Ваша среда.\nПод рукой.")
                    .font(.system(.largeTitle, design: .default, weight: .bold)).tracking(-1.1)
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.connected ? "Терминал и локальные проекты — через защищённое соединение с вашим компьютером." : "Подключитесь к своему компьютеру, чтобы продолжить работу с терминалом и проектами.")
                    .font(.body).foregroundStyle(ZColor.muted).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 18) {
                    Image(systemName: "laptopcomputer").font(.system(size: 42, weight: .ultraLight)).foregroundStyle(ZColor.accent).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.displayName).font(.title2.weight(.semibold))
                        Text(model.profile.username.isEmpty ? "Профиль ещё не добавлен" : model.profile.username)
                            .font(.subheadline.monospaced()).foregroundStyle(ZColor.muted)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { ZStatus(model: model); Spacer(); connectButton }
                    VStack(alignment: .leading, spacing: 16) { ZStatus(model: model); connectButton }
                }
                if model.connected {
                    Divider().overlay(ZColor.line)
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 16) { connectionFacts }
                    } else { HStack(alignment: .top, spacing: 24) { connectionFacts } }
                }
            }.padding(22).background(ZColor.surface, in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(ZColor.line, lineWidth: 1))
            if let error = model.error { ZFailure(message: error) }
            VStack(alignment: .leading, spacing: 2) {
                ZSectionTitle(title: "Продолжить работу")
                NavigationLink { ServerDoctorView(model: model) } label: { ZToolRow(symbol: "stethoscope", title: "Server Doctor", subtitle: "HTTP-статус · тайм-ауты · рекомендации") }.buttonStyle(.plain)
                NavigationLink { PortInspectorView(model: model) } label: { ZToolRow(symbol: "network", title: "Порты компьютера", subtitle: "TCP listeners · процессы · поиск") }.buttonStyle(.plain)
                NavigationLink { MonitorView(model: model) } label: { ZToolRow(symbol: "waveform.path.ecg", title: "Мониторинг", subtitle: "CPU и память · снимок по запросу") }.buttonStyle(.plain)
                Button { selection = .terminal } label: { ZToolRow(symbol: "terminal", title: "Терминал", subtitle: model.profile.tmux_session.map { "tmux · \($0)" } ?? "Интерактивная SSH-оболочка") }.buttonStyle(.plain)
                Divider().overlay(ZColor.line)
                Button { selection = .projects } label: { ZToolRow(symbol: "globe", title: "Локальные проекты", subtitle: model.profile.allowed_ports.isEmpty ? "Добавьте разрешённые порты" : model.profile.allowed_ports.map { String($0) }.joined(separator: " · ")) }.buttonStyle(.plain)
                Divider().overlay(ZColor.line)
                NavigationLink {DeviceSettingsView(model:model)} label: { ZToolRow(symbol: "key.horizontal", title: "Подключение и ключи", subtitle: "Профиль устройства · Проверка компьютера") }.buttonStyle(.plain)
            }
            Label("Happ остаётся включённым. Параметры VPN и маршруты приложение не меняет.", systemImage: "shield.lefthalf.filled")
                .font(.footnote).foregroundStyle(ZColor.muted).fixedSize(horizontal: false, vertical: true)
        }.navigationBarHidden(true)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.status)
    }
    private var connectButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if model.connectionRequested { model.disconnect() } else { Task { await model.connect() } }
        } label: { Label(model.connectionRequested ? "Отключиться" : "Подключиться", systemImage: model.connectionRequested ? "stop.fill" : "arrow.up.right").foregroundStyle(model.connectionRequested ? ZColor.ink : ZColor.onAccent) }
            .buttonStyle(.borderedProminent).tint(model.connectionRequested ? Color.secondary : ZColor.accent)
            .controlSize(.large).accessibilityIdentifier("connection.toggle")
    }
    @ViewBuilder private var connectionFacts: some View {
        fact("СЕССИЯ", model.profile.tmux_session ?? "Shell")
        fact("ТУННЕЛИ", String(model.tunnels.count))
        fact("ЗАЩИТА", !model.activeDirect ? "SSH + TLS":"SSH · LAN")
    }
    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(ZColor.muted)
            Text(value).font(.subheadline.monospaced()).lineLimit(2)
        }.accessibilityElement(children: .combine)
    }
}
