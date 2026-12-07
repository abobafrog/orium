import SwiftUI

struct ProjectsView: View {
    @ObservedObject var model: ConnectionModel
    var body: some View {
        ZPage {
            ZHero(eyebrow:"LOCAL WORKSPACE",title:"Проекты",detail:model.displayName+" · ваши локальные сервисы",symbol:"square.stack.3d.up",color:.cyan)
            if model.profile.allowed_ports.isEmpty {
                ZEmpty(symbol: "square.stack.3d.up", title: "Добавьте первый проект", detail: "Укажите разрешённые порты в настройках подключения. Приложение не ищет и не публикует другие сервисы автоматически.")
                    .accessibilityIdentifier("projects.empty")
                Text("Разрешённые порты добавляются в «Устройства → Настройки устройства».").font(.callout).foregroundStyle(ZColor.muted)
            } else {
                ZSectionTitle(title: "Разрешённые проекты", detail: "Наличие туннеля не гарантирует, что веб-сервер запущен.")
                ForEach(model.profile.allowed_ports.sorted(), id: \.self) { remote in
                    ProjectRow(model: model, remote: remote)

                }
            }
        }.navigationTitle("Проекты").navigationBarTitleDisplayMode(.inline)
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
        HStack(alignment: .top, spacing: 16) {
            Text("HTTP").font(.caption.monospaced().weight(.medium)).foregroundStyle(ZColor.accent)
                .padding(12).background(ZColor.surface, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 8) {
                if !name.isEmpty { Text(name).font(.headline) }
                Text(verbatim: "localhost:\(String(remote))").font(.title3.monospaced().weight(.medium))
                    .accessibilityIdentifier("project.port.\(String(remote))")
                Label(available ? "Туннель доступен" : "Ожидает подключения", systemImage: available ? "link" : "link.badge.plus")
                    .font(.subheadline).foregroundStyle(ZColor.muted)
                if available { Text("Открыть проект").font(.subheadline.weight(.semibold)).foregroundStyle(ZColor.accent) }
            }
            Spacer(minLength: 0)
            if available { Image(systemName: "arrow.up.right").foregroundStyle(ZColor.accent) }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(ZColor.surface,in:RoundedRectangle(cornerRadius:18)).overlay(RoundedRectangle(cornerRadius:18).stroke(ZColor.line,lineWidth:1)).accessibilityElement(children:.combine)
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
