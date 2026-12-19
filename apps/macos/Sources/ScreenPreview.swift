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
    init(){if enabled {do{try installBinary();startService()}catch{self.error=L("Couldn’t update the local capture helper.")}}}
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
        // The helper runs outside the app bundle, without access to its catalogs.
        var environment = ProcessInfo.processInfo.environment
        environment["ORIUM_CAPTURE_LABEL"] = L("ORIUM · Screenshot for Trusted iPhone")
        process.environment = environment
        process.terminationHandler={ [weak self] child in
            let data=(try? output.fileHandleForReading.read(upToCount:2049)) ?? Data()
            let code=(try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["error"] as? String
            Task{@MainActor [weak self] in guard let self,self.service?.processIdentifier==child.processIdentifier else{return};self.service=nil;self.serviceInput=nil;if self.enabled {self.error=code=="permission_denied" ? L("macOS denied screen recording access. Click Request macOS Permission and approve access manually."):L("Local capture helper stopped. Check permissions or enable preview again.")};self.objectWillChange.send()}
        }
        do{try process.run();service=process;serviceInput=input}catch{self.error=L("Couldn’t start the local capture helper.")}
    }
    func disable(){try? serviceInput?.fileHandleForWriting.close();serviceInput=nil;service=nil;preferences.set(false,forKey:"orium.screen.preview.enabled");preferences.synchronize();objectWillChange.send()}
    func enableAndRequest() {
        do {
            try installBinary()
            preferences.set(true,forKey:"orium.screen.preview.enabled");preferences.synchronize()
            query(request:true)
        }catch {self.error=L("Couldn’t prepare the preview helper in your home folder.")}
    }
    func query(request:Bool=false) {
        guard !busy,FileManager.default.isExecutableFile(atPath:binary.path) else{return};busy=true
        let binary=self.binary
        Task {
            let result=await Task.detached {()->Bool? in
                let process=Process(),pipe=Pipe();process.executableURL=binary;process.arguments=[request ? "request-permission":"status"];process.standardOutput=pipe;process.standardError=FileHandle.nullDevice;process.standardInput=FileHandle.nullDevice
                do {try process.run();let data=try pipe.fileHandleForReading.read(upToCount:2049) ?? Data();process.waitUntilExit();guard data.count<=2048,process.terminationStatus==0,let value=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{return nil};return value["permission"] as? Bool}catch{return nil}
            }.value
            busy=false;if let result {permission=result;error=nil;if result && enabled {startService()}}else{error=L("The helper didn’t confirm macOS permission.")};objectWillChange.send()
        }
    }
}
struct ScreenPreviewPanel:View {
    @ObservedObject var controller:ScreenPreviewController
    @State private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Label(L("Screen Preview"),systemImage:"display").font(.title3.weight(.semibold))
            Text(L("On macOS 14 or later, a trusted iPhone can request a single screenshot of the main display. The image travels over SSH and isn’t saved to disk. Your Mac shows an indicator for every capture.")).font(.callout).foregroundStyle(.secondary)
            Label(controller.enabled ? L("Allowed by Owner"):L("Off"),systemImage:controller.enabled ? "checkmark.shield":"lock")
            Text(controller.permission ? L("macOS screen recording permission confirmed"):L("Allow screen recording for orium-screen in macOS.")).font(.caption).foregroundStyle(.secondary)
            if controller.enabled {HStack{if !controller.permission {Button(L("Request macOS Permission")){controller.query(request:true)}};Button(L("Check Permission")){controller.query()};Button(L("Turn Off"),role:.destructive){controller.disable()}}}else{Button(L("Set Up Preview…")){confirm=true}.buttonStyle(.borderedProminent)}
            if let error=controller.error {Text(error).foregroundStyle(.orange)}
            Text(L("Mouse and keyboard control and video streaming aren’t available. Screen Sharing, VNC and Accessibility aren’t enabled.")).font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth:.infinity,alignment:.leading).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
        .disabled(controller.busy)
        .onAppear{controller.query()}
        .confirmationDialog(L("Allow Trusted Devices to Request Screenshots of the Main Display?"),isPresented:$confirm){Button(L("Allow and Request macOS Permission")){controller.enableAndRequest()}}message:{Text(L("Screenshots may include private windows and notifications. macOS will ask for permission separately. Approve it manually. Click Turn Off to revoke access."))}
    }
}
