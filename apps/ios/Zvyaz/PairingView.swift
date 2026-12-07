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
            Section("Подключение по QR") {
                Text("Откройте QR-приглашение в ORIUM Host на Mac. Приглашение действует до 5 минут; приватный ключ остаётся на iPhone.")
                if model.profile.private_key.isEmpty {
                    Button("Создать ключ этого iPhone") { Task { await model.generateIdentity() } }.disabled(busy)
                }
                Button("Сканировать QR-приглашение") { scanning = true }.disabled(busy || model.active || model.profile.private_key.isEmpty || fingerprint == nil || !PairingScanner.supported)
                if !PairingScanner.supported { Text("Сканер недоступен. Нужен поддерживаемый iPhone и разрешение камеры в настройках iOS.").font(.caption) }
                if model.active { Text("Сначала отключитесь от текущего компьютера. Сохранённый профиль не меняется до успешного получения нового.").font(.caption) }
            }
            if let fingerprint { Section("Ключ этого iPhone — сверьте в ORIUM Host") { Text(fingerprint).font(.caption.monospaced()).textSelection(.enabled) } }
            if busy { Section { ProgressView("Ожидание разрешения на Mac…"); Text("Оставьте этот экран открытым, сверьте ключ и подтвердите запрос в ORIUM Host. Пока идёт сопряжение, экран iPhone не гаснет. Ожидание ограничено сроком QR — до 5 минут.").font(.caption); Button("Отменить", role: .cancel) { cancel(); message = "Сопряжение отменено. Прежний профиль сохранён." } } }
            if let message { Text(message).textSelection(.enabled) }
            Text("На компьютере нужно отдельно разрешить новый ключ SSH и подготовить постоянный маршрут. Получение профиля не доказывает работоспособность постоянного SSH; после этого проверьте подключение.").font(.caption)
        }.navigationTitle("QR-сопряжение")
            .sheet(isPresented: $scanning) {
                ZStack(alignment: .topTrailing) {
                    PairingScanner(scanned: { text in scanning = false; pair(text) }, failed: { scanning = false; message = "Не удалось открыть камеру. Проверьте разрешение iOS." })
                    Button("Закрыть") { scanning = false }.padding().background(.regularMaterial)
                }
            }
            .confirmationDialog("Сохранить полученное подключение?",isPresented:$confirmProfile) {
                Button("Сохранить профиль") {
                    if var data=receivedProfile {model.importProfile(data);data.resetBytes(in:0..<data.count)}
                    receivedProfile=nil
                    message=model.error == nil ? "Профиль сохранён. Проверьте подключение и терминал.":"Профиль не импортирован. Прежние данные сохранены."
                }
                Button("Отмена",role:.cancel){clearReceived();message="Прежний профиль сохранён."}
            } message: {Text("Профиль относится к выбранной записи устройства. Если здесь уже настроен другой компьютер, отмените и сначала добавьте отдельное устройство на главном экране. Ключ iPhone сохраняется.")}
            .onDisappear { cancel() }
            .onChange(of: scenePhase) { _, value in if value == .background { let interrupted = busy; scanning = false; cancel(); if interrupted { message = "Сопряжение остановлено после сворачивания приложения. Уже подтверждённый ключ сохранён на Mac. Создайте новый QR и повторите с тем же ключом iPhone." } } }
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
        catch { message = "Неверный или истёкший QR. Создайте новое приглашение в ORIUM Host и проверьте часы устройств."; return }
        busy = true; message = nil
        previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let token = UUID(); generation = token
        let remaining = min(300, max(0, Double(invitation.expires_at) - Date().timeIntervalSince1970))
        deadlineJob = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard generation == token, busy else { return }
            cancel(); message = "Истёк срок приглашения. Создайте новый QR; прежний профиль и ключ iPhone сохранены."
        }
        job = Task { @MainActor in
            defer { if generation == token { if handle != 0 { zvyaz_pairing_close(handle); handle = 0 }; busy = false; job = nil; authentication = nil; deadlineJob?.cancel(); deadlineJob = nil; restoreIdleTimer() } }
            do {
                let context = LAContext(); authentication = context
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Сопрячь этот iPhone с компьютером"), !Task.isCancelled, generation == token else { return }
                struct Request: Encodable { let invitation: PairingInvitation; let private_key: String }
                var bytes = try JSONEncoder().encode(Request(invitation: invitation, private_key: model.profile.private_key))
                handle = bytes.withUnsafeBytes { zvyaz_pairing_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
                bytes.resetBytes(in: 0..<bytes.count)
                guard handle != 0 else { message = "Не удалось начать сопряжение."; return }
                var output = [UInt8](repeating: 0, count: 65536)
                defer { _ = output.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
                while !Task.isCancelled && generation == token {
                    let capacity = output.count
                    let count = zvyaz_pairing_poll(handle, &output, capacity)
                    if count > 0 {
                        receivedProfile=Data(output.prefix(Int(count)));confirmProfile=true
                        message="ORIUM Host подтвердил запрос. Сохраните полученный профиль или отмените без изменения прежнего."
                        return
                    }
                    if count < 0 {
                        let reason: String
                        switch count {
                        case -10: reason = "Не удалось установить транспортное соединение с приглашением."
                        case -11: reason = "Не завершена проверка SSH-ключа приглашения. Проверка не отключалась."
                        case -12: reason = "Соединение прервалось во время ожидания разрешения Host либо запрос отклонён."
                        case -13: reason = "Разрешение получено, но передача профиля по SSH не завершилась."
                        case -14: reason = "Истёк срок приглашения."
                        default: reason = "Запрос не завершён."
                        }
                        message = "Сопряжение не завершено (\(count)). " + reason + " Прежний профиль сохранён."
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch { if !Task.isCancelled { message = "Подтверждение сопряжения отменено." } }
        }
    }
}
