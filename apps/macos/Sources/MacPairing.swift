import SwiftUI
import AppKit
import CryptoKit
import CoreImage.CIFilterBuiltins
import Security
import Darwin

private struct RegisteredDevice: Codable, Identifiable {
    let id: String
    let fingerprint: String
    let expires: Date
    var approvalID:String? = nil
    var publicKey:String? = nil
    var state:String? = nil
    var issuerReservation:String? = nil
    var issuerInstallation:String? = nil
}
private enum PairingSecrets {
    static func query(_ account: String) -> [String: Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"app.zvyaz.pairing",kSecAttrAccount as String:account] }
    static func load() throws -> [RegisteredDevice] {
        var q = query("devices"); q[kSecReturnData as String] = true
        var item: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 16384 else { throw Failure.invalid }
        let records = try JSONDecoder().decode([RegisteredDevice].self, from: bytes)
        guard records.count <= 3 else { throw Failure.invalid }; return records
    }
    static func save(_ records: [RegisteredDevice]) throws {
        guard records.count <= 3 else { throw Failure.invalid }
        let data = try JSONEncoder().encode(records)
        let status = SecItemUpdate(query("devices") as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query("devices"); q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure.invalid }
        } else if status != errSecSuccess { throw Failure.invalid }
    }
    private struct Used: Codable { let route: String; let expires: Double }
    static func consumeRoute(_ route: String, expires: Double) throws {
        var q = query("used-enrollment-routes"); q[kSecReturnData as String] = true
        var item: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &item)
        var used: [Used] = []
        if status != errSecItemNotFound {
            guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 16384 else { throw Failure.invalid }
            used = try JSONDecoder().decode([Used].self, from: bytes)
        }
        used = used.filter { $0.expires > Date().timeIntervalSince1970 }
        guard used.count < 32, !used.contains(where: { $0.route == route }) else { throw Failure.invalid }
        used.append(Used(route: route, expires: expires))
        let data = try JSONEncoder().encode(used)
        let update = SecItemUpdate(query("used-enrollment-routes") as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if update == errSecItemNotFound {
            var item = query("used-enrollment-routes"); item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.invalid }
        } else if update != errSecSuccess { throw Failure.invalid }
    }
    enum Failure: Error { case invalid }
}
// LAN is a shared opaque SSH bridge: changes to one device's permissions
// close all current LAN streams. Reopening remains an explicit owner action.
extension Notification.Name {
    static let oriumLANPermissionChanged = Notification.Name("app.zvyaz.lan-permission-changed")
}
@MainActor func pairingLANDeadline() throws -> Date? {
    let records = try PairingSecrets.load()
    return try LANTrustPolicy.deadline(grants:records.map { .init(expires:$0.expires,revoking:$0.state == "revoking") },now:Date())
}
@MainActor func restorePairedDeviceRoutes(root:HelperController) throws {
    for record in try PairingSecrets.load() where record.expires > Date() && record.state != "revoking" {
        try root.attachDevice(route:record.id,expires:record.expires)
    }
}
private final class PairingFrames: @unchecked Sendable {
    private let lock = NSLock(); private var bytes = Data(); private var dropping = false
    func feed(_ chunk: Data) -> [Data] {
        lock.lock(); defer { lock.unlock() }; var frames: [Data] = []
        for byte in chunk {
            if byte == 10 { if !dropping && !bytes.isEmpty { frames.append(bytes) }; bytes = Data(); dropping = false }
            else if !dropping { if bytes.count < 16384 { bytes.append(byte) } else { bytes = Data(); dropping = true } }
        }
        return frames
    }
}
@MainActor private final class MacPairingModel: ObservableObject {
    @Published var qr: NSImage?
    @Published var fingerprint: String?
    @Published var message = "Нажмите «Создать QR-приглашение» и отсканируйте его новым устройством. Перед первым использованием требуется однократное разрешение выдачи приглашений."
    @Published var command: String?
    @Published var running = false
    @Published var devices: [RegisteredDevice] = []
    private var config: [String: Any]?
    private var process: Process?
    private var input: FileHandle?
    private var reader: FileHandle?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var request: URL?
    private var key: String?
    private var keyExpiry: Date?
    private var existingApproval: RegisteredDevice?
    private weak var root: HelperController?
    private weak var issuer:QRIssuerController?
    private var issuerReservation:String?
    private var issuerInstallation:String?
    @Published var preparing=false
    @Published var approving=false
    @Published var awaitingDelivery=false
    private func authorizedEntry(_ record: RegisteredDevice, in authorized: String) -> Bool {
        guard let key = record.publicKey, let id = record.approvalID else { return false }
        return PairingGrantPolicy.matches(publicKey:key,approvalID:id,expires:record.expires,authorized:authorized)
    }
    func restore(root: HelperController,issuer:QRIssuerController) {
        self.root = root; self.issuer = issuer
        do {
            devices = try PairingSecrets.load()
            if let authorized = try? String(contentsOfFile:"/etc/ssh/zvyaz/authorized_keys",encoding:.utf8) {
                // Repair only the known old invitation association bug: a duplicate
                // revoking row whose exact grant never existed, while the same
                // key/approval ID has a distinct, still valid authorized record.
                let invalid = devices.filter { candidate in
                    candidate.state == "revoking" && !authorizedEntry(candidate,in:authorized)
                    && devices.contains { valid in valid.id != candidate.id && valid.state != "revoking" && valid.expires > Date() && valid.approvalID == candidate.approvalID && valid.publicKey == candidate.publicKey && authorizedEntry(valid,in:authorized) }
                }
                if !invalid.isEmpty {
                    let updated = devices.filter { row in !invalid.contains { $0.id == row.id } }
                    try PairingSecrets.save(updated); devices = updated
                    for row in invalid {
                        root.detachDevice(route:row.id)
                        if let reservation = row.issuerReservation, issuer.installationID == row.issuerInstallation { issuer.cancelAndRevoke(reservation) }
                    }
                }
            }
            for record in devices where record.expires > Date() && record.state != "revoking" { try root.attachDevice(route:record.id,expires:record.expires) }
        } catch { message = "Не удалось прочитать список устройств из Keychain." }
    }
    func importPreparation() {
        guard !running,!preparing,devices.count<3 else{return}
        let panel=NSOpenPanel();panel.allowsMultipleSelection=false;panel.canChooseDirectories=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let values=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
            guard values.isSymbolicLink != true,(values.fileSize ?? 65537)<=65536,(try FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as? NSNumber)?.intValue==0o600 else{throw PairingSecrets.Failure.invalid}
            try acceptPreparation(Data(contentsOf:url))
        }catch {message="Подготовка отклонена или истекла. Создайте новое приглашение. Существующие ключи и профили сохранены."}
    }
    private func acceptPreparation(_ data:Data)throws {
            guard data.count<=65536,var object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                  object["version"] as? Int == 1,
                  let permanent = object.removeValue(forKey: "permanent_mac") as? [String: String],
                  let expiry = object.removeValue(forKey: "trust_expires_at") as? Double,
                  let connection = object["connection"] as? [String: Any], connection["username"] as? String == NSUserName(),
                  let relay = connection["relay"] as? [String: String], relay["route"] == permanent["route"], relay["relay_url"] == permanent["relay_url"], relay["token"] != permanent["token"],
                  let ports = connection["allowed_ports"] as? [Int], !ports.contains(where: { $0 != 8000 }),
                  expiry > Date().timeIntervalSince1970, expiry <= Date().addingTimeInterval(30*86400).timeIntervalSince1970,
                  let ephemeralExpiry = object["expires_at"] as? Double, ephemeralExpiry > Date().timeIntervalSince1970, ephemeralExpiry <= Date().addingTimeInterval(300).timeIntervalSince1970 else { throw PairingSecrets.Failure.invalid }
            let publicKey = try String(contentsOfFile: "/etc/ssh/zvyaz/ssh_host_ed25519_key.pub", encoding: .utf8).split(separator: " ")
            guard publicKey.count >= 2, let publicBytes = Data(base64Encoded: String(publicKey[1])) else { throw PairingSecrets.Failure.invalid }
            let actualPin = "SHA256:" + Data(SHA256.hash(data: publicBytes)).base64EncodedString().replacingOccurrences(of: "=", with: "")
            guard connection["host_fingerprint"] as? String == actualPin else { throw PairingSecrets.Failure.invalid }
            guard let temporary = object["enrollment_mac"] as? [String:String], let temporaryRoute = temporary["route"], temporaryRoute.count == 32,
                  let permanentRoute = permanent["route"], root?.routeInUse(permanentRoute) == false, root?.routeInUse(temporaryRoute) == false else { throw PairingSecrets.Failure.invalid }
            try PairingSecrets.consumeRoute(temporaryRoute, expires: ephemeralExpiry)
            // Finish the previous invitation against its own configuration;
            // never associate its installed key with the next invitation route.
            stop()
            config = ["permanent_mac":permanent,"trust_expires_at":expiry]
            keyExpiry = Date(timeIntervalSince1970: expiry)
            try launch(try JSONSerialization.data(withJSONObject: object))
    }
    func generate(using issuer:QRIssuerController) async {
        guard !running,!preparing,devices.count<3,let root,root.running,let origin=root.pairingRelayOrigin,issuer.configured else {message="Для кнопки выдачи нужна однократная настройка ограниченного ключа сервера ниже и запущенный помощник.";return}
        preparing=true;message="Создаю одноразовое приглашение…";defer{preparing=false}
        let installation=issuer.installationID
        let current=generation
        var reservation:String?
        do {
            let reply=try await issuer.perform("issue")
            guard let id=reply["reservation"] as? String,let temporary=reply["temporary"] as? [String:Any],let permanent=reply["permanent"] as? [String:Any] else{throw PairingSecrets.Failure.invalid}
            reservation=id
            guard root.running,generation==current,issuer.installationID==installation else{throw PairingSecrets.Failure.invalid}
            let fields=try String(contentsOfFile:"/etc/ssh/zvyaz/ssh_host_ed25519_key.pub",encoding:.utf8).split(separator:" ")
            guard fields.count>=2,let bytes=Data(base64Encoded:String(fields[1])) else{throw PairingSecrets.Failure.invalid}
            let host="SHA256:"+Data(SHA256.hash(data:bytes)).base64EncodedString().replacingOccurrences(of:"=",with:"")
            func role(_ value:[String:Any],_ name:String)throws->[String:String] {
                guard let route=value["route"] as? String,let token=value[name+"_token"] as? String else{throw PairingSecrets.Failure.invalid}
                return ["relay_url":origin,"route":route,"token":token]
            }
            guard let expiry=temporary["expires_at"] as? NSNumber,let trust=permanent["expires_at"] as? NSNumber else{throw PairingSecrets.Failure.invalid}
            let connection:[String:Any]=["version":1,"relay":try role(permanent,"phone"),"username":NSUserName(),"host_fingerprint":host,"allowed_ports":[8000],"tmux_session":"zvyaz"]
            let manifest:[String:Any]=["version":1,"enrollment_mac":try role(temporary,"mac"),"enrollment_phone":try role(temporary,"phone"),"expires_at":expiry,"permanent_mac":try role(permanent,"mac"),"trust_expires_at":trust,"connection":connection]
            try acceptPreparation(JSONSerialization.data(withJSONObject:manifest))
            self.issuer=issuer;issuerReservation=id;issuerInstallation=installation
        }catch {
            if let reservation {_ = try? await issuer.perform("cancel",reservation:reservation)}
            message="Не удалось создать приглашение. Проверьте однократное разрешение ключа, fingerprint сервера и лимит устройств. Профили компьютеров не менялись."
        }
    }
    private func launch(_ data: Data) throws {
        let current = UUID(); generation = current
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "zvyaz-pairing-agent") else { throw PairingSecrets.Failure.invalid }
        let child = Process(); let stdin = Pipe(); let stdout = Pipe()
        child.executableURL = executable; child.arguments = ["--supervised"]; child.standardInput = stdin; child.standardOutput = stdout; child.standardError = FileHandle.nullDevice
        let frames = PairingFrames(); let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(4))
        reader = stdout.fileHandleForReading
        stdout.fileHandleForReading.readabilityHandler = { handle in
            var bytes=[UInt8](repeating:0,count:1024)
            let count=Darwin.read(handle.fileDescriptor,&bytes,bytes.count)
            if count<0 && errno==EINTR {return}
            guard count>0 else {handle.readabilityHandler=nil;continuation.finish();return}
            for frame in frames.feed(Data(bytes.prefix(count))) {continuation.yield(frame)}
        }
        task = Task { [weak self] in
            for await frame in stream {
                guard let self, self.generation == current, !Task.isCancelled else { return }
                self.event(frame)
            }
        }
        child.terminationHandler = { [weak self] _ in Task { @MainActor in
            guard let self, self.generation == current else { return }
            self.running = false; self.qr = nil; self.input = nil; self.reader?.readabilityHandler = nil
        } }
        try child.run(); process = child; input = stdin.fileHandleForWriting; running = true
        var length = UInt32(data.count).littleEndian; var payload = withUnsafeBytes(of: &length) { Data($0) }; payload.append(data)
        let writer = stdin.fileHandleForWriting
        Task.detached { try? writer.write(contentsOf: payload) }
    }
    private func event(_ data: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = value["type"] as? String else { return }
        switch type {
        case "invitation":
            guard let text = value["qr"] as? String, text.utf8.count <= 6000 else { return }
            let filter = CIFilter.qrCodeGenerator(); filter.message = Data(text.utf8); filter.correctionLevel = "M"
            if let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)), let image = CIContext().createCGImage(output, from: output.extent) { qr = NSImage(cgImage: image, size: NSSize(width: 240,height: 240)) }
            message = "Сканируйте камерой ORIUM на новом iPhone. Приватные ключи не передаются."
        case "candidate":
            guard let fingerprint = value["fingerprint"] as? String, let key = value["public_key"] as? String, key.utf8.count < 256 else { return }
            self.fingerprint = fingerprint; self.key = key; qr = nil
            do { try makePublicRequest() } catch { message = "Не удалось подготовить публичный запрос SSH. Отмените приглашение." }
        case "delivered":
            finishDelivery()
            message = "Профиль передан iPhone по SSH. Сохраните его на телефоне и проверьте подключение."; qr = nil
        case "failed": message = "Получение профиля не подтверждено. Разрешённый SSH-ключ сохранён. Создайте новый QR и повторите с тем же ключом iPhone; sudo повторять не нужно."; qr = nil
        default: break
        }
    }
    private func finishDelivery() {
        guard let config, let permanent = config["permanent_mac"] as? [String:String], let route = permanent["route"],
              let current = devices.first(where: { $0.id == route }) else { return }
        // Retire old routes for this exact OS key only after receipt. The SSH
        // permission and its original expiry remain unchanged.
        let superseded = devices.filter { $0.id != route && $0.publicKey == current.publicKey && $0.approvalID == current.approvalID && $0.state != "revoking" }
        var updated = devices.filter { record in !superseded.contains(where: { $0.id == record.id }) }
        if let index = updated.firstIndex(where: { $0.id == route }) { updated[index].state = "active" }
        do { try PairingSecrets.save(updated); devices = updated }
        catch { message = "Профиль получен, но список устройств не сохранён. Проверьте Keychain."; return }
        for previous in superseded {
            root?.detachDevice(route:previous.id)
            if let reservation = previous.issuerReservation, let issuer, issuer.installationID == previous.issuerInstallation { issuer.cancelAndRevoke(reservation) }
        }
    }
    private func makePublicRequest() throws {
        guard let key, let fingerprint, let expiry = keyExpiry else { throw PairingSecrets.Failure.invalid }
        if let existing = devices.first(where: { $0.fingerprint == fingerprint && $0.publicKey == key && $0.state != "revoking" && $0.expires > Date() && $0.approvalID != nil }) {
            existingApproval = existing
            keyExpiry = min(expiry, existing.expires)
            command = nil
            message = "Этот ключ уже разрешён. Сверьте fingerprint с iPhone и подтвердите повторную выдачу профиля. Новая sudo-команда не нужна; срок SSH-доверия не продлевается."
            return
        }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zvyaz/PairingRequests", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        let id = UUID().uuidString.lowercased(); let url = folder.appendingPathComponent(id + ".json")
        let object: [String: Any] = ["version":1,"id":id,"user":NSUserName(),"public_key":key,"fingerprint":fingerprint,"expires_at":Int(expiry.timeIntervalSince1970)]
        let data = try JSONSerialization.data(withJSONObject: object)
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o600); guard fd >= 0 else { throw PairingSecrets.Failure.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true); try file.write(contentsOf: data); try file.close()
        request = url
        guard let script = Bundle.main.url(forResource: "approve-ssh-device", withExtension: "py") else { throw PairingSecrets.Failure.invalid }
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        command = "sudo /usr/bin/python3 " + quote(script.path) + " " + quote(url.path)
        message = "Сверьте этот fingerprint с iPhone. Для добавления НОВОГО публичного ключа в выделенный SSH-файл выполните команду ниже вручную в Терминале. Она создаёт резервную копию; VPN/службы/firewall не меняет. Затем подтвердите установленный ключ."
    }
    func approve() async {
        guard !approving else{return};approving=true;defer{approving=false}
        let current=generation
        do {
            guard let root, root.running, let key, let fingerprint, let expiry = keyExpiry, expiry > Date(),
                  let config, let permanent = config["permanent_mac"] as? [String: String], let route = permanent["route"], route.count == 32 else { throw PairingSecrets.Failure.invalid }
            let id: String
            if let existingApproval, let previousID = existingApproval.approvalID { id = previousID }
            else {
                guard let request, let requestData = try JSONSerialization.jsonObject(with: Data(contentsOf: request)) as? [String: Any], let requestID = requestData["id"] as? String else { throw PairingSecrets.Failure.invalid }
                id = requestID
            }
            let authorized = try String(contentsOfFile: "/etc/ssh/zvyaz/authorized_keys", encoding: .utf8)
            guard PairingGrantPolicy.matches(publicKey:key,approvalID:id,expires:expiry,authorized:authorized) else { throw PairingSecrets.Failure.invalid }
            guard !devices.contains(where: { $0.id == route }), devices.count < 3 else { throw PairingSecrets.Failure.invalid }
            if let reservation=issuerReservation {
                guard let issuer,issuer.installationID==issuerInstallation else{throw PairingSecrets.Failure.invalid}
                _=try await issuer.perform("commit",reservation:reservation)
                guard generation==current,root.running else{throw PairingSecrets.Failure.invalid}
            }
            let updated = devices + [RegisteredDevice(id:route,fingerprint:fingerprint,expires:expiry,approvalID:id,publicKey:key,state:"awaiting-profile",issuerReservation:issuerReservation,issuerInstallation:issuerInstallation)]
            try root.attachDevice(route: route, expires: expiry, data: JSONSerialization.data(withJSONObject: permanent))
            try PairingSecrets.save(updated); devices = updated
            try send(["type":"approve","fingerprint":fingerprint]); command = nil; awaitingDelivery = true
            message = "Ключ подтверждён. Передаю профиль iPhone — оставьте ORIUM открытым на телефоне."
        } catch { message = "Подтверждение остановлено. Проверьте fingerprint, установку ключа, запуск основного помощника и Keychain." }
    }
    @Published var revokingID:String?
    @Published var revokeCommand:String?
    func beginRevoke(_ record:RegisteredDevice) {
        guard let id=record.approvalID,let key=record.publicKey,id.count==36,key.utf8.count<256,let root else {message="У старой записи нет данных выделенного SSH-ключа. Требуется ручная проверка владельцем.";return}
        do {
            var updated=devices
            guard let index=updated.firstIndex(where:{$0.id==record.id}) else{return}
            updated[index].state="revoking";try PairingSecrets.save(updated);devices=updated
            NotificationCenter.default.post(name:.oriumLANPermissionChanged,object:nil)
            root.detachDevice(route:record.id)
            if let reservation=record.issuerReservation,let issuer,issuer.installationID==record.issuerInstallation {Task{_ = try? await issuer.perform("cancel",reservation:reservation)}}
            let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zvyaz/PairingRequests")
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let meta=try FileManager.default.attributesOfItem(atPath:folder.path)
            guard meta[.type] as? FileAttributeType == .typeDirectory,(meta[.ownerAccountID] as? NSNumber)?.uint32Value==getuid(),(meta[.posixPermissions] as? NSNumber)?.intValue==0o700 else{throw PairingSecrets.Failure.invalid}
            let file=folder.appendingPathComponent(id+".revoke.json")
            let object:[String:Any]=["version":1,"id":id,"user":NSUserName(),"public_key":key,"fingerprint":record.fingerprint,"expires_at":Int(record.expires.timeIntervalSince1970)]
            let data=try JSONSerialization.data(withJSONObject:object,options:.sortedKeys)
            let fd=open(file.path,O_CREAT | O_EXCL | O_WRONLY,0o600)
            if fd>=0 {let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);try handle.write(contentsOf:data);try handle.close()}
            else {
                let fd=open(file.path,O_RDONLY | O_NOFOLLOW);guard fd>=0 else{throw PairingSecrets.Failure.invalid}
                let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);var info=stat();guard fstat(fd,&info)==0,info.st_uid==getuid(),info.st_nlink==1,info.st_size<=4096,info.st_mode & 0o077==0,try handle.readToEnd()==data else{throw PairingSecrets.Failure.invalid}
            }
            guard let script=Bundle.main.url(forResource:"approve-ssh-device",withExtension:"py") else{throw PairingSecrets.Failure.invalid}
            func quote(_ text:String)->String {"'"+text.replacingOccurrences(of:"'",with:"'\\''")+"'"}
            revokeCommand="sudo /usr/bin/python3 "+quote(script.path)+" "+quote(file.path)+" --revoke";revokingID=record.id
            message="Маршрут устройства остановлен. Для полного отзыва удалите только его выделенный SSH-ключ командой ниже; исходный ключ владельца сохраняется."
        }catch {message="Маршрут приостановлен. Подготовка полного отзыва не завершена; проверьте выделенный ключ вручную."}
    }
    func confirmRevoke() {
        guard let id=revokingID,let record=devices.first(where:{$0.id==id}),let key=record.publicKey else{return}
        do {
            let authorized=try String(contentsOfFile:"/etc/ssh/zvyaz/authorized_keys",encoding:.utf8)
            guard !authorized.contains(key) else{message="SSH-ключ ещё разрешён. Выполните команду отзыва и повторите проверку.";return}
            let updated=devices.filter{$0.id != id};try PairingSecrets.save(updated);devices=updated;revokingID=nil;revokeCommand=nil
            message="Выделенный SSH-ключ удалён, маршрут Host остановлен. Маршрут Relay удаляется администратором либо по сроку TTL; он не заменяет проверку ключа SSH."
        }catch{message="Не удалось подтвердить отзыв SSH-ключа. Доступ не отмечен полностью отозванным."}
    }
    private func send(_ object: [String: Any]) throws {
        guard let input else { throw PairingSecrets.Failure.invalid }
        var data = try JSONSerialization.data(withJSONObject: object); data.append(10); try input.write(contentsOf: data)
    }
    func stop() {
        if let reservation=issuerReservation,!devices.contains(where:{$0.issuerReservation==reservation}),let issuer {
            issuer.cancelAndRevoke(reservation)
        }else if preparing {issuer?.cancelCurrentRequest()}
        if let key,let fingerprint,let expiry=keyExpiry,let request,
           let config,let permanent=config["permanent_mac"] as? [String:String],let route=permanent["route"],!devices.contains(where:{$0.id==route}),
           let data=try? Data(contentsOf:request),let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let id=object["id"] as? String,
           let authorized=try? String(contentsOfFile:"/etc/ssh/zvyaz/authorized_keys",encoding:.utf8),authorized.contains(key+" zvyaz-device:"+id) {
            let pending=RegisteredDevice(id:route,fingerprint:fingerprint,expires:expiry,approvalID:id,publicKey:key,state:"revoking",issuerReservation:issuerReservation,issuerInstallation:issuerInstallation)
            if (try? PairingSecrets.save(devices+[pending])) != nil {devices.append(pending)}
        }
        issuerReservation=nil;issuerInstallation=nil
        generation = UUID(); try? input?.close(); input = nil
        process?.terminate(); process = nil; reader?.readabilityHandler = nil; try? reader?.close(); reader = nil
        task?.cancel(); task = nil; qr = nil; running = false; fingerprint = nil; command = nil; request = nil; key = nil; keyExpiry = nil; config = nil; existingApproval = nil; awaitingDelivery = false
    }
}
struct MacPairingPanel: View {
    @ObservedObject var root: HelperController
    @StateObject private var model = MacPairingModel()
    @StateObject private var issuer=QRIssuerController()
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Новое устройство через QR").font(.title2.bold())
            Text(model.message).textSelection(.enabled)
            if let qr = model.qr { Image(nsImage: qr).interpolation(.none).resizable().scaledToFit().frame(width: 240,height:240).padding(12).background(.white, in: RoundedRectangle(cornerRadius: 16)).privacySensitive() }
            if let fingerprint = model.fingerprint { Text(fingerprint).font(.body.monospaced()).textSelection(.enabled) }
            if let command = model.command { Text(command).font(.caption.monospaced()).textSelection(.enabled) }
            if model.fingerprint != nil && model.running && !model.awaitingDelivery {
                Button(model.command == nil ? "Fingerprint совпадает — выдать профиль повторно" : "Ключ установлен и fingerprint совпадает — подтвердить") {Task{await model.approve()}}.disabled(!root.running || model.approving || issuer.busy)
            }
            Button(model.preparing ? "Создаю приглашение…":"Создать QR-приглашение"){Task{await model.generate(using:issuer)}}.buttonStyle(.borderedProminent).disabled(model.running || model.preparing || issuer.busy || model.devices.count>=3 || !root.running)
            DisclosureGroup("Однократная настройка выдачи приглашений"){QRIssuerSetupPanel(issuer:issuer).disabled(model.running || model.preparing)}
            DisclosureGroup("Ручная подготовка для администратора") {HStack { Button("Импортировать подготовку приглашения…") { model.importPreparation() }.disabled(model.running || model.preparing || issuer.busy || model.devices.count >= 3); if model.running { Button("Отменить", role: .cancel) { model.stop() } } }}
            if model.running {Button("Отменить приглашение",role:.cancel){model.stop()}}
            Text("Создание маршрутов ограничено отдельным серверным разрешением. Закрытие этого раздела отменяет незавершённое приглашение. Остановка основного помощника также останавливает маршруты добавленных устройств.").font(.caption).foregroundStyle(.secondary)
            if let command=model.revokeCommand {Text(command).font(.caption.monospaced()).textSelection(.enabled);Button("Ключ отозван — проверить"){model.confirmRevoke()}}
            ForEach(model.devices) { device in
                VStack(alignment:.leading,spacing:10) {
                    Text(device.fingerprint).font(.caption.monospaced())
                    Text("Срок: \(device.expires.formatted(date:.abbreviated,time:.shortened))").font(.caption)
                    Text(device.state=="revoking" ? "Отзыв ожидает удаления SSH-ключа":device.state=="awaiting-profile" ? "Ключ разрешён, получение профиля не подтверждено":"Доверенное устройство").font(.caption).foregroundStyle(.secondary)
                    Button(device.state=="revoking" ? "Продолжить отзыв":"Отозвать доступ…",role:.destructive){model.beginRevoke(device)}
                }
            }
        }.onAppear { model.restore(root: root,issuer:issuer) }.onDisappear { model.stop() }
            .onReceive(root.$running) { running in if !running { model.stop() } }
    }
}
