import SwiftUI
import UniformTypeIdentifiers

struct DeviceSettingsView: View {
    @ObservedObject var model: ConnectionModel
    var onToggle:(()->Void)? = nil
    var showWorkspace = false
    @ObservedObject private var activity=ConnectionActivityController.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var importing = false
    @State private var confirmErase = false
    @State private var confirmKey = false
    @State private var confirmReuseKey=false
    @State private var ports = ""
    @State private var directAddress = ""
    @State private var directError:String?
    @StateObject private var lanDiscovery=LANDiscovery()
    var body: some View {
        Form {
            if showWorkspace { workspace }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red).accessibilityIdentifier("settings.error") }
            }
            Section {
                if !model.profile.username.isEmpty { LabeledContent(L("User"), value: model.profile.username) }
                if typeSize.isAccessibilitySize {
                    Text(model.statusLabel).lineLimit(1).minimumScaleFactor(0.65)
                } else {
                    Label(model.statusLabel, systemImage: model.connected ? "checkmark.shield" : "circle.dashed")
                }
                if model.hasConnectionProfile { LabeledContent(L("System (alternate)"), value: model.hostSystemName) }
                Button(model.connectionRequested ? (model.connected ? L("Disconnect (alternate)") : L("Cancel")) : L("Connect")) {
                    if let onToggle {onToggle()}else if model.connectionRequested {model.disconnect()}else{Task{await model.connect()}}
                }.lineLimit(1).minimumScaleFactor(0.65).accessibilityIdentifier("device.connection.toggle").disabled(!model.connectionRequested && !model.hasConnectionProfile)
            }
            Section {
                NavigationLink { PairingView(model: model) } label: {
                    Text(L("Scan QR Code")).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Section(L("iPhone Key")) {
                if model.profile.private_key.isEmpty && model.scopedStorage("identity") != "identity" {
                    Button(L("Use Existing iPhone Key")){confirmReuseKey=true}
                }
                Button(model.profile.private_key.isEmpty ? L("Create Device Key") : L("Replace Device Key")) { confirmKey = true }
                    .accessibilityIdentifier(model.profile.private_key.isEmpty ? "identity.create" : "identity.replace").disabled(model.connectionRequested)
                if !model.publicKey.isEmpty {
                    DisclosureGroup(L("Public Key")) {
                        Text(model.publicKey).font(.caption.monospaced()).textSelection(.enabled).accessibilityIdentifier("identity.public-key")
                    }.accessibilityIdentifier("identity.details")
                }
            }
            Section {
                Button { importing = true } label: { Label(L("Import Profile…"), systemImage: "square.and.arrow.down") }
                if !model.profile.host_fingerprint.isEmpty {
                    DisclosureGroup(L("Verify Computer Fingerprint")) {
                        Text(model.profile.host_fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup(L("Manual Setup")) {
                    TextField("wss://relay.example.com", text: $model.profile.relay.relay_url).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(L("Route"), text: $model.profile.relay.route).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Token iPhone", text: $model.profile.relay.token)
                    TextField(L("SSH Username"), text: $model.profile.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(L("SHA256:… from your computer"), text: $model.profile.host_fingerprint).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text(L("After making changes, tap Save under Workspace.")).font(.caption)
                }
            }.disabled(model.connectionRequested)
            Section {
                Toggle(L("Connect on Launch"), isOn: Binding(get: { model.automaticConnection }, set: { model.setAutomaticConnection($0) }))
                    .accessibilityIdentifier("connection.automatic")
                Toggle(L("Remember Sign-In for 30 Minutes"), isOn: Binding(get: { model.remembersDeviceAuthorization }, set: { model.setRemembersDeviceAuthorization($0) }))
                    .accessibilityIdentifier("connection.rememberAuthorization")
                Text(L("Access stays active for the rest of the 30 minutes even if you lock your phone."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup(L("Connection Method")) {
                    if model.connectionRequested {
                        Button(L("Disconnect to Make Changes")) {model.disconnect()}.accessibilityIdentifier("lan.disconnect-to-edit")
                    }
                    if model.connected { LabeledContent(L("Currently Using"),value:model.confirmedTransportLabel).accessibilityIdentifier("connection.route") }
                    Button(lanDiscovery.searching ? L("Searching…"):L("Find Computer on Network")){lanDiscovery.start()}.disabled(lanDiscovery.searching)
                    ForEach(lanDiscovery.candidates){candidate in Button{directAddress=candidate.address;lanDiscovery.stop()}label:{VStack(alignment:.leading){Text(candidate.name);Text(candidate.address).font(.caption.monospaced())}}}
                    Text(lanDiscovery.message).font(.caption).foregroundStyle(.secondary)
                    TextField(L("Private address and port"),text:$directAddress).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(model.connectionRequested).accessibilityIdentifier("lan.endpoint")
                    Button(L("LAN Only")) {
                        guard DirectEndpoint.valid(directAddress) else {directError=L("Enter a numeric private IP address and port. Hostnames, public addresses and wildcards aren’t allowed.");return}
                        model.profile.direct_address=directAddress;model.profile.relay_fallback=false;model.save();directError=nil
                    }.disabled(model.connectionRequested)
                    Button(L("LAN with Relay Fallback")) {
                        guard DirectEndpoint.valid(directAddress) else {directError=L("Enter a numeric private address and port.");return}
                        model.profile.direct_address=directAddress;model.profile.relay_fallback=true;model.save();directError=nil
                    }.disabled(model.connectionRequested || model.profile.relay.route.isEmpty || model.profile.relay.token.isEmpty)
                    Button(L("Via Relay")) {model.profile.direct_address=nil;model.profile.relay_fallback=false;model.save();directError=nil}.disabled(model.connectionRequested)
                    LabeledContent(L("Selected"), value: model.profile.direct_address == nil ? L("Via Relay"):model.profile.relay_fallback == true ? L("LAN with Relay Fallback"):L("LAN Only")).font(.caption)
                    if let directError {Text(directError).font(.caption).foregroundStyle(.orange)}
                }
            }
            Section(L("Lock Screen")) {
                if activity.deviceID == model.deviceID {
                    Button(L("Remove ORIUM Activity")) {activity.stop()}
                } else if activity.deviceID != nil {
                    Text(L("Close the other computer’s Live Activity first.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(L("Show Connection Activity")) {activity.start(model)}.disabled(!model.connected)
                }
                if let error=activity.error {Text(error).foregroundStyle(.secondary)}
                Text(L("The computer name and status will be visible.")).font(.caption).foregroundStyle(.secondary)
            }
            if !showWorkspace { workspace }
            Section {
                Button(L("Delete Local Profile"), role: .destructive) { confirmErase = true }
                Text(L("Deleting the profile doesn’t revoke access on the computer.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(20).scrollContentBackground(.hidden).background(ZBackdrop())
        .navigationTitle(model.displayName).navigationBarTitleDisplayMode(.inline)
        .tint(ZColor.accent)
        .onDisappear{lanDiscovery.stop()}
        .onAppear { ports = model.profile.allowed_ports.map(String.init).joined(separator: ",");directAddress=model.profile.direct_address ?? "" }
        .confirmationDialog(L("Use This iPhone’s Existing Key?"),isPresented:$confirmReuseKey, titleVisibility: .visible) {
            Button(L("Use Key")){model.reusePhoneIdentity()}
        }message:{Text(L("The key is copied between secure Keychain entries on this iPhone. The previous profile is kept. Only the public key is authorized on the new computer. The private key never leaves your iPhone."))}
        .confirmationDialog(model.profile.private_key.isEmpty ? L("Create Key on iPhone?") : L("Replace Key on iPhone?"), isPresented: $confirmKey, titleVisibility: .visible) {
            Button(model.profile.private_key.isEmpty ? L("Create") : L("Replace")) { Task { await model.generateIdentity() } }
        } message: {
            Text(model.profile.private_key.isEmpty
                 ? L("The private key stays on this iPhone.")
                 : L("Your previous key will be replaced. Authorize the new key on the computer before connecting."))
        }
        .confirmationDialog(L("Delete Profile from This iPhone?"), isPresented: $confirmErase, titleVisibility: .visible) {
            Button(L("Delete Local Profile"), role: .destructive) { model.erase() }
        } message: {
            Text(L("Deleting the profile doesn’t revoke access on the computer. Open Devices in ORIUM Host to revoke access."))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65536 else { throw ImportError.invalid }
                model.importProfile(try Data(contentsOf: url))
                ports = model.profile.allowed_ports.map(String.init).joined(separator: ",")
            } catch { model.error = L("Couldn’t import the JSON profile.") }
        }
    }
    private var workspace: some View {
        Section(L("Workspace")) {
                TextField(L("Ports, e.g. 8000, 5173"), text: $ports).keyboardType(.numbersAndPunctuation)
                TextField(L("Terminal session name"), text: Binding(get: { model.profile.tmux_session ?? "" }, set: { model.profile.tmux_session = $0.isEmpty ? nil : $0 })).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L("Save")) { savePorts() }
            }.disabled(model.connectionRequested)
    }
    private func savePorts() {
        let parts = ports.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let parsed = parts.compactMap(UInt16.init)
        guard parts.count == parsed.count, parsed.count <= 8, !parsed.contains(0) else { model.error = L("Enter up to eight ports from 1 to 65535."); return }
        model.profile.allowed_ports = Array(Set(parsed)).sorted(); model.save()
    }
    enum ImportError: Error { case invalid }
}
