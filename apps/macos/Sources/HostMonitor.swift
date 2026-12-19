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
        } catch { self.error = L("Couldn’t install the monitoring helper in your home folder.") }
    }
    private func startHub() {
        guard hub == nil else {return}
        do {
            let process = Process();let input = Pipe();process.executableURL = binary;process.arguments = ["serve"];process.standardInput = input;process.standardOutput = FileHandle.nullDevice;process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] _ in Task { @MainActor [weak self] in
                guard self?.hub === process else {return};self?.hub = nil;self?.error = L("Shared collector stopped. Update the monitoring helper.")
            }}
            try process.run();hub = process;hubInput = input
        } catch {self.error = L("Couldn’t start the shared collector.")}
    }
    func loadProcesses(after:UInt32=0) async {
        guard installed, !processBusy else {return};processBusy = true;defer {processBusy = false}
        do {
            let data = try await query(["processes-page",String(after)])
            let inventory = try JSONDecoder().decode(NativeProcessInventory.self,from:data)
            guard inventory.version == 1, inventory.processes.count <= 128 else {throw CocoaError(.fileReadCorruptFile)};nativeProcesses = inventory
        } catch {self.error = L("Couldn’t retrieve native process data.")}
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
        } catch { controlMessage = L("Couldn’t load memory usage by process. Update the monitoring helper.") }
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
        } catch {self.error=L("Couldn’t save rules in your home folder.")}
    }
    func setAlerts(_ enabled:Bool) {
        if !enabled {APNsProvider.shared.cancelPendingDelivery();UserDefaults.standard.set(false,forKey:"orium.monitor.alertsEnabled");try? alertInput?.fileHandleForWriting.close();alertInput=nil;alertProcess=nil;eventPolling?.cancel();eventPolling=nil;alertsEnabled=false;return}
        guard installed,alertProcess==nil,!rules.isEmpty else {return};saveRules();guard error==nil else{return}
        do {
            let process=Process();let input=Pipe();process.executableURL=binary;process.arguments=["alerts"];process.standardInput=input;process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
            process.terminationHandler={ [weak self] _ in Task { @MainActor [weak self] in guard self?.alertProcess === process else {return};self?.alertsEnabled=false;self?.alertProcess=nil;self?.error=L("Rule monitoring stopped.") }}
            try process.run();alertProcess=process;alertInput=input;alertsEnabled=true;alertsSince=Date();UserDefaults.standard.set(true,forKey:"orium.monitor.alertsEnabled")
            eventPolling=Task { [weak self] in while !Task.isCancelled {await self?.loadEvents(notify:true);try? await Task.sleep(for:.seconds(30))}}
        } catch {self.error=L("Couldn’t start rule monitoring.")}
    }
    func requestNotifications() async {
        do {let allowed=try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]);if !allowed {error=L("Notifications aren’t allowed. Events remain in Time Capsule.")}}
        catch {self.error=L("Couldn’t request notification permission.")}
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
                    let content=UNMutableNotificationContent();content.title="ORIUM · \(event.state == "recovered" ? L("Recovery") : L("Alert"))";content.body="\(event.metric): \(event.value)";content.sound = .default
                    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:event.id,content:content,trigger:nil))
                }
                if !fresh.isEmpty {APNsProvider.shared.notify()}
                if notified.count>128 {notified=Set(values.map(\.id))}
            }
        } catch {if source==epoch,!Task.isCancelled {eventsError=L("Couldn’t load rule events. Check the monitoring helper.")}}
    }
    func loadSeries(_ key:String,_ range:String) async {
        guard !numericSeriesBusy,["hour","day","week","month"].contains(range) else{return};numericSeriesBusy=true;defer {numericSeriesBusy=false};numericSeriesKey=key;numericSeriesRange=range;numericSeries=[]
        do {let values=try JSONDecoder().decode([NumericSeriesPoint].self,from:await query(["series-"+range,key]));guard values.count<=128,values.allSatisfy(\.valid) else {throw CocoaError(.fileReadCorruptFile)};numericSeries=values}
        catch {self.error=L("Couldn’t load historical metrics.")}
    }
    func terminateProcess(_ process:NativeProcess) async {
        guard !processBusy,let inventory=nativeProcesses,abs(Date().timeIntervalSince(inventory.date))<60,inventory.protected_pids?.contains(process.pid) != true,inventory.processes.contains(where:{$0.id==process.id}) else {controlMessage=L("Confirmation expired. Refresh the list.");return};processBusy=true;defer {processBusy=false}
        do {let result=try JSONSerialization.jsonObject(with:await query(["terminate",String(process.pid),String(process.start_time_us)])) as? [String:Any];controlMessage=result?["success"] as? Bool == true ? L("Sent SIGTERM to the verified process instance.") : L("Policy or macOS denied the request. No privileges were elevated.")}
        catch {controlMessage=L("Couldn’t request process termination.")}
    }
    func setSampleMode(_ mode:String) {
        guard ["live","home","emergency"].contains(mode),let writer=viewerInput?.fileHandleForWriting else{return}
        do {var data=try JSONSerialization.data(withJSONObject:["version":1,"mode":mode,"delta":false]);data.append(10);try writer.write(contentsOf:data)}catch{self.error=L("Couldn’t update the subscription.")}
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
                guard let self, self.epoch == current else {return}; self.viewer = nil; self.error = L("Collection stopped. The latest data remains on screen.")
            }}
            try process.run(); viewer = process
        } catch { self.error = L("Couldn’t start the native collector.") }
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
                guard self?.recorder === process else {return};self?.recording = false; self?.recorder = nil;self?.error = L("History recording stopped. Check storage access.")
            }}
            try process.run();recorder = process;recorderInput = input;recording = true
        } catch {self.error = L("Couldn’t enable history recording.");recording = false}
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
        } catch {self.error = L("Couldn’t export history.")}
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
        } catch {self.error = L("Couldn’t read the selected history range.")}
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
        } catch {self.error = L("Couldn’t clear history. Recording stopped.");return}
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
            if !monitor.installed {Text(L("The collector is installed in your personal ORIUM folder. System services and settings are unchanged."));Button(L("Install Monitoring Helper")) {monitor.install();monitor.observe(true)}}
            else {
                Picker(L("Refresh (alternate)"),selection:$sampleMode){Text(L("Live · 2 sec")).tag("live");Text(L("Efficient · 8 sec")).tag("home");Text(L("Emergency · 60 sec")).tag("emergency")}.pickerStyle(.segmented).onChange(of:sampleMode){mode in monitor.setSampleMode(mode)}
                SystemMetricsPanel(samples:monitor.samples,live:monitor.error == nil && (monitor.samples.last.map{Date().timeIntervalSince($0.date)<(sampleMode == "emergency" ? 75 : 20)} ?? false),onMemoryCleanup:{cleanupConsent=UUID();showMemoryCleanup=true})
                Divider()
                Text(L("Account Processes")).font(.headline)
                Button(monitor.processBusy ? L("Receiving…") : L("Load Native Processes")){Task {await monitor.loadProcesses()}}.disabled(monitor.processBusy)
                NativeProcessesPanel(inventory:monitor.nativeProcesses,connected:true,onTerminate:{process in selectedProcess=process;confirmTerminate=true},onPage:{after in Task{await monitor.loadProcesses(after:after)}})
                if let message=monitor.controlMessage {Text(message).font(.caption)}
                Divider()
                MonitorRulesEditor(rules:$monitor.rules)
                Button(L("Save Rules")){monitor.saveRules()}
                Toggle(L("Monitor Rules on Mac"),isOn:Binding(get:{monitor.alertsEnabled},set:{monitor.setAlerts($0)})).disabled(monitor.rules.isEmpty)
                Button(L("Allow ORIUM System Notifications")){Task {await monitor.requestNotifications()}}
                APNsProviderPanel()
                Text(L("Personal Teams can’t use remote APNs notifications. Your Mac collects events without an iPhone. Continuous background operation on iOS isn’t guaranteed.")).font(.caption).foregroundStyle(.secondary)
                Button(L("Refresh Time Capsule")){Task {await monitor.loadEvents()}}
                if let error=monitor.eventsError {Text(error).font(.caption).foregroundStyle(.orange)}
                MonitorEventList(events:monitor.events)
                Divider()
                MetricSeriesPanel(choices:MetricChoice.choices(monitor.samples.last),points:monitor.numericSeries,displayedKey:monitor.numericSeriesKey,displayedRange:monitor.numericSeriesRange,busy:monitor.numericSeriesBusy,onLoad:{key,range in Task {await monitor.loadSeries(key,range)}})
                Divider()
                Toggle(L("Record History on Mac"),isOn:Binding(get:{monitor.recording},set:{monitor.setRecording($0)}))
                Text(L("Off by default. Host and SSH share one Rust collector. History is recorded every 30 seconds in batches of up to 4 samples while ORIUM Host is open, even without your iPhone. History is limited to 30 days and 64 MiB. Quitting stops collection.")).font(.caption).foregroundStyle(.secondary)
                Picker(L("History Range"),selection:$historyRange){Text(L("Hour")).tag("hour");Text(L("Day")).tag("day");Text(L("7 Days")).tag("week");Text(L("30 Days")).tag("month")}.pickerStyle(.segmented)
                Button(monitor.historyBusy ? L("Loading…") : L("Load History")){Task {await monitor.loadHistory(historyRange)}}.disabled(monitor.historyBusy)
                SystemHistoryChart(points:monitor.history)
                HStack {Button(L("Export JSON")) {Task {await monitor.export("history")}};Button(L("Export CSV")) {Task {await monitor.export("csv")}}}
                HStack {Button(L("All Series as JSON (up to 5,000)")){Task {await monitor.export("metrics-json")}};Button(L("All Series as CSV (up to 5,000)")){Task {await monitor.export("metrics-csv")}}}
                Button(L("Clear History"),role:.destructive){confirmClear = true}
                Button(L("Update Helper")) {monitor.install();monitor.observe(true)}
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
        .confirmationDialog(L("Send SIGTERM to %@ (PID %@)? Unsaved changes may be lost.", "\(selectedProcess?.name ?? "")", "\(selectedProcess?.pid ?? 0)"),isPresented:$confirmTerminate,titleVisibility:.visible){Button(L("End Process"),role:.destructive){if let process=selectedProcess {Task {await monitor.terminateProcess(process)}}}}
        .confirmationDialog(L("Delete Saved Monitoring History and Rule Events?"),isPresented:$confirmClear){Button(L("Delete History"),role:.destructive){Task {await monitor.clear()}}}
    }
}
