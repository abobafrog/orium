import SwiftUI

struct MonitorView: View {
    @ObservedObject var model: ConnectionModel
    @AppStorage("orium.monitor.mode") private var sampleMode="auto"
    @State private var showMemoryCleanup = false
    @State private var historyRange = "hour"
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        if model.hostPlatform == .linux {LinuxSystemView(model:model)}else if !model.hasNativeMacTools {UnavailableHostTool(model:model,title:"Мониторинг")}else{monitorContent}
    }
    private var monitorContent:some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZHero(eyebrow:"SYSTEM MONITOR",title:"Обзор системы",detail:model.displayName+" · показатели и история",symbol:"waveform.path.ecg",color:.purple)
                DisclosureGroup("Соединение и трафик ORIUM Core"){ConnectionObservationPanel(observation:model.connectionObservation,date:model.connectionObservationDate,live:model.connected)}
                MobileSelfMonitorPanel()
                Divider()
                Picker("Режим сбора",selection:$sampleMode){Text("Авто").tag("auto");Text("Live").tag("live");Text("Экономия").tag("home");Text("Emergency").tag("emergency")}.pickerStyle(.segmented)
                Text("Авто: 2 с, при высоком RTT — 15 с. Экономия: 8 с. Emergency: 60 с и основные показатели. При включённой истории замеры SQLite сохраняются отдельно каждые 30 с.").font(.caption).foregroundStyle(.secondary)
                SystemMetricsPanel(samples: model.systemSamples, live: model.connected && scenePhase == .active && model.systemMonitorError == nil && (model.systemSamples.last.map { Date().timeIntervalSince($0.date) < (sampleMode == "emergency" ? 75 : 30) } ?? false), onMemoryCleanup: { showMemoryCleanup = true })
                if let error = model.systemMonitorError {
                    Text(error).font(.callout).foregroundStyle(.orange)
                    Button("Повторить наблюдение") { model.observeSystem(true) }.disabled(!model.connected)
                }
                Text("Окно до 120 точек; частота зависит от выбранного режима. При закрытии экрана подписка снимается. SQLite-история включается отдельно в ORIUM Host.").font(.caption).foregroundStyle(.secondary)
                Divider()
                MetricSeriesPanel(choices:MetricChoice.choices(model.systemSamples.last),points:model.metricSeries,displayedKey:model.metricSeriesKey,displayedRange:model.metricSeriesRange,busy:model.metricSeriesBusy || !model.connected,onLoad:{key,range in model.loadSeries(key,range)})
                if let error=model.metricSeriesError {Text(error).font(.caption).foregroundStyle(.orange)}
                Divider()
                Text("События / Time Capsule").font(.headline)
                Button(model.monitorEventsBusy ? "Загрузка…":"Загрузить события правил"){model.loadMonitorEvents()}.disabled(!model.connected || model.monitorEventsBusy)
                if let error=model.monitorEventsError {Text(error).font(.caption).foregroundStyle(.orange)}
                MonitorEventList(events:model.monitorEvents)
                Divider()
                Text("История CPU, совместимый формат").font(.headline)
                Picker("Диапазон",selection:$historyRange) {Text("Час").tag("hour");Text("Сутки").tag("day");Text("7 дней").tag("week");Text("30 дней").tag("month")}.pickerStyle(.segmented)
                Button(model.metricHistoryBusy ? "Загрузка…" : "Загрузить диапазон") {model.loadMetricHistory(historyRange)}.disabled(!model.connected || model.metricHistoryBusy)
                if let error = model.metricHistoryError {Text(error).font(.caption).foregroundStyle(.orange)}
                SystemHistoryChart(points:model.metricHistory)
                Divider()
                Text("Диагностический текстовый снимок").font(.headline)
                Text("Штатный top: два замера с интервалом секунду. Обновляется только по кнопке. Нужен один свободный SSH-канал — закройте одну вкладку, если открыты четыре.").font(.callout).foregroundStyle(ZColor.muted)
                Button { model.refreshMonitor() } label: { Label(model.monitorBusy ? "Получение…" : "Обновить показатели", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent).disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil).accessibilityIdentifier("monitor.refresh")
                if let date = model.monitorDate { Text("Последний ответ: \(date.formatted(date: .omitted, time: .standard))").font(.caption) }
                if !model.connected { Text("Подключитесь к компьютеру. Сохранённый снимок не является текущими показателями.") }
                if !model.monitorText.isEmpty {
                    Button {
                        let stamp = model.monitorDate?.formatted(date: .numeric, time: .standard) ?? "Время неизвестно"
                        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: "ORIUM · снимок компьютера · \(stamp)\n\(model.monitorText)"]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                    } label: { Label("Копировать снимок", systemImage: "doc.on.doc") }
                    .accessibilityIdentifier("monitor.copy")
                    ShareLink(item: "ORIUM · снимок компьютера · \(model.monitorDate?.formatted(date: .numeric, time: .standard) ?? "Время неизвестно")\n\(model.monitorText)") {
                        Label("Поделиться снимком", systemImage: "square.and.arrow.up")
                    }.accessibilityIdentifier("monitor.share")
                    Text(model.monitorText).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }.padding(20)
        }.navigationTitle("Мониторинг").navigationBarTitleDisplayMode(.inline).background(ZColor.canvas)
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
        .onChange(of: scenePhase) { _, phase in model.observeSystem(phase == .active) }
    }
}
