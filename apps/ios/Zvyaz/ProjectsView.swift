import SwiftUI

struct ProjectsView: View {
    @ObservedObject var model: ConnectionModel
    @State private var configuring = false
    var body: some View {
        List {
            if model.profile.allowed_ports.isEmpty {
                VStack(spacing: 20) {
                    Image(systemName: "globe").font(.system(size: 52, weight: .light)).foregroundStyle(ZColor.accent)
                    Text("Добавьте первый проект").font(.title2.bold()).multilineTextAlignment(.center)
                    Button { configuring = true } label: {
                        ViewThatFits(in: .horizontal) {
                            Text("Настроить порты").fixedSize()
                            Text("Настроить\nпорты")
                                .multilineTextAlignment(.center)
                                .lineLimit(2).minimumScaleFactor(0.65)
                        }
                        .font(.headline)
                    }
                    .accessibilityLabel("Настроить порты")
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
                    Button("Настроить порты") { configuring = true }
                }
            }
        }.navigationTitle("Проекты")
            .sheet(isPresented: $configuring) {
                NavigationStack {
                    DeviceSettingsView(model: model, showWorkspace: true)
                        .toolbar { Button("Готово") { configuring = false } }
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
        .contextMenu { Button("Переименовать", systemImage: "pencil") { draft = name; renaming = true } }
        .alert("Название проекта", isPresented: $renaming) {
            TextField("Например, Мой сайт", text: $draft)
            Button("Отмена", role: .cancel) {}
            Button("Сохранить") { name = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)) }
        } message: { Text("Название хранится только на этом iPhone. Пустое поле возвращает название по порту.") }
    }
    private func row(available: Bool) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if !name.isEmpty { Text(name).font(.headline) }
                Text(verbatim: "localhost:\(String(remote))").font(.body.monospaced())
                    .accessibilityIdentifier("project.port.\(String(remote))")
                Text(available ? "Туннель доступен" : "Ожидает подключения")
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
                    .accessibilityLabel("Обновить проект").disabled(!model.connected)
            }.padding(16).background(ZColor.surface)
            if devTools { PocketDevTools(page: page) }
            if page.loading { ProgressView().frame(maxWidth: .infinity).padding(10) }
            if model.connected, let local = model.tunnels[remote] {
                if page.failed {
                    ZFailure(message: "Веб-сервер не ответил. Убедитесь, что проект запущен на компьютере и слушает разрешённый порт. Затем обновите страницу.").padding(16)
                }
                ProjectBrowser(port: local, reload: reload, state: page).id("\(local)-\(page.diagnosticsEnabled)")
            } else {
                ZPage { ZEmpty(symbol: "network.slash", title: "Туннель восстанавливается", detail: "Страница снова станет доступна после безопасного подключения к компьютеру.") }
            }
        }.onChange(of: page.diagnosticsEnabled) { _, _ in page.console = ""; page.summary = "" }
        .background(ZColor.canvas).navigationTitle("Проект").navigationBarTitleDisplayMode(.inline)
    }
}
