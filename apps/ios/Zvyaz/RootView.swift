import SwiftUI

enum ZDestination: Hashable { case home, terminal, projects, tools, settings }

struct RootView: View {
    @Environment(\.locale) private var locale

    private func tabTitle(_ key: String) -> String {
        AppLanguage.translation(key, language: locale.language.languageCode?.identifier ?? "en")
    }

    @ObservedObject var model: ConnectionModel
    @ObservedObject var hub: DeviceHub
    @State private var selection = ZDestination.home
    @State private var palette = false
    @State private var terminalFullscreen = false
    @ScaledMetric(relativeTo: .subheadline) private var pickerWidth: CGFloat = 140

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack {
                DeviceHubView(hub: hub, model: model)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { paletteButton } }
            }
            .tabItem { Label(tabTitle("Devices"), systemImage: "desktopcomputer") }.tag(ZDestination.home)
            NavigationStack {
                VStack(spacing: 0) {
                    if !terminalFullscreen {
                        HStack { devicePicker; Spacer(); paletteButton }.padding(.horizontal, 16)
                    }
                    TerminalScreen(model: model, fullscreen: $terminalFullscreen)
                }
            }
            .tabItem { Label(tabTitle("Terminal"), systemImage: "terminal") }.tag(ZDestination.terminal)
            NavigationStack {
                ProjectsView(model: model)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { devicePicker }
                        ToolbarItem(placement: .topBarTrailing) { paletteButton }
                    }
            }
            .tabItem { Label(tabTitle("Projects"), systemImage: "square.stack.3d.up") }.tag(ZDestination.projects)
            NavigationStack {
                ToolsView(model: model, onNavigate: navigate, openPalette: { palette = true })
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { devicePicker }
                        ToolbarItem(placement: .topBarTrailing) { paletteButton }
                    }
            }
            .tabItem { Label(tabTitle("Tools"), systemImage: "wrench.and.screwdriver") }.tag(ZDestination.tools)
            NavigationStack { AppSettingsView { selection = .home } }
                .tabItem { Label(tabTitle("Settings"), systemImage: "gearshape") }.tag(ZDestination.settings)
        }
        .sheet(isPresented: $palette) {
            NavigationStack {
                ToolsView(model: model, onNavigate: navigate, paletteMode: true)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Spacer()
                    Button(L("Close")) { palette = false }.frame(minHeight: 44)
                }.padding(.horizontal, 18).background(.bar)
            }
        }
    }

    private func navigate(_ destination: ZDestination) {
        selection = destination
        palette = false
    }

    private var devicePicker: some View {
        Menu {
            ForEach(hub.registry.devices) { record in
                Button { hub.select(record.id) } label: {
                    if hub.registry.selected == record.id { Label(record.localizedName, systemImage: "checkmark") }
                    else { Text(record.localizedName) }
                }
            }
            Button(L("Devices")) { selection = .home }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(model.connected ? ZColor.success : ZColor.muted).frame(width: 7, height: 7)
                Text(hub.selectedRecord.localizedName).font(.subheadline.weight(.medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }.foregroundStyle(ZColor.ink).frame(maxWidth: pickerWidth, minHeight: 44, alignment: .leading)
        }.accessibilityIdentifier("device.switcher").accessibilityValue(model.statusLabel)
    }

    private var paletteButton: some View {
        Button { palette = true } label: { Image(systemName: "magnifyingglass").frame(minWidth: 36, minHeight: 44) }
            .accessibilityLabel(L("Command Palette")).keyboardShortcut("k", modifiers: .command)
    }
}
