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
            Section {
                Text(L("Leave the selected terminal at an empty shell prompt, outside any editor or interactive program. Commands can change files or start processes. You’ll be asked to confirm each run.")).font(.caption)
                Button(L("Add Command"), systemImage: "plus") { draft = QuickCommand(title: "", command: "", directory: "") }.disabled(records.count >= 8 || model.profile.host_fingerprint.isEmpty)
                Text(L("Selected tab: %@", "\(model.selectedSession?.definition.name ?? L("none"))")).font(.caption.monospaced())
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if records.isEmpty { Text(L("No saved commands yet")) }
            ForEach(records) { record in
                Section(record.title) {
                    Text(record.input.trimmingCharacters(in: .newlines)).font(.caption.monospaced()).textSelection(.enabled)
                    Button(L("Run…")) {
                        guard let tab = model.selectedSession, model.terminalReady(tab) else { return }
                        pending = Pending(command: record, tab: tab, epoch: tab.epoch)
                    }.disabled(!model.connected || model.selectedSession?.state != "connected")
                    HStack { Button(L("Edit")) { draft = record }; Spacer(); Button(L("Delete"), role: .destructive) { deleting = record.id } }
                }
            }
        }.scrollContentBackground(.hidden).background(ZBackdrop()).navigationTitle(L("Quick Commands")).navigationBarTitleDisplayMode(.inline).onAppear { load() }
            .sheet(item: $draft) { item in QuickCommandEditor(record: item) { value in
                var updated = records
                if let index = updated.firstIndex(where: { $0.id == value.id }) { updated[index] = value } else { updated.append(value) }
                if save(updated) { draft = nil; return true }; return false
            } }
            .alert(L("Run on Computer?"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                Button(L("Cancel (alternate)"), role: .cancel) { pending = nil }
                Button(L("Run")) {
                    guard let current = pending else { return }; pending = nil
                    guard current.command.valid, model.terminalReady(current.tab), current.tab.epoch == current.epoch, model.selectedSession === current.tab else { failure = L("The connection or tab changed. The command wasn’t sent."); return }
                    model.send(Data(current.command.input.utf8), to: current.tab)
                    onNavigate(.terminal)
                }
            } message: { Text(L("Tab: %@\n\n%@\nSee the terminal for output. Commands won’t run again after a disconnect.", "\(pending?.tab.definition.name ?? "")", "\(pending?.command.input ?? "")")) }
            .confirmationDialog(L("Delete Saved Command?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) { Button(L("Delete"), role: .destructive) { if let deleting { _ = save(records.filter { $0.id != deleting }) }; deleting = nil } }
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
        } catch { failure = L("Couldn’t read commands from Keychain. Your data is unchanged.") }
    }
    private func save(_ updated: [QuickCommand]) -> Bool {
        do {
            let archive = QuickCommandArchive(route: model.profile.relay.route, host: model.profile.host_fingerprint, user: model.profile.username, records: updated)
            guard archive.valid else { throw ArchiveError.invalid }
            let data = try JSONEncoder().encode(archive); guard data.count <= 65536 else { throw ArchiveError.invalid }
            try KeychainStore.save(data, account: account); records = updated; failure = nil; return true
        } catch { failure = L("Couldn’t save commands. Check limits and Keychain access."); return false }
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
                if failed { Text(L("Couldn’t save.")).foregroundStyle(.orange) }
                TextField(L("Name"), text: $record.title)
                TextField(L("Single-line command"), text: $record.command).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField(L("Working directory (optional)"), text: $record.directory).textInputAutocapitalization(.never).autocorrectionDisabled()
            }.navigationTitle(L("Command")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancel (alternate)")) { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button(L("Save")) { failed = !save(record) }.disabled(!record.valid) } }
        }
    }
}
