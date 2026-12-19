import ActivityKit
import Foundation

// Shared with the extension. Never include routing credentials, commands or keys.
struct ConnectionActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var name: String
        var phase: String
        var confirmedAt: Date
        var cpuPercent:Double?=nil
        var metricAt:Date?=nil
        var metricLabel:String? {
            guard live,let cpuPercent,metricAt != nil,cpuPercent.isFinite,(0...100).contains(cpuPercent) else{return nil}
            return String(format:"CPU %.0f%%",cpuPercent)
        }
        var label: String {
            switch phase {
            case "connected": L("Connection verified")
            case "reconnecting", "connecting", "waiting_network": L("Reconnecting")
            case "paused": L("Open ORIUM to connect")
            default: L("Connection ended")
            }
        }
        var live: Bool {phase == "connected"}
    }
    let deviceID: UUID
}
