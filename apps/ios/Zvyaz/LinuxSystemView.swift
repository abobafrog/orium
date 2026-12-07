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
    private func bytes(_ value:UInt64?)->String {value.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.binary)} ?? "Недоступно"}
    private var receive:Double? {let all=sample?.interfaces.filter{$0.name != "lo"}.compactMap(\.receive_per_second) ?? [];return all.isEmpty ? nil:all.reduce(0,+)}
    private var send:Double? {let all=sample?.interfaces.filter{$0.name != "lo"}.compactMap(\.send_per_second) ?? [];return all.isEmpty ? nil:all.reduce(0,+)}
    var body:some View {
        ZPage {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:6){Text(model.displayName).font(.title.bold());Label("Linux · System Monitor",systemImage:"server.rack").font(.subheadline).foregroundStyle(ZColor.muted)}
                Spacer()
                TimelineView(.periodic(from:.now,by:5)) {_ in Circle().fill(current ? Color.green:Color.orange).frame(width:8,height:8).padding(.top,8)}
            }
            TimelineView(.periodic(from:.now,by:5)) {_ in
                HStack {Label(current ? "Свежий замер":"Ожидание / сохранённые данные",systemImage:"clock");Spacer();if let sample {Text(sample.date,style:.time)}}.font(.caption).foregroundStyle(ZColor.muted)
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
                    Label("Ядра процессора",systemImage:"cpu").font(.headline)
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:64))],spacing:14){ForEach(Array(sample.cores.enumerated()),id:\.offset){i,value in
                        VStack(spacing:5){Gauge(value:value ?? 0,in:0...100){EmptyView()}.gaugeStyle(.accessoryCircularCapacity).tint(.cyan).opacity(value == nil ? 0.25:1);Text("CPU \(i+1)").font(.caption2);Text(value.map{String(format:"%.0f%%",$0)} ?? "—").font(.caption.monospacedDigit())}
                    }}
                    HStack {small("Load 1 / 5 / 15",sample.load.map{String(format:"%.2f",$0)}.joined(separator:" / "));Spacer();small("Время работы",sample.uptime_seconds.map{String(format:"%.1f ч",$0/3600)} ?? "—")}
                }.monitorCard()
                VStack(alignment:.leading,spacing:14) {
                    Label("Память",systemImage:"memorychip").font(.headline)
                    metric("Используется",bytes(sample.memoryUsed),.purple)
                    metric("Доступно",bytes(sample.memory_available),.green)
                    metric("Кэш",bytes(sample.memory_cached),.cyan)
                    metric("Swap",sample.swap_total.flatMap{total in sample.swap_free.flatMap{free in free<=total ? "\(bytes(total-free)) / \(bytes(total))":nil}} ?? "Недоступно",.orange)
                    Text("Доступная память учитывает освобождаемый кэш Linux. Свободная RAM сама по себе не определяет нехватку памяти.").font(.caption).foregroundStyle(ZColor.muted)
                }.monitorCard()
                VStack(alignment:.leading,spacing:14) {
                    Label("Сеть",systemImage:"network").font(.headline)
                    HStack {small("↓ Приём",rate(receive));Spacer();small("↑ Отправка",rate(send))}
                    ForEach(sample.interfaces){interface in
                        HStack {Text(interface.name).font(.caption.monospaced());Spacer();VStack(alignment:.trailing){Text("↓ \(rate(interface.receive_per_second))   ↑ \(rate(interface.send_per_second))");Text("Всего: ↓ \(bytes(interface.received)) · ↑ \(bytes(interface.sent))").foregroundStyle(ZColor.muted)}.font(.caption2)}
                    }
                    networkChart
                    Text("Скорости — дельта счётчиков за замер. Сумма интерфейсов может учитывать один поток несколько раз, например при VPN.").font(.caption).foregroundStyle(ZColor.muted)
                }.monitorCard()
                VStack(alignment:.leading,spacing:14){Label("Корневой том /",systemImage:"internaldrive").font(.headline);metric("Используется",bytes(sample.disk_used),.orange);metric("Доступно",bytes(sample.disk_available),.green);metric("Всего",bytes(sample.disk_total),.cyan)}.monitorCard()
            }
            VStack(alignment:.leading,spacing:12) {
                Toggle("Обновлять на этом экране",isOn:$live)
                Picker("Интервал",selection:$interval){Text(model.hasNativeLinuxMonitor ? "2 с":"5 с").tag(model.hasNativeLinuxMonitor ? 2:5);Text(model.hasNativeLinuxMonitor ? "8 с":"15 с").tag(model.hasNativeLinuxMonitor ? 8:15);Text("60 с").tag(60)}.pickerStyle(.segmented)
                Button(model.hasNativeLinuxMonitor ? "Возобновить наблюдение":model.linuxMetricsBusy ? "Получение…":"Обновить показатели"){if model.hasNativeLinuxMonitor {live=true;model.observeSystem(true)}else{model.refreshLinuxMetrics()}}.disabled(!model.connected || model.linuxMetricsBusy).accessibilityIdentifier("linux.metrics.refresh")
                Text(model.hasNativeLinuxMonitor ? "Один Rust-сборщик на Host. Передача 2/8/60 с; при закрытии экрана подписка снимается. SQLite хранится на Ubuntu, если запись отдельно включена владельцем.":"Графики хранят до 120 замеров этого подключения. В фоне и при закрытии экрана запросы прекращаются. Для серверной истории нужен обновлённый Linux Host.").font(.caption).foregroundStyle(ZColor.muted)
            }.monitorCard()
            if model.hasNativeLinuxMonitor {
                if let error=model.systemMonitorError {Text(error).font(.caption).foregroundStyle(.orange)}
                MetricSeriesPanel(choices:[MetricChoice(id:"linux.cpu_percent",title:"CPU, %"),MetricChoice(id:"linux.memory_available",title:"Доступная RAM, байты"),MetricChoice(id:"linux.memory_cached",title:"Кэш, байты"),MetricChoice(id:"linux.swap_free",title:"Свободный swap, байты"),MetricChoice(id:"linux.disk_available",title:"Доступное место, байты")],points:model.metricSeries,displayedKey:model.metricSeriesKey,displayedRange:model.metricSeriesRange,busy:model.metricSeriesBusy || !model.connected,onLoad:{key,range in model.loadSeries(key,range)})
            }
            DisclosureGroup("Соединение ORIUM"){ConnectionObservationPanel(observation:model.connectionObservation,date:model.connectionObservationDate,live:model.connected)}
            DisclosureGroup("Диагностический текст и экспорт") {
                Button("Получить текстовый снимок"){model.refreshMonitor()}.disabled(!model.connected || model.monitorBusy)
                if !model.monitorText.isEmpty {ShareLink("Экспортировать снимок",item:model.monitorText);ScrollView(.horizontal){Text(model.monitorText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}}
            }
        }.navigationTitle("Мониторинг").navigationBarTitleDisplayMode(.inline)
        .onAppear{if model.hasNativeLinuxMonitor,![2,8,60].contains(interval) {interval=2}}
        .onDisappear{if model.hasNativeLinuxMonitor {model.observeSystem(false)}}
        .task(id:"\(live)-\(scenePhase == .active)-\(interval)-\(model.connected)") {
            guard scenePhase == .active,model.connected else{model.observeSystem(false);return}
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
        ring("CPU",sample?.cpu_percent,.cyan,"Нагрузка")
        ring("RAM",sample?.memoryPercent,.purple,bytes(sample?.memoryUsed))
        ring("Диск",sample?.diskPercent,.orange,"Корневой том")
    }
    private func ring(_ title:String,_ value:Double?,_ color:Color,_ caption:String)->some View {
        VStack(spacing:10){Text(title).font(.caption.weight(.semibold)).foregroundStyle(ZColor.muted)
            ZStack {Circle().stroke(color.opacity(0.13),lineWidth:10);if let value {Circle().trim(from:0,to:CGFloat(value/100)).stroke(AngularGradient(colors:[color.opacity(0.45),color],center:.center),style:StrokeStyle(lineWidth:10,lineCap:.round)).rotationEffect(.degrees(-90))};Text(value.map{String(format:"%.0f%%",$0)} ?? "—").font(.title3.bold().monospacedDigit())}.frame(width:76,height:76).padding(5)
            Text(caption).font(.caption2).foregroundStyle(ZColor.muted).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity).padding(.vertical,16).background(color.opacity(0.055),in:RoundedRectangle(cornerRadius:20)).overlay(RoundedRectangle(cornerRadius:20).stroke(color.opacity(0.16)))
    }
    private var chartCard:some View {
        VStack(alignment:.leading,spacing:14){Label("Нагрузка во времени",systemImage:"waveform.path.ecg").font(.headline)
            if model.linuxSamples.count<2 {Text("График появится после двух реальных замеров.").font(.caption).foregroundStyle(ZColor.muted).frame(height:130)}else{
                Chart(model.linuxSamples){point in
                    if let cpu=point.cpu_percent {LineMark(x:.value("Время",point.date),y:.value("%",cpu)).foregroundStyle(by:.value("Показатель","CPU")).interpolationMethod(.linear)}
                    if let memory=point.memoryPercent {LineMark(x:.value("Время",point.date),y:.value("%",memory)).foregroundStyle(by:.value("Показатель","RAM")).interpolationMethod(.linear)}
                }.chartYScale(domain:0...100).chartForegroundStyleScale(["CPU":Color.cyan,"RAM":Color.purple]).chartXSelection(value:$selectedDate).frame(height:170)
                if let date=selectedDate,let point=model.linuxSamples.min(by:{abs($0.date.timeIntervalSince(date))<abs($1.date.timeIntervalSince(date))}) {
                    Text("\(point.date.formatted(date:.omitted,time:.standard)) · CPU \(point.cpu_percent.map{String(format:"%.1f%%",$0)} ?? "—") · RAM \(point.memoryPercent.map{String(format:"%.1f%%",$0)} ?? "—")").font(.caption.monospacedDigit()).foregroundStyle(ZColor.muted)
                }
                let cpu=model.linuxSamples.compactMap(\.cpu_percent)
                if let low=cpu.min(),let high=cpu.max(),!cpu.isEmpty {Text(String(format:"CPU · мин %.1f%% · сред %.1f%% · макс %.1f%%",low,cpu.reduce(0,+)/Double(cpu.count),high)).font(.caption2.monospacedDigit()).foregroundStyle(ZColor.muted)}
            }
        }.monitorCard()
    }
    private var networkChart:some View {
        Chart(model.linuxSamples){point in
            let incoming=point.interfaces.filter{$0.name != "lo"}.compactMap(\.receive_per_second)
            let outgoing=point.interfaces.filter{$0.name != "lo"}.compactMap(\.send_per_second)
            if !incoming.isEmpty {LineMark(x:.value("Время",point.date),y:.value("Б/с",incoming.reduce(0,+))).foregroundStyle(by:.value("Трафик","Приём"))}
            if !outgoing.isEmpty {LineMark(x:.value("Время",point.date),y:.value("Б/с",outgoing.reduce(0,+))).foregroundStyle(by:.value("Трафик","Отправка"))}
        }.chartForegroundStyleScale(["Приём":Color.cyan,"Отправка":Color.orange]).frame(height:130)
    }
    private func small(_ title:String,_ value:String)->some View {VStack(alignment:.leading,spacing:5){Text(title).font(.caption).foregroundStyle(ZColor.muted);Text(value).font(.subheadline.weight(.semibold).monospacedDigit())}}
    private func metric(_ title:String,_ value:String,_ color:Color)->some View {HStack{Circle().fill(color).frame(width:7,height:7);Text(title).foregroundStyle(ZColor.muted);Spacer();Text(value).monospacedDigit()}.font(.subheadline)}
    private func rate(_ value:Double?)->String {value.map{bytes(UInt64(max(0,min($0,Double(Int64.max)))))+"/с"} ?? "—"}
}
private extension View {
    func monitorCard()->some View {padding(18).frame(maxWidth:.infinity,alignment:.leading).background(ZColor.surface,in:RoundedRectangle(cornerRadius:22)).overlay(RoundedRectangle(cornerRadius:22).stroke(ZColor.line))}
}
