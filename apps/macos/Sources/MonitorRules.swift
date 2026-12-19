import SwiftUI
import Charts

struct MonitorRule: Codable, Identifiable {
    var id: String;var metric: String;var direction: String
    var threshold: Double;var hysteresis: Double
    var duration_seconds: UInt32;var cooldown_seconds: UInt32;var recovery: Bool
}
struct MonitorRules: Codable {var version: Int;var rules: [MonitorRule]}
struct MonitorEvent: Decodable, Identifiable {
    let timestamp_ms: UInt64;let rule_id: String;let metric: String;let state: String;let value: Double
    var id: String {"\(timestamp_ms)-\(rule_id)-\(state)"}
    var date: Date {Date(timeIntervalSince1970:Double(timestamp_ms)/1000)}
}
struct NumericSeriesPoint: Decodable, Identifiable {
    let timestamp_ms:UInt64;let resolution_seconds:UInt32
    let minimum:Double;let average:Double;let maximum:Double;let samples:UInt64
    var id:UInt64 {timestamp_ms}
    var date:Date {Date(timeIntervalSince1970:Double(timestamp_ms)/1000)}
    var valid:Bool {
        let tolerance=max(1,abs(minimum),abs(maximum))*1e-9
        return minimum.isFinite && average.isFinite && maximum.isFinite && minimum<=maximum && minimum-tolerance<=average && average<=maximum+tolerance && samples>0 && resolution_seconds>0
    }
}
struct MetricChoice: Identifiable {
    let id:String;let title:String
    static let basic:[MetricChoice] = [Self(id:"cpu.total.busy",title:"CPU, %"),Self(id:"memory.free_bytes",title:L("Free RAM, bytes")),Self(id:"memory.wired_bytes",title:L("Wired, bytes")),Self(id:"memory.compressed_bytes",title:L("Compressed, bytes")),Self(id:"memory.swap.used_bytes",title:L("Swap used, bytes")),Self(id:"memory.pressure_level",title:"Pressure: 0 normal / 1 warning / 2 critical"),Self(id:"root_disk.available_bytes",title:L("Storage, bytes")),Self(id:"battery.charge_percent",title:L("Charge, %")),Self(id:"collector_resources.rss_bytes",title:L("Collector RSS, bytes"))]
    static func choices(_ latest:SystemMetrics?)->[MetricChoice] {
        var result=basic
        for item in latest?.network ?? [] {result.append(Self(id:"network.\(item.name).receive_bytes_per_second",title:"\(item.name) RX, B/s"));result.append(Self(id:"network.\(item.name).send_bytes_per_second",title:"\(item.name) TX, B/s"))}
        for volume in latest?.volumes ?? [] {if let id=volume.persistent_id {result.append(Self(id:"volumes.\(id).available_bytes",title:L("%@: available, bytes", "\(volume.mount)")))}}
        for disk in latest?.disk_io ?? [] {result.append(Self(id:"disk_io.\(disk.id).read_bytes_per_second",title:L("Disk %@ read B/s", "\(disk.id)")));result.append(Self(id:"disk_io.\(disk.id).write_bytes_per_second",title:L("Disk %@ write B/s", "\(disk.id)")))}
        return result
    }
}
enum NumericSeriesSummary {
    static func average(_ points:[NumericSeriesPoint])->Double? {
        let values=points.filter(\.valid)
        let count=values.reduce(0.0){$0+Double($1.samples)}
        guard count>0 else{return nil}
        return values.reduce(0.0){$0+$1.average*(Double($1.samples)/count)}
    }
    static func csv(_ points:[NumericSeriesPoint])->String {
        "timestamp_ms,resolution_seconds,min,avg,max,samples\n"+points.prefix(128).map{"\($0.timestamp_ms),\($0.resolution_seconds),\($0.minimum),\($0.average),\($0.maximum),\($0.samples)"}.joined(separator:"\n")
    }
}
struct MetricSeriesPanel: View {
    let choices:[MetricChoice];let points:[NumericSeriesPoint];let displayedKey:String;let displayedRange:String;let busy:Bool
    var onLoad:(String,String)->Void
    @State private var key:String
    init(choices:[MetricChoice],points:[NumericSeriesPoint],displayedKey:String,displayedRange:String,busy:Bool,onLoad:@escaping(String,String)->Void) {
        self.choices=choices;self.points=points;self.displayedKey=displayedKey;self.displayedRange=displayedRange;self.busy=busy;self.onLoad=onLoad
        _key=State(initialValue:choices.first?.id ?? "cpu.total.busy")
    }
    @State private var range="hour"
    @State private var window=1
    @State private var selected:Date?
    private var visible:[NumericSeriesPoint] {
        guard key==displayedKey,range==displayedRange,let first=points.first,let last=points.last else{return []}
        let start=last.date.addingTimeInterval(-last.date.timeIntervalSince(first.date)/Double(window))
        return points.filter{$0.valid && $0.date>=start}
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L("Metric History")).font(.headline)
            Picker(L("Metric"),selection:$key){ForEach(choices){Text($0.title).tag($0.id)}}
            Picker(L("Range"),selection:$range){Text(L("Hour")).tag("hour");Text(L("Day")).tag("day");Text(L("7 Days")).tag("week");Text(L("30 Days")).tag("month")}.pickerStyle(.segmented)
            Button(busy ? L("Loading…") : L("Load Metric")){selected=nil;onLoad(key,range)}.disabled(busy)
            if !visible.isEmpty {
                Picker(L("Zoom Within Loaded Range"),selection:$window){Text(L("All (alternate)")).tag(1);Text(L("Last ½")).tag(2);Text(L("Last ¼")).tag(4)}.pickerStyle(.segmented)
                Chart(visible){point in
                    AreaMark(x:.value(L("Time"),point.date),yStart:.value("Min",point.minimum),yEnd:.value("Max",point.maximum)).foregroundStyle(.blue.opacity(0.12))
                    LineMark(x:.value(L("Time"),point.date),y:.value("Avg",point.average))
                    if let selected,point.id==visible.min(by:{abs($0.date.timeIntervalSince(selected))<abs($1.date.timeIntervalSince(selected))})?.id {RuleMark(x:.value(L("Selection"),point.date)).foregroundStyle(.secondary)}
                }.seriesSelection($selected).frame(height:180)
                if let min=visible.map(\.minimum).min(),let max=visible.map(\.maximum).max(),let avg=NumericSeriesSummary.average(visible){Text("Min \(min,specifier:"%.2f") · Avg \(avg,specifier:"%.2f") · Max \(max,specifier:"%.2f")").font(.caption.monospaced())}
                if let selected,let point=visible.min(by:{abs($0.date.timeIntervalSince(selected))<abs($1.date.timeIntervalSince(selected))}) {
                    Text(L("%@ · %@ · %@ samples · %@ sec window", "\(point.date.formatted())", String(format: "%.2f", point.average), "\(point.samples)", "\(point.resolution_seconds)")).font(.caption.monospaced())
                }
                if visible.count>=4 {
                    let half=visible.count/2
                    if let earlier=NumericSeriesSummary.average(Array(visible.prefix(half))),let later=NumericSeriesSummary.average(Array(visible.suffix(visible.count-half))){Text(L("Average: first half %@ → second half %@ · Δ %@", String(format: "%.2f", earlier), String(format: "%.2f", later), String(format: "%+.2f", later-earlier))).font(.caption)}
                }
                ShareLink(item:NumericSeriesSummary.csv(visible)){Label(L("Export Visible Range as CSV"),systemImage:"square.and.arrow.up")}
            } else {Text(L("No samples loaded for this metric and range.")).font(.caption).foregroundStyle(.secondary)}
            Text(L("Up to 128 aggregated points. Averages are weighted by sample count. Zoom and comparisons use loaded points. Lines connect adjacent points. Gaps don’t indicate zero values. Units appear in the title.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
private extension View {
    @ViewBuilder func seriesSelection(_ date:Binding<Date?>)->some View {
        if #available(macOS 14,iOS 17,*) {self.chartXSelection(value:date)}else{self}
    }
}
struct MonitorEventList: View {
    let events:[MonitorEvent]
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            ForEach(events.prefix(128)){event in
                VStack(alignment:.leading,spacing:4){Text("\(event.rule_id) · \(event.state == "recovered" ? L("Recovery") : L("Threshold Exceeded"))").font(.subheadline.weight(.semibold));Text("\(event.date.formatted()) · \(event.metric) = \(event.value,specifier:"%.2f")").font(.caption.monospaced()).foregroundStyle(.secondary)}
            }
            if events.isEmpty {Text(L("No Events Loaded")).foregroundStyle(.secondary)}
            Text(L("Time Capsule stores up to 512 local rule events for 30 days. It doesn’t record video or keep a complete Mac log.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct MonitorRulesEditor: View {
    @Binding var rules:[MonitorRule]
    @State private var metric="cpu.total.busy"
    @State private var direction="above"
    @State private var threshold=90.0
    @State private var hysteresis=10.0
    @State private var duration=30
    @State private var cooldown=300
    @State private var recovery=true
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L("Alert Rules")).font(.headline)
            ForEach(rules){rule in
                HStack {Text(L("%@ %@ %@ · %@ sec", "\(rule.metric)", "\(rule.direction == "above" ? ">" : "<")", String(format: "%.1f", rule.threshold), "\(rule.duration_seconds)")).font(.caption.monospaced());Spacer();Button(L("Delete"),role:.destructive){rules.removeAll{$0.id==rule.id}}}
            }
            Picker(L("Metric (alternate)"),selection:$metric){ForEach(MetricChoice.basic){Text($0.title).tag($0.id)}}
            Picker(L("Condition"),selection:$direction){Text(L("Above")).tag("above");Text(L("Below")).tag("below")}.pickerStyle(.segmented)
            HStack {Text(L("Threshold"));TextField(L("Threshold"),value:$threshold,format:.number);Text(L("Hysteresis"));TextField(L("Hysteresis"),value:$hysteresis,format:.number)}.textFieldStyle(.roundedBorder)
            Stepper(L("Duration: %@ sec", "\(duration)"),value:$duration,in:0...3600,step:10)
            Stepper(L("Cooldown: %@ sec", "\(cooldown)"),value:$cooldown,in:30...3600,step:30)
            Toggle(L("Notify on Recovery"),isOn:$recovery)
            Button(L("Add Rule")) {rules.append(MonitorRule(id:String(UUID().uuidString.replacingOccurrences(of:"-",with:"").prefix(24)),metric:metric,direction:direction,threshold:threshold,hysteresis:max(0,hysteresis),duration_seconds:UInt32(duration),cooldown_seconds:UInt32(cooldown),recovery:recovery))}.disabled(rules.count>=32 || !threshold.isFinite || !hysteresis.isFinite || hysteresis<0 || !(threshold+hysteresis).isFinite || !(threshold-hysteresis).isFinite)
            Text(L("Threshold and hysteresis use the metric’s original units. Rules generate events without running shell commands. Save your rules and enable monitoring to activate them.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
