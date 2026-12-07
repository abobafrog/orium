import SwiftUI
import SwiftTerm

enum TerminalPalette: String, CaseIterable, Identifiable {
    case zvyaz, nord, dracula, tokyoNight
    var id: String { rawValue }
    var title: String { switch self { case .zvyaz: "ORIUM"; case .nord: "Nord"; case .dracula: "Dracula"; case .tokyoNight: "Tokyo Night" } }
    var background: UIColor { let value: UInt32 = switch self { case .zvyaz: 0x141A25; case .nord: 0x2E3440; case .dracula: 0x282A36; case .tokyoNight: 0x1A1B26 }; return ZColor.rgb(value) }
    var foreground: UIColor { let value: UInt32 = switch self { case .zvyaz: 0xDFE8FA; case .nord: 0xD8DEE9; case .dracula: 0xF8F8F2; case .tokyoNight: 0xC0CAF5 }; return ZColor.rgb(value) }
    var cursor: UIColor { let value: UInt32 = switch self { case .zvyaz: 0x87ACFF; case .nord: 0x88C0D0; case .dracula: 0xBD93F9; case .tokyoNight: 0x7AA2F7 }; return ZColor.rgb(value) }
}

extension TerminalPalette {
    var ansi: [SwiftTerm.Color] {
        let colors: [UInt32] = switch self {
        case .zvyaz: [0x141A25,0xF07883,0x8DD6B1,0xE5C78B,0x87ACFF,0xC2A4EA,0x86CEDA,0xDFE8FA,0x62718B,0xFF9BA3,0xA9E8C8,0xF4DAA9,0xA8C4FF,0xD5BDF5,0xAFE4EC,0xF4F7FF]
        case .nord: [0x3B4252,0xBF616A,0xA3BE8C,0xEBCB8B,0x81A1C1,0xB48EAD,0x88C0D0,0xE5E9F0,0x4C566A,0xBF616A,0xA3BE8C,0xEBCB8B,0x81A1C1,0xB48EAD,0x8FBCBB,0xECEFF4]
        case .dracula: [0x21222C,0xFF5555,0x50FA7B,0xF1FA8C,0xBD93F9,0xFF79C6,0x8BE9FD,0xF8F8F2,0x6272A4,0xFF6E6E,0x69FF94,0xFFFFA5,0xD6ACFF,0xFF92DF,0xA4FFFF,0xFFFFFF]
        case .tokyoNight: [0x15161E,0xF7768E,0x9ECE6A,0xE0AF68,0x7AA2F7,0xBB9AF7,0x7DCFFF,0xA9B1D6,0x414868,0xF7768E,0x9ECE6A,0xE0AF68,0x7AA2F7,0xBB9AF7,0x7DCFFF,0xC0CAF5]
        }
        return colors.map { SwiftTerm.Color(red8: UInt16(($0 >> 16) & 255), green8: UInt16(($0 >> 8) & 255), blue8: UInt16($0 & 255)) }
    }
}
