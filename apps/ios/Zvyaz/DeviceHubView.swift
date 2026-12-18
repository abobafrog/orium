import SwiftUI

struct DeviceHubView:View {
    @ObservedObject var hub:DeviceHub
    @ObservedObject var model:ConnectionModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var search=""
    @State private var group=""
    @State private var adding=false
    @State private var showingFleet = false
    @State private var editing:DeviceRecord?
    @State private var configuring:DeviceRecord?
    private var groups:[String] {Array(Set(hub.registry.devices.map(\.group).filter{!$0.isEmpty})).sorted()}
    private var records:[DeviceRecord] {hub.registry.devices.filter{(group.isEmpty || $0.group==group) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.group.localizedCaseInsensitiveContains(search))}}
    var body:some View {
        List {
            if hub.registry.devices.count > 1 {
                Section {
                    TextField("Устройство или группа", text: $search)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !groups.isEmpty {
                        Picker("Группа", selection: $group) {
                            Text("Все").tag("")
                            ForEach(groups, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
            }
            if let error = hub.error { ZFailure(message: error) }
            ForEach(records.sorted { $0.id == hub.registry.selected && $1.id != hub.registry.selected }) { record in
                DeviceCard(record: record, model: hub.model(for: record), selected: record.id == hub.registry.selected,
                           onSelect: { hub.select(record.id) }, onEdit: { editing = record },
                           onToggle: { hub.toggle(record) }, onSettings: { configuring = record })
            }
            if records.isEmpty {
                ZEmpty(symbol: "magnifyingglass", title: "Ничего не найдено", detail: "Измените запрос или выберите другую группу.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("ORIUM")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Добавить компьютер", systemImage: "plus") { adding = true }
                        .disabled(hub.registry.devices.count >= 8)
                    Button("Переименовать", systemImage: "pencil") { editing = hub.selectedRecord }
                    Button("Все компьютеры", systemImage: "desktopcomputer") { showingFleet = true }
                        .accessibilityIdentifier("fleet.open")

                } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("Управление компьютерами")
            }
        }
        .sheet(isPresented: $showingFleet) {
            NavigationStack {
                FleetOverviewView(hub: hub)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Готово") { showingFleet = false } } }
            }
        }
        .sheet(isPresented:$adding){DeviceEditor(name:"",group:""){name,group in hub.add(name:name,group:group);return hub.error==nil}}
        .sheet(item:$configuring){record in
            NavigationStack {
                DeviceSettingsView(model:hub.model(for:record),onToggle:{hub.toggle(record)})
                    .toolbar{ToolbarItem(placement:.cancellationAction){Button("Готово"){configuring=nil}}}
            }
        }
        .sheet(item:$editing){record in DeviceEditor(name:record.name,group:record.group){name,group in hub.rename(record,name:name,group:group);return hub.error==nil}}
        .onAppear{model.observeHome(scenePhase == .active)}
        .onDisappear{model.observeHome(false)}
        .onChange(of:scenePhase){_,phase in if phase == .active { model.observeHome(true) }}
    }
}

private struct DeviceCard: View {
    let record: DeviceRecord
    @ObservedObject var model: ConnectionModel
    let selected: Bool
    @State private var pairing = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    var onSelect: () -> Void
    var onEdit: () -> Void
    var onToggle: () -> Void
    var onSettings: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    @Environment(\.verticalSizeClass) private var verticalSize
    private var compactSetup: Bool {
        needsSetup && verticalSize == .compact
    }

    private var needsSetup: Bool { !model.connectionRequested && !model.hasConnectionProfile }
    private var action: String {
        if model.connected { return "Отключить" }
        if model.connectionRequested { return "Остановить подключение" }
        return needsSetup ? "Настроить подключение" : "Подключиться"
    }
    private var metadata: String {
        let parts = [record.group, model.hostPlatform == .unknown ? "" : model.hostSystemName, model.profile.username]
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var statusColor: Color {
        model.connected ? ZColor.success : model.connectionRequested ? ZColor.amber : ZColor.muted
    }
    var body: some View {
        if selected {
            Section {
                VStack(spacing: compactSetup ? 8 : 18) {
                    if compactSetup {
                        HStack(spacing: 16) {
                            ConnectionOrbit(searching: false, connected: false, width: 76)
                            Text(record.legacyStorage && record.name == "Мой Mac" ? "Подключить компьютер" : record.name)
                                .font(.title2.bold()).multilineTextAlignment(.center)
                                .accessibilityAddTraits(.isHeader)
                        }
                    } else if needsSetup {
                        ConnectionOrbit(searching: false, connected: false, width: typeSize.isAccessibilitySize ? 112 : 194)
                            .padding(.vertical, typeSize.isAccessibilitySize ? 0 : 28)
                        if record.legacyStorage && record.name == "Мой Mac" {
                            if typeSize.isAccessibilitySize {
                                VStack(spacing: 0) {
                                    Text("Подключить")
                                    Text("компьютер")
                                }
                                .font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.55)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Подключить компьютер")
                                .accessibilityAddTraits(.isHeader)
                            } else {
                                Text("Подключить компьютер")
                                    .font(.largeTitle.bold()).multilineTextAlignment(.center)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        } else {
                            Text(record.name).font(.largeTitle.bold()).multilineTextAlignment(.center)
                                .accessibilityAddTraits(.isHeader)
                        }
                    } else {
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout(spacing: 12))
                        layout {
                            if !typeSize.isAccessibilitySize {
                                ConnectionOrbit(searching: model.connectionRequested && !model.connected,
                                                connected: model.connected, width: 76)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(record.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                Text(model.statusLabel).font(.subheadline.weight(.medium))
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(statusColor)
                                    .accessibilityIdentifier("connection.status")
                            }
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                            if model.connectionRequested {
                                Button(action: onToggle) {
                                    if typeSize.isAccessibilitySize {
                                        Text(model.connected ? "Отключиться" : "Отменить")
                                            .font(.subheadline).frame(minHeight: 44)
                                    } else {
                                        Image(systemName: model.connected ? "power" : "xmark")
                                            .font(.title3.weight(.medium)).frame(width: 46, height: 46)
                                            .background(ZColor.surface, in: Circle())
                                    }
                                }.buttonStyle(.borderless).foregroundStyle(.primary)
                                    .accessibilityLabel(model.connected ? "Отключиться" : "Отменить подключение")
                                    .accessibilityIdentifier("connection.toggle")
                            }
                        }
                    }
                    if let error = model.error { ZFailure(message: error).textSelection(.enabled) }
                    if needsSetup {
                        Button { pairing = true } label: {
                            Group {
                                if typeSize.isAccessibilitySize {
                                    Text("По QR-коду").lineLimit(1).minimumScaleFactor(0.7)
                                } else {
                                    Label("По QR-коду", systemImage: "qrcode.viewfinder")
                                }
                            }
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                            .foregroundStyle(ZColor.onAccent).tint(ZColor.accent)
                            .accessibilityIdentifier("connection.toggle")
                        Button(action: onSettings) {
                            Text("Другие способы")
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless).accessibilityIdentifier("device.settings")
                    } else if !model.connectionRequested {
                        Button(action: onToggle) {
                            Text("Подключиться").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                            .foregroundStyle(ZColor.onAccent).tint(ZColor.accent)
                            .accessibilityIdentifier("connection.toggle")
                    }
                }
                .animation(reducedMotion ? nil : .easeInOut(duration: 0.23), value: model.statusLabel)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .sheet(isPresented: $pairing) {
                    NavigationStack {
                        PairingView(model: model)
                            .toolbar { ToolbarItem(placement: .cancellationAction) {
                                Button("Готово") { pairing = false }
                            } }
                    }
                }
            }
            if model.connected {
                if model.hasNativeMacTools && model.filesAvailable {
                    Section("Буфер обмена") { TextBridge(model: model) }.textCase(nil)
                }
                Section {
                    NavigationLink { FilesView(model: model) } label: {
                        Label("Файлы", systemImage: "folder")
                    }.accessibilityIdentifier("home.files")
                    if model.hasNativeMacTools {
                        NavigationLink { ScreenPreviewView(model: model) } label: {
                            Label("Снимок экрана", systemImage: "display")
                        }
                    }
                    NavigationLink { MonitorView(model: model) } label: {
                        Label("Состояние компьютера", systemImage: "waveform.path.ecg")
                    }.accessibilityIdentifier("home.monitor")
                }
            }
            if !needsSetup {
                Section {
                    Button(action: onSettings) {
                        Label("Настройки устройства", systemImage: "gearshape")
                    }.accessibilityIdentifier("device.settings")
                    DisclosureGroup("Подключение") {
                        if !metadata.isEmpty { Text(metadata) }
                        if model.connected {
                            Text(model.confirmedTransportLabel).accessibilityIdentifier("connection.route")
                            readings
                        } else if let date = record.lastConnected {
                            Text("Последний вход · " + date.formatted(date: .abbreviated, time: .shortened))
                        }
                        NavigationLink("Диагностика") { ConnectionDiagnosticsView(model: model) }
                    }
                }
            }
        } else {
            Section {
                Button(action: onSelect) {
                    HStack { Text(record.name).font(.headline); Spacer(); Text("Выбрать") }
                }
                Text(model.statusLabel).foregroundStyle(statusColor)
                if let error = model.error { ZFailure(message: error) }
                if !needsSetup { Button(action, action: onToggle) }
                Button("Настройки устройства", action: onSettings)
                Button("Переименовать", action: onEdit)
            }
        }
    }

    @ViewBuilder private var readings: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) { metrics }
        } else {
            HStack(alignment: .top, spacing: 10) { metrics }
        }
        if model.hasNativeMacTools, let sample = model.systemSamples.last {
            Text("Последний замер · " + sample.date.formatted(date: .omitted, time: .standard))
                .font(.caption).foregroundStyle(ZColor.muted)
        }
        if let error = model.systemMonitorError { Text(error).font(.caption).foregroundStyle(ZColor.muted) }
    }

    @ViewBuilder private var metrics: some View {
        if model.hasNativeMacTools {
            let sample = model.systemSamples.last
            let fresh = sample.map { Date().timeIntervalSince($0.date) <= 25 } ?? false
            metric("CPU", fresh ? sample?.cpu.map { String(format: "%.0f%%", $0.total.busy) } : nil)
            metric("Сжато в RAM", fresh ? sample?.memory.map {
                ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.compressed_bytes), countStyle: .memory)
            } : nil)
        } else {
            metric("Терминалы", String(model.terminals.filter { $0.state == "connected" }.count))
            metric("Туннели", String(model.tunnels.count))
        }
        if let observation = model.connectionObservation, let direct = observation.direct,
           let time = model.connectionObservationDate,
           Date().timeIntervalSince(time) <= 25 {
            let rtt = direct ? observation.ssh_rtt_us : observation.relay_rtt_us
            metric(direct ? "SSH RTT" : "Relay RTT", rtt.map { String(format: "%.0f мс", Double($0) / 1000) })
        }
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(ZColor.muted)
            Text(value ?? "—").font(.headline.monospacedDigit())
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

}
private struct DeviceEditor:View {
    @State var name:String
    @State var group:String
    var onSave:(String,String)->Bool
    @State private var failed=false
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                TextField("Название компьютера",text:$name)
                TextField("Группа (необязательно)",text:$group)
                if failed {Text("Не удалось сохранить. Проверьте имя, длину и доступ к Keychain.").foregroundStyle(.orange)}
            }.navigationTitle("Компьютер")
            .toolbar {ToolbarItem(placement:.cancellationAction){Button("Отмена"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Сохранить"){if onSave(name,group){dismiss()}else{failed=true}}}}
        }
    }
}
// Static illustration. Only the connection indicator follows session state.
private struct ConnectionOrbit: View {
    let searching: Bool
    let connected: Bool
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.scenePhase) private var phase
    @State private var start = Date.now
    @State private var arriving = true
    @State private var visible = false

    var body: some View {
        let moving = visible && !reducedMotion && phase == .active && (searching || arriving)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { tick in
            let elapsed = max(0, tick.date.timeIntervalSince(start))
            let turn = searching ? elapsed / 1.8 : 1 - pow(1 - min(1, elapsed / 1.15), 3)
            let angle = (moving ? turn : 1) * 2 * Double.pi
            ZStack {
                Circle().stroke(ZColor.ink, lineWidth: width * 0.066)
                    .frame(width: width * 0.57, height: width * 0.57)
                Ellipse().stroke(ZColor.canvas, lineWidth: width * 0.057)
                    .frame(width: width, height: width * 0.224)
                Ellipse().stroke(ZColor.accent, lineWidth: width * 0.024)
                    .frame(width: width, height: width * 0.224)
                Circle().fill(connected ? ZColor.success : ZColor.accent)
                    .frame(width: width * 0.105, height: width * 0.105)
                    .overlay(Circle().stroke(ZColor.canvas, lineWidth: width * 0.018))
                    .offset(x: cos(angle) * width * 0.5, y: sin(angle) * width * 0.112)
            }
            .frame(width: width, height: width * 0.73)
            .rotationEffect(.degrees(-28))
        }
        .frame(width: width, height: width * 0.73)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: searching) {
            start = .now
            guard !searching else { arriving = false; return }
            if arriving && !reducedMotion { try? await Task.sleep(for: .milliseconds(1150)) }
            if !Task.isCancelled { arriving = false }
        }
        .accessibilityHidden(true)
    }
}

private struct TextBridge: View {
    @ObservedObject var model: ConnectionModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var size
    @State private var draft = ""
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var oversized = false
    @State private var editing = false

    var body: some View {
        VStack(spacing: 12) {
            if size.isAccessibilitySize {
                VStack(spacing: 12) { actions }
            } else {
                HStack(spacing: 12) { actions }
            }
            if oversized {
                Text("Выберите текст до 16 КБ.").font(.subheadline)
            } else if model.clipboardBusy {
                ProgressView("Копирование…")
            } else if let notice = model.clipboardNotice {
                Text(notice).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.2), value: model.clipboardNotice)
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.2), value: model.clipboardBusy)
        .buttonStyle(.bordered)
        .disabled(model.clipboardBusy)
        .sheet(isPresented: $editing, onDismiss: { draft = "" }) {
            NavigationStack {
                Form {
                    Section {
                        TextEditor(text: $draft)
                            .frame(minHeight: 140)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .accessibilityLabel("Текст для Mac")
                    } header: { Text(model.displayName) }
                    if draft.utf8.count > 16384 {
                        Text("Сократите текст до 16 КБ.").foregroundStyle(.red)
                    }
                    Button {
                        model.transferText(toMac: draft)
                        editing = false
                    } label: {
                        Label("Скопировать на Mac", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .disabled(draft.isEmpty || draft.utf8.count > 16384 || !model.connected)
                }
                .navigationTitle("Текст для Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { editing = false }
                }}
            }.presentationDetents([.medium, .large])
        }
        .onChange(of: phase) { _, value in
            if value == .background { draft = ""; editing = false }
        }
        .onDisappear { draft = ""; model.clearClipboardRequest() }
    }

    @ViewBuilder private var actions: some View {
        Button {
            let text = UIPasteboard.general.string ?? ""
            oversized = text.utf8.count > 16384
            guard !oversized else { return }
            draft = text
            editing = true
        } label: {
            Label("На Mac", systemImage: "desktopcomputer").frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityIdentifier("clipboard.send")
            .accessibilityHint("Открывает текст с iPhone для проверки перед отправкой на Mac.")
        Button { oversized = false; model.transferText() } label: {
            Label("На iPhone", systemImage: "iphone").frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityIdentifier("clipboard.receive")
            .accessibilityHint("Копирует текст с Mac в буфер iPhone.")
    }
}
