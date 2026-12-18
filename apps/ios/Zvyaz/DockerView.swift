import SwiftUI

struct DockerView: View {
    @ObservedObject var model: ConnectionModel
    @State private var query = ""
    @State private var state="all"
    @State private var selected:ContainerDisplay?
    private var filtered: String {
        guard !query.isEmpty else { return model.dockerText }
        return model.dockerText.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button(model.monitorBusy ? L("Receiving…") : L("Refresh Containers")) { model.inspectDocker() }.buttonStyle(.borderedProminent)
                    .disabled(!model.connected || model.monitorBusy || model.profile.tmux_session == nil).accessibilityIdentifier("docker.refresh")
                if let date = model.dockerDate { Text(L("Last response: %@", "\(date.formatted(date: .omitted, time: .standard))")).font(.caption) }
                if !model.connected { Text(L("Not connected")) }
                TextField(L("Container, image or port"), text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                Picker(L("Container Status"),selection:$state){Text(L("All")).tag("all");Text(L("Running")).tag("running");Text(L("Other")).tag("other")}.pickerStyle(.segmented)
                let containers=ContainerDisplay.parse(filtered).filter{state=="all" || (state=="running" ? $0.active:!$0.active)}
                if !containers.isEmpty {
                    LazyVStack(spacing:12){ForEach(containers){container in
                        Button{selected=container}label:{VStack(alignment:.leading,spacing:12){HStack(spacing:10){Image(systemName:"shippingbox").foregroundStyle(ZColor.accent);Text(container.name).font(.headline).lineLimit(2);Spacer(minLength:0);Circle().fill(container.active ? Color.green:Color.orange).frame(width:7,height:7)};Text(container.image).font(.caption.monospaced()).foregroundStyle(ZColor.muted).textSelection(.enabled);HStack{Text(container.state.capitalized).font(.caption.weight(.medium)).foregroundStyle(container.active ? Color.green:Color.orange);Spacer();Text(container.status).font(.caption).foregroundStyle(ZColor.muted)};if !container.ports.isEmpty {Label(container.ports,systemImage:"network").font(.caption2.monospaced()).foregroundStyle(ZColor.muted)}}.modifier(ZPanel())}.buttonStyle(.plain)
                    }}
                    DisclosureGroup(L("Diagnostic Text")){ScrollView(.horizontal){Text(model.dockerText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}}
                }else if !model.dockerText.isEmpty {Text(state != "all" ? L("No containers with this status in the snapshot"):(filtered.isEmpty ? L("No Matches"):filtered)).font(.caption.monospaced()).textSelection(.enabled)}
            }.padding(20)
        }.sheet(item:$selected){container in NavigationStack {ZPage {ZSectionTitle(title: container.name, detail: model.displayName);LabeledContent(L("State"),value:container.state);LabeledContent(L("Status"),value:container.status);Text(container.image).font(.body.monospaced()).textSelection(.enabled);if !container.ports.isEmpty {Text(container.ports).font(.caption.monospaced()).textSelection(.enabled)};Button(L("Copy Name")){UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:container.name]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])};Text(L("This snapshot is read-only. You can’t manage containers here.")).font(.caption).foregroundStyle(ZColor.muted)}.navigationTitle(L("Container")).navigationBarTitleDisplayMode(.inline).toolbar{Button(L("Done")){selected=nil}}}}
        .navigationTitle("Docker").navigationBarTitleDisplayMode(.inline).background(ZBackdrop())
    }
}


private struct ContainerDisplay:Identifiable {
    var id:String {name}
    let name:String
    let state:String
    let status:String
    let image:String
    let ports:String
    var active:Bool {state == "running"}
    static func parse(_ text:String)->[Self] {
        Array(text.split(separator:"\n").compactMap{line in
            let normalized=String(line).replacingOccurrences(of:"[ \t]{2,}|\t",with:"\t",options:.regularExpression)
            let fields=normalized.split(separator:"\t",omittingEmptySubsequences:false).map{String($0).trimmingCharacters(in:.whitespaces)}
            guard fields.count>=4,["running","exited","restarting","created","paused","dead","removing"].contains(fields[1]) else{return nil}
            return Self(name:fields[0],state:fields[1],status:fields[2],image:fields[3],ports:fields.count>4 ? fields[4]:"")
        }.prefix(40))
    }
}
