import UIKit
import UserNotifications
import SwiftUI

// Enabling APNs also requires a paid-team provisioning profile/aps-environment.
// This flag is deliberately absent from the Personal Team build.
@MainActor final class PushRegistration:ObservableObject {
    static let shared=PushRegistration()
    @Published private(set) var hasToken=false
    @Published var status="APNs не включён в сборке Personal Team"
    static var supported:Bool {
        #if ORIUM_APNS_ENABLED
        true
        #else
        false
        #endif
    }
    func request() async {
        guard Self.supported else {status="Нужна Apple Developer Program и профиль Push Notifications";return}
        do {
            let allowed=try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])
            guard allowed else {status="Уведомления не разрешены";return}
            status="Регистрация APNs…";UIApplication.shared.registerForRemoteNotifications()
        }catch{status="Не удалось запросить разрешение APNs"}
    }
    func copyToken() {
        guard Self.supported,let token=try? KeychainStore.load(account:"apns.device-token"),!token.isEmpty,token.count<=256 else {return}
        let hex=token.map{String(format:"%02x",$0)}.joined()
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:hex]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])
        status="Токен скопирован на 2 минуты. Передавайте только своему Host по доверенному каналу."
    }
    func registered(_ token:Data){
        guard Self.supported,!token.isEmpty,token.count<=256 else {return}
        do {try KeychainStore.save(token,account:"apns.device-token");hasToken=true;status="Токен APNs сохранён в Keychain. Добавьте его в настройку APNs своего ORIUM Host."}
        catch {status="Не удалось сохранить токен APNs"}
    }
}
@MainActor final class ORIUMAppDelegate:NSObject,UIApplicationDelegate,UNUserNotificationCenterDelegate {
    func application(_ application:UIApplication,didFinishLaunchingWithOptions launchOptions:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {
        UNUserNotificationCenter.current().delegate=self
        if PushRegistration.supported {application.registerForRemoteNotifications()}
        return true
    }
    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken token:Data){PushRegistration.shared.registered(token)}
    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error){PushRegistration.shared.status="Регистрация APNs недоступна для текущего профиля"}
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
                Button("Включить уведомления"){Task {await registration.request()}}
                if registration.hasToken {Button("Скопировать токен для Host"){registration.copyToken()}}
                Text("Токен связывается с одним iPhone в ORIUM Host вручную. После переустановки/изменения окружения зарегистрируйте и передайте новый токен. Уведомление не подтверждает метрики: откройте приложение и подключитесь к Host.").font(.caption).foregroundStyle(.secondary)
            }else{
                Label("Удалённые уведомления пока недоступны",systemImage:"bell.slash")
                Text("Статус подключения обновляется при открытии ORIUM. Система может приостанавливать приложение в фоне; процессы tmux продолжают работать на компьютере.").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Сведения для разработчика") {
                Text("Удалённые уведомления требуют Apple Developer Program, Push Notifications и настроенного сервера доставки. В текущей сборке Personal Team APNs не включён.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
