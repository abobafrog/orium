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
                    TextField(L("Device or group"), text: $search)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !groups.isEmpty {
                        Picker(L("Group"), selection: $group) {
                            Text(L("All")).tag("")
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
                ZEmpty(symbol: "magnifyingglass", title: L("No Results"), detail: L("Try a different search or group."))
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("ORIUM")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(L("Add Computer"), systemImage: "plus") { adding = true }
                        .disabled(hub.registry.devices.count >= 8)
                    Button(L("Rename"), systemImage: "pencil") { editing = hub.selectedRecord }
                    Button(L("All Computers"), systemImage: "desktopcomputer") { showingFleet = true }
                        .accessibilityIdentifier("fleet.open")

                } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel(L("Manage Computers"))
            }
        }
        .sheet(isPresented: $showingFleet) {
            NavigationStack {
                FleetOverviewView(hub: hub)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Done")) { showingFleet = false } } }
            }
        }
        .sheet(isPresented:$adding){DeviceEditor(name:"",group:""){name,group in hub.add(name:name,group:group);return hub.error==nil}}
        .sheet(item:$configuring){record in
            NavigationStack {
                DeviceSettingsView(model:hub.model(for:record),onToggle:{hub.toggle(record)})
                    .toolbar{ToolbarItem(placement:.cancellationAction){Button(L("Done")){configuring=nil}}}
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
        if model.connected { return L("Disconnect") }
        if model.connectionRequested { return L("Stop Connecting") }
        return needsSetup ? L("Set Up Connection") : L("Connect")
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
                            Text(record.legacyStorage && record.name == "Мой Mac" ? L("Connect a Computer") : record.name)
                                .font(.title2.bold()).multilineTextAlignment(.center)
                                .accessibilityAddTraits(.isHeader)
                        }
                    } else if needsSetup {
                        ConnectionOrbit(searching: false, connected: false, width: typeSize.isAccessibilitySize ? 112 : 194)
                            .padding(.vertical, typeSize.isAccessibilitySize ? 0 : 28)
                        if record.legacyStorage && record.name == "Мой Mac" {
                            if typeSize.isAccessibilitySize {
                                VStack(spacing: 0) {
                                    Text(L("Connect a"))
                                    Text(L("Computer (alternate)"))
                                }
                                .font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.55)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(L("Connect a Computer"))
                                .accessibilityAddTraits(.isHeader)
                            } else {
                                Text(L("Connect a Computer"))
                                    .font(.largeTitle.bold()).multilineTextAlignment(.center)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        } else {
                            Text(record.localizedName).font(.largeTitle.bold()).multilineTextAlignment(.center)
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
                                Text(record.localizedName).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                Text(model.statusLabel).font(.subheadline.weight(.medium))
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(statusColor)
                                    .accessibilityIdentifier("connection.status")
                            }
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                            if model.connectionRequested {
                                Button(action: onToggle) {
                                    if typeSize.isAccessibilitySize {
                                        Text(model.connected ? L("Disconnect (alternate)") : L("Cancel"))
                                            .font(.subheadline).frame(minHeight: 44)
                                    } else {
                                        Image(systemName: model.connected ? "power" : "xmark")
                                            .font(.title3.weight(.medium)).frame(width: 46, height: 46)
                                            .background(ZColor.surface, in: Circle())
                                    }
                                }.buttonStyle(.borderless).foregroundStyle(.primary)
                                    .accessibilityLabel(model.connected ? L("Disconnect (alternate)") : L("Cancel Connection"))
                                    .accessibilityIdentifier("connection.toggle")
                            }
                        }
                    }
                    if let error = model.error { ZFailure(message: error).textSelection(.enabled) }
                    if needsSetup {
                        Button { pairing = true } label: {
                            Group {
                                if typeSize.isAccessibilitySize {
                                    Text(L("Scan QR Code")).lineLimit(1).minimumScaleFactor(0.7)
                                } else {
                                    Label(L("Scan QR Code"), systemImage: "qrcode.viewfinder")
                                }
                            }
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                            .foregroundStyle(ZColor.onAccent).tint(ZColor.accent)
                            .accessibilityIdentifier("connection.toggle")
                        Button(action: onSettings) {
                            Text(L("Other Options"))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless).accessibilityIdentifier("device.settings")
                    } else if !model.connectionRequested {
                        Button(action: onToggle) {
                            Text(L("Connect")).font(.headline).frame(maxWidth: .infinity, minHeight: 34)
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
                                Button(L("Done")) { pairing = false }
                            } }
                    }
                }
            }
            if model.connected {
                if model.hasNativeMacTools && model.filesAvailable {
                    Section(L("Clipboard")) { TextBridge(model: model) }.textCase(nil)
                }
                Section {
                    NavigationLink { FilesView(model: model) } label: {
                        Label(L("Files"), systemImage: "folder")
                    }.accessibilityIdentifier("home.files")
                    if model.hasNativeMacTools {
                        NavigationLink { ScreenPreviewView(model: model) } label: {
                            Label(L("Screenshot"), systemImage: "display")
                        }
                    }
                    NavigationLink { MonitorView(model: model) } label: {
                        Label(L("System Status"), systemImage: "waveform.path.ecg")
                    }.accessibilityIdentifier("home.monitor")
                }
            }
            if !needsSetup {
                Section {
                    Button(action: onSettings) {
                        Label(L("Device Settings"), systemImage: "gearshape")
                    }.accessibilityIdentifier("device.settings")
                    DisclosureGroup(L("Connection")) {
                        if !metadata.isEmpty { Text(metadata) }
                        if model.connected {
                            Text(model.confirmedTransportLabel).accessibilityIdentifier("connection.route")
                            readings
                        } else if let date = record.lastConnected {
                            Text(L("Last login · ") + date.formatted(date: .abbreviated, time: .shortened))
                        }
                        NavigationLink(L("Diagnostics")) { ConnectionDiagnosticsView(model: model) }
                    }
                }
            }
        } else {
            Section {
                Button(action: onSelect) {
                    HStack { Text(record.localizedName).font(.headline); Spacer(); Text(L("Select")) }
                }
                Text(model.statusLabel).foregroundStyle(statusColor)
                if let error = model.error { ZFailure(message: error) }
                if !needsSetup { Button(action, action: onToggle) }
                Button(L("Device Settings"), action: onSettings)
                Button(L("Rename"), action: onEdit)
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
            Text(L("Last sample · ") + sample.date.formatted(date: .omitted, time: .standard))
                .font(.caption).foregroundStyle(ZColor.muted)
        }
        if let error = model.systemMonitorError { Text(error).font(.caption).foregroundStyle(ZColor.muted) }
    }

    @ViewBuilder private var metrics: some View {
        if model.hasNativeMacTools {
            let sample = model.systemSamples.last
            let fresh = sample.map { Date().timeIntervalSince($0.date) <= 25 } ?? false
            metric("CPU", fresh ? sample?.cpu.map { String(format: "%.0f%%", $0.total.busy) } : nil)
            metric(L("Compressed in RAM"), fresh ? sample?.memory.map {
                ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.compressed_bytes), countStyle: .memory)
            } : nil)
        } else {
            metric(L("Terminals"), String(model.terminals.filter { $0.state == "connected" }.count))
            metric(L("Tunnels"), String(model.tunnels.count))
        }
        if let observation = model.connectionObservation, let direct = observation.direct,
           let time = model.connectionObservationDate,
           Date().timeIntervalSince(time) <= 25 {
            let rtt = direct ? observation.ssh_rtt_us : observation.relay_rtt_us
            metric(direct ? "SSH RTT" : "Relay RTT", rtt.map { String(format: L("%.0f ms"), Double($0) / 1000) })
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
                TextField(L("Computer name"),text:$name)
                TextField(L("Group (optional)"),text:$group)
                if failed {Text(L("Couldn’t save. Check the name, length and Keychain access.")).foregroundStyle(.orange)}
            }.navigationTitle(L("Computer"))
            .toolbar {ToolbarItem(placement:.cancellationAction){Button(L("Cancel (alternate)")){dismiss()}};ToolbarItem(placement:.confirmationAction){Button(L("Save")){if onSave(name,group){dismiss()}else{failed=true}}}}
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
                Text(L("Choose up to 16 KB of text.")).font(.subheadline)
            } else if model.clipboardBusy {
                ProgressView(L("Copying…"))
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
                            .accessibilityLabel(L("Text for Mac"))
                    } header: { Text(model.displayName) }
                    if draft.utf8.count > 16384 {
                        Text(L("Shorten the text to 16 KB or less.")).foregroundStyle(.red)
                    }
                    Button {
                        model.transferText(toMac: draft)
                        editing = false
                    } label: {
                        Label(L("Copy to Mac"), systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .disabled(draft.isEmpty || draft.utf8.count > 16384 || !model.connected)
                }
                .navigationTitle(L("Text for Mac"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button(L("Cancel (alternate)")) { editing = false }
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
            Label(L("To Mac"), systemImage: "desktopcomputer").frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityIdentifier("clipboard.send")
            .accessibilityHint(L("Review text from your iPhone before sending it to your Mac."))
        Button { oversized = false; model.transferText() } label: {
            Label(L("To iPhone"), systemImage: "iphone").frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityIdentifier("clipboard.receive")
            .accessibilityHint(L("Copy text from your Mac to the iPhone clipboard."))
    }
}
