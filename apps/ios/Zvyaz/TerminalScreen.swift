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
        guard let paste = TerminalPaste(text: text, epoch: epoch) else { searchResult = L("Paste up to 16 KB at a time."); return }
        pendingPaste = paste
    }
    func search(_ term: String, previous: Bool = false) {
        guard !term.isEmpty else { view?.clearSearch(); searchResult = nil; return }
        let query = String(term.prefix(128))
        let found = previous ? view?.findPrevious(query) : view?.findNext(query)
        if found == true, let count = view?.searchMatchSummary(query, limit: 1000) { searchResult = "\(count.index) / \(count.total)" }
        else { searchResult = L("Not Found") }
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
                                Text(verbatim: tab.definition.id == 0 && tab.definition.name == "zvyaz" ? "ORIUM" : tab.definition.name).font(.subheadline.monospaced()).lineLimit(1)
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .foregroundStyle(model.selectedTerminal == tab.id ? ZColor.ink : ZColor.muted)
                                    .overlay(alignment: .bottom) {
                                        if model.selectedTerminal == tab.id { Rectangle().fill(ZColor.accent).frame(height: 2) }
                                    }
                            }.accessibilityIdentifier("terminal.tab.\(tab.id)").accessibilityAddTraits(model.selectedTerminal == tab.id ? .isSelected : [])
                        }
                    }
                }
                Button { name = ""; creating = true } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                    .accessibilityLabel(L("New Terminal Session")).disabled(!model.canAddTerminal)
                Button { closing = model.selectedSession } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel(L("Close Terminal Tab")).disabled(model.selectedSession == nil || model.profile.tmux_session == nil)
            }.buttonStyle(.borderless).padding(.horizontal, 10).background(ZColor.surface)
            if let error = model.error {
                HStack { Text(error).font(.caption).textSelection(.enabled); Spacer(); Button { model.error = nil } label: { Image(systemName: "xmark.circle") }.accessibilityLabel(L("Dismiss Terminal Error")) }
                    .foregroundStyle(ZColor.muted).padding(10).background(ZColor.surface)
            }
            ZStack {
                ForEach(model.terminals, id: \.instance) { tab in
                    TerminalSessionScreen(model: model, tab: tab, controls: tab.controls, selected: model.selectedTerminal == tab.id, fullscreen: $fullscreen)
                        .opacity(model.selectedTerminal == tab.id ? 1 : 0)
                        .allowsHitTesting(model.selectedTerminal == tab.id)
                        .accessibilityHidden(model.selectedTerminal != tab.id)
                }
                if model.terminals.isEmpty { ZPage { ZEmpty(symbol: "terminal", title: L("No Open Tabs"), detail: L("Tap + to open a tab.")) } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(ZColor.canvas).foregroundStyle(ZColor.ink).navigationBarHidden(true)
        .toolbar(fullscreen ? .hidden : .visible, for: .tabBar)
        .onChange(of: model.terminals.count) { _, count in if count == 0 { fullscreen = false } }
        .alert(L("New tmux Session"), isPresented: $creating) {
            TextField(L("Session name"), text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(L("Cancel (alternate)"), role: .cancel) {}
            Button(L("Open")) { model.addTerminal(name: name.isEmpty ? "zvyaz_" + String(UUID().uuidString.prefix(8)).lowercased() : name) }
        } message: { Text(L("Use letters A–Z, digits, underscores and hyphens. Enter the previous name to resume a session.")) }
        .alert(L("Close Tab?"), isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button(L("Cancel (alternate)"), role: .cancel) { closing = nil }
            Button(L("Detach"), role: .destructive) { if let tab = closing { model.closeTerminal(tab) }; closing = nil }
        } message: { Text(L("Programs will keep running on the computer. Reopen a tab with the same name to resume.")) }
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
            HStack(spacing: 0) {
                Text(tab.state == "closed" ? L("Tab Disconnected") : (model.terminalReady(tab) ? model.displayName : model.statusLabel))
                    .font(.subheadline).foregroundStyle(ZColor.muted)
                Spacer(minLength: 4)
                Button { searching.toggle(); if !searching { query = ""; controls.search("") } } label: { Image(systemName: "magnifyingglass").dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 44, height: 44) }.accessibilityLabel(L("Search Terminal"))
                Button { settings = true } label: { Image(systemName: "textformat.size").dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 44, height: 44) }.accessibilityLabel(L("Terminal Settings"))
                Button { controls.dismissKeyboard(); fullscreen.toggle() } label: { Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 44, height: 44) }.accessibilityLabel(fullscreen ? L("Exit Full Screen") : L("Full Screen"))
            }.buttonStyle(.borderless).padding(.horizontal, 12).background(ZColor.surface)
            }
            if selected && searching {
                VStack(spacing: 8) {
                    HStack {
                        TextField(L("Search output history"), text: $query).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { controls.search(query) }.accessibilityIdentifier("terminal.search")
                        Button { controls.search(query, previous: true) } label: { Image(systemName: "chevron.up") }.accessibilityLabel(L("Previous Match"))
                        Button { controls.search(query) } label: { Image(systemName: "chevron.down") }.accessibilityLabel(L("Next Match"))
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
                        ZEmpty(symbol: "terminal", title: L("Terminal"), detail: L("Connect in Devices to run commands on the computer."))
                    }.accessibilityIdentifier("terminal.empty")
                }
                if selected && model.active && !model.terminalReady(tab) {
                    VStack(spacing: 8) {
                        if tab.state != "closed" { ProgressView().tint(ZColor.accent) }
                        Text(tab.state == "closed" ? L("Tab Disconnected") : model.statusLabel).font(.headline)
                        Text(tab.error ?? (tab.state == "closed" ? L("Open a tab with the same name.") : L("Input temporarily unavailable."))).font(.caption).multilineTextAlignment(.center)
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
                    Picker(L("Color Theme"), selection: $paletteName) { ForEach(TerminalPalette.allCases) { Text($0.title).tag($0.rawValue) } }
                    Stepper(L("Font Size: %@", "\(Int(fontSize))"), value: $fontSize, in: 10...28, step: 1)
                }.navigationTitle(L("Terminal")).toolbar { Button(L("Done")) { settings = false } }
            }.presentationDetents([.medium, .large])
        }
        .alert(L("Paste into Terminal?"), isPresented: Binding(get: { controls.pendingPaste != nil }, set: { if !$0 { controls.pendingPaste = nil } })) {
            Button(L("Cancel (alternate)"), role: .cancel) { controls.pendingPaste = nil }
            Button(L("Paste")) {
                if let paste = controls.pendingPaste,
                   let data = paste.data(connected: model.terminalReady(tab) && selected, epoch: tab.epoch,
                                         bracketed: controls.view?.getTerminal().bracketedPasteMode == true) { model.send(data, to: tab) }
                controls.pendingPaste = nil
            }
        } message: { Text(L("Text will be sent to the shell on the selected computer. Line breaks can execute commands. Review the clipboard before pasting.")) }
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
                PasteButton(payloadType: String.self) { values in if selected, model.terminalReady(tab), let first = values.first { controls.stagePaste(first, epoch: tab.epoch) } }.labelStyle(.iconOnly).accessibilityLabel(L("Paste from Clipboard"))
                Button { controls.view?.copy(nil) } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel(L("Copy Selection"))
                Button { controls.focus() } label: { Image(systemName: "keyboard") }.accessibilityLabel(L("Show Keyboard"))
                Button { controls.dismissKeyboard() } label: { Image(systemName: "keyboard.chevron.compact.down") }.accessibilityLabel(L("Hide Keyboard"))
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
        }.tint(value.wrappedValue ? ZColor.accent : .secondary).accessibilityValue(value.wrappedValue ? L("On") : L("Off"))
    }
}
