import SwiftUI

struct ServerDoctorView: View {
    @ObservedObject var model: ConnectionModel
    @State private var selected: UInt16 = 0
    @State private var running = false
    @State private var result: HTTPDiagnosticResult?
    @State private var failure: String?
    @State private var measured: Date?
    @State private var task: Task<Void, Never>?
    @State private var request = UUID()
    private var allowed: [UInt16] { Array(Set(model.profile.allowed_ports)).sorted() }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if allowed.isEmpty { Text(L("Add an approved port in connection settings first.")) }
                else { Picker(L("Project Port"), selection: $selected) { ForEach(allowed, id: \.self) { Text(verbatim: String($0)).tag($0) } } }
                Label(model.connected ? L("SSH connected") : L("SSH Disconnected"), systemImage: model.connected ? "checkmark.shield" : "network.slash")
                Text(model.tunnels[selected] == nil ? L("Tunnel unavailable for the selected port.") : L("The tunnel is listening locally. HTTP is checked separately.")).font(.callout)
                Button(running ? L("Checking…") : L("Check HTTP")) { check() }.buttonStyle(.borderedProminent)
                    .disabled(running || !model.connected || model.tunnels[selected] == nil).accessibilityIdentifier("doctor.check")
                if running { Button(L("Cancel")) { cancel() } }
                if let result {
                    Text("HTTP \(String(result.status))").font(.title2.monospaced().bold())
                    Text(L("Time to response headers: %@ ms", "\(String(result.milliseconds))")).font(.subheadline.monospaced())
                    Text(result.advice)
                }
                if let failure { ZFailure(message: failure) }
                if let measured { Text(L("Checked: %@", "\(measured.formatted(date: .omitted, time: .standard))")).font(.caption).foregroundStyle(ZColor.muted) }
            }.padding(20)
        }.background(ZBackdrop()).navigationTitle(L("Website Diagnostics")).navigationBarTitleDisplayMode(.inline)
            .onAppear { if !allowed.contains(selected) { selected = allowed.first ?? 0 } }
            .onChange(of: selected) { _, _ in cancel() }
            .onChange(of: model.tunnels) { _, _ in cancel() }
            .onChange(of: model.connected) { _, _ in cancel() }
            .onDisappear { cancel() }
    }
    private func cancel() {
        request = UUID(); task?.cancel(); task = nil; running = false
        result = nil; failure = nil; measured = nil
    }
    private func check() {
        guard allowed.contains(selected), model.connected, let local = model.tunnels[selected] else { return }
        cancel(); running = true
        let token = request
        task = Task { @MainActor in
            defer { if request == token { running = false; task = nil } }
            do {
                let value = try await HTTPDiagnostic.check(localPort: local)
                guard !Task.isCancelled, request == token else { return }
                result = value; measured = Date()
            } catch {
                guard !Task.isCancelled, request == token else { return }
                if (error as? URLError)?.code == .timedOut { failure = L("No HTTP response within 6 seconds. Check the project server and your connection.") }
                else { failure = L("No HTTP response. Check whether the server is running on the approved port. This check can’t diagnose process failures or port conflicts.") }
                measured = Date()
            }
        }
    }
}
