import SwiftUI
import Charts

struct LinuxSystemView:View {
    @ObservedObject var model:ConnectionModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var live=true
    @State private var interval=5
    @State private var selectedDate:Date?
    private var sample:LinuxMetrics? {model.linuxSamples.last}
    private var current:Bool {model.connected && scenePhase == .active && sample.map{Date().timeIntervalSince($0.date)<15} == true}
    private func bytes(_ value:UInt64?)->String {value.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.binary)} ?? L("Unavailable")}
    private var receive:Double? {let all=sample?.interfaces.filter{$0.name != "lo"}.compactMap(\.receive_per_second) ?? [];return all.isEmpty ? nil:all.reduce(0,+)}
    private var send:Double? {let all=sample?.interfaces.filter{$0.name != "lo"}.compactMap(\.send_per_second) ?? [];return all.isEmpty ? nil:all.reduce(0,+)}
    var body:some View {
        ZPage {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:6){Text(model.displayName).font(.title.bold());Label(L("Linux · System Monitor"),systemImage:"server.rack").font(.subheadline).foregroundStyle(ZColor.muted)}
                Spacer()
                TimelineView(.periodic(from:.now,by:5)) {_ in Circle().fill(current ? Color.green:Color.orange).frame(width:8,height:8).padding(.top,8)}
            }
            TimelineView(.periodic(from:.now,by:5)) {_ in
                HStack {Label(current ? L("Latest Sample"):L("Waiting / Saved Data"),systemImage:"clock");Spacer();if let sample {Text(sample.date,style:.time)}}.font(.caption).foregroundStyle(ZColor.muted)
            }
            ViewThatFits(in:.horizontal) {
                HStack(spacing:10){rings}
                VStack(spacing:10){rings}
            }
            if let error=model.error {ZFailure(message:error)}
            if let error=model.linuxMetricsError {Text(error).font(.caption).foregroundStyle(.orange)}
            chartCard
            if let sample {
                VStack(alignment:.leading,spacing:14) {
                    Label(L("CPU Cores"),systemImage:"cpu").font(.headline)
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:64))],spacing:14){ForEach(Array(sample.cores.enumerated()),id:\.offset){i,value in
                        VStack(spacing:5){Gauge(value:value ?? 0,in:0...100){EmptyView()}.gaugeStyle(.accessoryCircularCapacity).tint(.cyan).opacity(value == nil ? 0.25:1);Text("CPU \(i+1)").font(.caption2);Text(value.map{String(format:"%.0f%%",$0)} ?? "—").font(.caption.monospacedDigit())}
                    }}
                    HStack {small("Load 1 / 5 / 15",sample.load.map{String(format:"%.2f",$0)}.joined(separator:" / "));Spacer();small(L("Uptime"),sample.uptime_seconds.map{String(format:L("%.1f hr"),$0/3600)} ?? "—")}
                }.monitorCard()
                VStack(alignment:.leading,spacing:14) {
                    Label(L("Memory"),systemImage:"memorychip").font(.headline)
                    metric(L("In Use"),bytes(sample.memoryUsed),.purple)
                    metric(L("Available"),bytes(sample.memory_available),.green)
                    metric(L("Cache"),bytes(sample.memory_cached),.cyan)
                    metric("Swap",sample.swap_total.flatMap{total in sample.swap_free.flatMap{free in free<=total ? "\(bytes(total-free)) / \(bytes(total))":nil}} ?? L("Unavailable"),.orange)
                }.monitorCard()
                VStack(alignment:.leading,spacing:14) {
                    Label(L("Network"),systemImage:"network").font(.headline)
                    HStack {small(L("↓ Received"),rate(receive));Spacer();small(L("↑ Sent"),rate(send))}
                    ForEach(sample.interfaces){interface in
                        HStack {Text(interface.name).font(.caption.monospaced());Spacer();VStack(alignment:.trailing){Text("↓ \(rate(interface.receive_per_second))   ↑ \(rate(interface.send_per_second))");Text(L("Total: ↓ %@ · ↑ %@", "\(bytes(interface.received))", "\(bytes(interface.sent))")).foregroundStyle(ZColor.muted)}.font(.caption2)}
                    }
                    networkChart
                }.monitorCard()
                VStack(alignment:.leading,spacing:14){Label(L("Root Volume /"),systemImage:"internaldrive").font(.headline);metric(L("In Use"),bytes(sample.disk_used),.orange);metric(L("Available"),bytes(sample.disk_available),.green);metric(L("Total"),bytes(sample.disk_total),.cyan)}.monitorCard()
            }
            VStack(alignment:.leading,spacing:12) {
                Toggle(L("Refresh While Viewing"),isOn:$live)
                Picker(L("Interval"),selection:$interval){Text(model.hasNativeLinuxMonitor ? L("2 sec"):L("5 sec")).tag(model.hasNativeLinuxMonitor ? 2:5);Text(model.hasNativeLinuxMonitor ? L("8 sec"):L("15 sec")).tag(model.hasNativeLinuxMonitor ? 8:15);Text(L("60 sec")).tag(60)}.pickerStyle(.segmented)
                Button(model.hasNativeLinuxMonitor ? L("Resume Monitoring"):model.linuxMetricsBusy ? L("Receiving…"):L("Refresh Metrics")){if model.hasNativeLinuxMonitor {live=true;model.observeSystem(true)}else{model.refreshLinuxMetrics()}}.disabled(!model.connected || model.linuxMetricsBusy).accessibilityIdentifier("linux.metrics.refresh")
            }.monitorCard()
            if model.hasNativeLinuxMonitor {
                if let error=model.systemMonitorError {Text(error).font(.caption).foregroundStyle(.orange)}
                MetricSeriesPanel(choices:[MetricChoice(id:"linux.cpu_percent",title:"CPU, %"),MetricChoice(id:"linux.memory_available",title:L("Available RAM, bytes")),MetricChoice(id:"linux.memory_cached",title:L("Cache, bytes")),MetricChoice(id:"linux.swap_free",title:L("Free swap, bytes")),MetricChoice(id:"linux.disk_available",title:L("Available storage, bytes"))],points:model.metricSeries,displayedKey:model.metricSeriesKey,displayedRange:model.metricSeriesRange,busy:model.metricSeriesBusy || !model.connected,onLoad:{key,range in model.loadSeries(key,range)})
            }
            DisclosureGroup(L("ORIUM Connection")){ConnectionObservationPanel(observation:model.connectionObservation,date:model.connectionObservationDate,live:model.connected)}
            DisclosureGroup(L("Diagnostics and Export")) {
                Button(L("Get Text Snapshot")){model.refreshMonitor()}.disabled(!model.connected || model.monitorBusy)
                if !model.monitorText.isEmpty {ShareLink(L("Export Snapshot"),item:model.monitorText);ScrollView(.horizontal){Text(model.monitorText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}}
            }
        }.navigationTitle(L("Monitoring")).navigationBarTitleDisplayMode(.inline)
        .onAppear{if model.hasNativeLinuxMonitor,![2,8,60].contains(interval) {interval=2}}
        .onDisappear{if model.hasNativeLinuxMonitor {model.observeSystem(false)}}
        .task(id:"\(live)-\(scenePhase == .active)-\(interval)-\(model.connected)") {
            guard scenePhase == .active,model.connected else{return}
            if model.hasNativeLinuxMonitor {model.setSystemMonitorMode(interval>=60 ? "emergency":interval>=8 ? "home":"live");model.observeSystem(live);return}
            model.refreshLinuxMetrics()
            guard live else{return}
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(interval))}catch{return}
                guard !Task.isCancelled else{return};model.refreshLinuxMetrics()
            }
        }
    }
    @ViewBuilder private var rings:some View {
        ring("CPU",sample?.cpu_percent,.cyan,L("Load"))
        ring("RAM",sample?.memoryPercent,.purple,bytes(sample?.memoryUsed))
        ring(L("Disk"),sample?.diskPercent,.orange,L("Root Volume"))
    }
    private func ring(_ title:String,_ value:Double?,_ color:Color,_ caption:String)->some View {
        VStack(spacing:10){Text(title).font(.caption.weight(.semibold)).foregroundStyle(ZColor.muted)
            ZStack {Circle().stroke(color.opacity(0.13),lineWidth:10);if let value {Circle().trim(from:0,to:CGFloat(value/100)).stroke(AngularGradient(colors:[color.opacity(0.45),color],center:.center),style:StrokeStyle(lineWidth:10,lineCap:.round)).rotationEffect(.degrees(-90))};Text(value.map{String(format:"%.0f%%",$0)} ?? "—").font(.title3.bold().monospacedDigit())}.frame(width:76,height:76).padding(5)
            Text(caption).font(.caption2).foregroundStyle(ZColor.muted).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity).padding(.vertical,16).background(color.opacity(0.055),in:RoundedRectangle(cornerRadius:20)).overlay(RoundedRectangle(cornerRadius:20).stroke(color.opacity(0.16)))
    }
    private var chartCard:some View {
        VStack(alignment:.leading,spacing:14){Label(L("Load over Time"),systemImage:"waveform.path.ecg").font(.headline)
            if model.linuxSamples.count<2 {Text(L("The chart appears after two samples.")).font(.caption).foregroundStyle(ZColor.muted).frame(height:130)}else{
                Chart(model.linuxSamples){point in
                    if let cpu=point.cpu_percent {LineMark(x:.value(L("Time"),point.date),y:.value("%",cpu)).foregroundStyle(by:.value(L("Metric"),"CPU")).interpolationMethod(.linear)}
                    if let memory=point.memoryPercent {LineMark(x:.value(L("Time"),point.date),y:.value("%",memory)).foregroundStyle(by:.value(L("Metric"),"RAM")).interpolationMethod(.linear)}
                }.chartYScale(domain:0...100).chartForegroundStyleScale(["CPU":Color.cyan,"RAM":Color.purple]).chartXSelection(value:$selectedDate).frame(height:170)
                if let date=selectedDate,let point=model.linuxSamples.min(by:{abs($0.date.timeIntervalSince(date))<abs($1.date.timeIntervalSince(date))}) {
                    Text("\(point.date.formatted(date:.omitted,time:.standard)) · CPU \(point.cpu_percent.map{String(format:"%.1f%%",$0)} ?? "—") · RAM \(point.memoryPercent.map{String(format:"%.1f%%",$0)} ?? "—")").font(.caption.monospacedDigit()).foregroundStyle(ZColor.muted)
                }
                let cpu=model.linuxSamples.compactMap(\.cpu_percent)
                if let low=cpu.min(),let high=cpu.max(),!cpu.isEmpty {Text(String(format:L("CPU · min %.1f%% · avg %.1f%% · max %.1f%%"),low,cpu.reduce(0,+)/Double(cpu.count),high)).font(.caption2.monospacedDigit()).foregroundStyle(ZColor.muted)}
            }
        }.monitorCard()
    }
    private var networkChart:some View {
        Chart(model.linuxSamples){point in
            let incoming=point.interfaces.filter{$0.name != "lo"}.compactMap(\.receive_per_second)
            let outgoing=point.interfaces.filter{$0.name != "lo"}.compactMap(\.send_per_second)
            if !incoming.isEmpty {LineMark(x:.value(L("Time"),point.date),y:.value(L("B/s"),incoming.reduce(0,+))).foregroundStyle(by:.value(L("Traffic"),L("Received")))}
            if !outgoing.isEmpty {LineMark(x:.value(L("Time"),point.date),y:.value(L("B/s"),outgoing.reduce(0,+))).foregroundStyle(by:.value(L("Traffic"),L("Sent")))}
        }.chartForegroundStyleScale([L("Received"):Color.cyan,L("Sent"):Color.orange]).frame(height:130)
    }
    private func small(_ title:String,_ value:String)->some View {VStack(alignment:.leading,spacing:5){Text(title).font(.caption).foregroundStyle(ZColor.muted);Text(value).font(.subheadline.weight(.semibold).monospacedDigit())}}
    private func metric(_ title:String,_ value:String,_ color:Color)->some View {HStack{Circle().fill(color).frame(width:7,height:7);Text(title).foregroundStyle(ZColor.muted);Spacer();Text(value).monospacedDigit()}.font(.subheadline)}
    private func rate(_ value:Double?)->String {value.map{bytes(UInt64(max(0,min($0,Double(Int64.max)))))+L("/s")} ?? "—"}
}
private extension View {
    func monitorCard()->some View {padding(18).frame(maxWidth:.infinity,alignment:.leading).background(ZColor.surface,in:RoundedRectangle(cornerRadius:22)).overlay(RoundedRectangle(cornerRadius:22).stroke(ZColor.line))}
}
