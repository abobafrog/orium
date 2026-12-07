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
        guard status==errSecSuccess,let data=value as? Data,data.count<=65536,let stored=try? JSONDecoder().decode([Data].self,from:data),stored.count<=4 else{error="Не удалось прочитать разрешённые репозитории из Keychain.";return}
        bookmarks=stored;resolve();if !roots.isEmpty {restart()}
    }
    private func resolve() {
        for url in scoped {url.stopAccessingSecurityScopedResource()};scoped=[];roots=[]
        for data in bookmarks {
            var stale=false
            guard let url=try? URL(resolvingBookmarkData:data,options:[.withSecurityScope,.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale),!stale else{error="Выберите репозиторий снова: сохранённое разрешение недоступно или устарело.";continue}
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
        guard bookmarks.count<4 else{error="Можно разрешить до четырёх репозиториев.";return}
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false
        panel.title="Разрешить чтение репозитория в ORIUM";panel.prompt="Разрешить чтение"
        panel.message="Только выбранный Git-каталог: статус, история и diff. Все доверенные SSH-устройства этого аккаунта смогут запросить его. Изменения, push и выполнение hooks отключены."
        guard panel.runModal() == .OK,let url=panel.url else{return}
        let canonical=url.resolvingSymlinksInPath().standardizedFileURL
        guard canonical.path.utf8.count<=1024,let git=try? FileManager.default.attributesOfItem(atPath:canonical.path+"/.git"),git[.type] as? FileAttributeType == .typeDirectory else{error="Выберите корень обычного репозитория с каталогом .git. Linked worktree и символьная ссылка .git пока не поддерживаются.";return}
        guard !roots.contains(canonical) else{error="Этот репозиторий уже разрешён.";return}
        do {
            let data=try url.bookmarkData(options:[.withSecurityScope,.securityScopeAllowOnlyReadAccess],includingResourceValuesForKeys:nil,relativeTo:nil)
            let values=bookmarks+[data];try save(values);bookmarks=values;error=nil;resolve();restart()
        }catch{self.error="Не удалось сохранить разрешение репозитория. Существующие разрешения сохранены."}
    }
    func removeAll() {
        do {try save([]);bookmarks=[];generation=UUID();try? input?.fileHandleForWriting.close();input=nil;service=nil;running=false;starting=false;resolve();error=nil}
        catch{self.error="Keychain не разрешил удалить список. Доступ не отмечен отозванным."}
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
                process.terminationHandler={ [weak self] child in Task{@MainActor [weak self] in guard let self,self.service?.processIdentifier==child.processIdentifier else{return};self.running=false;self.starting=false;self.error=child.terminationStatus==71 ? "Не удалось подтвердить подпись ORIUM Host для Git-компонента.":child.terminationStatus==73 ? "Выбранный репозиторий недоступен локальному компоненту. Выберите каталог снова.":"Локальный доступ Git остановлен. Нажмите «Возобновить доступ»; при необходимости выберите каталог снова."}}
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
                if ready,process.isRunning {running=true;error=nil}else{try? input?.fileHandleForWriting.close();running=false;if error==nil {error="Git-компонент не подтвердил готовность. Возобновите доступ или выберите каталог снова."}}
            }catch{starting=false;self.error="Не удалось запустить локальный доступ Git. Разрешения SSH и macOS не менялись."}
        }
    }
}
struct GitAccessPanel:View {
    @ObservedObject var controller:GitAccessController
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Репозитории Git",systemImage:"point.3.connected.trianglepath.dotted").font(.title3.weight(.semibold))
            Text("Доступ только к выбранным вами репозиториям через ORIUM Host. SSH не получает полный доступ к диску. Передача идёт внутри закреплённого SSH; публичных портов нет.").font(.callout).foregroundStyle(.secondary)
            ForEach(controller.roots,id:\.path){url in Label(url.path,systemImage:"folder.badge.checkmark").font(.caption.monospaced()).textSelection(.enabled)}
            Text(controller.roots.isEmpty ? "Нет разрешённых репозиториев":controller.starting ? "Подготовка локального доступа…":controller.running ? "Локальный доступ запущен":"Локальный доступ остановлен").font(.caption).foregroundStyle(.secondary)
            HStack {Button("Добавить репозиторий…"){controller.choose()}.disabled(!controller.canAdd || controller.starting);if controller.hasPermissions {if !controller.running && !controller.starting && !controller.roots.isEmpty {Button("Возобновить доступ"){controller.retry()}};Button("Отозвать все",role:.destructive){controller.removeAll()}}}
            if let error=controller.error {Text(error).foregroundStyle(.orange)}
            Text("До четырёх обычных репозиториев. Только чтение: статус, история, diff. ORIUM Host должен оставаться запущенным. Отзыв прерывает текущий запрос этого локального сервиса; существующий SSH-терминал сохраняет свои прежние права.").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth:.infinity,alignment:.leading).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
    }
}
