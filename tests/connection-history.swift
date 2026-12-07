import Foundation
@main struct HistoryCheck {
    static func main() throws {
        let now=Date(timeIntervalSince1970:2000000000)
        var history=ConnectionHistory()
        for i in 0..<300 { history.append(i%2==0 ? "connected":"disconnected",now:now.addingTimeInterval(Double(i))) }
        precondition(history.records.count==128)
        history.append("token=SHOULD_NEVER_SAVE",now:now.addingTimeInterval(301))
        precondition(history.records.count==128)
        let data=try JSONEncoder().encode(history)
        precondition(data.count<65536 && !String(decoding:data,as:UTF8.self).contains("SHOULD_NEVER_SAVE"))
        history.prune(now:now.addingTimeInterval(8*86400)); precondition(history.records.isEmpty)
        history.days=99;history.prune();precondition(history.days==7)
        print("Bounded history, retention, unknown-state rejection and safe serialization passed")
    }
}
