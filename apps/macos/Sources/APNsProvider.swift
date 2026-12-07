import SwiftUI
import AppKit
import Security
import ORIUMPush

private final class APNsSessionDelegate:NSObject,URLSessionTaskDelegate,Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {completionHandler(nil)}
}

/// Opt-in owner-operated delivery directly from this Mac to Apple's fixed API.
/// One worker, no retry queue, generic lock-screen text, no public server.
@MainActor final class APNsProvider:ObservableObject {
    static let shared=APNsProvider()
    @Published private(set) var status="Доставка APNs выключена"
    @Published private(set) var enabled=UserDefaults.standard.bool(forKey:"orium.apns.delivery")
    private var worker:Task<Void,Never>?
    private var revision=UUID()
    private var lastAttempt:Date?
    private var cachedAuthorization:(String,Date)?
    private let session:URLSession={
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.urlCache=nil
        config.timeoutIntervalForRequest=15;config.timeoutIntervalForResource=20
        config.httpMaximumConnectionsPerHost=1
        return URLSession(configuration:config,delegate:APNsSessionDelegate(),delegateQueue:nil)
    }()
    private static let keychainQuery:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"app.zvyaz.push-provider",kSecAttrAccount as String:"configuration.v1"]
    func configure(team:String,key:String,topic:String,token:String,production:Bool) {
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.message="Выберите APNs AuthKey .p8. Ключ будет сохранён только в Keychain этого Mac."
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size<=16384,let pem=String(data:try Data(contentsOf:url),encoding:.utf8) else{throw APNsError.configuration}
            let config=APNsConfiguration(teamID:team,keyID:key,topic:topic,deviceToken:token.lowercased(),privateKeyPEM:pem,production:production)
            try config.validate()
            let data=try JSONEncoder().encode(config)
            let result=SecItemUpdate(Self.keychainQuery as CFDictionary,[kSecValueData as String:data] as CFDictionary)
            if result==errSecItemNotFound {
                var item=Self.keychainQuery;item[kSecValueData as String]=data
                item[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                guard SecItemAdd(item as CFDictionary,nil)==errSecSuccess else{throw APNsError.configuration}
            }else if result != errSecSuccess {throw APNsError.configuration}
            cancel();enabled=false;UserDefaults.standard.set(false,forKey:"orium.apns.delivery")
            status="Настройка сохранена в Keychain. Включите доставку после проверки iPhone/topic/окружения."
        }catch{status="Настройка отклонена. Проверьте Team ID, Key ID, topic, токен и ключ P-256 .p8."}
    }
    private func load() throws -> APNsConfiguration {
        var query=Self.keychainQuery;query[kSecReturnData as String]=true;query[kSecMatchLimit as String]=kSecMatchLimitOne
        var item:CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&item)==errSecSuccess,let data=item as? Data,data.count<=32768 else{throw APNsError.configuration}
        let config=try JSONDecoder().decode(APNsConfiguration.self,from:data);try config.validate();return config
    }
    private func cancel() {revision=UUID();worker?.cancel();worker=nil;cachedAuthorization=nil;lastAttempt=nil}
    func cancelPendingDelivery() {cancel()}
    func setEnabled(_ value:Bool) {
        cancel()
        if value {do {_ = try load()}catch{status="Сначала сохраните действительную настройку APNs в Keychain.";return}}
        enabled=value;UserDefaults.standard.set(value,forKey:"orium.apns.delivery")
        status=value ? "Доставка включена; ожидаются новые события правил":"Доставка APNs выключена"
    }
    func forget() {
        setEnabled(false)
        let result=SecItemDelete(Self.keychainQuery as CFDictionary)
        status=(result==errSecSuccess || result==errSecItemNotFound) ? "Ключ и токен APNs удалены из Keychain":"Не удалось удалить настройку APNs из Keychain"
    }
    func notify() {
        guard enabled,worker==nil,lastAttempt.map({Date().timeIntervalSince($0)>=60}) ?? true else{return}
        lastAttempt=Date();let current=revision
        worker=Task { [weak self] in
            guard let self else{return}
            defer{if self.revision==current {self.worker=nil}}
            do {
                var request=try APNsRequest.make(configuration:self.load())
                let now=Date()
                if let cache=self.cachedAuthorization,(0..<3000).contains(now.timeIntervalSince(cache.1)) {request.setValue(cache.0,forHTTPHeaderField:"authorization")}
                else if let value=request.value(forHTTPHeaderField:"authorization"){self.cachedAuthorization=(value,now)}
                let response=try await APNsDelivery.send(request,session:self.session)
                guard self.revision==current,!Task.isCancelled else{return}
                let reason=response.reason
                switch response.status {
                case 200:self.status="APNs принял оповещение; получение iPhone отдельно не подтверждено"
                case 410:
                    self.setEnabled(false);self.status="Токен iPhone отозван APNs. Зарегистрируйте новый и сохраните настройку заново."
                case 400 where reason=="BadDeviceToken" || reason=="DeviceTokenNotForTopic":
                    self.setEnabled(false);self.status="Токен не подходит topic/окружению. Доставка остановлена."
                case 403:self.setEnabled(false);self.status="APNs отклонил ключ или права. Доставка остановлена."
                case 429,500...599:self.status="APNs временно недоступен. Старые события не ставятся в очередь."
                default:self.status="APNs отклонил оповещение (HTTP \(response.status))"
                }
            }catch{if self.revision==current,!Task.isCancelled {self.status="Не удалось отправить APNs. Проверьте сеть и настройку; повторной очереди нет."}}
        }
    }
}

struct APNsProviderPanel:View {
    @ObservedObject private var provider=APNsProvider.shared
    @State private var team=""
    @State private var key=""
    @State private var topic="app.zvyaz.ios"
    @State private var token=""
    @State private var production=false
    var body:some View {
        DisclosureGroup("Удалённые уведомления iPhone (APNs)") {
            VStack(alignment:.leading,spacing:10) {
                Text("Требуются платная Apple Developer Program, Push provisioning iPhone и APNs AuthKey. Один iPhone на этот Host. Apple получает только общее сообщение о новых событиях, без метрик и имени компьютера.").font(.caption)
                HStack{TextField("Team ID",text:$team);TextField("Key ID",text:$key)}
                TextField("Bundle ID / topic iPhone",text:$topic)
                SecureField("Токен APNs iPhone (hex)",text:$token)
                Toggle("Production / TestFlight (выключено: sandbox)",isOn:$production)
                Button("Выбрать .p8 и сохранить в Keychain") {provider.configure(team:team,key:key,topic:topic,token:token,production:production);token=""}
                Toggle("Доставлять новые события правил",isOn:Binding(get:{provider.enabled},set:{provider.setEnabled($0)}))
                Text(provider.status).font(.caption).textSelection(.enabled)
                Button("Удалить ключ и токен APNs",role:.destructive){provider.forget()}
                Text("Mac должен работать, наблюдение правил — быть включено. До одного запроса в минуту; события объединяются. Сон Mac и доставка Apple не гарантируются. Фоновый SSH на iPhone не запускается.").font(.caption).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder).padding(.top,8)
        }
    }
}
