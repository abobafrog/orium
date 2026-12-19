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
    @Published private(set) var status=L("APNs delivery is off")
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
        panel.message=L("Select your APNs .p8 authentication key. It will be stored only in this Mac’s Keychain.")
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
            status=L("Settings saved to Keychain. Verify the iPhone, topic and environment before enabling delivery.")
        }catch{status=L("Settings rejected. Check the Team ID, Key ID, topic, token and P-256 .p8 key.")}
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
        if value {do {_ = try load()}catch{status=L("Save valid APNs settings to Keychain first.");return}}
        enabled=value;UserDefaults.standard.set(value,forKey:"orium.apns.delivery")
        status=value ? L("Delivery enabled. Waiting for new rule events."):L("APNs delivery is off")
    }
    func forget() {
        setEnabled(false)
        let result=SecItemDelete(Self.keychainQuery as CFDictionary)
        status=(result==errSecSuccess || result==errSecItemNotFound) ? L("APNs key and token removed from Keychain"):L("Couldn’t remove APNs settings from Keychain")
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
                case 200:self.status=L("APNs accepted the notification. Receipt on iPhone hasn’t been confirmed.")
                case 410:
                    self.setEnabled(false);self.status=L("APNs revoked the iPhone token. Register a new token and save your settings again.")
                case 400 where reason=="BadDeviceToken" || reason=="DeviceTokenNotForTopic":
                    self.setEnabled(false);self.status=L("Token doesn’t match the topic or environment. Delivery stopped.")
                case 403:self.setEnabled(false);self.status=L("APNs rejected the key or permissions. Delivery stopped.")
                case 429,500...599:self.status=L("APNs temporarily unavailable. Past events won’t be queued.")
                default:self.status=L("APNs rejected the notification (HTTP %@)", "\(response.status)")
                }
            }catch{if self.revision==current,!Task.isCancelled {self.status=L("Couldn’t send via APNs. Check your network and settings. No retries are queued.")}}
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
        DisclosureGroup(L("Remote iPhone Notifications (APNs)")) {
            VStack(alignment:.leading,spacing:10) {
                Text(L("Requires paid Apple Developer Program membership, an iPhone push profile and an APNs authentication key. One iPhone per host. Apple receives only a generic event alert without metrics or the computer name.")).font(.caption)
                HStack{TextField("Team ID",text:$team);TextField("Key ID",text:$key)}
                TextField(L("iPhone Bundle ID / Topic"),text:$topic)
                SecureField(L("iPhone APNs token (hex)"),text:$token)
                Toggle(L("Production / TestFlight (off for sandbox)"),isOn:$production)
                Button(L("Choose .p8 and Save to Keychain")) {provider.configure(team:team,key:key,topic:topic,token:token,production:production);token=""}
                Toggle(L("Deliver New Rule Events"),isOn:Binding(get:{provider.enabled},set:{provider.setEnabled($0)}))
                Text(provider.status).font(.caption).textSelection(.enabled)
                Button(L("Delete APNs Key and Token"),role:.destructive){provider.forget()}
                Text(L("Keep your Mac awake and rule monitoring on. Events are grouped into at most one request per minute. Delivery during sleep or through Apple isn’t guaranteed. This won’t start background SSH on iPhone.")).font(.caption).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder).padding(.top,8)
        }
    }
}
