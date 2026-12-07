import Foundation

/// Names/selection only. Never persists terminal output, keystrokes or epochs.
struct TerminalDefinition: Codable, Equatable, Identifiable {
    var id: UInt8
    var name: String
    var cols: UInt32 = 80
    var rows: UInt32 = 24
    var valid: Bool {
        id < 4 && !name.isEmpty && name.utf8.count <= 48 && !name.hasPrefix("-") &&
        name.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 } &&
        (1...500).contains(cols) && (1...300).contains(rows)
    }
}
struct TerminalLayout: Codable {
    var version = 1
    var route: String
    var host: String
    var username: String
    var base: String?
    var terminals: [TerminalDefinition]
    var selected: UInt8
    var valid: Bool {
        version == 1 && terminals.count <= 4 && terminals.allSatisfy(\.valid) &&
        Set(terminals.map(\.id)).count == terminals.count && Set(terminals.map(\.name)).count == terminals.count &&
        (terminals.isEmpty || terminals.contains { $0.id == selected })
    }
    func matches(_ profile: ClientProfile) -> Bool {
        route == profile.relay.route && host == profile.host_fingerprint && username == profile.username && base == profile.tmux_session
    }
}
