import SwiftUI

/// App-wide settings deliberately has no selected-host model or credentials.
struct AppSettingsView:View {
    @AppStorage("appearance") private var appearance=ZTheme.system.rawValue
    @AppStorage("terminal.palette") private var palette=TerminalPalette.zvyaz.rawValue
    @AppStorage("terminal.fontSize") private var terminalFont=14.0
    var body:some View {
        Form {
            Section {ZHero(eyebrow:"PERSONAL EXPERIENCE",title:"Ваш ORIUM",detail:"Оформление и привычный рабочий ритм.",symbol:"slider.horizontal.3",color:ZColor.accent)}.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:0,leading:0,bottom:0,trailing:0))
            Section("Внешний вид") {
                Picker("Тема приложения",selection:$appearance){ForEach(ZTheme.allCases){Text($0.title).tag($0.rawValue)}}.accessibilityIdentifier("appearance.picker")
            }
            Section("Терминал") {
                Picker("Тема терминала",selection:$palette){ForEach(TerminalPalette.allCases){Text($0.title).tag($0.rawValue)}}
                Stepper("Шрифт терминала: \(Int(terminalFont))",value:$terminalFont,in:10...28,step:1)
                Text("Общие параметры отображения для всех компьютеров.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Фоновая работа и уведомления"){PushSettingsPanel()}
            Section("Виджет подключения"){ConnectionWidgetSettings()}
            Section("Настройки компьютеров") {
                Label("Подключение, ключи и туннели",systemImage:"desktopcomputer")
                Text("Откройте «Устройства» → «Настройки устройства» у нужного компьютера. Профиль, ключ, автоподключение, LAN и разрешённые порты настраиваются отдельно для каждого устройства.").font(.callout).foregroundStyle(.secondary)
            }
            Section("ORIUM") {
                Text("Beyond distance.").foregroundStyle(ZColor.muted)
                LabeledContent("Версия",value:Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            }
        }.listSectionSpacing(20).scrollContentBackground(.hidden).background(ZBackdrop())
            .navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline).tint(ZColor.accent)
    }
}
