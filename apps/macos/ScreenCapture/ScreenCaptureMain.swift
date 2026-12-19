import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
import Darwin
import Security

// One frame only, after local owner opt-in AND the system's Screen Recording grant.
@main
struct ORIUMScreen {
    @MainActor static func main() async {
        let command=CommandLine.arguments.dropFirst().first ?? "status"
        let preferences=(UserDefaults(suiteName:"app.zvyaz.mac") ?? .standard)
        preferences.synchronize()
        let enabled=preferences.bool(forKey:"orium.screen.preview.enabled")
        if command=="status" {emit(["version":1,"enabled":enabled,"permission":CGPreflightScreenCaptureAccess()]);return}
        guard enabled else {failure("owner_disabled");return}
        if command=="request-permission" {_=CGRequestScreenCaptureAccess();emit(["version":1,"enabled":true,"permission":CGPreflightScreenCaptureAccess()]);return}
        if command=="capture" {captureFromLocalHost();return}
        guard command=="serve" else {failure("invalid_request");return}
        await serveLocalHost()
    }
    @MainActor static func captureFrame() async -> Data {
        let preferences=(UserDefaults(suiteName:"app.zvyaz.mac") ?? .standard);preferences.synchronize()
        guard preferences.bool(forKey:"orium.screen.preview.enabled") else {return packet(["version":1,"error":"owner_disabled"])}
        guard #available(macOS 14.0,*) else {return packet(["version":1,"error":"unsupported_platform"])}
        let deadline=Task.detached {do {try await Task.sleep(for:.seconds(7));_exit(70)}catch{}}
        defer {deadline.cancel()}
        guard CGPreflightScreenCaptureAccess() else {return packet(["version":1,"error":"permission_denied"])}
        // A visible local indicator accompanies every explicitly requested frame.
        NSApplication.shared.setActivationPolicy(.accessory)
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:330,height:56),styleMask:[.borderless],backing:.buffered,defer:false)
        panel.level = .floating;panel.backgroundColor = .windowBackgroundColor;panel.isOpaque=false;panel.hasShadow=true;panel.center()
        let label = NSTextField(labelWithString: ProcessInfo.processInfo.environment["ORIUM_CAPTURE_LABEL"] ?? "ORIUM · Screenshot for Trusted iPhone")
        label.frame=NSRect(x:18,y:18,width:300,height:20);panel.contentView?.addSubview(label);panel.orderFrontRegardless()
        defer {panel.close()}
        do {
            try await Task.sleep(for:.milliseconds(180))
            let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
            guard let display=content.displays.first(where:{$0.displayID==CGMainDisplayID()}) else {return packet(["version":1,"error":"no_display"])}
            let filter=SCContentFilter(display:display,excludingApplications:content.applications.filter{$0.processID==ProcessInfo.processInfo.processIdentifier},exceptingWindows:[])
            let config=SCStreamConfiguration()
            let scale=min(1,960.0/Double(max(display.width,display.height)))
            config.width=max(1,Int(Double(display.width)*scale));config.height=max(1,Int(Double(display.height)*scale));config.showsCursor=false
            let image=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            for maximum in [960,720,480] {
                let scale=min(1,Double(maximum)/Double(max(image.width,image.height)))
                let width=max(1,Int(Double(image.width)*scale)),height=max(1,Int(Double(image.height)*scale))
                guard let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {continue}
                context.interpolationQuality = .high;context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
                guard let resized=context.makeImage() else {continue}
                for quality in [0.55,0.3,0.15] {
                    let data=NSMutableData()
                    guard let encoder=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else {continue}
                    CGImageDestinationAddImage(encoder,resized,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
                    guard CGImageDestinationFinalize(encoder),data.length<=32768 else {continue}
                    preferences.synchronize();guard preferences.bool(forKey:"orium.screen.preview.enabled"),CGPreflightScreenCaptureAccess() else {return packet(["version":1,"error":"owner_disabled"])}
                    return packet(["version":1,"width":width,"height":height,"timestamp_ms":UInt64(Date().timeIntervalSince1970*1000),"jpeg":(data as Data).base64EncodedString()])
                }
            }
            return packet(["version":1,"error":"content_too_large"])
        }catch {return packet(["version":1,"error":"capture_failed"])}
    }
    static func failure(_ code:String){emit(["version":1,"error":code])}
    static func packet(_ value:[String:Any])->Data {
        guard var data=try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys,.withoutEscapingSlashes]),data.count<=49151 else {return Data()}
        data.append(10);return data
    }
    static func emit(_ value:[String:Any]){FileHandle.standardOutput.write(packet(value))}
    static func socketPath() throws->String {
        let home=try FileManager.default.attributesOfItem(atPath:FileManager.default.homeDirectoryForCurrentUser.path)
        guard let device=home[.systemNumber] as? NSNumber,let inode=home[.systemFileNumber] as? NSNumber else {throw CocoaError(.fileReadNoPermission)}
        let directory="/tmp/orium-screen-\(getuid())"
        if !FileManager.default.fileExists(atPath:directory) {try FileManager.default.createDirectory(atPath:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
        let values=try FileManager.default.attributesOfItem(atPath:directory)
        guard values[.type] as? FileAttributeType == .typeDirectory,(values[.ownerAccountID] as? NSNumber)?.uint32Value==getuid(),let mode=values[.posixPermissions] as? NSNumber,mode.uint16Value & 0o077 == 0 else {throw CocoaError(.fileReadNoPermission)}
        return directory+"/\(device)-\(inode).sock"
    }
    static func endpoint(_ path:String)throws->sockaddr_un {
        let bytes=Array(path.utf8)+[0];var address=sockaddr_un();address.sun_len=UInt8(MemoryLayout<sockaddr_un>.size);address.sun_family=sa_family_t(AF_UNIX)
        guard bytes.count<=MemoryLayout.size(ofValue:address.sun_path) else {throw CocoaError(.fileReadInvalidFileName)}
        withUnsafeMutableBytes(of:&address.sun_path){$0.copyBytes(from:bytes)};return address
    }
    static func connect(_ fd:Int32,_ path:String)throws->Bool {
        var address=try endpoint(path)
        return withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))==0}}
    }
    static func configure(_ fd:Int32){let flags=fcntl(fd,F_GETFL);if flags>=0 {_ = fcntl(fd,F_SETFL,flags & ~O_NONBLOCK)};var timeout=timeval(tv_sec:8,tv_usec:0);var yes:Int32=1;_ = setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size));_ = setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size));_ = setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout<Int32>.size))}
    static func owner(_ fd:Int32)->Bool {var uid:uid_t=0,gid:gid_t=0;return getpeereid(fd,&uid,&gid)==0 && uid==getuid()}
    static func peerPID(_ fd:Int32)->pid_t? {var pid:pid_t=0;var size=socklen_t(MemoryLayout<pid_t>.size);guard getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&size)==0,pid>1 else{return nil};return pid}
    static func signedComponent(_ fd:Int32)->Bool {
        guard let pid=peerPID(fd) else{return false}
        var own:SecCode?,peer:SecCode?,staticOwn:SecStaticCode?,requirement:SecRequirement?
        let flags=SecCSFlags(rawValue:0)
        guard SecCodeCopySelf(flags,&own)==errSecSuccess,let own,SecCodeCopyStaticCode(own,flags,&staticOwn)==errSecSuccess,let staticOwn,SecCodeCopyDesignatedRequirement(staticOwn,flags,&requirement)==errSecSuccess,let requirement,SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributePid:pid] as CFDictionary,flags,&peer)==errSecSuccess,let peer else{return false}
        return SecCodeCheckValidity(peer,flags,requirement)==errSecSuccess
    }
    struct Identity:Equatable {let uid:uid_t;let parent:pid_t;let seconds:Int;let micros:Int}
    static func identity(_ pid:pid_t)->Identity? {
        guard pid>1 else{return nil}
        var info=kinfo_proc(),size=MemoryLayout<kinfo_proc>.stride
        var mib:[Int32]=[CTL_KERN,KERN_PROC,KERN_PROC_PID,pid]
        let result=mib.withUnsafeMutableBufferPointer{sysctl($0.baseAddress,UInt32($0.count),&info,&size,nil,0)}
        guard result==0,size==MemoryLayout<kinfo_proc>.size,info.kp_proc.p_pid==pid else{return nil}
        return Identity(uid:info.kp_eproc.e_ucred.cr_uid,parent:info.kp_eproc.e_ppid,seconds:Int(info.kp_proc.p_starttime.tv_sec),micros:Int(info.kp_proc.p_starttime.tv_usec))
    }
    static func trustedSSHAncestry(_ original:pid_t)->Bool {
        var pid=original
        for _ in 0..<16 {
            // PROC_PIDTBSDINFO may reject root processes with EPERM on macOS.
            // KERN_PROC_PID exposes only the public identity fields we need.
            guard let before=identity(pid) else{return false}
            if before.uid==0 {
                var path=[CChar](repeating:0,count:4096)
                let size=proc_pidpath(pid,&path,UInt32(path.count))
                let executable=String(decoding:path.prefix{$0 != 0}.map{UInt8(bitPattern:$0)},as:UTF8.self)
                guard let after=identity(pid),before==after else{return false}
                if size>0,["/usr/sbin/sshd","/usr/libexec/sshd-session"].contains(executable) {return true}
            }
            guard before.parent>1,before.parent != pid else{return false};pid=before.parent
        }
        return false
    }
    static func write(_ data:Data,to fd:Int32)->Bool {
        data.withUnsafeBytes {bytes in var sent=0;while sent<bytes.count {let n=Darwin.write(fd,bytes.baseAddress!.advanced(by:sent),bytes.count-sent);if n<=0{return false};sent+=n};return true}
    }
    static func captureFromLocalHost() {
        let fd=socket(AF_UNIX,SOCK_STREAM,0);guard fd>=0 else {failure("capture_failed");return};defer{Darwin.close(fd)};configure(fd)
        do {guard trustedSSHAncestry(getpid()),try connect(fd,socketPath()),owner(fd),signedComponent(fd),write(Data("frame\n".utf8),to:fd) else {failure("capture_failed");return}
            var bytes=Data(),buffer=[UInt8](repeating:0,count:4096)
            while true {let n=Darwin.read(fd,&buffer,buffer.count);if n==0{break};guard n>0,bytes.count+n<=49152 else {failure("capture_failed");return};bytes.append(contentsOf:buffer.prefix(n))}
            guard !bytes.isEmpty else {failure("capture_failed");return};FileHandle.standardOutput.write(bytes)
        }catch {failure("capture_failed")}
    }
    @MainActor static func serveLocalHost() async {
        guard #available(macOS 14.0,*) else {failure("unsupported_platform");return}
        guard CGPreflightScreenCaptureAccess() else {failure("permission_denied");return}
        let listener=socket(AF_UNIX,SOCK_STREAM,0);guard listener>=0 else{return}
        let state=SocketState(listener:listener)
        var path:String?
        var ownedInode:NSNumber?
        defer {state.cancel();Darwin.close(listener);if let path,let ownedInode,(try? FileManager.default.attributesOfItem(atPath:path)[.systemFileNumber] as? NSNumber)==ownedInode {try? FileManager.default.removeItem(atPath:path)}}
        do {
            let endpointPath=try socketPath()
            if FileManager.default.fileExists(atPath:endpointPath) {
                let meta=try FileManager.default.attributesOfItem(atPath:endpointPath)
                guard meta[.type] as? FileAttributeType == .typeSocket,(meta[.ownerAccountID] as? NSNumber)?.uint32Value==getuid() else{return}
                let probe=socket(AF_UNIX,SOCK_STREAM,0);configure(probe);let active=try connect(probe,endpointPath);Darwin.close(probe);guard !active else {return}
                try FileManager.default.removeItem(atPath:endpointPath)
            }
            var address=try endpoint(endpointPath)
            let bound=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(listener,$0,socklen_t(MemoryLayout<sockaddr_un>.size))==0}}
            guard bound else{return}
            path=endpointPath;ownedInode=(try FileManager.default.attributesOfItem(atPath:endpointPath))[.systemFileNumber] as? NSNumber
            guard chmod(endpointPath,0o600)==0,listen(listener,2)==0 else{return}
            Task.detached {var byte:UInt8=0;while Darwin.read(STDIN_FILENO,&byte,1)>0{};state.cancel()}
            _ = fcntl(listener,F_SETFL,fcntl(listener,F_GETFL) | O_NONBLOCK)
            while !state.cancelled {
                let ready=await Task.detached {var waits=[pollfd(fd:listener,events:Int16(POLLIN),revents:0),pollfd(fd:STDIN_FILENO,events:Int16(POLLIN),revents:0)];let n=poll(&waits,2,-1);return n>0 && waits[1].revents==0}.value
                guard ready,!state.cancelled else{break}
                let client=Darwin.accept(listener,nil,nil)
                if client<0 {if errno==EAGAIN {continue};break};state.setClient(client);configure(client)
                if owner(client),signedComponent(client),let pid=peerPID(client),trustedSSHAncestry(pid) {
                    let valid=await Task.detached {var request=[UInt8](repeating:0,count:6);var count=0;while count<6 {let n=request.withUnsafeMutableBytes{Darwin.read(client,$0.baseAddress!.advanced(by:count),6-count)};if n<=0{return false};count+=n};return request==Array("frame\n".utf8)}.value
                    if valid,!state.cancelled {let data=await captureFrame();if !state.cancelled {_ = Self.write(data,to:client)}}
                }
                state.setClient(-1);Darwin.close(client)
            }
        }catch{return}
    }
}
private final class SocketState:@unchecked Sendable {
    private let lock=NSLock()
    private let listener:Int32
    private var client:Int32 = -1
    private var stopped=false
    init(listener:Int32){self.listener=listener}
    var cancelled:Bool {lock.lock();defer{lock.unlock()};return stopped}
    func setClient(_ value:Int32){lock.lock();client=value;if stopped,value>=0{_ = Darwin.shutdown(value,SHUT_RDWR)};lock.unlock()}
    func cancel(){lock.lock();defer{lock.unlock()};guard !stopped else{return};stopped=true;_ = Darwin.shutdown(listener,SHUT_RDWR);if client>=0 {_ = Darwin.shutdown(client,SHUT_RDWR)}}
}
