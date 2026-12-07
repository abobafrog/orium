import SwiftUI

struct NativeProcessInventory: Decodable {
    let version: Int
    let timestamp_ms: UInt64
    let observed_processes: UInt32
    let truncated: Bool
    let processes: [NativeProcess]
    let after_pid: UInt32?
    let next_pid: UInt32?
    let sort_order: String?
    let protected_pids: [UInt32]?
    var date: Date {Date(timeIntervalSince1970:Double(timestamp_ms)/1000)}
    var isMemoryReview: Bool {
        guard version == 1, sort_order == "rss", processes.count <= 50, let protected_pids,
              protected_pids.count <= 50, Set(protected_pids).count == protected_pids.count else { return false }
        let ids = Set(processes.map(\.pid))
        return ids.count == processes.count && Set(protected_pids).isSubset(of: ids)
            && zip(processes, processes.dropFirst()).allSatisfy { $0.rss_bytes >= $1.rss_bytes }
    }
    func permitsMemoryAction(_ process: NativeProcess, at now: Date) -> Bool {
        isMemoryReview && abs(now.timeIntervalSince(date)) < 60
            && processes.contains(where: { $0.id == process.id }) && protected_pids?.contains(process.pid) == false
    }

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


/// Review only: loading this view never signals a process.
struct MemoryRecoveryPanel: View {
    let inventory: NativeProcessInventory?
    let connected: Bool
    let busy: Bool
    let consent: UUID
    let message: String?
    let onRefresh: () -> Void
    let onTerminate: (NativeProcess, UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: NativeProcess?
    @State private var selectedConsent: UUID?
    @State private var confirm = false
    private var ranking: NativeProcessInventory? {
        guard let inventory, inventory.isMemoryReview else { return nil }
        return inventory
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Освободить память", systemImage: "memorychip").font(.title2.weight(.semibold))
                Spacer()
                Button("Готово") { dismiss() }
            }
            Text("Выберите ненужный процесс. Завершение может привести к потере несохранённых данных. Happ и компоненты подключения защищены.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(busy ? "Получение…" : "Обновить список", action: onRefresh).disabled(!connected || busy)
                if busy { ProgressView().controlSize(.small) }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            TimelineView(.periodic(from: .now, by: 5)) { context in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let ranking {
                            let age = context.date.timeIntervalSince(ranking.date)
                            let fresh = abs(age) < 60
                            Text("До 50 крупных процессов вашего аккаунта · \(ranking.date.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                            if !fresh { Text("Снимок устарел. Обновите список перед действием.").font(.caption).foregroundStyle(.orange) }
                            ForEach(ranking.processes) { process in
                                let protected = ranking.protected_pids?.contains(process.pid) != false
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(process.name.isEmpty ? "Без имени" : process.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text("PID \(process.pid) · RSS \(ByteCountFormatter.string(fromByteCount: Int64(clamping: process.rss_bytes), countStyle: .binary))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if protected { Image(systemName: "lock.shield").foregroundStyle(.secondary).accessibilityLabel("Защищённый процесс") }
                                    else {
                                        Button("Завершить", role: .destructive) { selected = process; selectedConsent = consent; confirm = true }
                                            .disabled(!connected || busy || !fresh)
                                    }
                                }.padding(12).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                            }
                            if ranking.processes.isEmpty { Text("Доступных процессов нет.") }
                        } else if !busy {
                            Text("Обновите список. Если компонент Host устарел, обновите его на Mac.").foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("RSS — резидентная память процесса: общие страницы могут учитываться несколько раз. Освобождённый объём не гарантируется. macOS сама управляет кэшами и сжатием памяти.").font(.caption2).foregroundStyle(.secondary)
        }.padding(20)
        .confirmationDialog("Завершить \(selected?.name ?? "процесс")? Несохранённые данные могут быть потеряны.", isPresented: $confirm, titleVisibility: .visible) {
            Button("Завершить процесс", role: .destructive) {
                guard let selected, let selectedConsent, selectedConsent == consent, connected, !busy,
                      let ranking, ranking.permitsMemoryAction(selected, at: Date()) else { return }
                onTerminate(selected, selectedConsent)
            }
            Button("Отмена", role: .cancel) { selected = nil; selectedConsent = nil }
        }
        .accessibilityIdentifier("memory.recovery")
    }
}
