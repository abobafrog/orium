import Foundation
import SwiftUI
import Charts
import UniformTypeIdentifiers
import UserNotifications

// Owns ordinary user processes only. No launchd/login item or root service.
@MainActor
final class HostMonitor: ObservableObject {
    @Published var samples: [SystemMetrics] = []
    @Published var error: String?
    @Published var history: [SystemHistoryPoint] = []
    @Published var historyBusy = false
    @Published var recording = false
    @Published var installed = false
    @Published var rules:[MonitorRule] = []
    @Published var alertsEnabled = false
    @Published var events:[MonitorEvent] = []
    @Published var eventsError:String?
    @Published var numericSeries:[NumericSeriesPoint] = []
    @Published var numericSeriesKey = ""
    @Published var numericSeriesRange = ""
    @Published var numericSeriesBusy = false
    @Published var controlMessage:String?
    private var alertProcess:Process?
    private var alertInput:Pipe?
    private var eventPolling:Task<Void,Never>?
    private var notified=Set<String>()
    private var alertsSince=Date()

    private var hub: Process?
    private var hubInput: Pipe?
    @Published var nativeProcesses: NativeProcessInventory?
    @Published var processBusy = false
    private var viewer: Process?
    private var recorder: Process?
    private var viewerInput: Pipe?
    private var recorderInput: Pipe?
    private var epoch = UUID()
    private let binary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ORIUM/bin/orium-monitor")
    init() {
        installed = FileManager.default.isExecutableFile(atPath: binary.path)
        let rulesFile=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ORIUM/Monitor/rules.json")
        if let attributes=try? rulesFile.resourceValues(forKeys:[.fileSizeKey]),let size=attributes.fileSize,size<=16384,let data=try? Data(contentsOf:rulesFile),let value=try? JSONDecoder().decode(MonitorRules.self,from:data),value.version==1,value.rules.count<=32 {rules=value.rules}
        if installed {install()}
    }
    func install() {
        let restore = UserDefaults.standard.bool(forKey:"orium.monitor.historyEnabled")
        let restoreAlerts=UserDefaults.standard.bool(forKey:"orium.monitor.alertsEnabled")
        try? alertInput?.fileHandleForWriting.close();alertProcess=nil;alertInput=nil;alertsEnabled=false;eventPolling?.cancel();eventPolling=nil
        stopViewer();try? recorderInput?.fileHandleForWriting.close();recorderInput = nil;recorder = nil;recording = false
        try? hubInput?.fileHandleForWriting.close();hubInput = nil;hub = nil
        do {
            guard let source = Bundle.main.url(forAuxiliaryExecutable: "orium-monitor") else { throw CocoaError(.fileNoSuchFile) }
            let directory = binary.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
            let temporary = directory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try FileManager.default.copyItem(at: source, to: temporary)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporary.path)
            guard rename(temporary.path,binary.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            installed = true; error = nil
            startHub()
            if restore {setRecording(true)}
            if restoreAlerts {setAlerts(true)}
        } catch { self.error = "Не удалось установить компонент мониторинга в каталог текущего пользователя." }
    }
    private func startHub() {
        guard hub == nil else {return}
        do {
            let process = Process();let input = Pipe();process.executableURL = binary;process.arguments = ["serve"];process.standardInput = input;process.standardOutput = FileHandle.nullDevice;process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] _ in Task { @MainActor [weak self] in
                guard self?.hub === process else {return};self?.hub = nil;self?.error = "Общий сборщик остановлен. Обновите компонент мониторинга."
            }}
            try process.run();hub = process;hubInput = input
        } catch {self.error = "Не удалось запустить общий сборщик."}
    }
    func loadProcesses(after:UInt32=0) async {
        guard installed, !processBusy else {return};processBusy = true;defer {processBusy = false}
        do {
            let data = try await query(["processes-page",String(after)])
            let inventory = try JSONDecoder().decode(NativeProcessInventory.self,from:data)
            guard inventory.version == 1, inventory.processes.count <= 128 else {throw CocoaError(.fileReadCorruptFile)};nativeProcesses = inventory
        } catch {self.error = "Не удалось получить нативные процессы."}
    }
    func loadMemoryProcesses() async {
        guard installed, !processBusy else { return }
        processBusy = true; controlMessage = nil; nativeProcesses = nil
        defer { processBusy = false }
        do {
            let data = try await query(["processes-memory"])
            let inventory = try JSONDecoder().decode(NativeProcessInventory.self, from: data)
            guard inventory.isMemoryReview else { throw CocoaError(.fileReadCorruptFile) }
            nativeProcesses = inventory
        } catch { controlMessage = "Не удалось получить список памяти. Обновите компонент мониторинга." }
    }
    func saveRules() {
        do {
            guard rules.count<=32 else {throw CocoaError(.fileWriteUnknown)}
            let data=try JSONEncoder().encode(MonitorRules(version:1,rules:rules));guard data.count<=16384 else {throw CocoaError(.fileWriteUnknown)}
            let directory=binary.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Monitor")
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            guard try directory.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {throw CocoaError(.fileWriteNoPermission)}
            let temporary=directory.appendingPathComponent(UUID().uuidString);defer {try? FileManager.default.removeItem(at:temporary)}
            guard FileManager.default.createFile(atPath:temporary.path,contents:data,attributes:[.posixPermissions:0o600]),rename(temporary.path,directory.appendingPathComponent("rules.json").path)==0 else {throw CocoaError(.fileWriteUnknown)}
            error=nil
        } catch {self.error="Не удалось сохранить правила в личном каталоге."}
    }
    func setAlerts(_ enabled:Bool) {
        if !enabled {APNsProvider.shared.cancelPendingDelivery();UserDefaults.standard.set(false,forKey:"orium.monitor.alertsEnabled");try? alertInput?.fileHandleForWriting.close();alertInput=nil;alertProcess=nil;eventPolling?.cancel();eventPolling=nil;alertsEnabled=false;return}
        guard installed,alertProcess==nil,!rules.isEmpty else {return};saveRules();guard error==nil else{return}
        do {
            let process=Process();let input=Pipe();process.executableURL=binary;process.arguments=["alerts"];process.standardInput=input;process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
            process.terminationHandler={ [weak self] _ in Task { @MainActor [weak self] in guard self?.alertProcess === process else {return};self?.alertsEnabled=false;self?.alertProcess=nil;self?.error="Наблюдение правил остановлено." }}
            try process.run();alertProcess=process;alertInput=input;alertsEnabled=true;alertsSince=Date();UserDefaults.standard.set(true,forKey:"orium.monitor.alertsEnabled")
            eventPolling=Task { [weak self] in while !Task.isCancelled {await self?.loadEvents(notify:true);try? await Task.sleep(for:.seconds(30))}}
        } catch {self.error="Не удалось включить наблюдение правил."}
    }
    func requestNotifications() async {
        do {let allowed=try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]);if !allowed {error="Уведомления не разрешены. События остаются в Time Capsule."}}
        catch {self.error="Не удалось запросить разрешение уведомлений."}
    }
    private func query(_ arguments:[String],limit:Int=32768) async throws -> Data {
        try await monitorQuery(binary:binary,arguments:arguments,limit:limit)
    }
    func loadEvents(notify:Bool=false) async {
        let source=epoch
        do {
            let values=try JSONDecoder().decode([MonitorEvent].self,from:await query(["events"]))
            guard values.count<=128 else {throw CocoaError(.fileReadCorruptFile)}
            guard source==epoch,!Task.isCancelled,!notify || alertsEnabled else{return}
            events=values;eventsError=nil
            if notify {
                let fresh=values.filter{$0.date>=alertsSince && !notified.contains($0.id)}
                for event in fresh {
                    notified.insert(event.id)
                    let content=UNMutableNotificationContent();content.title="ORIUM · \(event.state == "recovered" ? "Восстановление" : "Оповещение")";content.body="\(event.metric): \(event.value)";content.sound = .default
                    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:event.id,content:content,trigger:nil))
                }
                if !fresh.isEmpty {APNsProvider.shared.notify()}
                if notified.count>128 {notified=Set(values.map(\.id))}
            }
        } catch {if source==epoch,!Task.isCancelled {eventsError="Не удалось загрузить события правил. Проверьте компонент мониторинга."}}
    }
    func loadSeries(_ key:String,_ range:String) async {
        guard !numericSeriesBusy,["hour","day","week","month"].contains(range) else{return};numericSeriesBusy=true;defer {numericSeriesBusy=false};numericSeriesKey=key;numericSeriesRange=range;numericSeries=[]
        do {let values=try JSONDecoder().decode([NumericSeriesPoint].self,from:await query(["series-"+range,key]));guard values.count<=128,values.allSatisfy(\.valid) else {throw CocoaError(.fileReadCorruptFile)};numericSeries=values}
        catch {self.error="Не удалось загрузить показатель истории."}
    }
    func terminateProcess(_ process:NativeProcess) async {
        guard !processBusy,let inventory=nativeProcesses,abs(Date().timeIntervalSince(inventory.date))<60,inventory.protected_pids?.contains(process.pid) != true,inventory.processes.contains(where:{$0.id==process.id}) else {controlMessage="Подтверждение устарело; обновите список.";return};processBusy=true;defer {processBusy=false}
        do {let result=try JSONSerialization.jsonObject(with:await query(["terminate",String(process.pid),String(process.start_time_us)])) as? [String:Any];controlMessage=result?["success"] as? Bool == true ? "SIGTERM отправлен подтверждённому экземпляру процесса." : "Действие отклонено политикой или macOS. Привилегии не повышались."}
        catch {controlMessage="Не удалось запросить завершение процесса."}
    }
    func setSampleMode(_ mode:String) {
        guard ["live","home","emergency"].contains(mode),let writer=viewerInput?.fileHandleForWriting else{return}
        do {var data=try JSONSerialization.data(withJSONObject:["version":1,"mode":mode,"delta":false]);data.append(10);try writer.write(contentsOf:data)}catch{self.error="Не удалось изменить подписку."}
    }
    func observe(_ enabled: Bool) {
        stopViewer()
        guard enabled, installed else { return }
        do {
            let process = Process(); process.executableURL = binary; process.arguments = ["stream"]
            let output = Pipe(); let input = Pipe(); viewerInput = input
            process.standardOutput = output; process.standardInput = input; process.standardError = FileHandle.nullDevice
            let parser = MetricLineParser(); let current = epoch
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty {handle.readabilityHandler = nil;return}
                if let point = parser.feed(data) {Task { @MainActor [weak self] in
                    guard let self, self.epoch == current else { return }
                    self.error = nil; self.samples.append(point)
                    if self.samples.count > 120 {self.samples.removeFirst(self.samples.count-120)}
                }}
            }
            process.terminationHandler = { [weak self] _ in Task { @MainActor [weak self] in
                guard let self, self.epoch == current else {return}; self.viewer = nil; self.error = "Сбор показателей остановлен. Последние данные сохранены на экране."
            }}
            try process.run(); viewer = process
        } catch { self.error = "Не удалось запустить нативный сборщик." }
    }
    func stopViewer() {
        epoch = UUID(); try? viewerInput?.fileHandleForWriting.close(); viewerInput = nil
        viewer = nil
    }
    func setRecording(_ enabled: Bool) {
        UserDefaults.standard.set(enabled,forKey:"orium.monitor.historyEnabled")
        if !enabled {try? recorderInput?.fileHandleForWriting.close();recorderInput = nil;recorder = nil;recording = false;return}
        guard recorder == nil, installed else {return}
        do {
            let process = Process(); process.executableURL = binary;process.arguments = ["record"]
            let input = Pipe();process.standardInput = input;process.standardOutput = FileHandle.nullDevice;process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] _ in Task { @MainActor [weak self] in
                guard self?.recorder === process else {return};self?.recording = false; self?.recorder = nil;self?.error = "Запись истории остановлена. Проверьте доступность хранилища."
            }}
            try process.run();recorder = process;recorderInput = input;recording = true
        } catch {self.error = "Не удалось включить запись истории.";recording = false}
    }
    func export(_ format: String) async {
        guard ["history","csv","metrics-json","metrics-csv"].contains(format), installed else {return}
        let panel = NSSavePanel();panel.allowedContentTypes = [format.hasSuffix("csv") ? .commaSeparatedText : .json];panel.nameFieldStringValue = "ORIUM-monitor.\(format.hasSuffix("csv") ? "csv" : "json")"
        guard panel.runModal() == .OK, let url = panel.url else {return}
        let binary = self.binary
        do {
            let data = try await Task.detached { () throws -> Data in
                let process = Process();let output = Pipe();process.executableURL = binary;process.arguments = [format];process.standardOutput = output;process.standardError = FileHandle.nullDevice
                try process.run()
                // CLI query is bounded to 5000 rows; never load the SQLite file.
                let data = try output.fileHandleForReading.readToEnd() ?? Data();process.waitUntilExit()
                guard process.terminationStatus == 0, data.count <= 2*1024*1024 else {throw CocoaError(.fileReadCorruptFile)}
                return data
            }.value
            try data.write(to:url,options:.atomic)
        } catch {self.error = "Не удалось экспортировать историю."}
    }
    func loadHistory(_ range: String) async {
        guard installed, !historyBusy, ["hour","day","week","month"].contains(range) else {return}
        historyBusy = true;defer {historyBusy = false};let binary = self.binary
        do {
            let data = try await Task.detached { () throws -> Data in
                let process = Process();let pipe = Pipe();process.executableURL = binary;process.arguments = ["history-"+range];process.standardOutput = pipe;process.standardError = FileHandle.nullDevice
                try process.run();let data = try pipe.fileHandleForReading.readToEnd() ?? Data();process.waitUntilExit()
                guard process.terminationStatus == 0,data.count <= 32768 else {throw CocoaError(.fileReadCorruptFile)};return data
            }.value
            let points = try JSONDecoder().decode([SystemHistoryPoint].self,from:data)
            guard points.count <= 128 else {throw CocoaError(.fileReadCorruptFile)};history = points
        } catch {self.error = "Не удалось прочитать диапазон истории."}
    }
    func clear() async {
        guard installed else {return}
        let resume = recording
        let previous = recorder
        setRecording(false)
        do {
            if let previous {
                try await Task.detached {
                    let deadline = Date().addingTimeInterval(4)
                    while previous.isRunning && Date() < deadline {try await Task.sleep(for:.milliseconds(50))}
                    guard !previous.isRunning else {throw CocoaError(.fileWriteUnknown)}
                }.value
            }
            let binary = self.binary
            try await Task.detached {
                let process = Process();process.executableURL = binary;process.arguments = ["clear"];process.standardOutput = FileHandle.nullDevice;process.standardError = FileHandle.nullDevice
                try process.run();process.waitUntilExit();guard process.terminationStatus == 0 else {throw CocoaError(.fileWriteUnknown)}
            }.value
            history = [];numericSeries=[];events=[]
        } catch {self.error = "Не удалось очистить историю. Запись остановлена.";return}
        if resume {setRecording(true)}
    }

}
private final class MetricLineParser: @unchecked Sendable {
    private let lock = NSLock();private var line = Data();private var dropping = false
    func feed(_ data: Data) -> SystemMetrics? {
        lock.lock();defer {lock.unlock()};var result: SystemMetrics?
        for byte in data {
            if byte == 10 {
                if !dropping, let value = try? JSONDecoder().decode(SystemMetrics.self,from:line),value.version == 1 {result = value}
                line.removeAll(keepingCapacity:true);dropping = false
            } else if !dropping {if line.count < 32768 {line.append(byte)}else{line.removeAll(keepingCapacity:true);dropping = true}}
        }
        return result
    }
}
struct HostMonitorView: View {
    @ObservedObject var monitor: HostMonitor
    @State private var confirmClear = false
    @State private var historyRange = "hour"
    @State private var sampleMode="live"
    @State private var selectedProcess:NativeProcess?
    @State private var confirmTerminate=false
    @State private var showMemoryCleanup=false
    @State private var cleanupConsent=UUID()
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            if !monitor.installed {Text("Сборщик устанавливается в личный каталог ORIUM. Системные службы и настройки не изменяются.");Button("Установить компонент мониторинга") {monitor.install();monitor.observe(true)}}
            else {
                Picker("Обновление",selection:$sampleMode){Text("Live 2 с").tag("live");Text("Экономия 8 с").tag("home");Text("Emergency 60 с").tag("emergency")}.pickerStyle(.segmented).onChange(of:sampleMode){mode in monitor.setSampleMode(mode)}
                SystemMetricsPanel(samples:monitor.samples,live:monitor.error == nil && (monitor.samples.last.map{Date().timeIntervalSince($0.date)<(sampleMode == "emergency" ? 75 : 20)} ?? false),onMemoryCleanup:{cleanupConsent=UUID();showMemoryCleanup=true})
                Divider()
                Text("Процессы аккаунта").font(.headline)
                Button(monitor.processBusy ? "Получение…" : "Загрузить нативные процессы"){Task {await monitor.loadProcesses()}}.disabled(monitor.processBusy)
                NativeProcessesPanel(inventory:monitor.nativeProcesses,connected:true,onTerminate:{process in selectedProcess=process;confirmTerminate=true},onPage:{after in Task{await monitor.loadProcesses(after:after)}})
                if let message=monitor.controlMessage {Text(message).font(.caption)}
                Divider()
                MonitorRulesEditor(rules:$monitor.rules)
                Button("Сохранить правила"){monitor.saveRules()}
                Toggle("Наблюдать правила на Mac",isOn:Binding(get:{monitor.alertsEnabled},set:{monitor.setAlerts($0)})).disabled(monitor.rules.isEmpty)
                Button("Разрешить системные уведомления ORIUM"){Task {await monitor.requestNotifications()}}
                APNsProviderPanel()
                Text("Удалённые APNs на Personal Team недоступны. События собираются на Mac без iPhone; постоянная фоновая работа iOS не гарантируется.").font(.caption).foregroundStyle(.secondary)
                Button("Обновить Time Capsule"){Task {await monitor.loadEvents()}}
                if let error=monitor.eventsError {Text(error).font(.caption).foregroundStyle(.orange)}
                MonitorEventList(events:monitor.events)
                Divider()
                MetricSeriesPanel(choices:MetricChoice.choices(monitor.samples.last),points:monitor.numericSeries,displayedKey:monitor.numericSeriesKey,displayedRange:monitor.numericSeriesRange,busy:monitor.numericSeriesBusy,onLoad:{key,range in Task {await monitor.loadSeries(key,range)}})
                Divider()
                Toggle("Сохранять историю на Mac",isOn:Binding(get:{monitor.recording},set:{monitor.setRecording($0)}))
                Text("Выключено по умолчанию. Единый Rust-сборщик для Host и SSH; история раз в 30 секунд, транзакция до 4 точек. Работает, пока запущен ORIUM Host, независимо от iPhone. Хранение до 30 дней, лимит 64 MiB. Сбор прекращается при выходе из приложения.").font(.caption).foregroundStyle(.secondary)
                Picker("Диапазон истории",selection:$historyRange){Text("Час").tag("hour");Text("Сутки").tag("day");Text("7 дней").tag("week");Text("30 дней").tag("month")}.pickerStyle(.segmented)
                Button(monitor.historyBusy ? "Загрузка…" : "Загрузить историю"){Task {await monitor.loadHistory(historyRange)}}.disabled(monitor.historyBusy)
                SystemHistoryChart(points:monitor.history)
                HStack {Button("Экспорт JSON") {Task {await monitor.export("history")}};Button("Экспорт CSV") {Task {await monitor.export("csv")}}}
                HStack {Button("Все ряды JSON (до5000)"){Task {await monitor.export("metrics-json")}};Button("Все ряды CSV (до5000)"){Task {await monitor.export("metrics-csv")}}}
                Button("Очистить историю",role:.destructive){confirmClear = true}
                Button("Обновить компонент") {monitor.install();monitor.observe(true)}
            }
            if let error = monitor.error {Text(error).foregroundStyle(.orange)}
        }.onAppear {monitor.observe(true)}.onDisappear {monitor.observe(false)}
        .sheet(isPresented:$showMemoryCleanup) {
            MemoryRecoveryPanel(inventory:monitor.nativeProcesses,connected:monitor.installed,busy:monitor.processBusy,
                consent:cleanupConsent,message:monitor.controlMessage,
                onRefresh:{cleanupConsent=UUID();Task{await monitor.loadMemoryProcesses()}},
                onTerminate:{process,consent in guard consent==cleanupConsent else{return};Task{await monitor.terminateProcess(process)}})
                .frame(minWidth:520,minHeight:520).task {await monitor.loadMemoryProcesses()}
        }
        .confirmationDialog("Отправить SIGTERM \(selectedProcess?.name ?? "") (PID \(selectedProcess?.pid ?? 0))? Несохранённые данные могут быть потеряны.",isPresented:$confirmTerminate,titleVisibility:.visible){Button("Завершить процесс",role:.destructive){if let process=selectedProcess {Task {await monitor.terminateProcess(process)}}}}
        .confirmationDialog("Удалить сохранённую историю мониторинга и события правил?",isPresented:$confirmClear){Button("Удалить историю",role:.destructive){Task {await monitor.clear()}}}
    }
}
