import SwiftUI

struct FleetOverviewView:View {
    @ObservedObject var hub:DeviceHub
    @State private var query=""
    private var records:[DeviceRecord] {hub.registry.devices.filter{query.isEmpty || ($0.name+" "+$0.group).localizedCaseInsensitiveContains(query)}}
    var body:some View {
        ZPage {
            ZHero(eyebrow:"FLEET MONITOR",title:"Все устройства",detail:"Ваш Mac и серверы в одном пространстве.",symbol:"rectangle.3.group",color:.cyan)
            HStack{summary("На связи",hub.onlineIDs.count,.green);Spacer();summary("В списке",hub.registry.devices.count,ZColor.accent)}.modifier(ZPanel())
            Text("Показатели поступают от каждого компьютера отдельно. Открытие обзора не подключает устройства автоматически.").font(.caption).foregroundStyle(ZColor.muted)
            ForEach(records){record in FleetDeviceCard(record:record,model:hub.model(for:record),onOpen:{hub.select(record.id)},onToggle:{hub.toggle(record)})}
            if records.isEmpty {ZEmpty(symbol:"magnifyingglass",title:"Нет совпадений",detail:"Попробуйте имя компьютера или группу.")}
            if let error=hub.error {ZFailure(message:error)}
        }.searchable(text:$query,prompt:"Имя или группа").navigationTitle("Обзор устройств").navigationBarTitleDisplayMode(.inline)
    }
    private func summary(_ name:String,_ count:Int,_ color:Color)->some View {VStack(alignment:.leading,spacing:6){Text(name).font(.caption).foregroundStyle(ZColor.muted);Text(String(count)).font(.largeTitle.weight(.semibold).monospacedDigit()).foregroundStyle(color)}}
}
private struct FleetDeviceCard:View {
    let record:DeviceRecord
    @ObservedObject var model:ConnectionModel
    let onOpen:()->Void
    let onToggle:()->Void
    @Environment(\.scenePhase) private var phase
    private var date:Date? {model.hostPlatform == .linux ? model.linuxSamples.last?.date:model.systemSamples.last?.date}
    private var fresh:Bool {model.connected && date.map{Date().timeIntervalSince($0)<25} == true}
    private var cpu:Double? {model.hostPlatform == .linux ? model.linuxSamples.last?.cpu_percent:model.systemSamples.last?.cpu?.total.busy}
    private var available:UInt64? {model.hostPlatform == .linux ? model.linuxSamples.last?.memory_available:model.systemSamples.last?.memory?.available_estimate_bytes}
    var body:some View {
        VStack(alignment:.leading,spacing:17) {
            HStack(spacing:12){Image(systemName:model.hostPlatform.symbol).font(.title2).foregroundStyle(.cyan);VStack(alignment:.leading,spacing:4){Text(record.name).font(.headline);Text(model.hostSystemName+(record.group.isEmpty ? "":" · "+record.group)).font(.caption).foregroundStyle(ZColor.muted)};Spacer();Circle().fill(model.connected ? Color.green:Color.secondary).frame(width:7,height:7)}
            Text(model.statusLabel).font(.caption).foregroundStyle(model.connected ? ZColor.success:ZColor.muted)
            HStack(alignment:.top,spacing:18){metric("CPU",cpu.map{String(format:"%.1f%%",$0)} ?? "—");Spacer();metric(model.hostPlatform == .linux ? "Доступно RAM":"Доступно RAM ≈",available.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.binary)} ?? "—")}.opacity(fresh ? 1:0.5)
            if let cpu {ProgressView(value:max(0,min(cpu,100)),total:100).tint(.cyan).opacity(fresh ? 1:0.35)}
            if let date {Text("\(fresh ? "Замер":"Сохранённый замер"): \(date.formatted(date:.omitted,time:.standard))").font(.caption2).foregroundStyle(ZColor.muted)}else{Text("Нет системного замера. Подключитесь и обновите показатели.").font(.caption2).foregroundStyle(ZColor.muted)}
            HStack{Label("\(model.terminals.filter{$0.state=="connected"}.count)",systemImage:"terminal");Label("\(model.tunnels.count)",systemImage:"link");Spacer();if let rtt=model.connectionObservation?.ssh_rtt_us {Text(String(format:"SSH %.0f мс",Double(rtt)/1000))}}.font(.caption2.monospaced()).foregroundStyle(ZColor.muted)
            HStack {Button("Открыть",action:onOpen).buttonStyle(.bordered);Spacer();Button(model.connectionRequested ? "Отключить":"Подключиться",action:onToggle).buttonStyle(.bordered)}
            if model.hostPlatform == .linux {Button(model.linuxMetricsBusy ? "Получение…":"Обновить показатели Linux"){model.refreshLinuxMetrics()}.font(.caption).disabled(!model.connected || model.linuxMetricsBusy)}
            if let error=model.error {Text(error).font(.caption).foregroundStyle(.orange)}
        }.modifier(ZPanel())
        .onAppear{observe(phase == .active)}
        .onDisappear{model.observeFleet(false)}
        .onChange(of:phase){_,value in observe(value == .active)}
        .onChange(of:model.connected){_,connected in if connected,phase == .active,model.hostPlatform == .linux {model.refreshLinuxMetrics()}}
    }
    private func observe(_ enabled:Bool){model.observeFleet(enabled);if enabled,model.hostPlatform == .linux {model.refreshLinuxMetrics()}}
    private func metric(_ title:String,_ value:String)->some View {VStack(alignment:.leading,spacing:5){Text(title).font(.caption).foregroundStyle(ZColor.muted);Text(value).font(.title3.weight(.semibold).monospacedDigit())}}
}
