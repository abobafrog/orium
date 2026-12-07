import Foundation

/// Session intent survives background/network transitions, never a manual stop
/// or a rejected device authentication. Contains no credentials or OS settings.
struct ForegroundResumePolicy {
    enum Action: Equatable { case none, resumeAuthentication, notifyCore(Bool) }
    private(set) var foreground = false
    private(set) var networkAvailable = true
    private(set) var wantsConnection = false

    mutating func requestConnection() { wantsConnection = true }
    mutating func stop() { wantsConnection = false }
    mutating func foregroundChanged(_ value: Bool, active: Bool, starting: Bool) -> Action {
        foreground = value
        return resumeAction(active: active, starting: starting)
    }
    mutating func pathChanged(available: Bool, changed: Bool, active: Bool, starting: Bool) -> Action {
        networkAvailable = available
        guard foreground, wantsConnection else { return .none }
        if active, changed || !available { return .notifyCore(available) }
        return resumeAction(active: active, starting: starting)
    }
    func resumeAction(active: Bool, starting: Bool) -> Action {
        foreground && networkAvailable && wantsConnection && !active && !starting ? .resumeAuthentication : .none
    }
}
