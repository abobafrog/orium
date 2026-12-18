import SwiftUI
import Foundation
import Darwin
import Network

@MainActor final class LANHostController:ObservableObject {
    @Published var address=""
    @Published var advertise=false
    @Published private(set) var addresses:[String]=[]
    @Published private(set) var starting=false
    private var service:NetService?
    func refreshAddresses() {
        var first:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first)==0 else{return};defer{freeifaddrs(first)}
        var cursor=first,values:[String]=[]
        while let item=cursor {defer{cursor=item.pointee.ifa_next}
            guard let raw=item.pointee.ifa_addr,raw.pointee.sa_family==AF_INET else{continue}
            let name=String(cString:item.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else{continue}
            var addr=UnsafeRawPointer(raw).assumingMemoryBound(to:sockaddr_in.self).pointee.sin_addr
            var buffer=[CChar](repeating:0,count:Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET,&addr,&buffer,socklen_t(buffer.count)) != nil else{continue}
            let host=String(decoding:buffer.prefix { $0 != 0 }.map { UInt8(bitPattern:$0) },as:UTF8.self)
            guard let ip=IPv4Address(host) else{continue};let b=Array(ip.rawValue)
            if b[0]==10 || (b[0]==172 && (16...31).contains(b[1])) || (b[0]==192 && b[1]==168) {values.append(host+":19231")}
        };addresses=Array(Set(values)).sorted()
    }
    private func announce() {
        guard advertise,running,let separator=address.lastIndex(of:":"),let port=Int32(address[address.index(after:separator)...]) else{return}
        let service=NetService(domain:"local.",type:"_orium-ssh._tcp.",name:"ORIUM Host",port:port)
        service.setTXTRecord(NetService.data(fromTXTRecord:["v":Data("1".utf8),"endpoint":Data(address.utf8)]));service.publish();self.service=service
    }
    @Published private(set) var running=false
    @Published private(set) var message=L("Off. Select an address manually.")
    private var process:Process?
    private var input:FileHandle?
    func start() {
        guard !running,!starting,let binary=Bundle.main.url(forAuxiliaryExecutable:"orium-host") else {return}
        do {
            let deadline:Date?
            do { deadline = try pairingLANDeadline() }
            catch { message = L("LAN unavailable. Finish revoking the key in Devices or check Keychain access."); return }
            var object:[String:Any]=["version":1,"ssh":"127.0.0.1:22","lan":address]
            if let deadline { object["expires_at"] = UInt64(deadline.timeIntervalSince1970) }
            let data=try JSONSerialization.data(withJSONObject:object)
            let child=Process();let pipe=Pipe(),output=Pipe()
            child.executableURL=binary;child.arguments=["--supervised"]
            child.standardInput=pipe;child.standardOutput=output;child.standardError=FileHandle.nullDevice
            child.terminationHandler={ [weak self] child in Task { @MainActor in
                guard let self,self.process === child else{return}
                self.process=nil;self.input=nil;self.running=false;self.starting=false;self.service?.stop();self.service=nil
                self.message=child.terminationStatus==0 ? L("LAN stopped."):L("LAN couldn’t start or has stopped. Check the private IP address, port availability and local SSH.")
            }}
            starting=true;try child.run();process=child;input=pipe.fileHandleForWriting
            var length=UInt32(data.count).littleEndian
            var frame=withUnsafeBytes(of:&length){Data($0)};frame.append(data)
            try input?.write(contentsOf:frame)
            message=L("Checking LAN listener…")
            Task { [weak self] in
                let ready=await Task.detached {()->Bool in
                    var wait=pollfd(fd:output.fileHandleForReading.fileDescriptor,events:Int16(POLLIN),revents:0)
                    guard poll(&wait,1,5000)>0 else{return false}
                    var bytes=[UInt8](repeating:0,count:128);let count=Darwin.read(wait.fd,&bytes,bytes.count)
                    guard count>0,let value=try? JSONSerialization.jsonObject(with:Data(bytes.prefix(count))) as? [String:Any] else{return false}
                    return value["version"] as? Int==1 && value["type"] as? String=="lan_ready"
                }.value
                guard let self,self.process === child else{return};self.starting=false
                if ready,child.isRunning {self.running=true;self.message=L("Private LAN listener ready. Verify the SSH key and connection on iPhone.");self.announce()}
                else {self.stop();self.message=L("LAN listener didn’t confirm readiness. Check the address and port availability.")}
            }
        }catch{stop();message=L("Couldn’t start the LAN helper.")}
    }
    func stopForPermissionChange() {
        guard running || starting else { return }
        stop()
        message = L("LAN connections closed because device permissions changed or access was paused. Check the keys, then enable LAN manually.")
    }
    func stop() {
        try? input?.close();input=nil;process?.terminate();process=nil;running=false;starting=false;service?.stop();service=nil;message=L("LAN stopped. Relay access runs independently.")
    }
    deinit {try? input?.close()}
}
struct LANHostPanel:View {
    @ObservedObject var controller:LANHostController
    @State private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Label(L("Direct LAN Connection"),systemImage:"point.3.connected.trianglepath.dotted").font(.title3.bold())
            TextField(L("Private address of this Mac: 192.168.1.20:19231"),text:$controller.address).disabled(controller.running || controller.starting)
            if !controller.running && !controller.starting {ForEach(controller.addresses,id:\.self){address in Button(L("Select ")+address){controller.address=address}};Button(L("Refresh Addresses")){controller.refreshAddresses()}}
            Toggle(L("Allow Local Network Discovery"),isOn:$controller.advertise).disabled(controller.running || controller.starting)
            Text(L("Discovery advertises only the ORIUM Host name and selected private address. Discovery doesn’t establish SSH trust.")).font(.caption).foregroundStyle(.secondary)
            Text(controller.message).font(.caption).foregroundStyle(.secondary)
            if controller.running {Button(L("Stop LAN"),role:.destructive){controller.stop()}}
            else {Button(L("Enable LAN…")){confirm=true}.disabled(controller.address.isEmpty || controller.starting)}
            Text(L("Only the selected numeric private address is used. Up to 4 connections, 8 new ones per minute and one hour per session. The only destination is 127.0.0.1:22. SSH verifies keys. System settings, firewall, Happ and routes are unchanged. Quitting ORIUM Host, pausing access, changing QR permissions or reaching the earliest trust expiry closes the LAN listener and its connections. LAN stays disabled until any pending key revocation is complete.")).font(.caption).foregroundStyle(.secondary)
        }.onAppear{controller.refreshAddresses()}.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
        .confirmationDialog(L("Enable LAN on This Private Address?"),isPresented:$confirm) {
            Button(L("Enable LAN")){controller.start()}
        }message:{Text(L("Devices on this network can reach SSH through ORIUM. SSH keys still protect access. Public and wildcard addresses aren’t allowed. Use the same address on iPhone and keep the verified host key pinned."))}
    }
}
