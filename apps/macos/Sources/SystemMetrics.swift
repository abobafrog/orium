import SwiftUI
import Charts

struct SystemMetrics: Decodable, Identifiable {
    struct CPU: Decodable { let user: Double; let system: Double; let idle: Double; let busy: Double }
    struct CPUs: Decodable { let total: CPU; let cores: [CPU] }
    struct Memory: Decodable { struct Swap: Decodable {let total_bytes:UInt64;let used_bytes:UInt64;let available_bytes:UInt64;let encrypted:Bool}
        let swap:Swap?;let pressure:String?;let file_backed_bytes:UInt64?;let available_estimate_bytes:UInt64?
        let total_bytes: UInt64; let free_bytes: UInt64; let active_bytes: UInt64; let inactive_bytes: UInt64; let wired_bytes: UInt64; let compressed_bytes: UInt64; let purgeable_bytes: UInt64 }
    struct Volume: Decodable, Identifiable {let persistent_id:String?;let mount:String;let filesystem:String;let total_bytes:UInt64;let available_bytes:UInt64;let read_only:Bool;var id:String {persistent_id ?? mount}}
    let volumes:[Volume]?
    struct Disk: Decodable { let total_bytes: UInt64; let available_bytes: UInt64 }
    struct Interface: Decodable, Identifiable {
        let index: UInt16;let name: String;let up: Bool;let loopback: Bool
        let received_bytes: UInt64;let sent_bytes: UInt64
        let receive_bytes_per_second: Double?;let send_bytes_per_second: Double?
        let input_errors: UInt64;let output_errors: UInt64
        var id: String {"\(index):\(name)"}
    }
    struct Battery: Decodable {let charge_percent: Double?;let charging: Bool?;let external_power: Bool?;let health: String?;let cycle_count:UInt32?;let temperature_c:Double?;let voltage_mv:Int64?;let current_ma:Int64?}
    let network: [Interface]?
    let battery: Battery?
    struct Resources: Decodable {let pid: UInt32;let rss_bytes: UInt64;let physical_footprint_bytes: UInt64?;let threads: UInt32?;let cpu_time_ns: UInt64;let start_time_us:UInt64?;let cpu_percent:Double?}
    struct Hub:Decodable {let subscribers:UInt32;let sample_count:UInt64;let uptime_ms:UInt64;let pending_history_samples:UInt32;let history_database_bytes:UInt64?;let storage_healthy:Bool;let rules_healthy:Bool}
    let hub_resources:Hub?
    struct HostProcesses:Decodable {let gui:Resources?;let helpers:[Resources]}
    let host_processes:HostProcesses?
    struct DiskIO:Decodable,Identifiable {let id:UInt64;let read_bytes:UInt64?;let written_bytes:UInt64?;let read_operations:UInt64?;let write_operations:UInt64?;let read_bytes_per_second:Double?;let write_bytes_per_second:Double?}
    let disk_io:[DiskIO]?
    let collector_resources: Resources?
    let version: Int
    let timestamp_ms: UInt64
    let cpu: CPUs?
    let memory: Memory?
    let root_disk: Disk?
    let load_average: [Double]?
    var date: Date { Date(timeIntervalSince1970: Double(timestamp_ms)/1000) }
    var id: UInt64 { timestamp_ms }
}
struct SystemMetricsPanel: View {
    let samples: [SystemMetrics]
    let live: Bool
    var onMemoryCleanup: (() -> Void)? = nil
    @State private var section="overview"
    @State private var selected: Date?
    @State private var selectedInterface = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let current = samples.last {
                Label(live ? L("Mac Metrics") : L("Saved Metrics"), systemImage: live ? "waveform.path.ecg" : "clock")
                    .font(.headline)
                Text(L("Last sample: %@", "\(current.date.formatted(date: .omitted, time: .standard))")).font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal,showsIndicators:false){HStack(spacing:8){ForEach([(id:"overview",title:L("Overview"),symbol:"square.grid.2x2"),(id:"cpu",title:"CPU",symbol:"cpu"),(id:"memory",title:L("Memory"),symbol:"memorychip"),(id:"network",title:L("Network"),symbol:"network"),(id:"disk",title:L("Drives"),symbol:"internaldrive"),(id:"battery",title:L("Battery"),symbol:"battery.100"),(id:"orium",title:"ORIUM",symbol:"waveform.path.ecg")],id:\.id){item in Button{section=item.id}label:{Label(item.title,systemImage:item.symbol).font(.caption.weight(.medium)).padding(.horizontal,12).padding(.vertical,9).background(section==item.id ? Color.purple.opacity(0.13):Color.primary.opacity(0.035),in:Capsule()).overlay(Capsule().stroke(section==item.id ? Color.purple.opacity(0.25):Color.primary.opacity(0.07)))}.buttonStyle(.plain)}}}
                if section=="overview" {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:135,maximum:190))],spacing:20) {
                    if let cpu = current.cpu {MetricRing(title:"CPU",value:cpu.total.busy,center:String(format:"%.0f%%",cpu.total.busy),detail:L("Overall Usage"),color:.blue)}
                    if let memory = current.memory, memory.total_bytes > 0 {
                        MetricRing(title:L("Compressed RAM"),value:Double(memory.compressed_bytes)/Double(memory.total_bytes)*100,center:ByteCountFormatter.string(fromByteCount:Int64(clamping:memory.compressed_bytes),countStyle:.binary),detail:L("Share of Physical RAM"),color:.purple)
                    }
                    if let disk = current.root_disk, disk.total_bytes > 0 {
                        MetricRing(title:L("Free Space"),value:Double(disk.available_bytes)/Double(disk.total_bytes)*100,center:ByteCountFormatter.string(fromByteCount:Int64(clamping:disk.available_bytes),countStyle:.binary),detail:L("Available to Account"),color:.teal)
                    }
                    if let charge = current.battery?.charge_percent {MetricRing(title:L("Battery (alternate)"),value:charge,center:String(format:"%.0f%%",charge),detail:current.battery?.charging == true ? L("Charging") : L("Battery Level"),color:.green)}
                }.padding(.vertical,8)
                }
                if let cpu = current.cpu,section=="cpu" || section=="overview" {
                    Text("CPU  \(cpu.total.busy, specifier: "%.1f") %").font(.title2.monospacedDigit())
                    Text(L("User %@%% · System %@%% · Idle %@%%", String(format: "%.1f", cpu.total.user), String(format: "%.1f", cpu.total.system), String(format: "%.1f", cpu.total.idle)))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    Chart(samples) { point in
                        if let value = point.cpu?.total.busy { LineMark(x: .value(L("Time"),point.date), y: .value("CPU %",value)).interpolationMethod(.linear) }
                    }.chartYScale(domain: 0...100).monitorSelection($selected).frame(height: 160)
                    if let selected, let point = samples.min(by: { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }), let value = point.cpu?.total.busy {
                        Text("\(point.date.formatted(date: .omitted,time: .standard)) · \(value,specifier: "%.1f")%").font(.caption.monospaced())
                    }
                    let values = samples.compactMap { $0.cpu?.total.busy }
                    if let min = values.min(), let max = values.max(), !values.isEmpty {
                        Text(L("Min %@ · Avg %@ · Max %@%%", String(format: "%.1f", min), String(format: "%.1f", values.reduce(0,+)/Double(values.count)), String(format: "%.1f", max))).font(.caption)
                    }
                    Chart(Array(cpu.cores.enumerated()), id: \.offset) { index, value in
                        BarMark(x: .value(L("Core"),String(index+1)), y: .value("CPU %",value.busy))
                    }.chartYScale(domain: 0...100).frame(height: 110).accessibilityLabel(L("Per-Core Usage"))
                } else if section=="cpu" { Text(L("CPU usage requires a second successful sample.")).foregroundStyle(.secondary) }
                if let memory = current.memory,section=="memory" {
                    NativeMemoryPanel(memory:memory,samples:samples,live:live,onMemoryCleanup:onMemoryCleanup)
                }
                if section=="overview",let memory=current.memory {
                    Button{section="memory"}label:{HStack(spacing:14){Image(systemName:"memorychip").font(.title2).foregroundStyle(.purple);VStack(alignment:.leading,spacing:5){Text(L("Mac Memory")).font(.headline);Text(L("RAM %@ · Details and charts", "\(ByteCountFormatter.string(fromByteCount:Int64(clamping:memory.total_bytes),countStyle:.binary))")).font(.caption).foregroundStyle(.secondary)};Spacer();Image(systemName:"chevron.right").font(.caption)}.padding(18).background(Color.purple.opacity(0.045),in:RoundedRectangle(cornerRadius:20))}.buttonStyle(.plain)
                }
                if let load = current.load_average, load.count == 3,section=="cpu" { Text(L("Load over 1/5/15 min: %@", "\(load.map { String(format: "%.2f",$0) }.joined(separator: " / "))")).font(.caption.monospaced()) }
                if let disk = current.root_disk,section=="disk" { Divider(); Text(L("Root Volume")).font(.headline); metric(L("Total"),disk.total_bytes);metric(L("Available to Account"),disk.available_bytes) }
                if let volumes = current.volumes,section=="disk" {
                    Divider(); Text(L("Local Volumes")).font(.headline)
                    ForEach(volumes) {volume in
                        Text("\(volume.mount) · \(volume.filesystem)\(volume.read_only ? L(" · read only") : "")").font(.caption.monospaced()).lineLimit(2)
                        metric(L("Available"),volume.available_bytes)
                    }
                    Text(L("Volumes may share the same storage.")).font(.caption).foregroundStyle(.secondary)
                }
                if let interfaces = current.network, !interfaces.isEmpty,section=="network" {
                    Divider(); Text(L("Mac Network")).font(.headline)
                    Picker(L("Interface"),selection:$selectedInterface) {
                        Text(L("Select an Interface")).tag("")
                        ForEach(interfaces) {item in Text("\(item.name) · \(item.up ? L("active") : L("off"))").tag(item.id)}
                    }
                    if let interface = interfaces.first(where:{$0.id == selectedInterface}) {
                        metric(L("Received Since Interface Started"),interface.received_bytes)
                        metric(L("Sent Since Interface Started"),interface.sent_bytes)
                        if let rate = interface.receive_bytes_per_second {Text(L("Inbound: %@ KiB/s", String(format: "%.1f", rate/1024))).font(.caption.monospaced())}
                        if let rate = interface.send_bytes_per_second {Text(L("Outbound: %@ KiB/s", String(format: "%.1f", rate/1024))).font(.caption.monospaced())}
                        Chart(samples) {point in
                            if let value = point.network?.first(where:{$0.id == selectedInterface}) {
                                if let rate = value.receive_bytes_per_second {LineMark(x:.value(L("Time"),point.date),y:.value(L("KiB/s"),rate/1024)).foregroundStyle(by:.value(L("Direction"),L("Inbound")))}
                                if let rate = value.send_bytes_per_second {LineMark(x:.value(L("Time"),point.date),y:.value(L("KiB/s"),rate/1024)).foregroundStyle(by:.value(L("Direction"),L("Outbound")))}
                            }
                        }.frame(height:140)
                        Text(L("Receive errors: %@ · Send errors: %@", "\(interface.input_errors)", "\(interface.output_errors)")).font(.caption)
                    }
                }
                if let battery = current.battery,section=="battery" {
                    Divider(); Text(L("Battery (alternate)")).font(.headline)
                    if let charge = battery.charge_percent {Text(L("Charge %@%%", String(format: "%.0f", charge))).font(.title3.monospacedDigit())}
                    if let charging = battery.charging {Text(charging ? L("Charging") : L("Not Charging"))}
                    if let external = battery.external_power {Text(external ? L("External Power Connected") : L("On Battery Power"))}
                    if let cycles=battery.cycle_count {Text(L("Charge cycles: %@", "\(cycles)"))}
                    if let temperature=battery.temperature_c {Text(L("Power source temperature %@ °C", String(format: "%.1f", temperature)))}
                    if let voltage=battery.voltage_mv {Text(L("Voltage %@ mV", "\(voltage)"))}
                    if let current=battery.current_ma {Text(L("Current %@ mA", "\(current)"))}
                    if let health = battery.health {Text(L("Power source status: %@", "\(health)"))}
                }
                if let devices=current.disk_io,section=="disk" {
                    Divider();Text(L("Disk Activity")).font(.headline)
                    if devices.isEmpty {Text(L("No disk activity data.")).font(.caption).foregroundStyle(.secondary)}
                    ForEach(devices){device in
                        Text(L("IORegistry ID %@ (current Mac boot)", "\(device.id)")).font(.caption.monospaced())
                        if let rate=device.read_bytes_per_second {Text(L("Read %@ MiB/s", String(format: "%.2f", rate/1048576)))}
                        if let rate=device.write_bytes_per_second {Text(L("Write %@ MiB/s", String(format: "%.2f", rate/1048576)))}
                        if let bytes=device.read_bytes {metric(L("Total Read"),bytes)}
                        if let bytes=device.written_bytes {metric(L("Total Written"),bytes)}
                        if let count=device.read_operations {Text(L("Read operations: %@", "\(count)")).font(.caption)}
                        if let count=device.write_operations {Text(L("Write operations: %@", "\(count)")).font(.caption)}
                        Chart(samples){point in
                            if let value=point.disk_io?.first(where:{$0.id==device.id}) {
                                if let rate=value.read_bytes_per_second {LineMark(x:.value(L("Time"),point.date),y:.value(L("MiB/s"),rate/1048576)).foregroundStyle(by:.value("I/O","Read"))}
                                if let rate=value.write_bytes_per_second {LineMark(x:.value(L("Time"),point.date),y:.value(L("MiB/s"),rate/1048576)).foregroundStyle(by:.value("I/O","Write"))}
                            }
                        }.frame(height:120)
                    }
                }
                if let hub=current.hub_resources,section=="orium" {
                    Divider();Text(L("Shared Collector")).font(.headline)
                    Text(L("Subscriptions %@/8 · Samples %@ · Uptime %@ sec", "\(hub.subscribers)", "\(hub.sample_count)", "\(hub.uptime_ms/1000)")).font(.caption.monospaced())
                    Text(L("History queue %@/4 · SQLite: %@ · Rules: %@", "\(hub.pending_history_samples)", "\(hub.storage_healthy ? L("no errors recorded"): L("write error"))", "\(hub.rules_healthy ? L("no errors recorded"): L("configuration error"))")).font(.caption)
                    if let size=hub.history_database_bytes {metric(L("SQLite on Disk"),size)}
                }
                if let processes=current.host_processes,section=="orium" {
                    Divider();Text(L("ORIUM Host Resource Usage")).font(.headline)
                    if let gui=processes.gui {resource(L("macOS Interface"),gui)}
                    ForEach(processes.helpers,id:\.pid){helper in resource("Rust Helper",helper)}
                }
                if let own = current.collector_resources,section=="orium" {
                    Divider(); Text(L("ORIUM Collector Resource Usage")).font(.headline)
                    metric("RSS",own.rss_bytes)
                    if let footprint = own.physical_footprint_bytes {metric("Physical Footprint",footprint)}
                    if let threads = own.threads {Text(L("Threads: %@", "\(threads)")).font(.caption)}
                    Text(L("Total CPU time: %@ sec", String(format: "%.3f", Double(own.cpu_time_ns)/1e9))).font(.caption.monospaced())
                }
                if (section=="memory" && current.memory==nil) || (section=="network" && (current.network?.isEmpty ?? true)) || (section=="battery" && current.battery==nil) || (section=="disk" && current.root_disk==nil && current.disk_io==nil && current.volumes==nil) {Label(L("This source hasn’t reported data yet."),systemImage:"clock").font(.callout).foregroundStyle(.secondary)}
            } else { Text(L("Waiting for data…")).foregroundStyle(.secondary) }
        }
    }
    private func resource(_ title:String,_ value:SystemMetrics.Resources)->some View {
        VStack(alignment:.leading,spacing:6){Text("\(title), PID \(value.pid)").font(.subheadline.weight(.semibold));metric("RSS",value.rss_bytes);if let footprint=value.physical_footprint_bytes{metric("Physical Footprint",footprint)};if let cpu=value.cpu_percent {Text("CPU \(cpu,specifier:"%.1f")%").font(.caption.monospaced())};if let threads=value.threads {Text(L("Threads %@", "\(threads)")).font(.caption)}}
    }
    private func metric(_ name: String,_ bytes: UInt64) -> some View {
        HStack { Text(name); Spacer(); Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .binary)).monospacedDigit() }.font(.callout)
    }
}

private extension View {
    @ViewBuilder func monitorSelection(_ value: Binding<Date?>) -> some View {
        if #available(macOS 14, iOS 17, *) { self.chartXSelection(value: value) } else { self }
    }
}

struct SystemHistoryPoint: Decodable, Identifiable {
    let timestamp_ms: UInt64
    let resolution_seconds: UInt32
    let cpu_percent: Double?
    let free_bytes: Double?
    let total_bytes: UInt64?
    let samples: UInt64
    var id: UInt64 {timestamp_ms}
    var date: Date {Date(timeIntervalSince1970:Double(timestamp_ms)/1000)}
}
struct SystemHistoryChart: View {
    let points: [SystemHistoryPoint]
    @State private var selected: Date?
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if points.isEmpty {Text(L("No saved samples in this range.")).foregroundStyle(.secondary)}
            else {
                Chart(points) {point in
                    if let cpu = point.cpu_percent {LineMark(x:.value(L("Time"),point.date),y:.value("CPU %",cpu))}
                }.chartYScale(domain:0...100).monitorSelection($selected).frame(height:180)
                if let selected, let point = points.min(by:{abs($0.date.timeIntervalSince(selected))<abs($1.date.timeIntervalSince(selected))}) {
                    Text(L("%@ · %@ sec interval · %@ samples", "\(point.date.formatted())", "\(point.resolution_seconds)", "\(point.samples)")).font(.caption)
                    if let cpu = point.cpu_percent {Text("CPU \(cpu,specifier:"%.1f") %").font(.caption.monospaced())}
                }
            }
        }
    }
}

private struct MetricRing: View {
    let title: String
    let value: Double
    let center: String
    let detail: String
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing:10) {
            ZStack {
                Circle().stroke(color.opacity(0.13),lineWidth:10)
                Circle().trim(from:0,to:max(0,min(1,value/100)))
                    .stroke(AngularGradient(colors:[color.opacity(0.5),color],center:.center,startAngle:.degrees(0),endAngle:.degrees(360)),style:StrokeStyle(lineWidth:10,lineCap:.round))
                    .rotationEffect(.degrees(-90))
                Text(center).font(.system(.title3,design:.rounded,weight:.semibold)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1).padding(10)
            }.frame(width:112,height:112)
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth:.infinity).padding(.vertical,10)
            .accessibilityElement(children:.ignore).accessibilityLabel("\(title), \(center), \(detail)")
            .animation(reduceMotion ? nil : .easeInOut(duration:0.35),value:value)
    }
}

struct ConnectionObservation:Decodable {
    let direct:Bool?
    struct Traffic:Decodable {let terminal_sent_bytes:UInt64;let terminal_received_bytes:UInt64;let monitoring_received_bytes:UInt64;let tools_received_bytes:UInt64;let project_sent_bytes:UInt64;let project_received_bytes:UInt64;let project_channels:UInt32}
    let feature_traffic:Traffic?;let input_queue_messages:UInt32?
    let relay_rtt_us:UInt64?;let ssh_rtt_us:UInt64?;let received_bytes:UInt64;let sent_bytes:UInt64;let reconnects:UInt64;let network_errors:UInt64;let recovery_ms:UInt64;let active_tasks:UInt32;let queued_send_bytes:UInt64?;let queued_receive_bytes:UInt64?
}
struct ConnectionObservationPanel:View {
    let observation:ConnectionObservation?;let date:Date?;let live:Bool
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(L("Connection")).font(.headline)
            if let value=observation {
                Text(live ? L("Connected") : L("Saved status. Connection unverified.")).foregroundStyle(live ? .green : .secondary)
                if let rtt=value.relay_rtt_us {Text(L("Server latency: %@ ms", String(format: "%.1f", Double(rtt)/1000)))}
                if let rtt=value.ssh_rtt_us {Text(L("Mac latency: %@ ms", String(format: "%.1f", Double(rtt)/1000)))}
                Text(L("SSH reconnects: %@ · Transport errors: %@", "\(value.reconnects)", "\(value.network_errors)"))
                Text(L("Last reconnection: %@ ms · Active tasks: %@", "\(value.recovery_ms)", "\(value.active_tasks)"))
                if let bytes=value.queued_send_bytes {Text(L("Send queue: %@/65536 B", "\(bytes)"))}
                if let bytes=value.queued_receive_bytes {Text(L("Receive queue: %@/65536 B", "\(bytes)"))}
                if let traffic=value.feature_traffic {
                    Text(L("Terminal: ↑ %@ / ↓ %@ B", "\(traffic.terminal_sent_bytes)", "\(traffic.terminal_received_bytes)"))
                    Text(L("Monitoring: ↓ %@ B · Tools: ↓ %@ B", "\(traffic.monitoring_received_bytes)", "\(traffic.tools_received_bytes)"))
                    Text(L("Projects: ↑ %@ / ↓ %@ B · Channels: %@", "\(traffic.project_sent_bytes)", "\(traffic.project_received_bytes)", "\(traffic.project_channels)"))
                }
                if let messages=value.input_queue_messages {Text(L("Queued terminal input messages: %@", "\(messages)"))}
                Text(L("Encrypted traffic: ↓ %@ B · ↑ %@ B", "\(value.received_bytes)", "\(value.sent_bytes)"))
                if let date {Text(L("Updated: %@", "\(date.formatted(date:.omitted,time:.standard))"))}
            }else{Text(L("Waiting for active connection diagnostics.")).foregroundStyle(.secondary)}
        }.font(.caption.monospaced())
    }
}

/// Shared native presentation. Mach counters are never added into a fictitious pie.
struct NativeMemoryPanel:View {
    let memory:SystemMetrics.Memory
    let samples:[SystemMetrics]
    let live:Bool
    var onMemoryCleanup: (() -> Void)? = nil
    @State private var metric="available"
    @State private var point:Date?
    @State private var explanation=false
    private var available:UInt64? {memory.available_estimate_bytes.flatMap{$0<=memory.total_bytes ? $0:nil}}
    private var occupiedEstimate:UInt64? {available.map{memory.total_bytes-$0}}
    private var pressure:(String,Color) {switch memory.pressure {case "normal":(L("Normal"),.green);case "warning":(L("Elevated"),.orange);case "critical":(L("Critical"),.red);default:(L("No data"),.secondary)}}
    private func bytes(_ value:UInt64?)->String {value.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.binary)} ?? "—"}
    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            HStack {Label(L("Memory"),systemImage:"memorychip").font(.title3.weight(.semibold));Spacer();Button{explanation=true}label:{Image(systemName:"info.circle").foregroundStyle(.secondary)}.buttonStyle(.plain).accessibilityLabel(L("Understanding Memory Usage"))}
            ViewThatFits(in:.horizontal) {
                HStack(spacing:24){ring;overview}
                VStack(alignment:.leading,spacing:20){ring;overview}
            }
            HStack(spacing:8){Circle().fill(live ? pressure.1:Color.secondary).frame(width:7,height:7);Text(L("Memory Pressure")).foregroundStyle(.secondary);Spacer();Text(pressure.0).foregroundStyle(live ? pressure.1:Color.secondary).fontWeight(.medium)}.font(.caption)
            if let onMemoryCleanup {
                Button(action:onMemoryCleanup){Label(L("Free Up Memory"),systemImage:"memorychip")}
                    .buttonStyle(.bordered).disabled(!live).accessibilityIdentifier("memory.cleanup")
            }
            VStack(alignment:.leading,spacing:12) {
                HStack{Text(L("Current Connection History")).font(.subheadline.weight(.semibold));Spacer();Image(systemName:"chart.xyaxis.line").foregroundStyle(.purple)}
                Picker(L("Memory Metric"),selection:$metric){Text(L("Available ≈")).tag("available");Text(L("Compressed")).tag("compressed");Text("Swap").tag("swap")}.pickerStyle(.segmented)
                Chart(samples){sample in
                    if let value=value(sample.memory) {
                        AreaMark(x:.value(L("Time"),sample.date),y:.value(L("GiB"),value)).foregroundStyle(LinearGradient(colors:[Color.purple.opacity(0.2),Color.purple.opacity(0.015)],startPoint:.top,endPoint:.bottom))
                        LineMark(x:.value(L("Time"),sample.date),y:.value(L("GiB"),value)).foregroundStyle(.purple).interpolationMethod(.linear)
                        if samples.count==1 {PointMark(x:.value(L("Time"),sample.date),y:.value(L("GiB"),value)).foregroundStyle(.purple)}
                    }
                }.monitorSelection($point).frame(height:145).accessibilityLabel(L("Chart of selected memory metric"))
                if let point,let selected=samples.min(by:{abs($0.date.timeIntervalSince(point))<abs($1.date.timeIntervalSince(point))}),let value=value(selected.memory) {Text(L("%@ · %@ GiB", "\(selected.date.formatted(date:.omitted,time:.standard))", String(format: "%.2f", value))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)}
                let values=samples.compactMap{value($0.memory)}
                if let min=values.min(),let max=values.max(),!values.isEmpty {HStack{stat(L("MIN"),min);Spacer();stat(L("AVG"),values.reduce(0,+)/Double(values.count));Spacer();stat(L("MAX"),max)}}
                else {Text(L("No samples for this metric.")).font(.caption).foregroundStyle(.secondary)}
            }.padding(16).background(Color.purple.opacity(0.035),in:RoundedRectangle(cornerRadius:18))
            if let swap=memory.swap {
                VStack(alignment:.leading,spacing:9) {
                    HStack {Label("Swap",systemImage:"arrow.left.arrow.right").font(.subheadline.weight(.semibold));Spacer();Text("\(bytes(swap.used_bytes)) / \(bytes(swap.total_bytes))").font(.caption.monospacedDigit())}
                    if swap.total_bytes>0 {ProgressView(value:min(1,Double(swap.used_bytes)/Double(swap.total_bytes))).tint(.orange)}
                    Text(swap.encrypted ? L("Swap encrypted by the system"):L("The system hasn’t reported swap encryption")).font(.caption2).foregroundStyle(.secondary)
                }
            }
            DisclosureGroup(L("Detailed macOS Counters")) {
                VStack(spacing:12) {
                    row(L("Free Pages"),memory.free_bytes)
                    row(L("Active"),memory.active_bytes);row(L("Inactive"),memory.inactive_bytes)
                    row(L("Wired"),memory.wired_bytes)
                    row(L("Compressed in Physical RAM"),memory.compressed_bytes)
                    row(L("Purgeable"),memory.purgeable_bytes)
                    if let backed=memory.file_backed_bytes {row(L("File-Backed Pages"),backed)}
                    Text(L("Available memory is an estimate.")).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.padding(.top,12)
            }.font(.caption).tint(.purple)
        }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
            .background(LinearGradient(colors:[Color.purple.opacity(0.065),Color.primary.opacity(0.025)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:24))
            .overlay(RoundedRectangle(cornerRadius:24).stroke(Color.primary.opacity(0.09)))
            .popover(isPresented:$explanation){VStack(alignment:.leading,spacing:14){Text(L("macOS Memory")).font(.headline);Text(L("Free pages are only part of available memory. The ring estimates available memory using free and inactive pages from the Rust collector. Compressed RAM and swap are shown separately. Swap size alone doesn’t indicate low memory. Memory pressure isn’t calculated from free RAM.")).font(.callout);Button(L("Got It")){explanation=false}}.padding(24).frame(idealWidth:340)}
    }
    private var ring:some View {
        ZStack {
            Circle().stroke(Color.purple.opacity(0.12),lineWidth:11)
            if let occupiedEstimate,memory.total_bytes>0 {Circle().trim(from:0,to:CGFloat(Double(occupiedEstimate)/Double(memory.total_bytes))).stroke(AngularGradient(colors:[Color.purple.opacity(0.45),.purple],center:.center),style:StrokeStyle(lineWidth:11,lineCap:.round)).rotationEffect(.degrees(-90))}
            VStack(spacing:5){Text(bytes(occupiedEstimate)).font(.title3.weight(.bold).monospacedDigit()).minimumScaleFactor(0.6).lineLimit(1);Text(L("USED ≈")).font(.caption2.weight(.medium)).tracking(1).foregroundStyle(.secondary)}.padding(10)
        }.frame(width:116,height:116).padding(5).accessibilityElement(children:.combine)
    }
    private var overview:some View {
        VStack(alignment:.leading,spacing:14){summary(L("Total RAM (alternate)"),bytes(memory.total_bytes),.primary);summary(L("Available ≈"),bytes(available),.green);summary(L("Compressed RAM"),bytes(memory.compressed_bytes),.purple)}.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func summary(_ name:String,_ value:String,_ color:Color)->some View {HStack(spacing:9){RoundedRectangle(cornerRadius:2).fill(color.opacity(0.7)).frame(width:3,height:28);VStack(alignment:.leading,spacing:3){Text(name).font(.caption).foregroundStyle(.secondary);Text(value).font(.subheadline.weight(.semibold).monospacedDigit())}}}
    private func row(_ name:String,_ value:UInt64)->some View {HStack(alignment:.firstTextBaseline){Text(name).foregroundStyle(.secondary);Spacer(minLength:12);Text(bytes(value)).monospacedDigit().fixedSize()}.font(.caption)}
    private func value(_ memory:SystemMetrics.Memory?)->Double? {guard let memory else{return nil};switch metric {case "compressed":return Double(memory.compressed_bytes)/1073741824;case "swap":return memory.swap.map{Double($0.used_bytes)/1073741824};default:return memory.available_estimate_bytes.map{Double($0)/1073741824}}}
    private func stat(_ label:String,_ value:Double)->some View {VStack(alignment:.leading,spacing:4){Text(label).font(.caption2).foregroundStyle(.secondary);Text(L("%@ GiB", String(format: "%.2f", value))).font(.caption.monospacedDigit().weight(.medium))}}
}
