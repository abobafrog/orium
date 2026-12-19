import SwiftUI

/// App-wide settings deliberately has no selected-host model or credentials.
struct AppSettingsView:View {
    @Environment(\.locale) private var locale
    let openDevices: () -> Void
    @AppStorage("appearance") private var appearance=ZTheme.system.rawValue
    @AppStorage("terminal.palette") private var palette=TerminalPalette.zvyaz.rawValue
    @AppStorage("terminal.fontSize") private var terminalFont=14.0
    var body:some View {
        Form {
            Section { LanguagePicker() }
            Section(L("Appearance")) {
                Picker(L("App Theme"), selection: $appearance) {
                    ForEach(ZTheme.allCases) { theme in
                        Text(verbatim: theme.title).tag(theme.rawValue)
                    }
                }
                .id(locale.identifier)
                .accessibilityIdentifier("appearance.picker")
            }
            Section(L("Terminal")) {
                Picker(L("Color Scheme"),selection:$palette){ForEach(TerminalPalette.allCases){Text($0.title).tag($0.rawValue)}}
                Stepper(L("Font Size %@", "\(Int(terminalFont))"),value:$terminalFont,in:10...28,step:1)
            }
            Section {
                PushSettingsPanel()
                ConnectionWidgetSettings()
            }
            Section {
                Button(L("My Computers"), systemImage: "desktopcomputer", action: openDevices)
            }
            Section {
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? "—"
                let build = info?["CFBundleVersion"] as? String ?? "—"
                LabeledContent("ORIUM", value: "\(version) (\(build))")
            }
        }.listSectionSpacing(20).scrollContentBackground(.hidden).background(ZBackdrop())
            .navigationTitle(L("Settings")).tint(ZColor.accent)
    }
}
