import SwiftUI

/// App-wide settings deliberately has no selected-host model or credentials.
struct AppSettingsView:View {
    let openDevices: () -> Void
    @AppStorage("appearance") private var appearance=ZTheme.system.rawValue
    @AppStorage("terminal.palette") private var palette=TerminalPalette.zvyaz.rawValue
    @AppStorage("terminal.fontSize") private var terminalFont=14.0
    var body:some View {
        Form {
            Section("Внешний вид") {
                Picker("Тема приложения",selection:$appearance){ForEach(ZTheme.allCases){Text($0.title).tag($0.rawValue)}}.accessibilityIdentifier("appearance.picker")
            }
            Section("Терминал") {
                Picker("Цветовая схема",selection:$palette){ForEach(TerminalPalette.allCases){Text($0.title).tag($0.rawValue)}}
                Stepper("Размер шрифта \(Int(terminalFont))",value:$terminalFont,in:10...28,step:1)
            }
            Section {
                PushSettingsPanel()
                ConnectionWidgetSettings()
            }
            Section {
                Button("Мои компьютеры", systemImage: "desktopcomputer", action: openDevices)
            }
            Section {
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? "—"
                let build = info?["CFBundleVersion"] as? String ?? "—"
                LabeledContent("ORIUM", value: "\(version) (\(build))")
            }
        }.listSectionSpacing(20).scrollContentBackground(.hidden).background(ZBackdrop())
            .navigationTitle("Настройки").tint(ZColor.accent)
    }
}
