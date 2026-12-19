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
        if !model.hasPosixTools {UnavailableHostTool(model:model,title:L("Computer Ports"))}else{portContent}
    }
    private var portContent:some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button { model.inspectPorts() } label: { Label(model.monitorBusy ? L("Receiving…") : L("Check Ports"), systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent).disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil)
                if let date = model.portDate { Text(L("Last response: %@", "\(date.formatted(date: .omitted, time: .standard))")).font(.caption) }
                if !model.connected { Text(L("Not connected")) }
                TextField(L("Port, PID or process"), text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                if model.hostPlatform == .linux {
                    Toggle(L("Only Ports Allowed in ORIUM"),isOn:$allowedOnly)
                    let lines=filtered.split(separator:"\n").filter{$0.split(whereSeparator:{$0.isWhitespace}).first == "LISTEN"}
                    ForEach(Array(lines.enumerated()),id:\.offset){_,line in
                        let fields=line.split(maxSplits:5,omittingEmptySubsequences:true,whereSeparator:{$0.isWhitespace})
                        if fields.count>=5, !allowedOnly || fields[3].split(separator:":").last.flatMap({UInt16($0)}).map({model.profile.allowed_ports.contains($0)}) == true {VStack(alignment:.leading,spacing:9){HStack{Label("LISTEN",systemImage:"dot.radiowaves.left.and.right").font(.caption.weight(.medium)).foregroundStyle(ZColor.accent);Spacer();Text("TCP").font(.caption2.monospaced()).foregroundStyle(ZColor.muted)};Text(String(fields[3])).font(.headline.monospaced()).textSelection(.enabled);if fields.count>5 {Text(String(fields[5])).font(.caption2.monospaced()).foregroundStyle(ZColor.muted).textSelection(.enabled)};if let port=fields[3].split(separator:":").last.flatMap({UInt16($0)}),model.profile.allowed_ports.contains(port),model.connected,model.tunnels[port] != nil {NavigationLink(L("Open Approved Project :%@", "\(String(port))")){ProjectScreen(model:model,remote:port)}.font(.caption.weight(.semibold))}}.modifier(ZPanel()).contextMenu{Button(L("Copy Address")){UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:String(fields[3])]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])}}}
                    }
                }
                if !model.portText.isEmpty {DisclosureGroup(L("Diagnostic Text")){ScrollView(.horizontal) { Text(filtered.isEmpty ? L("No Matches") : filtered).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }}}

            }.padding(20)
        }.navigationTitle(L("Computer Ports")).navigationBarTitleDisplayMode(.inline).background(ZBackdrop())
    }
}
