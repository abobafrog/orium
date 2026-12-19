import Foundation
import Combine

@MainActor final class HistoryStore: ObservableObject {
    @Published private(set) var history = ConnectionHistory()
    @Published private(set) var storageError: String?
    private let key:String
    init(scope:UUID?=nil) {
        key=scope.map{"device.\($0.uuidString.lowercased()).connection.history.v1"} ?? "connection.history.v1"
        if let data = UserDefaults.standard.data(forKey: key) {
            if data.count <= 65536, let value = try? JSONDecoder().decode(ConnectionHistory.self, from: data) { history = value }
            else { storageError = L("Saved history is damaged or exceeds the size limit.") }
        }
        history.prune()
    }
    func record(_ state: String) { guard ConnectionRecord.allowed.contains(state), history.records.last?.state != state else { return }; history.append(state); save() }
    func retention(_ days: Int) { history.days = days; history.prune(); save() }
    func prune() {
        var retained = history
        retained.prune()
        guard retained.records.count != history.records.count || retained.days != history.days else { return }
        history = retained
        save()
    }
    func clear() { history.records = []; UserDefaults.standard.removeObject(forKey: key); storageError = nil }
    private func save() {
        guard let data = try? JSONEncoder().encode(history), data.count <= 65536 else { storageError = L("Couldn’t save recent history."); return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
