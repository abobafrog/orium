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
    static let basic:[MetricChoice] = [Self(id:"cpu.total.busy",title:"CPU, %"),Self(id:"memory.free_bytes",title:"Free RAM, байты"),Self(id:"memory.wired_bytes",title:"Wired, байты"),Self(id:"memory.compressed_bytes",title:"Compressed, байты"),Self(id:"memory.swap.used_bytes",title:"Swap used, байты"),Self(id:"memory.pressure_level",title:"Pressure: 0 normal / 1 warning / 2 critical"),Self(id:"root_disk.available_bytes",title:"Место, байты"),Self(id:"battery.charge_percent",title:"Заряд, %"),Self(id:"collector_resources.rss_bytes",title:"Сборщик RSS, байты")]
    static func choices(_ latest:SystemMetrics?)->[MetricChoice] {
        var result=basic
        for item in latest?.network ?? [] {result.append(Self(id:"network.\(item.name).receive_bytes_per_second",title:"\(item.name) RX, B/s"));result.append(Self(id:"network.\(item.name).send_bytes_per_second",title:"\(item.name) TX, B/s"))}
        for volume in latest?.volumes ?? [] {if let id=volume.persistent_id {result.append(Self(id:"volumes.\(id).available_bytes",title:"\(volume.mount): доступно, байты"))}}
        for disk in latest?.disk_io ?? [] {result.append(Self(id:"disk_io.\(disk.id).read_bytes_per_second",title:"Диск \(disk.id) read B/s"));result.append(Self(id:"disk_io.\(disk.id).write_bytes_per_second",title:"Диск \(disk.id) write B/s"))}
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
            Text("История показателей").font(.headline)
            Picker("Показатель",selection:$key){ForEach(choices){Text($0.title).tag($0.id)}}
            Picker("Диапазон",selection:$range){Text("Час").tag("hour");Text("Сутки").tag("day");Text("7 дней").tag("week");Text("30 дней").tag("month")}.pickerStyle(.segmented)
            Button(busy ? "Загрузка…" : "Загрузить показатель"){selected=nil;onLoad(key,range)}.disabled(busy)
            if !visible.isEmpty {
                Picker("Масштаб загруженного диапазона",selection:$window){Text("Весь").tag(1);Text("Последняя ½").tag(2);Text("Последняя ¼").tag(4)}.pickerStyle(.segmented)
                Chart(visible){point in
                    AreaMark(x:.value("Время",point.date),yStart:.value("Min",point.minimum),yEnd:.value("Max",point.maximum)).foregroundStyle(.blue.opacity(0.12))
                    LineMark(x:.value("Время",point.date),y:.value("Avg",point.average))
                    if let selected,point.id==visible.min(by:{abs($0.date.timeIntervalSince(selected))<abs($1.date.timeIntervalSince(selected))})?.id {RuleMark(x:.value("Выбор",point.date)).foregroundStyle(.secondary)}
                }.seriesSelection($selected).frame(height:180)
                if let min=visible.map(\.minimum).min(),let max=visible.map(\.maximum).max(),let avg=NumericSeriesSummary.average(visible){Text("Min \(min,specifier:"%.2f") · Avg \(avg,specifier:"%.2f") · Max \(max,specifier:"%.2f")").font(.caption.monospaced())}
                if let selected,let point=visible.min(by:{abs($0.date.timeIntervalSince(selected))<abs($1.date.timeIntervalSince(selected))}) {
                    Text("\(point.date.formatted()) · \(point.average,specifier:"%.2f") · \(point.samples) замеров · окно \(point.resolution_seconds) с").font(.caption.monospaced())
                }
                if visible.count>=4 {
                    let half=visible.count/2
                    if let earlier=NumericSeriesSummary.average(Array(visible.prefix(half))),let later=NumericSeriesSummary.average(Array(visible.suffix(visible.count-half))){Text("Среднее: первая часть \(earlier,specifier:"%.2f") → вторая \(later,specifier:"%.2f") · Δ \(later-earlier,specifier:"%+.2f")").font(.caption)}
                }
                ShareLink(item:NumericSeriesSummary.csv(visible)){Label("Экспорт видимого диапазона CSV",systemImage:"square.and.arrow.up")}
            } else {Text("Нет загруженных точек для выбранного показателя и диапазона.").font(.caption).foregroundStyle(.secondary)}
            Text("До 128 агрегированных точек; среднее взвешено по числу замеров. Масштаб и сравнение используют загруженные точки, Линии соединяют соседние загруженные точки; пропуски не означают нулевые значения. Исходные единицы указаны в названии.").font(.caption).foregroundStyle(.secondary)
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
                VStack(alignment:.leading,spacing:4){Text("\(event.rule_id) · \(event.state == "recovered" ? "Восстановление" : "Превышение")").font(.subheadline.weight(.semibold));Text("\(event.date.formatted()) · \(event.metric) = \(event.value,specifier:"%.2f")").font(.caption.monospaced()).foregroundStyle(.secondary)}
            }
            if events.isEmpty {Text("Нет загруженных событий").foregroundStyle(.secondary)}
            Text("Time Capsule: локальные события правил, до512 записей/30 дней. Это не удалённая видеозапись и не полный журнал Mac.").font(.caption).foregroundStyle(.secondary)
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
            Text("Правила оповещений").font(.headline)
            ForEach(rules){rule in
                HStack {Text("\(rule.metric) \(rule.direction == "above" ? ">" : "<") \(rule.threshold,specifier:"%.1f") · \(rule.duration_seconds) с").font(.caption.monospaced());Spacer();Button("Удалить",role:.destructive){rules.removeAll{$0.id==rule.id}}}
            }
            Picker("Метрика",selection:$metric){ForEach(MetricChoice.basic){Text($0.title).tag($0.id)}}
            Picker("Условие",selection:$direction){Text("Выше").tag("above");Text("Ниже").tag("below")}.pickerStyle(.segmented)
            HStack {Text("Порог");TextField("Порог",value:$threshold,format:.number);Text("Гистерезис");TextField("Гистерезис",value:$hysteresis,format:.number)}.textFieldStyle(.roundedBorder)
            Stepper("Длительность: \(duration) с",value:$duration,in:0...3600,step:10)
            Stepper("Cooldown: \(cooldown) с",value:$cooldown,in:30...3600,step:30)
            Toggle("Оповещать о восстановлении",isOn:$recovery)
            Button("Добавить правило") {rules.append(MonitorRule(id:String(UUID().uuidString.replacingOccurrences(of:"-",with:"").prefix(24)),metric:metric,direction:direction,threshold:threshold,hysteresis:max(0,hysteresis),duration_seconds:UInt32(duration),cooldown_seconds:UInt32(cooldown),recovery:recovery))}.disabled(rules.count>=32 || !threshold.isFinite || !hysteresis.isFinite || hysteresis<0 || !(threshold+hysteresis).isFinite || !(threshold-hysteresis).isFinite)
            Text("Порог и гистерезис используют исходные единицы метрики. Автоматизация этого блока создаёт событие; команды shell не запускаются. Правила начинают работать после сохранения и явного включения наблюдения.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
