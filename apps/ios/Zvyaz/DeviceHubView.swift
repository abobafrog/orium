import SwiftUI

struct DeviceHubView:View {
    @ObservedObject var hub:DeviceHub
    @ObservedObject var model:ConnectionModel
    @Binding var selection:ZDestination
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var search=""
    @State private var group=""
    @State private var adding=false
    @State private var editing:DeviceRecord?
    @State private var configuring:DeviceRecord?
    private var groups:[String] {Array(Set(hub.registry.devices.map(\.group).filter{!$0.isEmpty})).sorted()}
    private var records:[DeviceRecord] {hub.registry.devices.filter{(group.isEmpty || $0.group==group) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.group.localizedCaseInsensitiveContains(search))}}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                ZHero(eyebrow:"ORIUM · BEYOND DISTANCE",title:"Устройства",detail:"Компьютеры и проекты — под рукой.",symbol:"point.3.connected.trianglepath.dotted",color:ZColor.accent)
                if typeSize.isAccessibilitySize {
                    Text("Устройства").font(.title.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                    Button{adding=true}label:{Text("Добавить устройство").font(.body).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).padding(14).background(ZColor.surface,in:RoundedRectangle(cornerRadius:15))}.disabled(hub.registry.devices.count>=8)
                    VStack(alignment:.leading,spacing:12){counters}.font(.caption.weight(.medium))
                } else {
                    HStack {
                        VStack(alignment:.leading,spacing:5){Text("ПОДКЛЮЧЕНИЯ").font(.caption2.weight(.semibold)).tracking(2).foregroundStyle(ZColor.muted);Text("Компьютеры").font(.title3.weight(.semibold)).tracking(-0.4)}
                        Spacer();Button{adding=true}label:{Image(systemName:"plus").font(.title3.weight(.medium)).frame(width:46,height:46).background(ZColor.surface,in:RoundedRectangle(cornerRadius:15)).overlay(RoundedRectangle(cornerRadius:15).stroke(ZColor.line,lineWidth:1))}.accessibilityLabel("Добавить устройство").disabled(hub.registry.devices.count>=8)
                    }
                    HStack(spacing:18){counters}.font(.caption.weight(.medium))
                }
                NavigationLink{FleetOverviewView(hub:hub)}label:{HStack{Label("Обзор всех устройств",systemImage:"chart.bar.xaxis");Spacer();Image(systemName:"arrow.up.right").font(.caption)}.font(.subheadline.weight(.medium)).padding(15).background(ZColor.surface,in:RoundedRectangle(cornerRadius:16))}.buttonStyle(.plain).accessibilityIdentifier("fleet.open")
                if hub.registry.devices.count>1 {
                    HStack {Image(systemName:"magnifyingglass").foregroundStyle(ZColor.muted);TextField("Устройство или группа",text:$search).textInputAutocapitalization(.never).autocorrectionDisabled();if !search.isEmpty {Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.accessibilityLabel("Очистить поиск")}}
                        .padding(13).background(ZColor.surface,in:RoundedRectangle(cornerRadius:13))
                }
                if !groups.isEmpty {
                    ScrollView(.horizontal,showsIndicators:false){HStack(spacing:8){groupButton("Все",value:"");ForEach(groups,id:\.self){groupButton($0,value:$0)}}}
                }
                if let error=hub.error {ZFailure(message:error)}
                ForEach(records) {record in
                    DeviceCard(record:record,model:hub.model(for:record),selected:record.id==hub.registry.selected,selection:$selection,onSelect:{hub.select(record.id)},onEdit:{editing=record},onToggle:{hub.toggle(record)},onSettings:{configuring=record})
                }
                if records.isEmpty {ZEmpty(symbol:"magnifyingglass",title:"Устройство не найдено",detail:"Измените запрос или выберите другую группу.")}
                HStack(alignment:.top,spacing:9){Image(systemName:"lock.shield");Text("Переключение устройства сохраняет другие подключения. Доступ защищён SSH и проверкой ключа компьютера.").fixedSize(horizontal:false,vertical:true)}.font(.caption).foregroundStyle(ZColor.muted).padding(.horizontal,4)
            }.frame(maxWidth:720,alignment:.leading).padding(20).frame(maxWidth:.infinity)
        }.background(ZBackdrop()).foregroundStyle(ZColor.ink).scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden,for:.navigationBar)
        .sheet(isPresented:$adding){DeviceEditor(name:"",group:""){name,group in hub.add(name:name,group:group);return hub.error==nil}}
        .sheet(item:$configuring){record in
            NavigationStack {
                DeviceSettingsView(model:hub.model(for:record),onToggle:{hub.toggle(record)})
                    .toolbar{ToolbarItem(placement:.cancellationAction){Button("Готово"){configuring=nil}}}
            }
        }
        .sheet(item:$editing){record in DeviceEditor(name:record.name,group:record.group){name,group in hub.rename(record,name:name,group:group);return hub.error==nil}}
        .onAppear{model.observeHome(scenePhase == .active)}
        .onDisappear{model.observeHome(false)}
        .onChange(of:scenePhase){_,phase in model.observeHome(phase == .active)}
    }
    @ViewBuilder private var counters:some View {
        Label("\(hub.registry.devices.count) в списке",systemImage:"square.stack.3d.up").foregroundStyle(ZColor.muted)
        HStack(spacing:6){Circle().fill(hub.onlineIDs.isEmpty ? ZColor.muted:ZColor.success).frame(width:5,height:5);Text("\(hub.onlineIDs.count) на связи")}.foregroundStyle(hub.onlineIDs.isEmpty ? ZColor.muted:ZColor.success)
    }
    private func groupButton(_ title:String,value:String)->some View {
        Button{group=value}label:{Text(title).font(.caption.weight(.medium)).padding(.horizontal,14).padding(.vertical,8).background(group==value ? ZColor.accent.opacity(0.14):ZColor.surface,in:Capsule()).overlay(Capsule().stroke(group==value ? ZColor.accent.opacity(0.35):ZColor.line,lineWidth:1)).frame(minHeight:44)}.buttonStyle(.plain)
    }
}
private struct DeviceCard:View {
    let record:DeviceRecord
    @ObservedObject var model:ConnectionModel
    let selected:Bool
    @Binding var selection:ZDestination
    var onSelect:()->Void
    var onEdit:()->Void
    var onToggle:()->Void
    var onSettings:()->Void
    @Environment(\.dynamicTypeSize) private var typeSize
    private var sample:SystemMetrics? {model.systemSamples.last}
    private var stale:Bool {!model.connected || (sample.map{Date().timeIntervalSince($0.date)>25} ?? true)}
    var body:some View {
        VStack(alignment:.leading,spacing:selected ? 20:14) {
            if typeSize.isAccessibilitySize {
                HStack{deviceGlyph;Spacer();editButton}
                identityLabels
            } else {
                HStack(alignment:.top,spacing:14){deviceGlyph;identityLabels;Spacer(minLength:0);editButton}
            }
            HStack(spacing:7) {
                Circle().fill(model.connected ? ZColor.success:ZColor.muted).frame(width:6,height:6)
                Text(model.statusLabel).font(.caption.weight(.medium)).foregroundStyle(model.connected ? ZColor.success:ZColor.muted)
                Spacer()
                if model.connected {Label(model.confirmedTransportLabel,systemImage:"lock.fill").font(.caption2.monospaced()).foregroundStyle(ZColor.muted).accessibilityIdentifier("connection.route")}
            }.accessibilityIdentifier("connection.status")
            if selected {
                Button(action:onToggle) {
                    HStack(spacing:9){Image(systemName:model.connectionRequested ? "pause.fill":"arrow.up.right");Text(model.connectionRequested ? "Отключить":"Подключиться").fontWeight(.semibold);Spacer();Image(systemName:"chevron.right").font(.caption.weight(.semibold))}
                        .padding(16).foregroundStyle(model.connectionRequested ? ZColor.ink:ZColor.onAccent)
                        .background(model.connectionRequested ? ZColor.line:ZColor.accent,in:RoundedRectangle(cornerRadius:14))
                }.buttonStyle(.plain).accessibilityIdentifier("connection.toggle")
                Rectangle().fill(ZColor.line).frame(height:1)
                VStack(alignment:.leading,spacing:0) {
                if typeSize.isAccessibilitySize {
                    metric(model.hasNativeMacTools ? "CPU":"СЕССИИ",value:model.hasNativeMacTools ? (sample?.cpu.map{String(format:"%.0f%%",$0.total.busy)} ?? "—"):(model.connected ? String(model.terminals.filter{$0.state == "connected"}.count):"—"),detail:model.hasNativeMacTools ? "Нагрузка":"SSH-терминалы",dimmed:model.hasNativeMacTools ? stale:!model.connected).padding(.bottom,12)
                    metric(model.hasNativeMacTools ? "RAM":"ТУННЕЛИ",value:model.hasNativeMacTools ? (sample?.memory.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0.compressed_bytes),countStyle:.memory)} ?? "—"):(model.connected ? String(model.tunnels.count):"—"),detail:model.hasNativeMacTools ? "Сжатая память":"Локальные порты",dimmed:model.hasNativeMacTools ? stale:!model.connected).padding(.bottom,12)
                    metric(!model.activeDirect ? "RELAY":"SSH",value:(!model.activeDirect ? model.connectionObservation?.relay_rtt_us:model.connectionObservation?.ssh_rtt_us).map{String(format:"%.0f",Double($0)/1000)} ?? "—",detail:!model.activeDirect ? "мс · WSS RTT":"мс · SSH RTT",dimmed:!model.connected)
                } else {
                HStack(spacing:0) {
                    metric(model.hasNativeMacTools ? "CPU":"СЕССИИ",value:model.hasNativeMacTools ? (sample?.cpu.map{String(format:"%.0f%%",$0.total.busy)} ?? "—"):(model.connected ? String(model.terminals.filter{$0.state == "connected"}.count):"—"),detail:model.hasNativeMacTools ? "Нагрузка":"SSH-терминалы",dimmed:model.hasNativeMacTools ? stale:!model.connected)
                    Rectangle().fill(ZColor.line).frame(width:1,height:38)
                    metric(model.hasNativeMacTools ? "RAM":"ТУННЕЛИ",value:model.hasNativeMacTools ? (sample?.memory.map{ByteCountFormatter.string(fromByteCount:Int64(clamping:$0.compressed_bytes),countStyle:.memory)} ?? "—"):(model.connected ? String(model.tunnels.count):"—"),detail:model.hasNativeMacTools ? "Сжатая память":"Локальные порты",dimmed:model.hasNativeMacTools ? stale:!model.connected)
                    Rectangle().fill(ZColor.line).frame(width:1,height:38)
                    metric(!model.activeDirect ? "RELAY":"SSH",value:(!model.activeDirect ? model.connectionObservation?.relay_rtt_us:model.connectionObservation?.ssh_rtt_us).map{String(format:"%.0f",Double($0)/1000)} ?? "—",detail:!model.activeDirect ? "мс · WSS RTT":"мс · SSH RTT",dimmed:!model.connected)
                }
                }
                }
                if let date=sample?.date {Text("\(stale ? "Последний системный замер":"Системный замер") · \(date.formatted(date:.omitted,time:.standard))").font(.caption2.monospaced()).foregroundStyle(ZColor.muted)}
                else {Text(!model.hasNativeMacTools ? "Структурированные показатели этой системы пока недоступны":model.connected ? "Ожидаем системные показатели":"Показатели появятся после подключения").font(.caption2).foregroundStyle(ZColor.muted)}
                if let error=model.error {Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)}
                if let error=model.systemMonitorError,model.connected {Text(error).font(.caption2).foregroundStyle(ZColor.muted)}
                if typeSize.isAccessibilitySize {VStack(spacing:8){quickActions}}else{HStack(spacing:8){quickActions}}
            } else {
                HStack {Button("Выбрать",action:onSelect);Spacer();Button(model.connectionRequested ? "Отключить":"Подключиться",action:onToggle)}.font(.caption.weight(.semibold)).buttonStyle(.borderless)
            }
            Button(action:onSettings) {
                HStack {Label("Настройки устройства",systemImage:"slider.horizontal.3");Spacer();Image(systemName:"chevron.right").font(.caption2)}.font(.subheadline).foregroundStyle(ZColor.muted).padding(.vertical,8)
            }.buttonStyle(.plain).accessibilityIdentifier("device.settings").accessibilityLabel("Настройки \(record.name)")
        }.padding(selected ? 20:16).background(LinearGradient(colors:[ZColor.surface,ZColor.surface.opacity(0.8)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:24))
        .overlay(RoundedRectangle(cornerRadius:24).stroke(LinearGradient(colors:[ZColor.accent.opacity(selected ? 0.3:0.1),ZColor.line],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1))
    }
    private var deviceGlyph:some View {
        Image(systemName:model.hostPlatform.symbol).font(.system(size:selected ? 36:24,weight:.ultraLight)).foregroundStyle(LinearGradient(colors:[ZColor.ink,ZColor.muted],startPoint:.topLeading,endPoint:.bottomTrailing)).frame(width:selected ? 64:48,height:selected ? 64:48).background(ZColor.accent.opacity(0.07),in:RoundedRectangle(cornerRadius:17)).accessibilityHidden(true)
    }
    private var editButton:some View {Button(action:onEdit){Image(systemName:"ellipsis").font(.headline).frame(width:44,height:44)}.accessibilityLabel("Изменить \(record.name)").foregroundStyle(ZColor.muted)}
    private var identityLabels:some View {
        VStack(alignment:.leading,spacing:6) {
            if selected && !typeSize.isAccessibilitySize {Text("ВЫБРАННОЕ УСТРОЙСТВО").font(.caption2.weight(.semibold)).tracking(1.5).foregroundStyle(ZColor.muted)}
            Button(action:onSelect){Text(record.name).font(selected ? .title2.weight(.semibold):.headline).tracking(-0.4).fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.leading)}.buttonStyle(.plain).frame(minHeight:44,alignment:.leading)
            if model.hostPlatform != .unknown {Label(model.hostSystemName,systemImage:model.hostPlatform.symbol).font(.caption2.weight(.medium)).foregroundStyle(ZColor.accent)}
            Text(record.group.isEmpty ? (model.profile.username.isEmpty ? "Профиль не настроен":model.profile.username):record.group).font(.caption).foregroundStyle(ZColor.muted).fixedSize(horizontal:false,vertical:true)
        }
    }
    @ViewBuilder private var quickActions:some View {
        Button{selection = .terminal}label:{quick("Терминал",symbol:"terminal")}
        Button{selection = .projects}label:{quick("Проекты",symbol:"square.stack.3d.up")}
        NavigationLink{ScreenPreviewView(model:model).toolbar(.visible,for:.navigationBar)}label:{quick("Экран",symbol:"display")}
        NavigationLink{MonitorView(model:model).toolbar(.visible,for:.navigationBar)}label:{quick("Мониторинг",symbol:"waveform.path.ecg")}.accessibilityLabel("Мониторинг")
    }
    private func metric(_ title:String,value:String,detail:String,dimmed:Bool)->some View {
        VStack(alignment:.leading,spacing:6){Text(title).font(.caption2.monospaced().weight(.medium)).tracking(1).foregroundStyle(ZColor.muted);Text(value).font(.system(.title3,design:.rounded,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(dimmed ? ZColor.muted:ZColor.ink);Text(detail).font(.caption2).foregroundStyle(ZColor.muted)}.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,8).accessibilityElement(children:.combine)
    }
    private func quick(_ title:String,symbol:String)->some View {
        VStack(spacing:8){Image(systemName:symbol).font(.system(size:17,weight:.regular));Text(title).font(.caption2.weight(.medium)).lineLimit(1)}.frame(maxWidth:.infinity).padding(.vertical,13).foregroundStyle(ZColor.ink).background(ZColor.accent.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
    }
}
private struct DeviceEditor:View {
    @State var name:String
    @State var group:String
    var onSave:(String,String)->Bool
    @State private var failed=false
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                TextField("Название компьютера",text:$name)
                TextField("Группа (необязательно)",text:$group)
                Text("Создание записи не выдаёт доступа. Профиль и отдельный ключ добавляются в настройках выбранного устройства. Имя не заменяет проверку SSH-отпечатка.").font(.caption)
                if failed {Text("Не удалось сохранить. Проверьте имя, длину и доступ к Keychain.").foregroundStyle(.orange)}
            }.navigationTitle("Компьютер")
            .toolbar {ToolbarItem(placement:.cancellationAction){Button("Отмена"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Сохранить"){if onSave(name,group){dismiss()}else{failed=true}}}}
        }
    }
}
