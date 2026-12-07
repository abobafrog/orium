import SwiftUI


struct GitView:View {
    @ObservedObject var model:ConnectionModel
    @State private var path=""
    @State private var tab="status"
    @State private var search=""
    @State private var selected:GitReport.File?
    @Environment(\.scenePhase) private var phase
    var body:some View {
        ZPage {
            ZHero(eyebrow:"GIT CENTER",title:"Репозиторий",detail:model.displayName+" · ветка, файлы и история",symbol:"point.3.connected.trianglepath.dotted",color:.orange)
            if model.hasPosixTools {
                VStack(alignment:.leading,spacing:12) {
                    TextField("Абсолютный путь к репозиторию",text:$path).textInputAutocapitalization(.never).autocorrectionDisabled().font(.caption.monospaced()).textFieldStyle(.roundedBorder).accessibilityIdentifier("git.path").disabled(model.gitBusy)
                    Text("Выберите доверенный репозиторий этого компьютера. Путь сохраняется в Keychain отдельно для устройства и SSH-ключа компьютера.").font(.caption).foregroundStyle(ZColor.muted)
                    if !path.isEmpty {Button("Очистить сохранённый путь"){model.forgetGitPath();path=""}.font(.caption)}
                    Picker("Раздел Git",selection:$tab){Text("Файлы").tag("status");Text("Коммиты").tag("history")}.pickerStyle(.segmented).disabled(model.gitBusy)
                    HStack {Button{model.inspectGit(path:path,kind:tab)}label:{Label(model.gitBusy ? "Получение…":"Обновить",systemImage:"arrow.clockwise")}.buttonStyle(.borderedProminent).disabled(!model.connected || model.gitBusy || path.isEmpty).accessibilityIdentifier("git.refresh");if model.gitBusy {Button("Отмена"){model.cancelGit()}}}
                }.modifier(ZPanel())
                if let error=model.gitError {ZFailure(message:error)}
                if tab=="status",let report=model.gitStatus {
                    if report.blocked_reason != nil {ZFailure(message:"Обнаружены внешние Git-фильтры. ORIUM не запускает их, поэтому статус и diff отключены. Историю коммитов можно посмотреть отдельно.")}
                    else {
                        if let branch=report.branch {Label(branch,systemImage:"arrow.triangle.branch").font(.headline).textSelection(.enabled)}
                        Text("Снимок \(report.received.formatted(date:.omitted,time:.standard)) · файлов: \(report.total_files ?? 0)\(report.truncated == true ? " · показаны первые 64":"")").font(.caption).foregroundStyle(ZColor.muted)
                        TextField("Найти файл",text:$search).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        ForEach((report.files ?? []).filter{search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)}){file in
                            Button{selected=file}label:{HStack(spacing:12){Text(file.index+file.working).font(.caption.monospaced().weight(.bold)).foregroundStyle(.orange).frame(width:35);VStack(alignment:.leading,spacing:5){Text(file.path).font(.subheadline).lineLimit(3);Text(file.title).font(.caption).foregroundStyle(ZColor.muted)};Spacer(minLength:0);Image(systemName:"chevron.right").font(.caption)}.modifier(ZPanel())}.buttonStyle(.plain).disabled(model.gitBusy)
                        }
                        if report.total_files==0 {Label("Отслеживаемые файлы без изменений",systemImage:"checkmark.circle").foregroundStyle(ZColor.success)}
                        Text("Неотслеживаемые файлы и содержимое подмодулей в этот снимок не входят.").font(.caption).foregroundStyle(ZColor.muted)
                    }
                }else if tab=="history",let report=model.gitHistory {
                    ForEach(report.commits ?? []){commit in VStack(alignment:.leading,spacing:10){HStack{Text(String(commit.hash.prefix(8))).font(.caption.monospaced()).foregroundStyle(.orange);Spacer();Text(Date(timeIntervalSince1970:Double(commit.timestamp)),format:.dateTime.day().month().year()).font(.caption2).foregroundStyle(ZColor.muted)};Text(commit.subject).font(.subheadline.weight(.medium)).textSelection(.enabled);Button("Копировать hash"){copy(commit.hash)}.font(.caption)}.modifier(ZPanel())}
                }else {ZEmpty(symbol:"arrow.triangle.branch",title:"Откройте репозиторий",detail:"Укажите путь и нажмите «Обновить». Запросы выполняются только по вашему действию внутри существующего SSH.")}
                Text("Только чтение. Индекс не обновляется, hooks, pager, внешние diff/textconv и автоматическая догрузка объектов отключены. Commit, pull, push, reset и удаление веток здесь не выполняются.").font(.caption).foregroundStyle(ZColor.muted)
            }else {UnavailableHostTool(model:model,title:"Git Center")}
        }.navigationTitle("Git").navigationBarTitleDisplayMode(.inline)
        .onAppear{path=model.savedGitPath()}
        .onChange(of:path){_,_ in model.cancelGit(clear:true)}
        .onChange(of:tab){_,value in if model.connected,!path.isEmpty,!model.gitBusy {model.inspectGit(path:path,kind:value)}}
        .onDisappear{model.cancelGit(clear:true)}
        .onChange(of:phase){_,value in if value != .active {model.cancelGit(clear:true)}}
        .sheet(item:$selected){file in NavigationStack{GitDiffView(model:model,path:path,file:file).toolbar{Button("Готово"){selected=nil}}}}
    }
    private func copy(_ text:String){UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:text]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])}
}
private struct GitDiffView:View {
    @ObservedObject var model:ConnectionModel
    let path:String
    let file:GitReport.File
    @State private var staged=false
    @Environment(\.scenePhase) private var phase
    var body:some View {
        ZPage {
            Text(file.path).font(.headline.monospaced()).textSelection(.enabled)
            if let previous=file.previous_path {Text("Ранее: "+previous).font(.caption).foregroundStyle(ZColor.muted)}
            Toggle("Изменения в индексе",isOn:$staged).disabled(model.gitBusy)
            Button(model.gitBusy ? "Получение…":"Получить diff"){model.inspectGit(path:path,kind:staged ? "staged_diff":"diff",file:file.path)}.buttonStyle(.borderedProminent).disabled(!model.connected || model.gitBusy)
            if let error=model.gitError {ZFailure(message:error)}
            if let report=model.gitDiff,report.file==file.path,report.kind==(staged ? "staged_diff":"diff") {
                if report.blocked_reason != nil {Text("Внешние Git-фильтры не запускаются.").foregroundStyle(.orange)}
                else if let diff=report.diff {
                    if diff.isEmpty {Text("Изменений в выбранном слое нет.").foregroundStyle(ZColor.muted)}
                    else {ScrollView(.horizontal){LazyVStack(alignment:.leading,spacing:3){ForEach(Array(diff.split(separator:"\n",omittingEmptySubsequences:false).prefix(400).enumerated()),id:\.offset){_,line in Text(String(line)).font(.system(.caption,design:.monospaced)).foregroundStyle(line.first=="+" ? Color.green:line.first=="-" ? Color.orange:line.first=="@" ? Color.purple:ZColor.ink).textSelection(.enabled)}}};Text("До 32 КиБ ответа и 400 отображаемых строк. Файлы не изменяются.").font(.caption).foregroundStyle(ZColor.muted)}
                }
            }
        }.navigationTitle("Изменения").navigationBarTitleDisplayMode(.inline)
        .onDisappear{model.cancelGit()}
        .onChange(of:phase){_,value in if value != .active {model.cancelGit()}}
    }
}
