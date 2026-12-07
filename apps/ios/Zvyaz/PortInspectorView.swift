import SwiftUI

struct PortInspectorView: View {
    @ObservedObject var model: ConnectionModel
    @State private var query = ""
    @State private var allowedOnly=false
    private var filtered: String {
        guard !query.isEmpty else { return model.portText }
        return model.portText.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }
    var body: some View {
        if !model.hasPosixTools {UnavailableHostTool(model:model,title:"Порты компьютера")}else{portContent}
    }
    private var portContent:some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZHero(eyebrow:"NETWORK SERVICES",title:"Порты",detail:model.displayName+" · сетевые сервисы",symbol:"network",color:.cyan)
                Text("Слушающие TCP-порты и процессы, доступные вашему аккаунту компьютера. Снимок по запросу; адрес * не доказывает доступность из интернета.").foregroundStyle(ZColor.muted)
                Button { model.inspectPorts() } label: { Label(model.monitorBusy ? "Получение…" : "Проверить порты", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent).disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil)
                Text("Нужен один свободный SSH-канал. Эта проверка не разрешает доступ к обнаруженным портам и не меняет настройки компьютера.").font(.caption).foregroundStyle(ZColor.muted)
                if let date = model.portDate { Text("Последний ответ: \(date.formatted(date: .omitted, time: .standard))").font(.caption) }
                if !model.connected { Text("Подключитесь к компьютеру. Предыдущий снимок может устареть.") }
                TextField("Порт, PID или процесс", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                if model.hostPlatform == .linux {
                    Toggle("Только разрешённые в ORIUM",isOn:$allowedOnly)
                    let lines=filtered.split(separator:"\n").filter{$0.split(whereSeparator:{$0.isWhitespace}).first == "LISTEN"}
                    ForEach(Array(lines.enumerated()),id:\.offset){_,line in
                        let fields=line.split(maxSplits:5,omittingEmptySubsequences:true,whereSeparator:{$0.isWhitespace})
                        if fields.count>=5, !allowedOnly || fields[3].split(separator:":").last.flatMap({UInt16($0)}).map({model.profile.allowed_ports.contains($0)}) == true {VStack(alignment:.leading,spacing:9){HStack{Label("LISTEN",systemImage:"dot.radiowaves.left.and.right").font(.caption.weight(.medium)).foregroundStyle(.cyan);Spacer();Text("TCP").font(.caption2.monospaced()).foregroundStyle(ZColor.muted)};Text(String(fields[3])).font(.headline.monospaced()).textSelection(.enabled);if fields.count>5 {Text(String(fields[5])).font(.caption2.monospaced()).foregroundStyle(ZColor.muted).textSelection(.enabled)};if let port=fields[3].split(separator:":").last.flatMap({UInt16($0)}),model.profile.allowed_ports.contains(port),model.connected,model.tunnels[port] != nil {NavigationLink("Открыть разрешённый проект :\(String(port))"){ProjectScreen(model:model,remote:port)}.font(.caption.weight(.semibold))}}.modifier(ZPanel()).contextMenu{Button("Копировать адрес"){UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:String(fields[3])]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])}}}
                    }
                }
                if !model.portText.isEmpty {DisclosureGroup("Диагностический текст"){ScrollView(.horizontal) { Text(filtered.isEmpty ? "Нет совпадений" : filtered).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }}}

            }.padding(20)
        }.navigationTitle("Порты компьютера").navigationBarTitleDisplayMode(.inline).background(ZBackdrop())
    }
}
