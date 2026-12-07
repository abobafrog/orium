import Foundation

@main
struct LayoutCheck {
    static func main() throws {
        var profile = ClientProfile(); profile.relay.route = "route"; profile.host_fingerprint = "host"; profile.username = "user"
        let definitions = (0..<4).map { TerminalDefinition(id: UInt8($0), name: "session_\($0)") }
        var layout = TerminalLayout(route: "route", host: "host", username: "user", base: "zvyaz", terminals: definitions, selected: 2)
        precondition(layout.valid && layout.matches(profile))
        let restored = try JSONDecoder().decode(TerminalLayout.self, from: JSONEncoder().encode(layout))
        precondition(restored.valid && restored.terminals == definitions && restored.selected == 2)
        for name in ["", "-x", "x;id", "$(id)", "x:y", "русский", String(repeating: "a", count: 49)] { precondition(!TerminalDefinition(id:0,name:name).valid) }
        layout.terminals.append(TerminalDefinition(id:4,name:"fifth")); precondition(!layout.valid)
        layout.terminals = [definitions[0], definitions[0]]; precondition(!layout.valid)
        layout.terminals = [definitions[0], TerminalDefinition(id:1,name:definitions[0].name)]; precondition(!layout.valid)
        layout.terminals = definitions; layout.selected = 9; precondition(!layout.valid)
        layout.selected = 2; profile.host_fingerprint = "other-host"; precondition(!layout.matches(profile))
        profile.host_fingerprint = "host"; profile.tmux_session = "other-session"; precondition(!layout.matches(profile))
        print("Four-tab limits, names, unique slots, selection, Keychain payload and profile scope passed")
    }
}
