import SwiftUI

struct QuickCommandsView: View {
    @ObservedObject var model: ConnectionModel
    var onNavigate: (ZDestination) -> Void
    @State private var records: [QuickCommand] = []
    @State private var draft: QuickCommand?
    @State private var failure: String?
    @State private var deleting: UUID?
    @State private var pending: Pending?
    private struct Pending { let command: QuickCommand; let tab: TerminalSession; let epoch: UInt64 }
    private var account: String { model.scopedStorage("quick-commands.v1.\(model.profile.relay.route).\(model.profile.host_fingerprint).\(model.profile.username)") }
    var body: some View {
        List {
            Section {ZHero(eyebrow:"WORKSPACE",title:"Команды",detail:"Сохранённые действия с подтверждением",symbol:"bolt.horizontal",color:.orange)}.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:0,leading:0,bottom:0,trailing:0))
            Section {
                Text("Перед запуском оставьте выбранный терминал на пустом приглашении оболочки, вне редактора или интерактивной программы. Любая команда может изменять файлы или запускать процессы — каждый запуск требует подтверждения.").font(.caption)
                Button("Добавить команду", systemImage: "plus") { draft = QuickCommand(title: "", command: "", directory: "") }.disabled(records.count >= 8 || model.profile.host_fingerprint.isEmpty)
                Text("Выбранная вкладка: \(model.selectedSession?.definition.name ?? "нет")").font(.caption.monospaced())
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if records.isEmpty { Text("Сохранённых команд пока нет") }
            ForEach(records) { record in
                Section(record.title) {
                    Text(record.input.trimmingCharacters(in: .newlines)).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Выполнить…") {
                        guard let tab = model.selectedSession, model.terminalReady(tab) else { return }
                        pending = Pending(command: record, tab: tab, epoch: tab.epoch)
                    }.disabled(!model.connected || model.selectedSession?.state != "connected")
                    HStack { Button("Изменить") { draft = record }; Spacer(); Button("Удалить", role: .destructive) { deleting = record.id } }
                }
            }
        }.scrollContentBackground(.hidden).background(ZBackdrop()).navigationTitle("Быстрые команды").navigationBarTitleDisplayMode(.inline).onAppear { load() }
            .sheet(item: $draft) { item in QuickCommandEditor(record: item) { value in
                var updated = records
                if let index = updated.firstIndex(where: { $0.id == value.id }) { updated[index] = value } else { updated.append(value) }
                if save(updated) { draft = nil; return true }; return false
            } }
            .alert("Выполнить на компьютере?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                Button("Отмена", role: .cancel) { pending = nil }
                Button("Выполнить") {
                    guard let current = pending else { return }; pending = nil
                    guard current.command.valid, model.terminalReady(current.tab), current.tab.epoch == current.epoch, model.selectedSession === current.tab else { failure = "Подключение или вкладка изменились. Команда не отправлена."; return }
                    model.send(Data(current.command.input.utf8), to: current.tab)
                    onNavigate(.terminal)
                }
            } message: { Text("Вкладка: \(pending?.tab.definition.name ?? "")\n\n\(pending?.command.input ?? "")\nВывод смотрите в терминале. После обрыва запуск не повторяется.") }
            .confirmationDialog("Удалить сохранённую команду?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) { Button("Удалить", role: .destructive) { if let deleting { _ = save(records.filter { $0.id != deleting }) }; deleting = nil } }
            .onChange(of: model.connected) { _, connected in if !connected { pending = nil } }
            .onChange(of: model.selectedTerminal) { _, _ in pending = nil }
            .onDisappear { pending = nil }
    }
    private func load() {
        do {
            guard let data = try KeychainStore.load(account: account) else { records = []; return }
            guard data.count <= 65536 else { throw ArchiveError.invalid }
            let archive = try JSONDecoder().decode(QuickCommandArchive.self, from: data)
            guard archive.valid, archive.matches(model.profile) else { throw ArchiveError.invalid }
            records = archive.records
        } catch { failure = "Не удалось прочитать команды из Keychain. Данные не изменены." }
    }
    private func save(_ updated: [QuickCommand]) -> Bool {
        do {
            let archive = QuickCommandArchive(route: model.profile.relay.route, host: model.profile.host_fingerprint, user: model.profile.username, records: updated)
            guard archive.valid else { throw ArchiveError.invalid }
            let data = try JSONEncoder().encode(archive); guard data.count <= 65536 else { throw ArchiveError.invalid }
            try KeychainStore.save(data, account: account); records = updated; failure = nil; return true
        } catch { failure = "Не удалось сохранить команды: проверьте лимиты и доступность Keychain."; return false }
    }
    private enum ArchiveError: Error { case invalid }
}
private struct QuickCommandEditor: View {
    @State var record: QuickCommand
    var save: (QuickCommand) -> Bool
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if failed { Text("Сохранение не удалось.").foregroundStyle(.orange) }
                TextField("Название", text: $record.title)
                TextField("Команда в одну строку", text: $record.command).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Рабочая директория (необязательно)", text: $record.directory).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Используйте абсолютный путь к директории. Пустое поле оставляет текущую директорию терминала. Сохранение не запускает команду.").font(.caption)
            }.navigationTitle("Команда").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { failed = !save(record) }.disabled(!record.valid) } }
        }
    }
}
