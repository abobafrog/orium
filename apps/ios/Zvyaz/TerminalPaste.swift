import Foundation

/// Pending input is memory-only and belongs to one authenticated SSH epoch.
/// A confirmation opened before reconnect must never send into a later session.
struct TerminalPaste {
    let text: String
    let epoch: UInt64
    init?(text: String, epoch: UInt64) {
        guard !text.isEmpty, text.utf8.count <= 16 * 1024 - 12 else { return nil }
        self.text = text; self.epoch = epoch
    }
    func data(connected: Bool, epoch: UInt64, bracketed: Bool) -> Data? {
        guard connected, epoch == self.epoch else { return nil }
        return Data(((bracketed ? "\u{1B}[200~" : "") + text + (bracketed ? "\u{1B}[201~" : "")).utf8)
    }
}
