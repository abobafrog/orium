import SwiftUI
import SwiftTerm

struct TerminalPane: UIViewRepresentable {
    @ObservedObject var model: ConnectionModel
    @ObservedObject var controls: TerminalControls
    @ObservedObject var tab: TerminalSession
    let selected: Bool
    let fontSize: Double
    let palette: TerminalPalette
    @Environment(\.dynamicTypeSize) private var typeSize
    func makeCoordinator() -> Coordinator { Self.coordinator(model:model,tab:tab) }
    static func coordinator(model:ConnectionModel,tab:TerminalSession)->Coordinator {
        if let coordinator = tab.rendererCoordinator { return coordinator }
        let coordinator = Coordinator(model: model, controls: tab.controls, tab: tab)
        tab.rendererCoordinator = coordinator
        return coordinator
    }
    func makeUIView(context: Context) -> TerminalView { Self.prepareRenderer(model:model,tab:tab,fontSize:fontSize) }
    @discardableResult static func prepareRenderer(model:ConnectionModel,tab:TerminalSession,fontSize:Double=14)->GuardedTerminalView {
        if let renderer = tab.renderer { return renderer }
        let controls=tab.controls
        let coordinator=Self.coordinator(model:model,tab:tab)
        var options = TerminalOptions.default
        options.scrollback = 1000
        let terminal = GuardedTerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular), options: options)
        terminal.inputAccessoryView = nil
        terminal.onPaste = { [weak controls, weak model, weak tab] text in
            guard let model, let tab, model.terminalReady(tab), model.selectedTerminal == tab.id else { return }; controls?.stagePaste(text, epoch: tab.epoch) }
        terminal.accessibilityLabel = L("Terminal %@", "\(tab.definition.name)")
        controls.view = terminal
        terminal.terminalDelegate = coordinator
        terminal.onReply = { [weak model, weak tab] data in
            guard let model, let tab else {return}; model.sendTerminalReply(data, to: tab)
        }
        coordinator.outputOwner = tab.install { [weak terminal, weak tab, weak coordinator] data, replay in
            guard let terminal, let tab, let coordinator else {return}
            terminal.replaying = replay
            defer {terminal.replaying = false}
            if coordinator.renderedEpoch != tab.epoch {
                coordinator.renderedEpoch = tab.epoch
                terminal.getTerminal().resetToInitialState()
            }
            terminal.feed(byteArray: Array(data)[...])
        }
        tab.renderer = terminal
        return terminal
    }
    func updateUIView(_ uiView: TerminalView, context: Context) {
        uiView.isUserInteractionEnabled = model.terminalReady(tab) && selected
        uiView.accessibilityElementsHidden = !selected
        uiView.isHidden = !selected
        if !selected && uiView.isFirstResponder { _ = uiView.resignFirstResponder() }
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: UIFont.monospacedSystemFont(ofSize: CGFloat(min(28, max(10, fontSize))), weight: .regular), maximumPointSize: 34)
        if uiView.font != font { uiView.font = font }
        if uiView.nativeForegroundColor != palette.foreground { uiView.nativeForegroundColor = palette.foreground }
        if uiView.nativeBackgroundColor != palette.background { uiView.nativeBackgroundColor = palette.background }
        uiView.caretColor = palette.cursor
        uiView.controlModifier = controls.control
        uiView.metaModifier = controls.alternate
        if context.coordinator.palette != palette {
            context.coordinator.palette = palette
            uiView.installColors(palette.ansi)
        }
    }
    static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        // A tab switch only hides the renderer. Closing a PTY releases its
        // TerminalSession and invalidates the renderer's display link there.
        _ = uiView.resignFirstResponder()
    }
    // SwiftTerm 1.19 delegates predate actor annotations; callbacks are invoked
    // by the UIKit view on the main thread. Xcode uses Swift 5 language mode.
    final class Coordinator: NSObject, TerminalViewDelegate {
        weak var model: ConnectionModel?
        weak var controls: TerminalControls?
        weak var tab: TerminalSession?
        var outputOwner: UUID?
        var renderedEpoch: UInt64?
        var palette: TerminalPalette?
        init(model: ConnectionModel, controls: TerminalControls, tab: TerminalSession) { self.model = model; self.controls = controls; self.tab = tab }
        func send(source: TerminalView, data: ArraySlice<UInt8>) { MainActor.assumeIsolated { [model, controls, tab] in guard let model, let controls, let tab else {return}; model.send(Data(data), to: tab); if controls.control != source.controlModifier { controls.control = source.controlModifier }; if controls.alternate != source.metaModifier { controls.alternate = source.metaModifier } } }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { MainActor.assumeIsolated { [model, tab] in guard let model, let tab else {return}; model.resize(tab, cols: newCols, rows: newRows) } }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

// Native user paste is intercepted for confirmation; OSC clipboard requests
// remain denied by the delegate. No clipboard access during background polling.
final class GuardedTerminalView: TerminalView {
    var replaying = false
    var onReply: ((Data) -> Void)?
    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes=Data(data)
        guard TerminalReplyPolicy.permits(bytes,replay:replaying) else {return}
        onReply?(bytes)
    }
    var onPaste: ((String) -> Void)?
    override func paste(_ sender: Any?) {
        if let text = UIPasteboard.general.string { onPaste?(text) }
    }
}
