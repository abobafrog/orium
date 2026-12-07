import SwiftUI
import SwiftTerm

@MainActor
final class TerminalControls: ObservableObject {
    weak var view: TerminalView?
    @Published var control = false
    @Published var alternate = false
    @Published var pendingPaste: TerminalPaste?
    @Published var searchResult: String?
    func stagePaste(_ text: String, epoch: UInt64) {
        guard let paste = TerminalPaste(text: text, epoch: epoch) else { searchResult = "Вставляйте текст порциями до 16 КБ."; return }
        pendingPaste = paste
    }
    func search(_ term: String, previous: Bool = false) {
        guard !term.isEmpty else { view?.clearSearch(); searchResult = nil; return }
        let query = String(term.prefix(128))
        let found = previous ? view?.findPrevious(query) : view?.findNext(query)
        if found == true, let count = view?.searchMatchSummary(query, limit: 1000) { searchResult = "\(count.index) / \(count.total)" }
        else { searchResult = "Не найдено" }
    }
    func focus() { _ = view?.becomeFirstResponder() }
    func dismissKeyboard() { _ = view?.resignFirstResponder() }
    func resetModifiers() { control = false; alternate = false; view?.controlModifier = false; view?.metaModifier = false }
}

struct TerminalScreen: View {
    @ObservedObject var model: ConnectionModel
    @State private var creating = false
    @State private var name = ""
    @State private var closing: TerminalSession?
    @Binding var fullscreen:Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.terminals, id: \.instance) { tab in
                            Button { model.selectTerminal(tab.id) } label: {
                                Text(tab.definition.name).font(.subheadline.monospaced()).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 10)
                                    .foregroundStyle(model.selectedTerminal == tab.id ? ZColor.ink:ZColor.muted).background(model.selectedTerminal == tab.id ? ZColor.accent.opacity(0.12) : ZColor.canvas, in: RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).stroke(model.selectedTerminal == tab.id ? ZColor.accent.opacity(0.3):ZColor.line.opacity(0.5)))
                            }.accessibilityIdentifier("terminal.tab.\(tab.id)").accessibilityAddTraits(model.selectedTerminal == tab.id ? .isSelected : [])
                        }
                    }
                }
                Button { name = ""; creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Новая терминальная сессия").disabled(!model.canAddTerminal)
                Button { closing = model.selectedSession } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Закрыть вкладку терминала").disabled(model.selectedSession == nil || model.profile.tmux_session == nil)
            }.buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8).background(ZColor.surface)
            if let error = model.error {
                HStack { Text(error).font(.caption).textSelection(.enabled); Spacer(); Button { model.error = nil } label: { Image(systemName: "xmark.circle") }.accessibilityLabel("Скрыть ошибку терминала") }
                    .foregroundStyle(ZColor.muted).padding(10).background(ZColor.surface)
            }
            ZStack {
                ForEach(model.terminals, id: \.instance) { tab in
                    TerminalSessionScreen(model: model, tab: tab, controls: tab.controls, selected: model.selectedTerminal == tab.id, fullscreen: $fullscreen)
                        .opacity(model.selectedTerminal == tab.id ? 1 : 0)
                        .allowsHitTesting(model.selectedTerminal == tab.id)
                        .accessibilityHidden(model.selectedTerminal != tab.id)
                }
                if model.terminals.isEmpty { ZPage { ZEmpty(symbol: "terminal", title: "Нет открытых вкладок", detail: "Нажмите +, чтобы открыть tmux-сессию. Закрытые вкладки не завершают процессы на компьютере.") } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(ZColor.canvas).foregroundStyle(ZColor.ink).navigationBarHidden(true)
        .toolbar(fullscreen ? .hidden : .visible, for: .tabBar)
        .onChange(of: model.terminals.count) { _, count in if count == 0 { fullscreen = false } }
        .alert("Новая tmux-сессия", isPresented: $creating) {
            TextField("Имя сессии", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Отмена", role: .cancel) {}
            Button("Открыть") { model.addTerminal(name: name.isEmpty ? "zvyaz_" + String(UUID().uuidString.prefix(8)).lowercased() : name) }
        } message: { Text("До четырёх независимых вкладок. Латинские буквы, цифры, _ и -. Существующая tmux-сессия с этим именем будет подключена.") }
        .alert("Закрыть вкладку?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Отмена", role: .cancel) { closing = nil }
            Button("Отсоединить", role: .destructive) { if let tab = closing { model.closeTerminal(tab) }; closing = nil }
        } message: { Text("SSH-канал вкладки закроется. tmux и его процессы продолжат работать на компьютере; к ним можно вернуться по тому же имени.") }
    }
}

private struct TerminalSessionScreen: View {
    @ObservedObject var model: ConnectionModel
    @ObservedObject var tab: TerminalSession
    @ObservedObject var controls: TerminalControls
    let selected: Bool
    @AppStorage("terminal.fontSize") private var fontSize = 14.0
    @AppStorage("terminal.palette") private var paletteName = TerminalPalette.zvyaz.rawValue
    @Binding var fullscreen: Bool
    @State private var searching = false
    @State private var query = ""
    @State private var settings = false
    var body: some View {
        VStack(spacing: 0) {
            if selected {
            HStack(spacing: 10) {
                Image(systemName: "terminal").foregroundStyle(ZColor.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.displayName) · \(tab.definition.name)").font(.subheadline.monospaced().weight(.medium)).lineLimit(1)
                    Text(tab.state == "closed" ? "Канал закрыт" : (model.terminalReady(tab) ? (model.profile.tmux_session == nil ? "SSH · shell" : "SSH · tmux") : model.statusLabel)).font(.caption).foregroundStyle(ZColor.muted)
                }
                Spacer()
                Button { searching.toggle(); if !searching { query = ""; controls.search("") } } label: { Image(systemName: "magnifyingglass") }.accessibilityLabel("Поиск в терминале")
                Button { settings = true } label: { Image(systemName: "textformat.size") }.accessibilityLabel("Настройки терминала")
                Button { controls.dismissKeyboard(); fullscreen.toggle() } label: { Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }.accessibilityLabel(fullscreen ? "Выйти из полного экрана" : "Полный экран")
            }.buttonStyle(.borderless).padding(16).background(ZColor.surface)
            }
            if selected && searching {
                VStack(spacing: 8) {
                    HStack {
                        TextField("Поиск в истории вывода", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { controls.search(query) }.accessibilityIdentifier("terminal.search")
                        Button { controls.search(query, previous: true) } label: { Image(systemName: "chevron.up") }.accessibilityLabel("Предыдущее совпадение")
                        Button { controls.search(query) } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Следующее совпадение")
                    }
                    if let result = controls.searchResult { Text(result).font(.caption.monospaced()).foregroundStyle(ZColor.muted) }
                }.padding(12).background(ZColor.surface)
            }
            ZStack(alignment: .top) {
                if model.active {
                    TerminalPane(model: model, controls: controls, tab: tab, selected: selected, fontSize: fontSize, palette: TerminalPalette(rawValue: paletteName) ?? .zvyaz)
                        .id(model.terminalGeneration).padding(.horizontal, 4)
                } else if selected {
                    ZPage {
                        ZEmpty(symbol: "terminal", title: "Терминал готов к работе", detail: "Подключитесь к выбранному компьютеру. Здесь появится настоящая SSH-сессия; tmux сохранит процесс при временном обрыве связи.")
                    }.accessibilityIdentifier("terminal.empty")
                }
                if selected && model.active && !model.terminalReady(tab) {
                    VStack(spacing: 8) {
                        if tab.state != "closed" { ProgressView().tint(ZColor.accent) }
                        Text(tab.state == "closed" ? "Канал закрыт" : model.statusLabel).font(.headline)
                        Text(tab.error ?? (tab.state == "closed" ? "Отсоедините вкладку и откройте сессию по тому же имени, чтобы вернуться." : "Ввод приостановлен. Старые команды не будут отправлены повторно.")).font(.caption).multilineTextAlignment(.center)
                    }.padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).padding(24)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if model.active && selected { keyBar } }
        .background(ZColor.canvas).foregroundStyle(ZColor.ink)
        .navigationBarHidden(true)
        .sheet(isPresented: $settings) {
            NavigationStack {
                Form {
                    Picker("Цветовая тема", selection: $paletteName) { ForEach(TerminalPalette.allCases) { Text($0.title).tag($0.rawValue) } }
                    Stepper("Размер шрифта: \(Int(fontSize))", value: $fontSize, in: 10...28, step: 1)
                    Text("История вывода ограничена 1000 строками и не записывается на диск.").font(.footnote)
                }.navigationTitle("Терминал").toolbar { Button("Готово") { settings = false } }
            }.presentationDetents([.medium, .large])
        }
        .alert("Вставить в терминал?", isPresented: Binding(get: { controls.pendingPaste != nil }, set: { if !$0 { controls.pendingPaste = nil } })) {
            Button("Отмена", role: .cancel) { controls.pendingPaste = nil }
            Button("Вставить") {
                if let paste = controls.pendingPaste,
                   let data = paste.data(connected: model.terminalReady(tab) && selected, epoch: tab.epoch,
                                         bracketed: controls.view?.getTerminal().bracketedPasteMode == true) { model.send(data, to: tab) }
                controls.pendingPaste = nil
            }
        } message: { Text("Текст будет отправлен в оболочку выбранного компьютера. Переводы строк могут выполнить команды. Проверьте содержимое буфера перед вставкой.") }
        .onChange(of: model.connected) { _, connected in if !connected { controls.pendingPaste = nil; controls.resetModifiers() } }
        .onChange(of: selected) { _, value in if !value { controls.dismissKeyboard(); controls.pendingPaste = nil; controls.resetModifiers() } }
        .onChange(of: tab.epoch) { _, _ in controls.pendingPaste = nil; controls.resetModifiers() }
        .onDisappear { controls.dismissKeyboard(); controls.pendingPaste = nil; query = ""; controls.search("") }
    }
    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                modifier("Ctrl", value: $controls.control)
                modifier("Alt", value: $controls.alternate)
                key("Esc", bytes: [27]); key("Tab", bytes: [9]); key("Ctrl-C", bytes: [3])
                key("←", bytes: [27,91,68]); key("↓", bytes: [27,91,66]); key("↑", bytes: [27,91,65]); key("→", bytes: [27,91,67])
                key("Home", bytes: [27,91,72]); key("End", bytes: [27,91,70])
                key("PgUp", bytes: [27,91,53,126]); key("PgDn", bytes: [27,91,54,126])
                key("Del", bytes: [27,91,51,126])
                PasteButton(payloadType: String.self) { values in if selected, model.terminalReady(tab), let first = values.first { controls.stagePaste(first, epoch: tab.epoch) } }.labelStyle(.iconOnly).accessibilityLabel("Вставить из буфера")
                Button { controls.view?.copy(nil) } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("Копировать выделенное")
                Button { controls.focus() } label: { Image(systemName: "keyboard") }.accessibilityLabel("Показать клавиатуру")
                Button { controls.dismissKeyboard() } label: { Image(systemName: "keyboard.chevron.compact.down") }.accessibilityLabel("Скрыть клавиатуру")
            }.font(.system(.subheadline, design: .monospaced)).buttonStyle(.bordered).controlSize(.regular).padding(10)
        }.background(.bar).disabled(!model.terminalReady(tab) || !selected)
    }
    private func key(_ title: String, bytes: [UInt8]) -> some View {
        Button(title) { model.send(Data(bytes), to: tab); controls.focus() }.accessibilityLabel(title)
    }
    private func modifier(_ title: String, value: Binding<Bool>) -> some View {
        Button(title) {
            value.wrappedValue.toggle()
            controls.view?.controlModifier = controls.control
            controls.view?.metaModifier = controls.alternate
            controls.focus()
        }.tint(value.wrappedValue ? ZColor.accent : .secondary).accessibilityValue(value.wrappedValue ? "Включено" : "Выключено")
    }
}
