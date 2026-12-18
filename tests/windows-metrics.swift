import Foundation
@main struct WindowsMetricsChecks {
    static func main() {
        let good=#"{"version":1,"timestamp_ms":1000,"cpu_percent":20,"memory_total":100,"memory_available":25,"disk_total":200,"disk_available":50,"disk_root":"C:\\","uptime_seconds":100}"#
        let s=WindowsMetrics.parse(good)!
        precondition(s.memoryPercent==75 && s.diskPercent==75)
        precondition(WindowsMetrics.parse(good.replacingOccurrences(of:"\"cpu_percent\":20",with:"\"cpu_percent\":101"))==nil)
        precondition(WindowsMetrics.parse(good.replacingOccurrences(of:"\"memory_available\":25",with:"\"memory_available\":101"))==nil)
        precondition(WindowsMetrics.parse(good.replacingOccurrences(of:"C:",with:"\\\\server"))==nil)
        precondition(WindowsMetrics.parse(String(repeating:" ",count:8193))==nil)
        precondition(WindowsMetrics.parse(#"{"version":1,"timestamp_ms":1,"uptime_seconds":1}"#)?.cpu_percent==nil)
        print("Windows snapshot decoder: counters, unavailable values and bounds passed")
    }
}
