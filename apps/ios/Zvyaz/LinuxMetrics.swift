import Foundation

struct LinuxMetrics:Decodable,Identifiable {
    var id:Date {date}
    var date=Date()
    let timestamp_ms:UInt64?
    let version:Int
    let cpu_percent:Double?
    let cores:[Double?]
    let memory_total:UInt64?
    let memory_available:UInt64?
    let memory_cached:UInt64?
    let swap_total:UInt64?
    let swap_free:UInt64?
    let disk_total:UInt64?
    let disk_used:UInt64?
    let disk_available:UInt64?
    let load:[Double]
    let uptime_seconds:Double?
    let interfaces:[Interface]
    enum CodingKeys:String,CodingKey {case timestamp_ms,version,cpu_percent,cores,memory_total,memory_available,memory_cached,swap_total,swap_free,disk_total,disk_used,disk_available,load,uptime_seconds,interfaces}
    struct Interface:Decodable,Identifiable {
        var id:String {name}
        let name:String
        let received:UInt64
        let sent:UInt64
        let receive_per_second:Double?
        let send_per_second:Double?
    }
    var memoryUsed:UInt64? {guard let total=memory_total,let available=memory_available,available<=total else{return nil};return total-available}
    var memoryPercent:Double? {guard let total=memory_total,total>0,let used=memoryUsed else{return nil};return 100*Double(used)/Double(total)}
    var diskPercent:Double? {guard let total=disk_total,total>0,let used=disk_used else{return nil};return 100*Double(used)/Double(total)}
    static func parse(_ text:String)->LinuxMetrics? {
        guard text.utf8.count<=32768,let data=text.data(using:.utf8),var value=try? JSONDecoder().decode(Self.self,from:data),value.version==1,value.cores.count<=128,value.interfaces.count<=64,value.load.count<=3 else{return nil}
        guard ([value.cpu_percent,value.memoryPercent,value.diskPercent]+value.cores).allSatisfy({$0.map{ $0.isFinite && (0...100).contains($0) } ?? true}) else{return nil}
        if let timestamp=value.timestamp_ms {guard timestamp<=253402300799000 else{return nil};value.date=Date(timeIntervalSince1970:Double(timestamp)/1000)}
        return value
    }
}
