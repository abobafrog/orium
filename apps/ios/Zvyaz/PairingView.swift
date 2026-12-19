import SwiftUI
import CryptoKit
import LocalAuthentication
import ZvyazFFI
import UIKit

struct PairingView: View {
    @ObservedObject var model: ConnectionModel
    @State private var scanning = false
    @State private var receivedProfile:Data?
    @State private var confirmProfile=false
    @State private var busy = false
    @State private var previousIdleTimer: Bool?
    @State private var message: String?
    @State private var job: Task<Void, Never>?
    @State private var deadlineJob: Task<Void, Never>?
    @State private var handle: UInt64 = 0
    @State private var generation = UUID()
    @State private var authentication: LAContext?
    @Environment(\.scenePhase) private var scenePhase
    private var fingerprint: String? {
        let parts = model.publicKey.split(separator: " ")
        guard parts.count >= 2, parts[0] == "ssh-ed25519", let bytes = Data(base64Encoded: String(parts[1])) else { return nil }
        return "SHA256:" + Data(SHA256.hash(data: bytes)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
    var body: some View {
        List {
            Section(L("1. On your Mac")) {
                Text(L("Create a QR code in ORIUM Host."))
            }
            Section(L("2. On your iPhone")) {
                if model.profile.private_key.isEmpty {
                    Text(L("Your Mac identifies this iPhone by its key."))
                    Button(L("Create Key on iPhone")) { Task { await model.generateIdentity() } }
                        .disabled(busy || model.connectionRequested)
                }
                if let error = model.error { Text(error).foregroundStyle(.red) }
                Button(L("Scan QR Code (alternate)")) { scanning = true }.accessibilityIdentifier("pairing.scan").disabled(busy || model.active || model.profile.private_key.isEmpty || fingerprint == nil || !PairingScanner.supported)
                if !PairingScanner.supported { Text(L("Scanner unavailable. Use a supported iPhone and allow camera access in iOS Settings.")).font(.caption) }
                if model.active { Text(L("Disconnect from the current computer first. Your saved profile stays in place until you receive a new one.")).font(.caption) }
            }
            if let fingerprint { Section(L("3. Compare the codes on both devices")) { Text(fingerprint).font(.caption.monospaced()).textSelection(.enabled) } }
            if busy { Section { ProgressView(L("Waiting for approval on Mac…")); Text(L("Compare the codes and approve the request on your Mac within 5 minutes.")).font(.caption); Button(L("Cancel"), role: .cancel) { cancel(); message = L("Pairing canceled. Your previous profile was kept.") } } }
            if let message { Text(message).textSelection(.enabled) }
        }.navigationTitle(L("Pair with QR Code")).navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $scanning) {
                ZStack(alignment: .topTrailing) {
                    PairingScanner(scanned: { text in scanning = false; pair(text) }, failed: { scanning = false; message = L("Couldn’t open the camera. Check camera access in Settings.") })
                    Button(L("Close")) { scanning = false }.padding().background(.regularMaterial)
                }
            }
            .confirmationDialog(L("Save This Connection?"),isPresented:$confirmProfile, titleVisibility: .visible) {
                Button(L("Save Profile")) {
                    if var data=receivedProfile {model.importProfile(data);data.resetBytes(in:0..<data.count)}
                    receivedProfile=nil
                    message=model.error == nil ? L("Profile saved. Check the connection and terminal."):L("Profile not imported. Your existing data is unchanged.")
                }
                Button(L("Cancel (alternate)"),role:.cancel){clearReceived();message=L("Your previous profile was kept.")}
            } message: {Text(L("This profile belongs to the selected device. If another computer is set up here, cancel and add a separate device on the Home screen first. Your iPhone key will be kept."))}
            .onDisappear { cancel() }
            .onChange(of: scenePhase) { _, value in if value == .background { let interrupted = busy; scanning = false; cancel(); if interrupted { message = L("Pairing stopped when ORIUM went into the background. Your Mac keeps any key you already approved. Create a new QR code and try again with the same iPhone key.") } } }
    }
    private func clearReceived() {
        if receivedProfile != nil {receivedProfile!.resetBytes(in:0..<receivedProfile!.count)}
        receivedProfile=nil;confirmProfile=false
    }
    private func restoreIdleTimer() {
        if let previous = previousIdleTimer { UIApplication.shared.isIdleTimerDisabled = previous; previousIdleTimer = nil }
    }
    private func cancel() {
        restoreIdleTimer()
        deadlineJob?.cancel(); deadlineJob = nil
        clearReceived()
        generation = UUID(); authentication?.invalidate(); authentication = nil
        job?.cancel(); job = nil
        if handle != 0 { zvyaz_pairing_close(handle); handle = 0 }
        busy = false
    }
    private func pair(_ text: String) {
        guard !model.active, !busy else { return }
        let invitation: PairingInvitation
        do { invitation = try PairingInvitation.decodeQR(text) }
        catch { message = L("Invalid or expired QR code. Create a new invitation in ORIUM Host and check both devices’ clocks."); return }
        busy = true; message = nil
        previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let token = UUID(); generation = token
        let remaining = min(300, max(0, Double(invitation.expires_at) - Date().timeIntervalSince1970))
        deadlineJob = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard generation == token, busy else { return }
            cancel(); message = L("Invitation expired. Create a new QR code. Your previous profile and iPhone key were kept.")
        }
        job = Task { @MainActor in
            defer { if generation == token { if handle != 0 { zvyaz_pairing_close(handle); handle = 0 }; busy = false; job = nil; authentication = nil; deadlineJob?.cancel(); deadlineJob = nil; restoreIdleTimer() } }
            do {
                let context = LAContext(); authentication = context
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("Pair this iPhone with the computer")), !Task.isCancelled, generation == token else { return }
                struct Request: Encodable { let invitation: PairingInvitation; let private_key: String }
                var bytes = try JSONEncoder().encode(Request(invitation: invitation, private_key: model.profile.private_key))
                handle = bytes.withUnsafeBytes { zvyaz_pairing_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
                bytes.resetBytes(in: 0..<bytes.count)
                guard handle != 0 else { message = L("Couldn’t start pairing."); return }
                var output = [UInt8](repeating: 0, count: 65536)
                defer { _ = output.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
                while !Task.isCancelled && generation == token {
                    let capacity = output.count
                    let count = zvyaz_pairing_poll(handle, &output, capacity)
                    if count > 0 {
                        receivedProfile=Data(output.prefix(Int(count)));confirmProfile=true
                        message=L("ORIUM Host approved the request. Save the new profile or cancel to keep your current profile.")
                        return
                    }
                    if count < 0 {
                        let reason: String
                        switch count {
                        case -10: reason = L("Couldn’t connect using this invitation.")
                        case -11: reason = L("Couldn’t verify the invitation’s SSH key. Verification remains enabled.")
                        case -12: reason = L("The connection dropped while waiting for approval, or the host declined the request.")
                        case -13: reason = L("Approved, but the profile transfer over SSH didn’t finish.")
                        case -14: reason = L("Invitation expired.")
                        default: reason = L("Request incomplete.")
                        }
                        message = L("Pairing incomplete (%@). ", "\(count)") + reason + L(" Your previous profile was kept.")
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch { if !Task.isCancelled { message = L("Pairing confirmation canceled.") } }
        }
    }
}
