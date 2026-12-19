import SwiftUI

struct MonitorView: View {
    @ObservedObject var model: ConnectionModel
    @AppStorage("orium.monitor.mode") private var sampleMode="auto"
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showMemoryCleanup = false
    @State private var historyRange = "hour"
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        if model.hostPlatform == .linux {LinuxSystemView(model:model)}else if model.hostPlatform == .windows {WindowsSystemView(model:model)}else if !model.hasNativeMacTools {UnavailableHostTool(model:model,title:L("Monitoring"))}else{monitorContent}
    }
    private var monitorContent:some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZSectionTitle(title: L("System Overview"), detail: model.displayName)
                let modes = Picker(L("Refresh Rate"), selection: $sampleMode) {
                    Text(L("Auto")).tag("auto")
                    Text(L("Frequent")).tag("live")
                    Text(L("Efficient")).tag("home")
                    Text(L("Infrequent")).tag("emergency")
                }
                if typeSize.isAccessibilitySize {
                    modes.pickerStyle(.menu).accessibilityHint(L("Metrics refresh rate"))
                } else {
                    modes.pickerStyle(.segmented)
                }
                if model.connected || !model.systemSamples.isEmpty {
                    SystemMetricsPanel(samples: model.systemSamples, live: model.connected && scenePhase == .active && model.systemMonitorError == nil && (model.systemSamples.last.map { Date().timeIntervalSince($0.date) < (sampleMode == "emergency" ? 75 : 30) } ?? false), onMemoryCleanup: { showMemoryCleanup = true })
                } else {
                    Text(L("Not connected")).foregroundStyle(.secondary)
                }
                if let error = model.systemMonitorError {
                    Text(error).font(.callout).foregroundStyle(.orange)
                    Button(L("Retry")) { model.observeSystem(true) }.disabled(!model.connected)
                }
                Divider()
                DisclosureGroup(L("History")) {
                    MetricSeriesPanel(choices:MetricChoice.choices(model.systemSamples.last),points:model.metricSeries,displayedKey:model.metricSeriesKey,displayedRange:model.metricSeriesRange,busy:model.metricSeriesBusy || !model.connected,onLoad:{key,range in model.loadSeries(key,range)})
                    if let error=model.metricSeriesError {Text(error).font(.caption).foregroundStyle(.orange)}
                    Divider()
                    Button(model.monitorEventsBusy ? L("Loading…"):L("Load Events")){model.loadMonitorEvents()}.disabled(!model.connected || model.monitorEventsBusy)
                    if let error=model.monitorEventsError {Text(error).font(.caption).foregroundStyle(.orange)}
                    MonitorEventList(events:model.monitorEvents)
                    Divider()
                    Text(L("CPU Usage")).font(.headline)
                    Picker(L("Range"),selection:$historyRange) {Text(L("Hour")).tag("hour");Text(L("Day")).tag("day");Text(L("7 Days")).tag("week");Text(L("30 Days")).tag("month")}.pickerStyle(.segmented)
                    Button(model.metricHistoryBusy ? L("Loading…") : L("Load Range")) {model.loadMetricHistory(historyRange)}.disabled(!model.connected || model.metricHistoryBusy)
                    if let error = model.metricHistoryError {Text(error).font(.caption).foregroundStyle(.orange)}
                    SystemHistoryChart(points:model.metricHistory)
                }
                DisclosureGroup(L("Connection and Traffic")) {
                    ConnectionObservationPanel(observation: model.connectionObservation, date: model.connectionObservationDate, live: model.connected)
                }
                MobileSelfMonitorPanel()
                Divider()
                DisclosureGroup(L("Process Snapshot")) {
                    Button { model.refreshMonitor() } label: { Label(model.monitorBusy ? L("Receiving…") : L("Refresh Snapshot"), systemImage: "arrow.clockwise") }
                        .buttonStyle(.borderedProminent).disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil).accessibilityIdentifier("monitor.refresh")
                    if let date = model.monitorDate { Text(L("Last response: %@", "\(date.formatted(date: .omitted, time: .standard))")).font(.caption) }
                    if !model.connected { Text(L("Not connected")) }
                    if !model.monitorText.isEmpty {
                        Button {
                            let stamp = model.monitorDate?.formatted(date: .numeric, time: .standard) ?? L("Unknown time")
                            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: L("ORIUM · Computer snapshot · %@\n%@", "\(stamp)", "\(model.monitorText)")]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                        } label: { Label(L("Copy Snapshot"), systemImage: "doc.on.doc") }
                        .accessibilityIdentifier("monitor.copy")
                        ShareLink(item: L("ORIUM · Computer snapshot · %@\n%@", "\(model.monitorDate?.formatted(date: .numeric, time: .standard) ?? L("Unknown time"))", "\(model.monitorText)")) {
                            Label(L("Share Snapshot"), systemImage: "square.and.arrow.up")
                        }.accessibilityIdentifier("monitor.share")
                        Text(model.monitorText).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }.padding(20)
        }.navigationTitle(L("Monitoring")).navigationBarTitleDisplayMode(.inline).background(ZColor.canvas)
        .sheet(isPresented: $showMemoryCleanup) {
            MemoryRecoveryPanel(inventory: model.nativeProcesses, connected: model.connected && scenePhase == .active,
                busy: model.nativeProcessBusy, consent: model.processConsentEpoch,
                message: model.nativeProcessError ?? model.processControlMessage,
                onRefresh: { model.inspectMemoryProcesses() },
                onTerminate: { process, consent in model.terminateProcess(process, consent: consent) })
                .task { model.inspectMemoryProcesses() }
        }
        .onAppear { model.setSystemMonitorMode(sampleMode);model.observeSystem(scenePhase == .active) }
        .onChange(of:sampleMode){_,mode in model.setSystemMonitorMode(mode)}
        .onDisappear { model.observeSystem(false) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.observeSystem(true) } }
    }
}
