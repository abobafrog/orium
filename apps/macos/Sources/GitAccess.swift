import SwiftUI
import AppKit
import Security
import Darwin

@MainActor
final class GitAccessController:ObservableObject {
    @Published private(set) var roots:[URL]=[]
    @Published private(set) var running=false
    @Published private(set) var starting=false
    var hasPermissions:Bool {!bookmarks.isEmpty}
    var canAdd:Bool {bookmarks.count<4}
    @Published var error:String?
    private var bookmarks:[Data]=[]
    private var scoped:[URL]=[]
    private var service:Process?
    private var input:Pipe?
    private var generation=UUID()
    private let binary=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ORIUM/bin/orium-git")
    private var query:[String:Any] {[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"app.zvyaz.mac.git",kSecAttrAccount as String:"selected-repositories"]}
    init() {
        var q=query;q[kSecReturnData as String]=true;var value:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&value)
        if status==errSecItemNotFound {return}
        guard status==errSecSuccess,let data=value as? Data,data.count<=65536,let stored=try? JSONDecoder().decode([Data].self,from:data),stored.count<=4 else{error=L("Couldn’t read approved repositories from Keychain.");return}
        bookmarks=stored;resolve();if !roots.isEmpty {restart()}
    }
    private func resolve() {
        for url in scoped {url.stopAccessingSecurityScopedResource()};scoped=[];roots=[]
        for data in bookmarks {
            var stale=false
            guard let url=try? URL(resolvingBookmarkData:data,options:[.withSecurityScope,.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale),!stale else{error=L("Saved access is unavailable or expired. Choose the repository again.");continue}
            if url.startAccessingSecurityScopedResource() {scoped.append(url)}
            roots.append(url.resolvingSymlinksInPath().standardizedFileURL)
        }
    }
    private func save(_ values:[Data]) throws {
        let data=try JSONEncoder().encode(values);guard values.count<=4,data.count<=65536 else{throw CocoaError(.fileWriteOutOfSpace)}
        let status=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status==errSecItemNotFound {var item=query;item[kSecValueData as String]=data;item[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly;guard SecItemAdd(item as CFDictionary,nil)==errSecSuccess else{throw CocoaError(.fileWriteNoPermission)}}
        else if status != errSecSuccess {throw CocoaError(.fileWriteNoPermission)}
    }
    func choose() {
        guard bookmarks.count<4 else{error=L("You can authorize up to four repositories.");return}
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false
        panel.title=L("Allow ORIUM to Read Repository");panel.prompt=L("Allow Read Access")
        panel.message=L("Only the selected Git folder’s status, history and diff are available. Any trusted SSH device on this account can request them. Changes, pushes and hooks are disabled.")
        guard panel.runModal() == .OK,let url=panel.url else{return}
        let canonical=url.resolvingSymlinksInPath().standardizedFileURL
        guard canonical.path.utf8.count<=1024,let git=try? FileManager.default.attributesOfItem(atPath:canonical.path+"/.git"),git[.type] as? FileAttributeType == .typeDirectory else{error=L("Select a standard repository root with a .git folder. Linked worktrees and .git symlinks aren’t supported yet.");return}
        guard !roots.contains(canonical) else{error=L("This repository is already authorized.");return}
        do {
            let data=try url.bookmarkData(options:[.withSecurityScope,.securityScopeAllowOnlyReadAccess],includingResourceValuesForKeys:nil,relativeTo:nil)
            let values=bookmarks+[data];try save(values);bookmarks=values;error=nil;resolve();restart()
        }catch{self.error=L("Couldn’t save access to this repository. Existing permissions are unchanged.")}
    }
    func removeAll() {
        do {try save([]);bookmarks=[];generation=UUID();try? input?.fileHandleForWriting.close();input=nil;service=nil;running=false;starting=false;resolve();error=nil}
        catch{self.error=L("Keychain denied deletion. Access hasn’t been marked as revoked.")}
    }
    func retry(){error=nil;restart()}
    private func install() throws {
        guard let source=Bundle.main.url(forAuxiliaryExecutable:"orium-git") else{throw CocoaError(.fileNoSuchFile)}
        let directory=binary.deletingLastPathComponent();try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let meta=try FileManager.default.attributesOfItem(atPath:directory.path)
        guard meta[.type] as? FileAttributeType == .typeDirectory,(meta[.ownerAccountID] as? NSNumber)?.uint32Value==getuid(),let mode=meta[.posixPermissions] as? NSNumber,mode.uint16Value & 0o022 == 0 else{throw CocoaError(.fileWriteNoPermission)}
        let temporary=directory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:temporary)}
        try FileManager.default.copyItem(at:source,to:temporary);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:temporary.path)
        guard rename(temporary.path,binary.path)==0 else{throw CocoaError(.fileWriteUnknown)}
    }
    private func restart() {
        let old=service;try? input?.fileHandleForWriting.close();input=nil;service=nil;running=false
        let token=UUID();generation=token
        Task { [weak self] in
            if let old {await Task.detached {let deadline=ProcessInfo.processInfo.systemUptime+2;while old.isRunning,ProcessInfo.processInfo.systemUptime<deadline {usleep(10000)};if old.isRunning {_ = Darwin.kill(old.processIdentifier,SIGKILL)}}.value}
            guard let self,self.generation==token,!self.roots.isEmpty else{return}
            do {
                starting=true
                try install();let process=Process(),pipe=Pipe(),output=Pipe();process.executableURL=binary;process.arguments=["serve"];process.standardInput=pipe;process.standardOutput=output;process.standardError=FileHandle.nullDevice
                process.terminationHandler={ [weak self] child in Task{@MainActor [weak self] in guard let self,self.service?.processIdentifier==child.processIdentifier else{return};self.running=false;self.starting=false;self.error=child.terminationStatus==71 ? L("Couldn’t verify the ORIUM Host signature for the Git helper."):child.terminationStatus==73 ? L("The Git helper can’t access this repository. Choose the folder again."):L("Local Git access stopped. Click Resume Access and select the folder again if needed.")}}
                try process.run();service=process;input=pipe
                var config=try JSONSerialization.data(withJSONObject:["version":1,"roots":roots.map(\.path)]);config.append(10)
                try pipe.fileHandleForWriting.write(contentsOf:config)
                let ready=await Task.detached {()->Bool in
                    var descriptor=pollfd(fd:output.fileHandleForReading.fileDescriptor,events:Int16(POLLIN),revents:0)
                    guard poll(&descriptor,1,5000)>0 else{return false}
                    var bytes=[UInt8](repeating:0,count:128)
                    let count=Darwin.read(descriptor.fd,&bytes,bytes.count)
                    guard count>0,let value=try? JSONSerialization.jsonObject(with:Data(bytes.prefix(count))) as? [String:Any] else{return false}
                    return value["version"] as? Int==1 && value["type"] as? String=="git_ready"
                }.value
                guard generation==token else{return};starting=false
                if ready,process.isRunning {running=true;error=nil}else{try? input?.fileHandleForWriting.close();running=false;if error==nil {error=L("The Git helper didn’t confirm readiness. Resume access or select the folder again.")}}
            }catch{starting=false;self.error=L("Couldn’t start local Git access. SSH and macOS permissions are unchanged.")}
        }
    }
}
struct GitAccessPanel:View {
    @ObservedObject var controller:GitAccessController
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Label(L("Git Repositories"),systemImage:"point.3.connected.trianglepath.dotted").font(.title3.weight(.semibold))
            Text(L("ORIUM Host shares only the repositories you choose. SSH isn’t granted Full Disk Access. Data travels over pinned SSH without public ports.")).font(.callout).foregroundStyle(.secondary)
            ForEach(controller.roots,id:\.path){url in Label(url.path,systemImage:"folder.badge.checkmark").font(.caption.monospaced()).textSelection(.enabled)}
            Text(controller.roots.isEmpty ? L("No Authorized Repositories"):controller.starting ? L("Preparing local access…"):controller.running ? L("Local access running"):L("Local access stopped")).font(.caption).foregroundStyle(.secondary)
            HStack {Button(L("Add Repository…")){controller.choose()}.disabled(!controller.canAdd || controller.starting);if controller.hasPermissions {if !controller.running && !controller.starting && !controller.roots.isEmpty {Button(L("Resume Access")){controller.retry()}};Button(L("Revoke All"),role:.destructive){controller.removeAll()}}}
            if let error=controller.error {Text(error).foregroundStyle(.orange)}
            Text(L("Up to four standard repositories. Read-only access to status, history and diff. Keep ORIUM Host running. Revoking access interrupts the current local service request. Existing SSH terminals retain their permissions.")).font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth:.infinity,alignment:.leading).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
    }
}
