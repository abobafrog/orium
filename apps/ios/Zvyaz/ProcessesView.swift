import SwiftUI

struct ProcessesView: View {
    @ObservedObject var model: ConnectionModel
    @State private var selectedProcess:NativeProcess?
    @State private var consent=UUID()
    @State private var confirmTermination=false
    @State private var query = ""
    @State private var sort="cpu"
    private var filtered: String {
        guard !query.isEmpty else { return model.processText }
        return model.processText.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }
    private var rows:[RemoteProcessDisplay] {RemoteProcessDisplay.parse(filtered).sorted {a,b in switch sort {case "memory":return a.rss>b.rss;case "pid":return (UInt32(a.pid) ?? 0)<(UInt32(b.pid) ?? 0);default:return a.cpuValue>b.cpuValue}}}
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.hasNativeMacTools {
                Button(model.nativeProcessBusy ? L("Receiving…") : L("Native Process List")) {model.inspectNativeProcesses()}.buttonStyle(.borderedProminent) .accessibilityIdentifier("processes.native.refresh").disabled(!model.connected || model.nativeProcessBusy)
                if let error = model.nativeProcessError {Text(error).foregroundStyle(.orange)}
                NativeProcessesPanel(inventory:model.nativeProcesses,connected:model.connected,onTerminate:{process in selectedProcess=process;consent=model.processConsentEpoch;confirmTermination=true},onPage:{after in model.inspectNativeProcesses(after:after)})
                if let message=model.processControlMessage {Text(message).font(.caption).foregroundStyle(.secondary)}
                Divider()
                }else{Text(L("Read Only")).font(.caption).foregroundStyle(ZColor.muted)}
                Text(L("ps Diagnostics")).font(.headline)
                Button(model.monitorBusy ? L("Receiving…") : L("Refresh Processes")) { model.inspectProcesses() }.buttonStyle(.borderedProminent)
                    .disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil).accessibilityIdentifier("processes.refresh")
                if let date = model.processDate { Text(L("Last response: %@", "\(date.formatted(date: .omitted, time: .standard))")).font(.caption) }
                if !model.connected { Text(L("Not connected")) }
                TextField(L("PID or process name"), text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                Picker(L("Sort Snapshot"),selection:$sort){Text("CPU").tag("cpu");Text(L("Memory")).tag("memory");Text("PID").tag("pid")}.pickerStyle(.segmented)
                if !rows.isEmpty {
                    LazyVStack(spacing:10){ForEach(rows){row in
                        HStack(spacing:13){Image(systemName:"app.dashed").foregroundStyle(ZColor.accent).frame(width:38,height:38).background(ZColor.accent.opacity(0.08),in:RoundedRectangle(cornerRadius:12));VStack(alignment:.leading,spacing:4){Text(row.name).font(.subheadline.weight(.semibold)).lineLimit(2);Text("PID \(row.pid)").font(.caption.monospaced()).foregroundStyle(ZColor.muted)};Spacer(minLength:4);VStack(alignment:.trailing,spacing:4){Text(row.cpu+"% CPU").font(.subheadline.monospacedDigit()).foregroundStyle(ZColor.accent);Text(row.memory).font(.caption).foregroundStyle(ZColor.muted)}}.modifier(ZPanel())
                    }}
                }else if !model.processText.isEmpty {Text(L("No matching processes in this snapshot")).foregroundStyle(ZColor.muted)}
                if !model.processText.isEmpty {DisclosureGroup(L("Diagnostic Text")){ScrollView(.horizontal){Text(model.processText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}}}
            }.padding(20)
        }.navigationTitle(L("Processes")).navigationBarTitleDisplayMode(.inline).background(ZColor.canvas)
        .confirmationDialog(L("Send SIGTERM to %@ (PID %@)? You may lose unsaved changes.", "\(selectedProcess?.name ?? "")", "\(selectedProcess?.pid ?? 0)"),isPresented:$confirmTermination,titleVisibility:.visible){Button(L("End Process"),role:.destructive){if let process=selectedProcess {model.terminateProcess(process,consent:consent)}}}
    }
}


private struct RemoteProcessDisplay:Identifiable {
    var id:String {pid}
    let pid:String
    let cpu:String
    let cpuValue:Double
    let rss:UInt64
    let memory:String
    let name:String
    static func parse(_ text:String)->[Self] {
        Array(text.split(separator:"\n").compactMap {line in
            let fields=line.split(maxSplits:3,omittingEmptySubsequences:true,whereSeparator:{$0.isWhitespace})
            guard fields.count==4,UInt32(fields[0]) != nil,let cpu=Double(fields[1]),cpu.isFinite,cpu>=0,let rss=UInt64(fields[2]),rss<=UInt64(Int64.max)/1024 else{return nil}
            return Self(pid:String(fields[0]),cpu:String(format:"%.1f",cpu),cpuValue:cpu,rss:rss,memory:ByteCountFormatter.string(fromByteCount:Int64(rss*1024),countStyle:.binary),name:String(fields[3]))
        }.prefix(40))
    }
}
