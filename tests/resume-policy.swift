import Foundation

@main
struct ResumePolicyCheck {
    static func main() {
        var state = ForegroundResumePolicy()
        precondition(state.foregroundChanged(true, active: false, starting: false) == .none)
        state.requestConnection()
        precondition(state.foregroundChanged(false, active: true, starting: false) == .none)
        // Settings/background must preserve intent but never authenticate there.
        precondition(state.pathChanged(available: false, changed: true, active: false, starting: false) == .none)
        precondition(state.foregroundChanged(true, active: false, starting: false) == .none)
        precondition(state.pathChanged(available: true, changed: true, active: false, starting: false) == .resumeAuthentication)
        // A live authorized session wakes Rust; it does not start a second auth flow.
        precondition(state.pathChanged(available: true, changed: true, active: true, starting: false) == .notifyCore(true))
        precondition(state.foregroundChanged(true, active: false, starting: true) == .none)
        state.stop() // Manual stop or rejected Face ID.
        precondition(state.pathChanged(available: true, changed: true, active: false, starting: false) == .none)
        precondition(state.foregroundChanged(true, active: false, starting: false) == .none)
        state.requestConnection()
        precondition(state.resumeAction(active: false, starting: false) == .resumeAuthentication)
        print("Foreground/network resume preserves intent; background, duplicate auth and manual/rejected resume blocked")
    }
}
