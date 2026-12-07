import SwiftUI
import UniformTypeIdentifiers

@main
struct ZvyazApp: App {
    @UIApplicationDelegateAdaptor(ORIUMAppDelegate.self) private var appDelegate
    @StateObject private var hub = DeviceHub()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = ZTheme.system.rawValue
    var body: some Scene {
        WindowGroup {
            RootView(model:hub.activeModel,hub:hub).id(hub.registry.selected)
                .modifier(ConnectionWidgetPublisher(model:hub.activeModel))
                .tint(ZColor.accent)
                .preferredColorScheme((ZTheme(rawValue: appearance) ?? .system).scheme)
                .task { hub.setForeground(scenePhase == .active) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { hub.setForeground(false) }
                    else if phase == .active { hub.setForeground(true) }
                }
        }
    }
}

