import Foundation

struct AutoConnectionPolicy {
    private var loaded = false
    mutating func startup(enabled: Bool, paused: Bool, configured: Bool) -> Bool {
        guard !loaded else { return false }
        loaded = true
        return enabled && !paused && configured
    }
}
