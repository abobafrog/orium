import SwiftUI
import Charts

struct WindowsSystemView:View {
    @ObservedObject var model:ConnectionModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var live=true
    private var sample:WindowsMetrics? {model.windowsSamples.last}
    private func bytes(_ value:UInt64?)->String {value.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.binary)} ?? "Недоступно"}
    private func percent(_ value:Double?)->String {value.map{String(format:"%.1f%%",$0)} ?? "Недоступно"}
    var body:some View {
        ZPage {
            Label("Windows · Система",systemImage:"pc").font(.title2.bold())
            Text(model.displayName).foregroundStyle(ZColor.muted)
            if let error=model.windowsMetricsError {Text(error).foregroundStyle(.orange)}
            TimelineView(.periodic(from:.now,by:5)) {_ in
                if let sample {
                    Text(model.connected && Date().timeIntervalSince(sample.receivedAt)<15 ? "Свежий замер":"Сохранённый замер — показатели могут устареть").font(.caption).foregroundStyle(ZColor.muted)
                    Text(sample.date,style:.time).font(.caption.monospacedDigit())
                }
            }
            VStack(alignment:.leading,spacing:16) {
                LabeledContent("CPU (основная группа)",value:percent(sample?.cpu_percent))
                LabeledContent("RAM используется",value:percent(sample?.memoryPercent))
                LabeledContent("RAM доступно",value:bytes(sample?.memory_available))
                LabeledContent("RAM всего",value:bytes(sample?.memory_total))
                LabeledContent("Системный диск",value:sample?.disk_root ?? "Недоступно")
                LabeledContent("Занято в доступном объёме",value:percent(sample?.diskPercent))
                LabeledContent("Доступно аккаунту",value:bytes(sample?.disk_available))
                LabeledContent("Объём доступный аккаунту",value:bytes(sample?.disk_total))
                LabeledContent("Время работы",value:sample.map{String(format:"%.1f ч",Double($0.uptime_seconds)/3600)} ?? "Недоступно")
            }.padding().background(ZColor.surface,in:RoundedRectangle(cornerRadius:16))
            if !model.windowsSamples.isEmpty {
                Chart(model.windowsSamples) {s in
                    if let cpu=s.cpu_percent {LineMark(x:.value("Время",s.date),y:.value("%",cpu)).foregroundStyle(by:.value("Показатель","CPU"))}
                    if let memory=s.memoryPercent {LineMark(x:.value("Время",s.date),y:.value("%",memory)).foregroundStyle(by:.value("Показатель","RAM"))}
                }.chartYScale(domain:0...100).frame(height:180)
            }
            Toggle("Обновлять каждые 5 секунд",isOn:$live)
            Button(model.windowsMetricsBusy ? "Получение…":"Обновить показатели"){model.refreshWindowsMetrics()}.disabled(!model.connected || model.windowsMetricsBusy).accessibilityIdentifier("windows.metrics.refresh")
        }.navigationTitle("Мониторинг")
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
