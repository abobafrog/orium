import Foundation
import Security
import OSLog
import Darwin

// Separate from screen capture. Only GUI-selected repositories and fixed read operations.
@main
struct ORIUMGit {
    static let marker="@orium_git_v1\n"
    static func envelope(_ value:[String:Any])->Data {
        guard let data=try? JSONSerialization.data(withJSONObject:value),data.count<=45000 else{return Data()}
        return Data(marker.utf8)+data
    }
    static func failure(_ code:String)->Data {envelope(["version":1,"error_code":code])}
    static func main() {
        let args=Array(CommandLine.arguments.dropFirst())
        if args == ["diagnose"] {diagnose();return}
        if args == ["serve"] {guard trustedGUIParent() else{exit(71)};serve();return}
        guard args.count==2,args[0]=="request",args[1].utf8.count<=11000,let data=Data(base64Encoded:args[1]),data.count<=8192 else {FileHandle.standardOutput.write(failure("query_rejected"));return}
        request(data)
    }
    static func diagnose() {
        var result:[String:Any]=["version":1,"ssh_context":trustedSSHAncestry(getpid())]
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else{result["socket_created"]=false;printReport(result);return}
        defer{Darwin.close(fd)};configure(fd)
        do {
            let connected=try connect(fd,socketPath());result["socket_connected"]=connected
            if connected {
                let sameUser=owner(fd),signed=signedComponent(fd);result["same_user"]=sameUser;result["peer_signature"]=signed
                if sameUser,signed,write(Data("{\"diagnostic\":true}\n".utf8),to:fd) {
                    var data=Data(),buffer=[UInt8](repeating:0,count:1024)
                    while data.count<2048 {let n=Darwin.read(fd,&buffer,buffer.count);if n<=0{break};data.append(contentsOf:buffer.prefix(n))}
                    if data.starts(with:Data(marker.utf8)),let value=try? JSONSerialization.jsonObject(with:data.dropFirst(marker.utf8.count)) as? [String:Any] {
                        result["authenticated_channel"]=value["version"] as? Int==1 && value["error_code"] as? String=="repository_not_allowed"
                    }else{result["authenticated_channel"]=false}
                }
            }
        }catch{result["endpoint_available"]=false}
        printReport(result)
    }
    static func printReport(_ value:[String:Any]) {if var data=try? JSONSerialization.data(withJSONObject:value,options:.sortedKeys) {data.append(10);FileHandle.standardOutput.write(data)}}
    static func trustedGUIParent()->Bool {
        let flags=SecCSFlags(rawValue:0)
        var own:SecCode?,staticOwn:SecStaticCode?,info:CFDictionary?,peer:SecCode?,requirement:SecRequirement?
        guard SecCodeCopySelf(flags,&own)==errSecSuccess,let own,SecCodeCopyStaticCode(own,flags,&staticOwn)==errSecSuccess,let staticOwn,SecCodeCopySigningInformation(staticOwn,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,let team=(info as? [String:Any])?[kSecCodeInfoTeamIdentifier as String] as? String,!team.isEmpty,team.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber)}),SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributePid:getppid()] as CFDictionary,flags,&peer)==errSecSuccess,let peer else{return false}
        let text="anchor apple generic and identifier \"app.zvyaz.mac\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecRequirementCreateWithString(text as CFString,flags,&requirement)==errSecSuccess,let requirement else{return false}
        return SecCodeCheckValidity(peer,flags,requirement)==errSecSuccess
    }
    static func readLine(_ fd:Int32,limit:Int,seconds:Double)->Data? {
        let deadline=ProcessInfo.processInfo.systemUptime+seconds;var bytes=Data()
        while ProcessInfo.processInfo.systemUptime<deadline {
            var descriptor=pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            guard poll(&descriptor,1,100)>=0 else{return nil}
            if descriptor.revents==0 {continue}
            var byte:UInt8=0;guard Darwin.read(fd,&byte,1)==1 else{return nil}
            if byte==10 {return bytes};guard bytes.count<limit else{return nil};bytes.append(byte)
        };return nil
    }
    enum Stage:String {case clientSSH="client_ssh_context",socket="socket_unavailable",uid="peer_uid",signature="peer_signature",write="write_failed",read="read_failed",serverSignature="server_rejected_signature",serverSSH="server_rejected_ssh_context",serverUID="server_rejected_uid"}
    static func record(_ stage:Stage) {Logger(subsystem:"app.zvyaz.git-access",category:"channel").error("Local Git channel: \(stage.rawValue,privacy:.public)")}
    static func request(_ query:Data) {
        let fd=socket(AF_UNIX,SOCK_STREAM,0);guard fd>=0 else{FileHandle.standardOutput.write(failure("host_access_unavailable"));return};defer{Darwin.close(fd)};configure(fd)
        do {
            guard trustedSSHAncestry(getpid()) else{record(.clientSSH);FileHandle.standardOutput.write(failure("host_access_unavailable"));return}
            guard try connect(fd,socketPath()) else{record(.socket);FileHandle.standardOutput.write(failure("host_access_unavailable"));return}
            guard owner(fd) else{record(.uid);FileHandle.standardOutput.write(failure("host_access_unavailable"));return}
            guard signedComponent(fd) else{record(.signature);FileHandle.standardOutput.write(failure("host_access_unavailable"));return}
            guard write(query+Data([10]),to:fd) else{record(.write);FileHandle.standardOutput.write(failure("host_access_unavailable"));return}
            var data=Data(),buffer=[UInt8](repeating:0,count:4096)
            while true {let n=Darwin.read(fd,&buffer,buffer.count);if n==0{break};guard n>0,data.count+n<=45032 else{FileHandle.standardOutput.write(failure("query_rejected"));return};data.append(contentsOf:buffer.prefix(n))}
            guard data.starts(with:Data(marker.utf8)) else{record(.read);FileHandle.standardOutput.write(failure("host_access_unavailable"));return};FileHandle.standardOutput.write(data)
        }catch{FileHandle.standardOutput.write(failure("host_access_unavailable"))}
    }
    static func serve() {
        guard let config=readLine(STDIN_FILENO,limit:16384,seconds:3),let values=try? JSONSerialization.jsonObject(with:config) as? [String:Any],values["version"] as? Int==1,let paths=values["roots"] as? [String],!paths.isEmpty,paths.count<=4 else{exit(72)}
        let roots=paths.compactMap{Root(path:$0)};guard roots.count==paths.count else{exit(73)}
        let listener=socket(AF_UNIX,SOCK_STREAM,0);guard listener>=0 else{return}
        let state=SocketState(listener:listener);var path:String?,ownedInode:NSNumber?
        defer{state.cancel();Darwin.close(listener);if let path,let ownedInode,(try? FileManager.default.attributesOfItem(atPath:path)[.systemFileNumber] as? NSNumber)==ownedInode {try? FileManager.default.removeItem(atPath:path)}}
        do {
            let endpointPath=try socketPath()
            if FileManager.default.fileExists(atPath:endpointPath) {
                let meta=try FileManager.default.attributesOfItem(atPath:endpointPath)
                guard meta[.type] as? FileAttributeType == .typeSocket,(meta[.ownerAccountID] as? NSNumber)?.uint32Value==getuid() else{return}
                let probe=socket(AF_UNIX,SOCK_STREAM,0);configure(probe);let active=try connect(probe,endpointPath);Darwin.close(probe);guard !active else{return}
                try FileManager.default.removeItem(atPath:endpointPath)
            }
            var address=try endpoint(endpointPath)
            let bound=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(listener,$0,socklen_t(MemoryLayout<sockaddr_un>.size))==0}}
            guard bound else{return};path=endpointPath;ownedInode=(try FileManager.default.attributesOfItem(atPath:endpointPath))[.systemFileNumber] as? NSNumber
            guard chmod(endpointPath,0o600)==0,listen(listener,2)==0 else{exit(74)}
            FileHandle.standardOutput.write(Data("{\"version\":1,\"type\":\"git_ready\"}\n".utf8))
            DispatchQueue.global().async{var byte:UInt8=0;while Darwin.read(STDIN_FILENO,&byte,1)>0{};state.cancel()}
            _ = fcntl(listener,F_SETFL,fcntl(listener,F_GETFL) | O_NONBLOCK)
            while !state.cancelled {
                var waits=[pollfd(fd:listener,events:Int16(POLLIN),revents:0),pollfd(fd:STDIN_FILENO,events:Int16(POLLIN),revents:0)]
                let count=poll(&waits,2,-1)
                if count<0 {if errno==EINTR {continue};break}
                if waits[1].revents != 0 {state.cancel();break}
                guard !state.cancelled else{break}
                let client=Darwin.accept(listener,nil,nil);if client<0 {if errno==EAGAIN {continue};break};state.setClient(client);configure(client)
                if !owner(client) {record(.serverUID)}
                else if !signedComponent(client) {record(.serverSignature)}
                else if let pid=peerPID(client),trustedSSHAncestry(pid) {
                    if let data=readLine(client,limit:8192,seconds:2) {
                        let reply=GitRead.execute(data,roots:roots,client:client,state:state)
                        if !state.cancelled {_ = write(reply,to:client)}
                    }
                }else{record(.serverSSH)}
                state.setClient(-1);Darwin.close(client)
            }
        }catch{return}
    }
    static func socketPath() throws->String {
        let home=try FileManager.default.attributesOfItem(atPath:FileManager.default.homeDirectoryForCurrentUser.path)
        guard let device=home[.systemNumber] as? NSNumber,let inode=home[.systemFileNumber] as? NSNumber else {throw CocoaError(.fileReadNoPermission)}
        let directory="/tmp/orium-git-\(getuid())"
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
}
final class SocketState:@unchecked Sendable {
    private let lock=NSLock()
    private let listener:Int32
    private var client:Int32 = -1
    private var stopped=false
    init(listener:Int32){self.listener=listener}
    var cancelled:Bool {lock.lock();defer{lock.unlock()};return stopped}
    func setClient(_ value:Int32){lock.lock();client=value;if stopped,value>=0{_ = Darwin.shutdown(value,SHUT_RDWR)};lock.unlock()}
    func cancel(){lock.lock();defer{lock.unlock()};guard !stopped else{return};stopped=true;_ = Darwin.shutdown(listener,SHUT_RDWR);if client>=0 {_ = Darwin.shutdown(client,SHUT_RDWR)}}
}
