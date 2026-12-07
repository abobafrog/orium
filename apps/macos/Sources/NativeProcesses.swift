import SwiftUI

struct NativeProcessInventory: Decodable {
    let version: Int
    let timestamp_ms: UInt64
    let observed_processes: UInt32
    let truncated: Bool
    let processes: [NativeProcess]
    let after_pid: UInt32?
    let next_pid: UInt32?
    var date: Date {Date(timeIntervalSince1970:Double(timestamp_ms)/1000)}
}
struct NativeProcess: Decodable, Identifiable {
    let pid: UInt32
    let name: String
    let start_time_us: UInt64
    let cpu_percent: Double?
    let rss_bytes: UInt64
    let threads: UInt32?
    let uptime_seconds: UInt64?
    let state: String
    var id: String {"\(pid):\(start_time_us)"}
}
struct NativeProcessesPanel: View {
    let inventory: NativeProcessInventory?
    let connected: Bool
    var onTerminate: ((NativeProcess)->Void)? = nil
    var onPage: ((UInt32) -> Void)? = nil
    @State private var search = ""
    @State private var sort = "cpu"
    @State private var state = "all"
    private var rows: [NativeProcess] {
        (inventory?.processes ?? []).filter {p in
            (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) || String(p.pid).contains(search)) && (state == "all" || p.state == state)
        }.sorted {a,b in
            switch sort {case "rss":return a.rss_bytes > b.rss_bytes;case "name":return a.name.localizedStandardCompare(b.name) == .orderedAscending;case "pid":return a.pid < b.pid;default:return (a.cpu_percent ?? -1) > (b.cpu_percent ?? -1)}
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            TextField("PID или имя",text:$search).textFieldStyle(.roundedBorder)
            HStack {
                Picker("Сортировка",selection:$sort) {Text("CPU").tag("cpu");Text("RSS").tag("rss");Text("Имя").tag("name");Text("PID").tag("pid")}
                Picker("Состояние",selection:$state) {Text("Все").tag("all");Text("Running").tag("running");Text("Sleeping").tag("sleeping");Text("Stopped").tag("stopped")}
            }
            if let inventory {
                Text("Замер: \(inventory.date.formatted(date:.omitted,time:.standard)) · наблюдалось \(inventory.observed_processes) процессов аккаунта\(inventory.truncated ? "; результат ограничен" : "")").font(.caption).foregroundStyle(.secondary)
                if !connected {Text("Сохранённый снимок, соединения нет.").font(.caption).foregroundStyle(.orange)}
                ForEach(rows) {p in
                    VStack(alignment:.leading,spacing:5) {
                        HStack {Text(p.name.isEmpty ? "Без имени" : p.name).font(.subheadline.weight(.semibold)).lineLimit(1);Spacer();Text("PID \(p.pid)").font(.caption.monospaced())}
                        HStack {
                            if let cpu = p.cpu_percent {Text("CPU \(cpu,specifier:"%.1f")%")}
                            else {Text("CPU —")}
                            Spacer();Text("RSS \(ByteCountFormatter.string(fromByteCount:Int64(clamping:p.rss_bytes),countStyle:.binary))")
                        }.font(.caption.monospaced())
                        HStack {Text(p.state);if let threads = p.threads {Text("· \(threads) потоков")};if let seconds = p.uptime_seconds {Text("· \(seconds/60) мин")}}.font(.caption2).foregroundStyle(.secondary)
                        if let onTerminate {Button("Завершить (SIGTERM)",role:.destructive){onTerminate(p)}.disabled(!connected)}
                    }.padding(12).background(.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:12))
                }
                if let onPage {
                    HStack {
                        if (inventory.after_pid ?? 0)>0 {Button("В начало"){onPage(0)}.disabled(!connected)}
                        if let next=inventory.next_pid {Button("Следующая страница"){onPage(next)}.disabled(!connected)}
                    }
                }
                if rows.isEmpty {Text("Совпадений нет").foregroundStyle(.secondary)}
            }
            Text("Публичный libproc, только ваш аккаунт. Новый список: страницы по 50 PID; сортировка и поиск внутри страницы, состав процессов меняется между запросами. Старый снимок: top80. CPU: 100% = одно полностью занятое ядро; RSS не равен Physical Footprint. PID и время рождения различают повторное использование PID. Аргументы и environment не собираются. Снимок хранится только в памяти.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
