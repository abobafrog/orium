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
                ZHero(eyebrow:"SYSTEM ACTIVITY",title:"Процессы",detail:model.displayName+" · CPU и память",symbol:"cpu",color:.purple)
                if model.hasNativeMacTools {
                Button(model.nativeProcessBusy ? "Получение…" : "Нативный список процессов") {model.inspectNativeProcesses()}.buttonStyle(.borderedProminent) .accessibilityIdentifier("processes.native.refresh").disabled(!model.connected || model.nativeProcessBusy)
                if let error = model.nativeProcessError {Text(error).foregroundStyle(.orange)}
                NativeProcessesPanel(inventory:model.nativeProcesses,connected:model.connected,onTerminate:{process in selectedProcess=process;consent=model.processConsentEpoch;confirmTermination=true},onPage:{after in model.inspectNativeProcesses(after:after)})
                if let message=model.processControlMessage {Text(message).font(.caption).foregroundStyle(.secondary)}
                Divider()
                }else{Text("Список Linux — только чтение. Нативное управление процессами пока недоступно.").font(.caption).foregroundStyle(ZColor.muted)}
                Text("Диагностический ps").font(.headline)
                Text("До 40 процессов вашего аккаунта по CPU. Снимок по запросу, без аргументов команд и переменных окружения.").foregroundStyle(ZColor.muted)
                Button(model.monitorBusy ? "Получение…" : "Обновить процессы") { model.inspectProcesses() }.buttonStyle(.borderedProminent)
                    .disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil).accessibilityIdentifier("processes.refresh")
                Text("PID — идентификатор. %CPU — оценка ps. RSS — резидентная память в КиБ. Этот диагностический текст не управляет процессами; нужен свободный SSH-канал.").font(.caption)
                if let date = model.processDate { Text("Последний ответ: \(date.formatted(date: .omitted, time: .standard))").font(.caption) }
                if !model.connected { Text("Подключитесь к компьютеру. Предыдущий снимок может устареть.") }
                TextField("PID или имя процесса", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                Picker("Сортировка снимка",selection:$sort){Text("CPU").tag("cpu");Text("Память").tag("memory");Text("PID").tag("pid")}.pickerStyle(.segmented)
                if !rows.isEmpty {
                    LazyVStack(spacing:10){ForEach(rows){row in
                        HStack(spacing:13){Image(systemName:"app.dashed").foregroundStyle(.purple).frame(width:38,height:38).background(Color.purple.opacity(0.08),in:RoundedRectangle(cornerRadius:12));VStack(alignment:.leading,spacing:4){Text(row.name).font(.subheadline.weight(.semibold)).lineLimit(2);Text("PID \(row.pid)").font(.caption.monospaced()).foregroundStyle(ZColor.muted)};Spacer(minLength:4);VStack(alignment:.trailing,spacing:4){Text(row.cpu+"% CPU").font(.subheadline.monospacedDigit()).foregroundStyle(.purple);Text(row.memory).font(.caption).foregroundStyle(ZColor.muted)}}.modifier(ZPanel())
                    }}
                }else if !model.processText.isEmpty {Text("Нет совпадений среди полученных процессов").foregroundStyle(ZColor.muted)}
                if !model.processText.isEmpty {DisclosureGroup("Диагностический текст"){ScrollView(.horizontal){Text(model.processText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}}}
            }.padding(20)
        }.navigationTitle("Процессы").navigationBarTitleDisplayMode(.inline).background(ZColor.canvas)
        .confirmationDialog("Отправить SIGTERM \(selectedProcess?.name ?? "") (PID \(selectedProcess?.pid ?? 0))? Несохранённые данные процесса могут быть потеряны.",isPresented:$confirmTermination,titleVisibility:.visible){Button("Завершить процесс",role:.destructive){if let process=selectedProcess {model.terminateProcess(process,consent:consent)}}}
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
