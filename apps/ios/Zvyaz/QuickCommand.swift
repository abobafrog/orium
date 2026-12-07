import Foundation

struct QuickCommand: Codable, Identifiable {
    var id = UUID()
    var title: String
    var command: String
    var directory: String
    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 64 &&
        !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && command.utf8.count <= 2048 &&
        command.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 } &&
        directory.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 } && directory.utf8.count <= 512 &&
        (directory.isEmpty || directory.hasPrefix("/"))
    }
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    var input: String { (directory.isEmpty ? "" : "cd -- \(Self.quote(directory)) && ") + command + "\n" }
}
struct QuickCommandArchive: Codable {
    var version = 1
    let route: String
    let host: String
    let user: String
    var records: [QuickCommand]
    var valid: Bool { version == 1 && records.count <= 8 && records.allSatisfy(\.valid) && Set(records.map(\.id)).count == records.count }
    func matches(_ profile: ClientProfile) -> Bool { route == profile.relay.route && host == profile.host_fingerprint && user == profile.username }
}
