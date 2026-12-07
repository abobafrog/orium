import SwiftUI
import Foundation

@MainActor
final class ScreenPreviewController:ObservableObject {
    @Published var permission=false
    @Published var busy=false
    @Published var error:String?
    private var service:Process?
    private var serviceInput:Pipe?
    private let preferences=UserDefaults.standard
    var enabled:Bool {preferences.bool(forKey:"orium.screen.preview.enabled")}
    private let binary=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ORIUM/bin/orium-screen")
    init(){if enabled {do{try installBinary();startService()}catch{self.error="Не удалось обновить локальный компонент захвата."}}}
    private func installBinary() throws {
        guard let source=Bundle.main.url(forAuxiliaryExecutable:"orium-screen") else {throw CocoaError(.fileNoSuchFile)}
        let directory=binary.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard try directory.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {throw CocoaError(.fileWriteNoPermission)}
        let temporary=directory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:temporary)}
        try FileManager.default.copyItem(at:source,to:temporary);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:temporary.path)
        guard rename(temporary.path,binary.path)==0 else {throw CocoaError(.fileWriteUnknown)}
    }
    private func startService(){
        guard enabled,service?.isRunning != true,FileManager.default.isExecutableFile(atPath:binary.path) else{return}
        let process=Process(),input=Pipe(),output=Pipe();process.executableURL=binary;process.arguments=["serve"];process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        process.terminationHandler={ [weak self] child in
            let data=(try? output.fileHandleForReading.read(upToCount:2049)) ?? Data()
            let code=(try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["error"] as? String
            Task{@MainActor [weak self] in guard let self,self.service?.processIdentifier==child.processIdentifier else{return};self.service=nil;self.serviceInput=nil;if self.enabled {self.error=code=="permission_denied" ? "macOS не разрешила локальному компоненту запись экрана. Нажмите «Запросить разрешение macOS» и подтвердите доступ самостоятельно.":"Локальный компонент захвата остановлен. Проверьте разрешение или повторно включите предпросмотр."};self.objectWillChange.send()}
        }
        do{try process.run();service=process;serviceInput=input}catch{self.error="Не удалось запустить локальный компонент захвата."}
    }
    func disable(){try? serviceInput?.fileHandleForWriting.close();serviceInput=nil;service=nil;preferences.set(false,forKey:"orium.screen.preview.enabled");preferences.synchronize();objectWillChange.send()}
    func enableAndRequest() {
        do {
            try installBinary()
            preferences.set(true,forKey:"orium.screen.preview.enabled");preferences.synchronize()
            query(request:true)
        }catch {self.error="Не удалось подготовить компонент предпросмотра в личном каталоге."}
    }
    func query(request:Bool=false) {
        guard !busy,FileManager.default.isExecutableFile(atPath:binary.path) else{return};busy=true
        let binary=self.binary
        Task {
            let result=await Task.detached {()->Bool? in
                let process=Process(),pipe=Pipe();process.executableURL=binary;process.arguments=[request ? "request-permission":"status"];process.standardOutput=pipe;process.standardError=FileHandle.nullDevice;process.standardInput=FileHandle.nullDevice
                do {try process.run();let data=try pipe.fileHandleForReading.read(upToCount:2049) ?? Data();process.waitUntilExit();guard data.count<=2048,process.terminationStatus==0,let value=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{return nil};return value["permission"] as? Bool}catch{return nil}
            }.value
            busy=false;if let result {permission=result;error=nil;if result && enabled {startService()}}else{error="Компонент не подтвердил разрешение macOS."};objectWillChange.send()
        }
    }
}
struct ScreenPreviewPanel:View {
    @ObservedObject var controller:ScreenPreviewController
    @State private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Label("Предпросмотр экрана",systemImage:"display").font(.title3.weight(.semibold))
            Text("macOS 14+: один снимок основного дисплея по явному запросу доверенного iPhone. Передача только внутри SSH; изображение не сохраняется на диск. На Mac показывается индикатор каждого снимка.").font(.callout).foregroundStyle(.secondary)
            Label(controller.enabled ? "Разрешено владельцем":"Выключено",systemImage:controller.enabled ? "checkmark.shield":"lock")
            Text(controller.permission ? "macOS: разрешение записи экрана подтверждено":"Требуется разрешение macOS «Запись экрана» для компонента orium-screen.").font(.caption).foregroundStyle(.secondary)
            if controller.enabled {HStack{if !controller.permission {Button("Запросить разрешение macOS"){controller.query(request:true)}};Button("Проверить разрешение"){controller.query()};Button("Выключить",role:.destructive){controller.disable()}}}else{Button("Настроить предпросмотр…"){confirm=true}.buttonStyle(.borderedProminent)}
            if let error=controller.error {Text(error).foregroundStyle(.orange)}
            Text("Управление мышью/клавиатурой и видеопоток здесь пока отсутствуют. Screen Sharing, VNC и Accessibility не включаются.").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth:.infinity,alignment:.leading).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
        .disabled(controller.busy)
        .onAppear{controller.query()}
        .confirmationDialog("Разрешить доверенным устройствам запрашивать снимки основного экрана?",isPresented:$confirm){Button("Разрешить и запросить доступ macOS"){controller.enableAndRequest()}}message:{Text("На снимке могут быть личные окна и уведомления. macOS отдельно запросит системное разрешение; подтвердите его самостоятельно. Отменить доступ можно кнопкой «Выключить».")}
    }
}
