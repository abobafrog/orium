import SwiftUI

struct WorkspacesView: View {
    @ObservedObject var model: ConnectionModel
    var onNavigate: (ZDestination) -> Void
    @State private var records: [WorkspaceRecord] = []
    @State private var draft: WorkspaceRecord?
    @State private var failure: String?
    @State private var deleting: UUID?
    @State private var search = ""
    private var account: String { model.scopedStorage("workspaces.v1.\(model.profile.relay.route).\(model.profile.host_fingerprint).\(model.profile.username)") }
    var body: some View {
        List {
            Section {ZHero(eyebrow:"WORKSPACE",title:"Пространства",detail:"Терминал, проекты и рабочий контекст",symbol:"square.stack.3d.up",color:.cyan)}.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:0,leading:0,bottom:0,trailing:0))
            Section {
                Text("Контекст этого iPhone: tmux, разрешённый сайт и заметка. Синхронизация заметок с компьютером ещё не поддерживается.").font(.caption)
                Button("Создать пространство", systemImage: "plus") { draft = WorkspaceRecord(title: "", terminal: "zvyaz_" + String(UUID().uuidString.prefix(8)).lowercased(), note: "") }.disabled(records.count >= 8 || model.profile.host_fingerprint.isEmpty)
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if records.isEmpty { Text("Сохранённых рабочих пространств пока нет") }
            ForEach(records.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { record in
                Section(record.title) {
                    Text("tmux · \(record.terminal)").font(.subheadline.monospaced())
                    Button("Открыть терминал") {
                        if let tab = model.terminals.first(where: { $0.definition.name == record.terminal }) { model.selectTerminal(tab.id); onNavigate(.terminal) }
                        else if model.canAddTerminal {
                            model.addTerminal(name: record.terminal)
                            if model.selectedSession?.definition.name == record.terminal { onNavigate(.terminal) }
                        } else { failure = "Нет свободной терминальной вкладки. Отсоедините ненужную вкладку; tmux-процессы сохранятся." }
                    }.disabled(model.profile.tmux_session == nil)
                    if let port = record.port {
                        if model.profile.allowed_ports.contains(port), model.connected, model.tunnels[port] != nil {
                            NavigationLink("Открыть localhost:\(String(port))") { ProjectScreen(model: model, remote: port) }
                        } else { Text("localhost:\(String(port)) недоступен: проверьте разрешённые порты, подключение и сервер проекта.").font(.caption) }
                    }
                    if !record.note.isEmpty { Text(record.note).textSelection(.enabled) }
                    HStack {
                        Button("Изменить") { draft = record }
                        Spacer()
                        Button("Удалить", role: .destructive) { deleting = record.id }
                    }
                }
            }
        }.scrollContentBackground(.hidden).background(ZBackdrop()).navigationTitle("Рабочие пространства").navigationBarTitleDisplayMode(.inline).searchable(text: $search, prompt: "Название проекта")
            .onAppear { load() }
            .sheet(item: $draft) { item in WorkspaceEditor(record: item, ports: model.profile.allowed_ports) { edited in
                var updated = records
                if let index = updated.firstIndex(where: { $0.id == edited.id }) { updated[index] = edited } else { updated.append(edited) }
                if save(updated) { draft = nil; return true }
                return false
            } }
            .confirmationDialog("Удалить сохранённый контекст?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Удалить", role: .destructive) { if let deleting { _ = save(records.filter { $0.id != deleting }) }; deleting = nil }
            } message: { Text("Заметка будет удалена с iPhone. Процессы tmux и сервер проекта на компьютере продолжат работать.") }
    }
    private func load() {
        do {
            guard let data = try KeychainStore.load(account: account) else { records = []; return }
            guard data.count <= 65536 else { throw ArchiveError.invalid }
            let archive = try JSONDecoder().decode(WorkspaceArchive.self, from: data)
            guard archive.valid, archive.matches(model.profile) else { throw ArchiveError.invalid }
            records = archive.records
        } catch { failure = "Не удалось прочитать рабочие пространства из Keychain. Сохранённые данные не изменены." }
    }
    private func save(_ updated: [WorkspaceRecord]) -> Bool {
        do {
            let archive = WorkspaceArchive(route: model.profile.relay.route, host: model.profile.host_fingerprint, user: model.profile.username, records: updated)
            guard archive.valid else { throw ArchiveError.invalid }
            let data = try JSONEncoder().encode(archive)
            guard data.count <= 65536 else { throw ArchiveError.invalid }
            try KeychainStore.save(data, account: account); records = updated; failure = nil; return true
        } catch { failure = "Не удалось сохранить: максимум 8 пространств, заметка до 4 КиБ, корректное имя tmux. Проверьте доступ к Keychain."; return false }
    }
    private enum ArchiveError: Error { case invalid }
}
private struct WorkspaceEditor: View {
    @State var record: WorkspaceRecord
    let ports: [UInt16]
    var save: (WorkspaceRecord) -> Bool
    @State private var failure = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if failure { Text("Сохранение не удалось. Проверьте лимиты и доступность Keychain.").foregroundStyle(.orange) }
                TextField("Название проекта", text: $record.title)
                TextField("Имя tmux", text: $record.terminal).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("Веб-порт", selection: $record.port) {
                    Text("Без сайта").tag(Optional<UInt16>.none)
                    ForEach(Array(Set(ports + (record.port.map { [$0] } ?? []))).sorted(), id: \.self) { Text(verbatim: String($0)).tag(Optional($0)) }
                }
                Section("Локальная заметка") { TextEditor(text: $record.note).frame(minHeight: 140); Text("\(record.note.utf8.count) / 4096 байт · Keychain этого iPhone").font(.caption) }
                Text("Сохранение не запускает команды и серверы. Для существующей сессии укажите её tmux-имя.").font(.caption)
            }.navigationTitle("Рабочее пространство").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { failure = !save(record) }.disabled(!record.valid) } }
        }
    }
}
