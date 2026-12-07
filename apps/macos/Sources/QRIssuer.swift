import Foundation
import SwiftUI
import Security
import AppKit
import Darwin

private final class IssuerIPCJob:@unchecked Sendable {
    private let lock=NSLock()
    private var child:Process?
    private var cancelled=false
    func cancel(){lock.lock();cancelled=true;let process=child;lock.unlock();if process?.isRunning==true {process?.terminate()}}
    private func isCancelled()->Bool {lock.lock();defer{lock.unlock()};return cancelled}
    func run(mode:String,payload:Data?) throws -> Data {
        guard let executable=Bundle.main.url(forAuxiliaryExecutable:"zvyaz-pairing-agent") else{throw QRIssuerFailure.unavailable}
        let process=Process(),input=Pipe(),output=Pipe()
        process.executableURL=executable;process.arguments=[mode];process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        lock.lock()
        if cancelled {lock.unlock();throw CancellationError()}
        do {try process.run();child=process;lock.unlock()}catch{lock.unlock();throw error}
        defer {if process.isRunning {process.terminate()};try? input.fileHandleForWriting.close();try? output.fileHandleForReading.close()}
        if let payload {
            guard payload.count<=8192 else{throw QRIssuerFailure.invalid}
            var size=UInt32(payload.count).littleEndian;var frame=withUnsafeBytes(of:&size){Data($0)};frame.append(payload)
            try input.fileHandleForWriting.write(contentsOf:frame)
        }
        let fd=output.fileHandleForReading.fileDescriptor
        let deadline=Date().addingTimeInterval(40);var data=Data()
        while Date()<deadline {
            if isCancelled(){throw CancellationError()}
            var item=pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            let ready=poll(&item,1,100)
            if ready<0 {if errno==EINTR {continue};throw QRIssuerFailure.unavailable}
            if ready==0 {continue}
            var bytes=[UInt8](repeating:0,count:2048)
            let count=Darwin.read(fd,&bytes,bytes.count)
            if count==0 {break}
            guard count>0,data.count+count<=32768 else{throw QRIssuerFailure.invalid};data.append(contentsOf:bytes.prefix(count))
        }
        while process.isRunning && Date()<deadline {if isCancelled(){throw CancellationError()};Thread.sleep(forTimeInterval:0.01)}
        guard !process.isRunning,process.terminationStatus==0,!data.isEmpty else{throw QRIssuerFailure.unavailable}
        return data
    }
}
private enum QRIssuerFailure:Error {case invalid,unavailable}
private func issuerIPC(mode:String,payload:Data?=nil) async throws -> Data {
    let job=IssuerIPCJob()
    return try await withTaskCancellationHandler(operation:{try await Task.detached {try job.run(mode:mode,payload:payload)}.value},onCancel:{job.cancel()})
}
private struct IssuerProfile:Codable {
    var version=1
    let id:String
    let privateKey:String
    let publicKey:String
    var server:String
    var username:String
    var pin:String
    let expiresAt:Int
}
@MainActor final class QRIssuerController:ObservableObject {
    @Published var server=""
    @Published var username=""
    @Published var pin=""
    @Published private(set) var publicKey=""
    @Published private(set) var publicRequestPath:String?
    @Published private(set) var busy=false
    @Published var message="Однократная настройка выдачи приглашений: отдельный SSH-ключ без shell, PTY и перенаправления портов."
    private var profile:IssuerProfile?
    private var rpc:Task<Data,Error>?
    private static let service="app.zvyaz.qr-issuer"
    private static var query:[String:Any] {[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:"installation"]}
    var installationID:String? {profile?.id}
    var configured:Bool {profile != nil && !server.isEmpty && !username.isEmpty && !pin.isEmpty}
    init(){
        do {
            var query=Self.query;query[kSecReturnData as String]=true;var value:CFTypeRef?
            let status=SecItemCopyMatching(query as CFDictionary,&value)
            if status==errSecItemNotFound {return}
            guard status==errSecSuccess,let data=value as? Data,data.count<=16384 else{throw QRIssuerFailure.invalid}
            let saved=try JSONDecoder().decode(IssuerProfile.self,from:data)
            guard saved.version==1,saved.id.count==32,saved.publicKey.hasPrefix("ssh-ed25519 "),saved.privateKey.utf8.count<=16384 else{throw QRIssuerFailure.invalid}
            profile=saved;server=saved.server;username=saved.username;pin=saved.pin;publicKey=saved.publicKey
            publicRequestPath=requestURL(saved.id).path
        }catch {message="Не удалось прочитать отдельный ключ выдачи приглашений. Существующие профили устройств не изменены."}
    }
    private func requestURL(_ id:String)->URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ORIUM/IssuerRequests/"+id+".public.json")}
    private func save(_ value:IssuerProfile)throws {
        let data=try JSONEncoder().encode(value)
        let status=SecItemUpdate(Self.query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status==errSecItemNotFound {
            var query=Self.query;query[kSecValueData as String]=data;query[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(query as CFDictionary,nil)==errSecSuccess else{throw QRIssuerFailure.unavailable}
        }else if status != errSecSuccess {throw QRIssuerFailure.unavailable}
        profile=value;publicKey=value.publicKey
    }
    func prepareIdentity() async {
        guard !busy else{return};busy=true;defer{busy=false}
        do {
            if profile==nil {
                let data=try await issuerIPC(mode:"--issuer-keygen")
                guard let identity=try JSONSerialization.jsonObject(with:data) as? [String:String],let secret=identity["private_key"],let key=identity["public_key"],key.hasPrefix("ssh-ed25519 "),secret.utf8.count<=16384 else{throw QRIssuerFailure.invalid}
                try save(IssuerProfile(id:UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased(),privateKey:secret,publicKey:key,server:server,username:username,pin:pin,expiresAt:Int(Date().addingTimeInterval(30*86400).timeIntervalSince1970)))
            }
            guard let profile else{throw QRIssuerFailure.invalid}
            let file=requestURL(profile.id),folder=file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var info=stat();guard lstat(folder.path,&info)==0,info.st_mode&S_IFMT==S_IFDIR,info.st_uid==getuid(),info.st_mode&0o077==0 else{throw QRIssuerFailure.invalid}
            if !FileManager.default.fileExists(atPath:file.path) {
                let data=try JSONSerialization.data(withJSONObject:["version":1,"id":profile.id,"public_key":profile.publicKey,"expires_at":profile.expiresAt])
                let fd=open(file.path,O_CREAT|O_EXCL|O_WRONLY,0o600);guard fd>=0 else{throw QRIssuerFailure.invalid}
                let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);try handle.write(contentsOf:data);try handle.close()
            }
            publicRequestPath=file.path;message="Публичный запрос готов. Приватный ключ хранится только в Keychain. Владелец сервера однократно разрешает этот ключ для ограниченной команды выдачи приглашений."
        }catch {message="Не удалось подготовить отдельный ключ. Существующие ключи и профили устройств не заменялись."}
    }
    func saveServer() {
        guard !busy,let profile,server.count<=128,username.count<=64,username.range(of:"^[A-Za-z0-9_.-]+$",options:.regularExpression) != nil,pin.range(of:"^SHA256:[A-Za-z0-9+/]{43}$",options:.regularExpression) != nil else{message="Проверьте числовой адрес SSH, аккаунт и независимо сверенный fingerprint сервера.";return}
        do {try save(IssuerProfile(id:profile.id,privateKey:profile.privateKey,publicKey:profile.publicKey,server:server,username:username,pin:pin,expiresAt:profile.expiresAt));message="Параметры сохранены в Keychain. Разрешение сервером проверяется при создании приглашения."}
        catch {message="Keychain не сохранил параметры выдачи приглашений."}
    }
    func cancelCurrentRequest(){rpc?.cancel()}
    func cancelAndRevoke(_ reservation:String) {
        let pending=rpc;pending?.cancel()
        Task{_ = await pending?.result;_ = try? await self.perform("cancel",reservation:reservation)}
    }
    func perform(_ action:String,reservation:String?=nil) async throws -> [String:Any] {
        guard !busy,let profile,profile.server==server,profile.username==username,profile.pin==pin,configured,profile.expiresAt>Int(Date().timeIntervalSince1970) else{throw QRIssuerFailure.unavailable}
        busy=true;defer{rpc=nil;busy=false}
        var operation:[String:Any]=["action":action];if let reservation {operation["reservation"]=reservation}
        let payload=try JSONSerialization.data(withJSONObject:["version":1,"server":profile.server,"username":profile.username,"host_fingerprint":profile.pin,"private_key":profile.privateKey,"expires_at":profile.expiresAt,"operation":operation])
        let job=Task{try await issuerIPC(mode:"--issuer-request",payload:payload)}
        rpc=job
        let data=try await job.value
        guard let reply=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw QRIssuerFailure.invalid}
        return reply
    }
}
struct QRIssuerSetupPanel:View {
    @ObservedObject var issuer:QRIssuerController
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(issuer.message).font(.caption).foregroundStyle(.secondary)
            Button(issuer.publicKey.isEmpty ? "Подготовить отдельный ключ выдачи":"Показать публичный запрос") {Task{await issuer.prepareIdentity()}}.disabled(issuer.busy)
            if !issuer.publicKey.isEmpty {
                Text(issuer.publicKey).font(.caption.monospaced()).textSelection(.enabled)
                if let path=issuer.publicRequestPath {Text(path).font(.caption.monospaced()).textSelection(.enabled);Button("Показать запрос в Finder"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])}}
                TextField("Числовой SSH-адрес сервера и порт",text:$issuer.server)
                TextField("Аккаунт ограниченной команды",text:$issuer.username)
                TextField("SSH fingerprint сервера, SHA256:…",text:$issuer.pin)
                Button("Сохранить параметры выдачи"){issuer.saveServer()}.disabled(issuer.busy)
                Text("Это отдельное разрешение сервера. Полный административный ключ, пароль и ключ iPhone здесь не используются. Существующие профили устройств сохраняются.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
