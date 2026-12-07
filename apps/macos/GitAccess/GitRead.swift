import Foundation
import Darwin

struct Root {
    let path:String
    private let inode:NSNumber
    private let device:NSNumber
    init?(path:String) {
        guard path.hasPrefix("/"),path.utf8.count<=1024,!path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),!path.split(separator:"/").contains("..") else{return nil}
        let canonical=URL(fileURLWithPath:path).resolvingSymlinksInPath().standardizedFileURL.path
        guard canonical==path,let meta=try? FileManager.default.attributesOfItem(atPath:path),meta[.type] as? FileAttributeType == .typeDirectory,let inode=meta[.systemFileNumber] as? NSNumber,let device=meta[.systemNumber] as? NSNumber,let git=try? FileManager.default.attributesOfItem(atPath:path+"/.git"),git[.type] as? FileAttributeType == .typeDirectory else{return nil}
        self.path=path;self.inode=inode;self.device=device
    }
    func matches(_ requested:String)->Bool {
        guard requested==path,let current=Root(path:requested) else{return false}
        return current.inode==inode && current.device==device
    }
}
struct GitRead {
    static func execute(_ data:Data,roots:[Root],client:Int32,state:SocketState)->Data {
        guard data.count<=8192,let query=try? JSONSerialization.jsonObject(with:data) as? [String:Any],Set(query.keys).isSubset(of:["path","kind","file"]),let path=query["path"] as? String,roots.contains(where:{$0.matches(path)}),let kind=query["kind"] as? String,["status","history","diff","staged_diff"].contains(kind) else{return ORIUMGit.failure("repository_not_allowed")}
        var operation:[String]
        switch kind {
        case "status":operation=["status","--porcelain=v1","--branch","-z","--untracked-files=no","--ignore-submodules=all"]
        case "history":operation=["log","-n","12","-z","--no-show-signature","--no-notes","--no-decorate","--format=%H%x00%ct%x00%s","--"]
        default:
            guard let file=query["file"] as? String,!file.isEmpty,file.utf8.count<=2048,!file.hasPrefix("/"),!file.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),!file.split(separator:"/").contains("..") else{return ORIUMGit.failure("query_rejected")}
            operation=["diff"]+(kind=="staged_diff" ? ["--cached"]:[])+["--no-ext-diff","--no-textconv","--no-color","--no-renames","--ignore-submodules=all","--",file]
        }
        if ["status","history"].contains(kind),query["file"] != nil,!(query["file"] is NSNull) {return ORIUMGit.failure("query_rejected")}
        let base=["--literal-pathspecs","--no-optional-locks","--no-pager","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null","-c","log.showSignature=false","-C",path]
        let deadline=ProcessInfo.processInfo.systemUptime+6
        if kind != "history" {
            let check=run(base+["config","--includes","--name-only","--get-regexp","^filter\\..*\\.(clean|process|smudge)$"],client:client,state:state,deadline:deadline,allowedStatuses:[0,1])
            if check.status==0 {return ORIUMGit.envelope(["version":1,"stdout":Data("@external_filters\0".utf8).base64EncodedString()])}
            guard check.status==1,check.error==nil else{return ORIUMGit.failure(check.error ?? "command_failed")}
        }
        guard roots.contains(where:{$0.matches(path)}) else{return ORIUMGit.failure("repository_not_allowed")}
        let result=run(base+operation,client:client,state:state,deadline:deadline)
        guard result.status==0,result.error==nil else{return ORIUMGit.failure(result.error ?? "command_failed")}
        return ORIUMGit.envelope(["version":1,"stdout":result.data.base64EncodedString()])
    }
    struct Output {var data=Data();var status:Int32 = -1;var error:String?}
    static func run(_ arguments:[String],client:Int32,state:SocketState,deadline:TimeInterval,allowedStatuses:Set<Int32>=[0])->Output {
        let process=Process(),output=Pipe(),errors=Pipe()
        process.executableURL=URL(fileURLWithPath:"/usr/bin/git");process.arguments=arguments
        process.environment=["PATH":"/usr/bin:/bin","HOME":FileManager.default.homeDirectoryForCurrentUser.path,"LC_ALL":"C","GIT_OPTIONAL_LOCKS":"0","GIT_TERMINAL_PROMPT":"0","GIT_NO_LAZY_FETCH":"1"]
        process.standardOutput=output;process.standardError=errors;process.standardInput=FileHandle.nullDevice
        var result=Output();var stderr=Data();defer{stderr.resetBytes(in:0..<stderr.count)}
        guard !state.cancelled else{result.error="query_rejected";return result}
        do {try process.run()}catch{result.error="command_missing";return result}
        let out=output.fileHandleForReading.fileDescriptor,err=errors.fileHandleForReading.fileDescriptor
        _ = fcntl(out,F_SETFL,O_NONBLOCK);_ = fcntl(err,F_SETFL,O_NONBLOCK)
        var openOut=true,openErr=true
        while openOut || openErr || process.isRunning {
            if state.cancelled || ProcessInfo.processInfo.systemUptime>=deadline {result.error=state.cancelled ? "query_rejected":"timeout";break}
            var descriptors=[pollfd(fd:openOut ? out:-1,events:Int16(POLLIN),revents:0),pollfd(fd:openErr ? err:-1,events:Int16(POLLIN),revents:0),pollfd(fd:client,events:Int16(POLLIN),revents:0)]
            guard poll(&descriptors,3,50)>=0 else{result.error="command_failed";break}
            if descriptors[2].revents != 0 {result.error="query_rejected";break}
            for i in 0..<2 where descriptors[i].revents != 0 {
                var buffer=[UInt8](repeating:0,count:4096);let count=Darwin.read(i==0 ? out:err,&buffer,buffer.count)
                if count==0 {if i==0 {openOut=false}else{openErr=false}}
                else if count>0 {
                    if i==0 {guard result.data.count+count<=32768 else{result.error="output_limit";break};result.data.append(contentsOf:buffer.prefix(count))}
                    else {stderr.append(contentsOf:buffer.prefix(min(count,max(0,4096-stderr.count))))}
                }else if errno != EAGAIN && errno != EINTR {result.error="command_failed"}
            }
            if result.error != nil {break}
        }
        if process.isRunning {_ = Darwin.kill(process.processIdentifier,SIGKILL)}
        process.waitUntilExit();result.status=process.terminationStatus
        if result.error==nil,!allowedStatuses.contains(result.status) {result.error=category(stderr,status:result.status)}
        return result
    }
    static func category(_ stderr:Data,status:Int32)->String {
        let text=String(decoding:stderr,as:UTF8.self).lowercased()
        if text.contains("operation not permitted") || text.contains("permission denied") {return "permission_denied"}
        if text.contains("not a git repository") {return "not_repository"}
        if text.contains("dubious ownership") || text.contains("unsafe repository") {return "ownership_refused"}
        if text.contains("does not have any commits yet") || text.contains("bad default revision") {return "empty_history"}
        if status==127 {return "command_missing"};return "command_failed"
    }
}
