import Foundation

struct HelperMetrics:Decodable,Sendable {
    let connection_attempts:UInt64;let transport_errors:UInt64;let received_bytes:UInt64;let sent_bytes:UInt64
    let relay_rtt_us:UInt64?;let queued_send_bytes:UInt64?;let queued_receive_bytes:UInt64?
    let active_tokio_tasks:UInt64;let uptime_seconds:UInt64
}
struct HelperUpdate:Sendable {let state:String;let metrics:HelperMetrics?}
final class HelperStatusParser: @unchecked Sendable {
    private let lock=NSLock();private var line=Data();private var dropping=false
    static let allowed:Set<String>=["connecting","relay_peer_ready","forwarding","retrying","failed","stopped"]
    private struct Event:Decodable {let version:Int;let state:String;let metrics:HelperMetrics?}
    func feed(_ data:Data)->String? {feedUpdate(data)?.state}
    func feedUpdate(_ data:Data)->HelperUpdate? {
        lock.lock();defer {lock.unlock()};var latest:HelperUpdate?
        for byte in data {
            if byte==10 {
                if !dropping,let value=try? JSONDecoder().decode(Event.self,from:line),value.version==1,Self.allowed.contains(value.state),value.metrics?.queued_send_bytes.map({$0<=65536}) != false,value.metrics?.queued_receive_bytes.map({$0<=65536}) != false {latest=HelperUpdate(state:value.state,metrics:value.metrics)}
                line.removeAll(keepingCapacity:true);dropping=false
            }else if !dropping {if line.count<1024 {line.append(byte)}else{line.removeAll(keepingCapacity:true);dropping=true}}
        }
        return latest
    }
}
