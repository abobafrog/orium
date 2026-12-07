import Foundation
@main struct Check {
    static func main() throws {
        let record=WorkspaceRecord(title:"App",terminal:"zvyaz",port:8000,note:"offline note")
        precondition(record.valid)
        for name in ["","-bad","x;id","$(id)","x:y",String(repeating:"a",count:49)] {var bad=record;bad.terminal=name;precondition(!bad.valid)}
        var bad=record;bad.note=String(repeating:"🔒",count:1025);precondition(!bad.valid)
        bad=record;bad.port=0;precondition(!bad.valid)
        var profile=ClientProfile();profile.relay.route="r";profile.host_fingerprint="h";profile.username="u"
        var archive=WorkspaceArchive(route:"r",host:"h",user:"u",records:[record])
        precondition(archive.valid && archive.matches(profile))
        let restored=try JSONDecoder().decode(WorkspaceArchive.self,from:JSONEncoder().encode(archive));precondition(restored.records==[record])
        archive.records=[record,record];precondition(!archive.valid)
        archive.records=(0..<9).map {WorkspaceRecord(title:"App \($0)",terminal:"tab_\($0)",note:"")};precondition(!archive.valid)
        profile.host_fingerprint="other";precondition(!archive.matches(profile))
        print("Workspace validation, UTF8 limit, profile scope, duplicate/cap limits and roundtrip passed")
    }
}
