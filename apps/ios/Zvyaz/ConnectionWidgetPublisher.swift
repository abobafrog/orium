import SwiftUI
import WidgetKit
import Combine

struct ConnectionWidgetPublisher:ViewModifier {
    @ObservedObject var model:ConnectionModel
    @AppStorage("orium.widget.shareStatus") private var enabled=false
    @Environment(\.scenePhase) private var scenePhase
    @State private var previous:ConnectionWidgetSnapshot?
    @State private var lastReload=Date.distantPast
    func body(content:Content)->some View {
        content
            .onReceive(Publishers.CombineLatest3(model.$status,model.$connectionObservationDate,model.$displayName)){status,date,name in
                publish(status:status,date:date,name:name)
            }
            .onChange(of:enabled){_,_ in publish(status:model.status,date:model.connectionObservationDate,name:model.displayName,force:true)}
            .onChange(of:scenePhase){_,phase in if phase != .active {publish(status:"paused",date:Date(),name:model.displayName,force:true)}}
            .onAppear{publish(status:model.status,date:model.connectionObservationDate,name:model.displayName,force:true)}
    }
    private func publish(status:String,date:Date?,name:String,force:Bool=false) {
        guard ConnectionWidgetStore.group != nil else{return}
        let value:ConnectionWidgetSnapshot? = enabled ? .init(name:String(name.prefix(80)),phase:scenePhase == .active ? status:"paused",confirmedAt:date ?? .distantPast):nil
        guard force || previous != value else{return}
        // Coalesce transport observations (1/s); transitions and disabling are immediate.
        guard force || previous?.phase != value?.phase || previous?.name != value?.name || Date().timeIntervalSince(lastReload)>=15 else{return}
        do {try ConnectionWidgetStore.write(value);previous=value;lastReload=Date();WidgetCenter.shared.reloadTimelines(ofKind:ConnectionWidgetStore.kind)}catch{/* Widget remains a stale snapshot; never claim live. */}
    }
}
struct ConnectionWidgetSettings:View {
    @AppStorage("orium.widget.shareStatus") private var enabled=false
    var body:some View {
        Toggle("Показывать последний статус в виджете",isOn:$enabled).disabled(ConnectionWidgetStore.group==nil)
        Text(ConnectionWidgetStore.group==nil ? "Виджет открывает ORIUM. Для общего снимка статуса нужна сборка с App Groups и соответствующим provisioning.":"Виджету передаются имя компьютера и последнее состояние, без ключей и адресов. Через 30 секунд статус считается устаревшим. Виджет не поддерживает SSH в фоне.").font(.caption).foregroundStyle(.secondary)
    }
}
