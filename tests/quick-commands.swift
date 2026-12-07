import Foundation
@main struct Check {
    static func main() throws {
        let record=QuickCommand(title:"Check",command:"pwd",directory:"/tmp")
        precondition(record.valid && record.input=="cd -- '/tmp' && pwd\n")
        for path in ["/tmp/with space", "/tmp/a'b", "/tmp/$(id);x", "/tmp/\"quoted\""] {
            let process=Process();process.executableURL=URL(fileURLWithPath:"/bin/sh")
            process.arguments=["-c","printf '%s' "+QuickCommand.quote(path)]
            let pipe=Pipe();process.standardOutput=pipe
            try process.run();let data=pipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
            precondition(process.terminationStatus==0 && String(decoding:data,as:UTF8.self)==path)
        }
        for command in ["", "pwd\nrm", "a\0b", "\u{1B}[31m",String(repeating:"a",count:2049)] {var bad=record;bad.command=command;precondition(!bad.valid)}
        var bad=record;bad.directory="relative";precondition(!bad.valid)
        var archive=QuickCommandArchive(route:"r",host:"h",user:"u",records:[record]);precondition(archive.valid)
        archive.records=[record,record];precondition(!archive.valid)
        archive.records=(0..<9).map {QuickCommand(title:"t\($0)",command:"pwd",directory:"")};precondition(!archive.valid)
        print("Quick-command validation, absolute directory, real shell quoting, control-byte rejection and limits passed")
    }
}
