import Foundation

@main
struct PasteCheck {
    static func main() {
        let pending = TerminalPaste(text: "echo hello\n", epoch: 42)!
        precondition(pending.data(connected: false, epoch: 42, bracketed: false) == nil)
        precondition(pending.data(connected: true, epoch: 43, bracketed: true) == nil)
        precondition(pending.data(connected: true, epoch: 42, bracketed: false) == Data("echo hello\n".utf8))
        precondition(pending.data(connected: true, epoch: 42, bracketed: true) == Data("\u{1B}[200~echo hello\n\u{1B}[201~".utf8))
        precondition(TerminalPaste(text: String(repeating: "🔒", count: 5000), epoch: 42) == nil)
        let boundary = TerminalPaste(text: String(repeating: "x", count: 16 * 1024 - 12), epoch: 42)!
        precondition(boundary.data(connected: true, epoch: 42, bracketed: true)?.count == 16 * 1024)
        print("Paste budget, UTF-8 bytes, bracketed mode and stale-session rejection passed")
    }
}
