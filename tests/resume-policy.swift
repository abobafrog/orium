import Foundation

@main
struct ResumePolicyCheck {
    static func main() {
        let wifi = SessionPath(available: true, wifi: true, cellular: false, wired: false)
        let lte = SessionPath(available: true, wifi: false, cellular: true, wired: false)
        let offline = SessionPath(available: false, wifi: false, cellular: false, wired: false)
        precondition(!wifi.requiresNotification(after: nil))
        for _ in 0..<1000 { precondition(!wifi.requiresNotification(after: wifi)) }
        precondition(lte.requiresNotification(after: wifi))
        precondition(wifi.requiresNotification(after: lte))
        precondition(offline.requiresNotification(after: lte))
        precondition(!offline.requiresNotification(after: offline))
        precondition(wifi.requiresNotification(after: offline))
        var state = ForegroundResumePolicy()
        precondition(state.foregroundChanged(true, active: false, starting: false) == .none)
        state.requestConnection()
        precondition(state.foregroundChanged(false, active: true, starting: false) == .none)
        precondition(state.canKeepSession(active: true, approved: true))
        precondition(!state.canKeepSession(active: true, approved: false))
        precondition(!state.canKeepSession(active: false, approved: true))
        for _ in 0..<100 {
            precondition(state.foregroundChanged(true, active: true, starting: false) == .none)
            precondition(state.monitorMode("live") == "live")
            precondition(state.foregroundChanged(false, active: true, starting: false) == .none)
            precondition(state.monitorMode("live") == "emergency")
            precondition(state.monitorMode(nil) == nil)
            precondition(state.canKeepSession(active: true, approved: true))
        }
        // Settings/background must preserve intent but never authenticate there.
        precondition(state.pathChanged(available: false, changed: true, active: false, starting: false) == .none)
        precondition(state.foregroundChanged(true, active: false, starting: false) == .none)
        precondition(state.pathChanged(available: true, changed: true, active: false, starting: false) == .resumeAuthentication)
        // A live authorized session wakes Rust; it does not start a second auth flow.
        precondition(state.pathChanged(available: true, changed: true, active: true, starting: false) == .notifyCore(true))
        precondition(state.foregroundChanged(true, active: false, starting: true) == .none)
        state.stop() // Manual stop or rejected Face ID.
        precondition(!state.canKeepSession(active: true, approved: true))
        precondition(state.pathChanged(available: true, changed: true, active: false, starting: false) == .none)
        precondition(state.foregroundChanged(true, active: false, starting: false) == .none)
        state.requestConnection()
        precondition(state.resumeAction(active: false, starting: false) == .resumeAuthentication)
        print("Foreground/network resume preserves intent; background, duplicate auth and manual/rejected resume blocked")
    }
}
