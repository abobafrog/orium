import Foundation

// Applied only to emulator-generated responses, never keyboard or paste bytes.
// XTVERSION is optional identification. Delayed DCS >| replies can outlive a
// multiplexer query and reach the shell as text; use xterm DA/DSR instead.
enum TerminalReplyPolicy {
    static func permits(_ data: Data, replay: Bool) -> Bool {
        guard !replay, !data.isEmpty, data.count <= 4096 else { return false }
        let bytes = [UInt8](data)
        if bytes.starts(with: [0x1b,0x50,0x3e,0x7c]) || bytes.starts(with:[0x90,0x3e,0x7c]) { return false }
        return true
    }
}
