import SwiftUI

struct ProjectsView: View {
    @ObservedObject var model: ConnectionModel
    @State private var configuring = false
    var body: some View {
        List {
            if model.profile.allowed_ports.isEmpty {
                VStack(spacing: 20) {
                    Image(systemName: "globe").font(.system(size: 52, weight: .light)).foregroundStyle(ZColor.accent)
                    Text(L("Add Your First Project")).font(.title2.bold()).multilineTextAlignment(.center)
                    Button { configuring = true } label: {
                        ViewThatFits(in: .horizontal) {
                            Text(L("Configure Ports")).fixedSize()
                            Text(L("Configure\nPorts"))
                                .multilineTextAlignment(.center)
                                .lineLimit(2).minimumScaleFactor(0.65)
                        }
                        .font(.headline)
                    }
                    .accessibilityLabel(L("Configure Ports"))
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .foregroundStyle(ZColor.onAccent).tint(ZColor.accent)
                }.frame(maxWidth: .infinity).padding(.vertical, 48)
                    .accessibilityIdentifier("projects.empty").listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(model.profile.allowed_ports.sorted(), id: \.self) { remote in
                        ProjectRow(model: model, remote: remote)
                    }
                } header: {
                    Text(model.displayName)
                } footer: {
                    Button(L("Configure Ports")) { configuring = true }
                }
            }
        }.navigationTitle(L("Projects"))
            .sheet(isPresented: $configuring) {
                NavigationStack {
                    DeviceSettingsView(model: model, showWorkspace: true)
                        .toolbar { Button(L("Done")) { configuring = false } }
                }
            }
    }
}
private struct ProjectRow: View {
    @ObservedObject var model: ConnectionModel
    let remote: UInt16
    @AppStorage private var name: String
    @State private var renaming = false
    @State private var draft = ""
    init(model: ConnectionModel, remote: UInt16) {
        self.model = model; self.remote = remote
        _name = AppStorage(wrappedValue: "", model.scopedStorage("project.name.\(model.profile.host_fingerprint).\(model.profile.username).\(remote)"))
    }
    var body: some View {
        Group {
        if model.tunnels[remote] != nil, model.connected {
            NavigationLink {
                ProjectScreen(model: model, remote: remote)
            } label: { row(available: true) }.buttonStyle(.plain)
        } else { row(available: false) }
        }
        .contextMenu { Button(L("Rename"), systemImage: "pencil") { draft = name; renaming = true } }
        .alert(L("Project Name"), isPresented: $renaming) {
            TextField(L("For example, My Website"), text: $draft)
            Button(L("Cancel (alternate)"), role: .cancel) {}
            Button(L("Save")) { name = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)) }
        } message: { Text(L("This name stays on your iPhone. Leave it blank to use the port number.")) }
    }
    private func row(available: Bool) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if !name.isEmpty { Text(name).font(.headline) }
                Text(verbatim: "localhost:\(String(remote))").font(.body.monospaced())
                    .accessibilityIdentifier("project.port.\(String(remote))")
                Text(available ? L("Tunnel Available") : L("Waiting for connection"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
        } icon: {
            Image(systemName: "globe").foregroundStyle(available ? ZColor.accent : ZColor.muted)
        }.accessibilityElement(children: .combine)
    }
}
struct ProjectScreen: View {
    @ObservedObject var model: ConnectionModel
    let remote: UInt16
    @State private var reload = 0
    @State private var devTools = false
    @StateObject private var page = BrowserPageState()
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "lock.shield").foregroundStyle(ZColor.accent)
                Text(verbatim: "localhost:\(String(remote))").font(.subheadline.monospaced())
                Spacer()
                Button { devTools.toggle() } label: { Image(systemName: "curlybraces") }.accessibilityLabel("Pocket DevTools")
                Button { reload += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel(L("Reload Project")).disabled(!model.connected)
            }.padding(16).background(ZColor.surface)
            if devTools { PocketDevTools(page: page) }
            if page.loading { ProgressView().frame(maxWidth: .infinity).padding(10) }
            if model.connected, let local = model.tunnels[remote] {
                if page.failed {
                    ZFailure(message: L("No response from the web server. Make sure the project is running on the computer and listening on an approved port, then reload.")).padding(16)
                }
                ProjectBrowser(port: local, reload: reload, state: page).id("\(local)-\(page.diagnosticsEnabled)")
            } else {
                ZPage { ZEmpty(symbol: "network.slash", title: L("Restoring Tunnel"), detail: L("The page will be available once the secure connection is restored.")) }
            }
        }.onChange(of: page.diagnosticsEnabled) { _, _ in page.console = ""; page.summary = "" }
        .background(ZColor.canvas).navigationTitle(L("Project")).navigationBarTitleDisplayMode(.inline)
    }
}
