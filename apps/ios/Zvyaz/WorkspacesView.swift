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
            Section {
                Button(L("Create Workspace"), systemImage: "plus") { draft = WorkspaceRecord(title: "", terminal: "zvyaz_" + String(UUID().uuidString.prefix(8)).lowercased(), note: "") }.disabled(records.count >= 8 || model.profile.host_fingerprint.isEmpty)
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if records.isEmpty { Text(L("No Saved Workspaces Yet")) }
            ForEach(records.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { record in
                Section(record.title) {
                    Text("tmux · \(record.terminal)").font(.subheadline.monospaced())
                    Button(L("Open Terminal")) {
                        if let tab = model.terminals.first(where: { $0.definition.name == record.terminal }) { model.selectTerminal(tab.id); onNavigate(.terminal) }
                        else if model.canAddTerminal {
                            model.addTerminal(name: record.terminal)
                            if model.selectedSession?.definition.name == record.terminal { onNavigate(.terminal) }
                        } else { failure = L("No free terminal tabs. Detach a tab to continue. Your tmux processes will keep running.") }
                    }.disabled(model.profile.tmux_session == nil)
                    if let port = record.port {
                        if model.profile.allowed_ports.contains(port), model.connected, model.tunnels[port] != nil {
                            NavigationLink(L("Open localhost:%@", "\(String(port))")) { ProjectScreen(model: model, remote: port) }
                        } else { Text(L("localhost:%@ unavailable. Check approved ports, the connection and the project server.", "\(String(port))")).font(.caption) }
                    }
                    if !record.note.isEmpty { Text(record.note).textSelection(.enabled) }
                    HStack {
                        Button(L("Edit")) { draft = record }
                        Spacer()
                        Button(L("Delete"), role: .destructive) { deleting = record.id }
                    }
                }
            }
        }.scrollContentBackground(.hidden).background(ZBackdrop()).navigationTitle(L("Workspaces")).navigationBarTitleDisplayMode(.inline).searchable(text: $search, prompt: L("Project Name"))
            .onAppear { load() }
            .sheet(item: $draft) { item in WorkspaceEditor(record: item, ports: model.profile.allowed_ports) { edited in
                var updated = records
                if let index = updated.firstIndex(where: { $0.id == edited.id }) { updated[index] = edited } else { updated.append(edited) }
                if save(updated) { draft = nil; return true }
                return false
            } }
            .confirmationDialog(L("Delete Saved Context?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button(L("Delete"), role: .destructive) { if let deleting { _ = save(records.filter { $0.id != deleting }) }; deleting = nil }
            } message: { Text(L("The note will be deleted from your iPhone. The tmux processes and project server will keep running on the computer.")) }
    }
    private func load() {
        do {
            guard let data = try KeychainStore.load(account: account) else { records = []; return }
            guard data.count <= 65536 else { throw ArchiveError.invalid }
            let archive = try JSONDecoder().decode(WorkspaceArchive.self, from: data)
            guard archive.valid, archive.matches(model.profile) else { throw ArchiveError.invalid }
            records = archive.records
        } catch { failure = L("Couldn’t read workspaces from Keychain. Saved data is unchanged.") }
    }
    private func save(_ updated: [WorkspaceRecord]) -> Bool {
        do {
            let archive = WorkspaceArchive(route: model.profile.relay.route, host: model.profile.host_fingerprint, user: model.profile.username, records: updated)
            guard archive.valid else { throw ArchiveError.invalid }
            let data = try JSONEncoder().encode(archive)
            guard data.count <= 65536 else { throw ArchiveError.invalid }
            try KeychainStore.save(data, account: account); records = updated; failure = nil; return true
        } catch { failure = L("Couldn’t save. Use up to 8 workspaces, notes up to 4 KiB and a valid tmux name. Check Keychain access."); return false }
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
                if failure { Text(L("Couldn’t save. Check limits and Keychain access.")).foregroundStyle(.orange) }
                TextField(L("Project Name"), text: $record.title)
                TextField(L("tmux name"), text: $record.terminal).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker(L("Web port"), selection: $record.port) {
                    Text(L("No Website")).tag(Optional<UInt16>.none)
                    ForEach(Array(Set(ports + (record.port.map { [$0] } ?? []))).sorted(), id: \.self) { Text(verbatim: String($0)).tag(Optional($0)) }
                }
                Section(L("Local Note")) { TextEditor(text: $record.note).frame(minHeight: 140); Text(L("%@ / 4096 bytes · iPhone Keychain", "\(record.note.utf8.count)")).font(.caption) }
            }.navigationTitle(L("Workspace (alternate)")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancel (alternate)")) { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button(L("Save")) { failure = !save(record) }.disabled(!record.valid) } }
        }
    }
}
