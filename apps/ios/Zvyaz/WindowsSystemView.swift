import SwiftUI
import Charts

struct WindowsSystemView:View {
    @ObservedObject var model:ConnectionModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var live=true
    private var sample:WindowsMetrics? {model.windowsSamples.last}
    private func bytes(_ value:UInt64?)->String {value.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.binary)} ?? L("Unavailable")}
    private func percent(_ value:Double?)->String {value.map{String(format:"%.1f%%",$0)} ?? L("Unavailable")}
    var body:some View {
        ZPage {
            Label(L("Windows · System"),systemImage:"pc").font(.title2.bold())
            Text(model.displayName).foregroundStyle(ZColor.muted)
            if let error=model.windowsMetricsError {Text(error).foregroundStyle(.orange)}
            TimelineView(.periodic(from:.now,by:5)) {_ in
                if let sample {
                    Text(model.connected && Date().timeIntervalSince(sample.receivedAt)<15 ? L("Latest Sample"):L("Saved sample — metrics may be out of date")).font(.caption).foregroundStyle(ZColor.muted)
                    Text(sample.date,style:.time).font(.caption.monospacedDigit())
                }
            }
            VStack(alignment:.leading,spacing:16) {
                LabeledContent(L("CPU (primary group)"),value:percent(sample?.cpu_percent))
                LabeledContent(L("RAM Used"),value:percent(sample?.memoryPercent))
                LabeledContent(L("RAM Available"),value:bytes(sample?.memory_available))
                LabeledContent(L("Total RAM"),value:bytes(sample?.memory_total))
                LabeledContent(L("System Drive"),value:sample?.disk_root ?? L("Unavailable"))
                LabeledContent(L("Used Space Within Quota"),value:percent(sample?.diskPercent))
                LabeledContent(L("Available to Account"),value:bytes(sample?.disk_available))
                LabeledContent(L("Account Capacity"),value:bytes(sample?.disk_total))
                LabeledContent(L("Uptime"),value:sample.map{String(format:L("%.1f hr"),Double($0.uptime_seconds)/3600)} ?? L("Unavailable"))
            }.padding().background(ZColor.surface,in:RoundedRectangle(cornerRadius:16))
            if !model.windowsSamples.isEmpty {
                Chart(model.windowsSamples) {s in
                    if let cpu=s.cpu_percent {LineMark(x:.value(L("Time"),s.date),y:.value("%",cpu)).foregroundStyle(by:.value(L("Metric"),"CPU"))}
                    if let memory=s.memoryPercent {LineMark(x:.value(L("Time"),s.date),y:.value("%",memory)).foregroundStyle(by:.value(L("Metric"),"RAM"))}
                }.chartYScale(domain:0...100).frame(height:180)
            }
            Toggle(L("Refresh Every 5 Seconds"),isOn:$live)
            Button(model.windowsMetricsBusy ? L("Receiving…"):L("Refresh Metrics")){model.refreshWindowsMetrics()}.disabled(!model.connected || model.windowsMetricsBusy).accessibilityIdentifier("windows.metrics.refresh")
        }.navigationTitle(L("Monitoring"))
        .task(id:"\(model.connectionEpoch)-\(scenePhase)-\(live)") {
            guard scenePhase == .active else{return}
            model.refreshWindowsMetrics()
            while live && !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(5))}catch{return}
                guard scenePhase == .active else{return}
                model.refreshWindowsMetrics()
            }
        }
    }
}
