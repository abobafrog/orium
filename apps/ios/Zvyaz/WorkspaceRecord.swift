import Foundation

struct WorkspaceRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var terminal: String
    var port: UInt16?
    var note: String
    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 64 &&
        !terminal.isEmpty && terminal.utf8.count <= 48 && !terminal.hasPrefix("-") &&
        terminal.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 } &&
        port != 0 && note.utf8.count <= 4096
    }
}
struct WorkspaceArchive: Codable {
    var version = 1
    let route: String
    let host: String
    let user: String
    var records: [WorkspaceRecord]
    var valid: Bool { version == 1 && records.count <= 8 && records.allSatisfy(\.valid) && Set(records.map(\.id)).count == records.count }
    func matches(_ profile: ClientProfile) -> Bool { route == profile.relay.route && host == profile.host_fingerprint && user == profile.username }
}
