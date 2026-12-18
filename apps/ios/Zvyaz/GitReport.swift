import Foundation

struct GitReport:Decodable {
    let version:Int
    let kind:String
    let blocked_reason:String?
    let error_code:String?
    let branch:String?
    let files:[File]?
    let total_files:Int?
    let truncated:Bool?
    let commits:[Commit]?
    let diff:String?
    let file:String?
    var received=Date()
    enum CodingKeys:String,CodingKey{case version,kind,blocked_reason,error_code,branch,files,total_files,truncated,commits,diff,file}
    struct File:Decodable,Identifiable {var id:String{path};let index:String;let working:String;let path:String;let previous_path:String?;var title:String {if index=="U" || working=="U" {return L("Conflict")};if index=="R" || working=="R" {return L("Renamed")};if index=="A" {return L("Added")};if index=="D" || working=="D" {return L("Deleted")};return L("Modified")}}
    struct Commit:Decodable,Identifiable {var id:String{hash};let hash:String;let timestamp:UInt64;let subject:String}
    static func parse(_ text:String)->Self? {
        guard text.utf8.count<=60000,let data=text.data(using:.utf8),let report=try? JSONDecoder().decode(Self.self,from:data),report.version==1,["status","history","diff","staged_diff"].contains(report.kind) else{return nil}
        if let code=report.error_code {return ["repository_not_allowed","host_access_unavailable","permission_denied","path_missing","not_repository","ownership_refused","empty_history","developer_tools","command_missing","command_failed","output_limit","channel_busy","timeout","query_rejected"].contains(code) ? report:nil}
        if let blocked=report.blocked_reason {return blocked=="external_filters" ? report:nil}
        switch report.kind {
        case "status":
            guard let branch=report.branch,!branch.isEmpty,branch.utf8.count<=1024,let files=report.files,files.count<=64,let total=report.total_files,(0...8192).contains(total),files.count==min(total,64),report.truncated==(total>64),files.allSatisfy({!$0.path.isEmpty && $0.path.utf8.count<=2048 && $0.index.utf8.count==1 && $0.working.utf8.count==1}) else{return nil}
        case "history":
            guard let commits=report.commits,commits.count<=12,commits.allSatisfy({[40,64].contains($0.hash.utf8.count) && $0.hash.allSatisfy{"0123456789abcdefABCDEF".contains($0)} && $0.subject.utf8.count<=4096 && $0.timestamp<=253402300799}) else{return nil}
        default:
            guard let file=report.file,!file.isEmpty,file.utf8.count<=2048,let diff=report.diff,diff.utf8.count<=32768 else{return nil}
        }
        return report
    }

}
