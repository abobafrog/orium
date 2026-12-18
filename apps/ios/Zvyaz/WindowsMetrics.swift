import Foundation

struct WindowsMetrics:Decodable,Identifiable {
    var receivedAt=Date()
    enum CodingKeys:String,CodingKey {case version,timestamp_ms,cpu_percent,memory_total,memory_available,disk_total,disk_available,disk_root,uptime_seconds}
    var id:UInt64 {timestamp_ms}
    var date:Date {Date(timeIntervalSince1970:Double(timestamp_ms)/1000)}
    let version:Int
    let timestamp_ms:UInt64
    let cpu_percent:Double?
    let memory_total:UInt64?
    let memory_available:UInt64?
    let disk_total:UInt64?
    let disk_available:UInt64?
    let disk_root:String?
    let uptime_seconds:UInt64
    var memoryPercent:Double? {percent(memory_total,memory_available)}
    var diskPercent:Double? {percent(disk_total,disk_available)}
    private func percent(_ total:UInt64?,_ available:UInt64?)->Double? {
        guard let total,let available,total>0,available<=total else{return nil}
        return 100*Double(total-available)/Double(total)
    }
    static func parse(_ text:String)->Self? {
        guard text.utf8.count<=8192,let data=text.data(using:.utf8),let s=try? JSONDecoder().decode(Self.self,from:data),s.version==1,s.timestamp_ms<=253402300799000 else{return nil}
        guard s.cpu_percent.map({$0.isFinite && (0...100).contains($0)}) ?? true else{return nil}
        for (total,available) in [(s.memory_total,s.memory_available),(s.disk_total,s.disk_available)] {
            switch (total,available) {case (nil,nil):break;case let (.some(t),.some(a)) where t>0 && a<=t:break;default:return nil}
        }
        if let root=s.disk_root {let b=Array(root.utf8);guard b.count==3,((65...90).contains(b[0]) || (97...122).contains(b[0])),b[1]==58,b[2]==92 else{return nil}}
        return s
    }
}
