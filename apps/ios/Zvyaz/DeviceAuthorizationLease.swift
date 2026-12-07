import Foundation

/// One in-memory approval for one profile generation. Never persisted, never sliding.
/// ContinuousClock includes time spent asleep and does not follow wall-clock changes.
struct DeviceAuthorizationLease {
    static let lifetime: Duration = .seconds(30 * 60)
    private var scope: UUID?
    private var expiresAt: ContinuousClock.Instant?

    func allows(_ scope: UUID, at now: ContinuousClock.Instant = .now) -> Bool {
        guard self.scope == scope, let expiresAt else { return false }
        return now < expiresAt
    }

    mutating func approve(_ scope: UUID, at now: ContinuousClock.Instant = .now) {
        self.scope = scope
        expiresAt = now.advanced(by: Self.lifetime)
    }

    mutating func invalidate() {
        scope = nil
        expiresAt = nil
    }
}
