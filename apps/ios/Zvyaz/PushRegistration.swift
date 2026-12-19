import UIKit
import UserNotifications
import SwiftUI

// Enabling APNs also requires a paid-team provisioning profile/aps-environment.
// This flag is deliberately absent from the Personal Team build.
@MainActor final class PushRegistration:ObservableObject {
    static let shared=PushRegistration()
    @Published private(set) var hasToken=false
    @Published var status=L("Notifications Off")
    static var supported:Bool {
        #if ORIUM_APNS_ENABLED
        true
        #else
        false
        #endif
    }
    func request() async {
        guard Self.supported else {status=L("Requires Apple Developer Program membership and a Push Notifications profile");return}
        do {
            let allowed=try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])
            guard allowed else {status=L("Notifications Not Allowed");return}
            status=L("Registering with APNs…");UIApplication.shared.registerForRemoteNotifications()
        }catch{status=L("Couldn’t request notification permission")}
    }
    func copyToken() {
        guard Self.supported,let token=try? KeychainStore.load(account:"apns.device-token"),!token.isEmpty,token.count<=256 else {return}
        let hex=token.map{String(format:"%02x",$0)}.joined()
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:hex]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])
        status=L("Token copied for 2 minutes. Share it only with your own host over a trusted channel.")
    }
    func registered(_ token:Data){
        guard Self.supported,!token.isEmpty,token.count<=256 else {return}
        do {try KeychainStore.save(token,account:"apns.device-token");hasToken=true;status=L("APNs token saved in Keychain. Add it to your APNs settings in ORIUM Host.")}
        catch {status=L("Couldn’t save the APNs token")}
    }
}
@MainActor final class ORIUMAppDelegate:NSObject,UIApplicationDelegate,UNUserNotificationCenterDelegate {
    func application(_ application:UIApplication,didFinishLaunchingWithOptions launchOptions:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {
        UNUserNotificationCenter.current().delegate=self
        if PushRegistration.supported {application.registerForRemoteNotifications()}
        return true
    }
    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken token:Data){PushRegistration.shared.registered(token)}
    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error){PushRegistration.shared.status=L("This profile doesn’t support APNs registration")}
    func application(_ application:UIApplication,didReceiveRemoteNotification userInfo:[AnyHashable:Any],fetchCompletionHandler completionHandler:@escaping (UIBackgroundFetchResult)->Void){
        // A push is only a wake hint, never a trusted metric or automation command.
        if PushRegistration.supported {UserDefaults.standard.set(Date(),forKey:"orium.push.pendingSince")}
        completionHandler(.noData)
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification) async -> UNNotificationPresentationOptions {[.banner,.sound]}
}
struct PushSettingsPanel:View {
    @ObservedObject private var registration=PushRegistration.shared
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if PushRegistration.supported {
                Text(registration.status)
                Button(L("Enable Notifications")){Task {await registration.request()}}
                if registration.hasToken {Button(L("Copy Token for Host")){registration.copyToken()}}
            } else {
                LabeledContent(L("Notifications"), value: L("Unavailable (alternate)"))
                    .accessibilityIdentifier("push.unavailable")
            }
        }
    }
}
