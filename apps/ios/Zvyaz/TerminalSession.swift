import Foundation
import Combine

@MainActor
final class TerminalSession: ObservableObject, Identifiable {
    @Published var definition: TerminalDefinition
    @Published var state = "connecting"
    @Published var epoch: UInt64 = 0
    @Published var error: String?
    let controls = TerminalControls()
    // The emulator belongs to the PTY, not to the currently visible SwiftUI tab.
    // Its bounded scrollback keeps consuming output while Tools is visible.
    var renderer: GuardedTerminalView?
    var rendererCoordinator: TerminalPane.Coordinator?
    deinit {
        MainActor.assumeIsolated { renderer?.updateUiClosed() }
    }
    nonisolated let id: UInt8
    nonisolated let instance = UUID()
    private var output: ((Data, Bool) -> Void)?
    private var owner: UUID?
    private var pending = Data()
    init(_ definition: TerminalDefinition) { self.definition = definition; self.id = definition.id }
    func receive(_ data: Data) -> Bool {
        if let output { output(data, false); return true }
        guard pending.count + data.count <= 128 * 1024 else { return false }
        pending.append(data); return true
    }
    func install(_ callback: @escaping (Data, Bool) -> Void) -> UUID {
        let token = UUID(); owner = token; output = callback
        if !pending.isEmpty { callback(pending, true); pending.removeAll(keepingCapacity: false) }
        return token
    }
    func uninstall(_ token: UUID) { if owner == token { output = nil; owner = nil } }
    func reset() {
        epoch = 0; state = "connecting"; error = nil
        pending.removeAll(keepingCapacity: false)
        controls.pendingPaste = nil; controls.resetModifiers()
    }
}
