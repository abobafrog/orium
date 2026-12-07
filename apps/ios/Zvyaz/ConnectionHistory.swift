import Foundation

struct ConnectionRecord: Codable, Identifiable {
    var id = UUID()
    let time: Date
    let state: String
    static let allowed = ["connecting", "connected", "reconnecting", "waiting_network", "disconnected"]
    var title: String {
        switch state { case "connecting": "Начато подключение"; case "connected": "SSH подключён"; case "reconnecting": "Восстановление соединения"; case "waiting_network": "Ожидание сети"; default: "Отключено" }
    }
}
struct ConnectionHistory: Codable {
    var records: [ConnectionRecord] = []
    var days = 7
    mutating func prune(now: Date = Date()) {
        if ![1,7,30].contains(days) { days = 7 }
        records = Array(records.filter { ConnectionRecord.allowed.contains($0.state) && $0.time <= now && $0.time >= now.addingTimeInterval(-Double(days) * 86400) }.suffix(128))
    }
    mutating func append(_ state: String, now: Date = Date()) {
        prune(now: now)
        guard ConnectionRecord.allowed.contains(state), records.last?.state != state else { return }
        records.append(ConnectionRecord(time: now, state: state)); prune(now: now)
    }
}
