import Foundation

@main
struct MonitorQueryChecks {
    static func main() async throws {
        let output = try await monitorQuery(binary: URL(fileURLWithPath: "/bin/echo"), arguments: ["native-result"])
        precondition(String(decoding: output, as: UTF8.self) == "native-result\n")
        do {
            _ = try await monitorQuery(binary: URL(fileURLWithPath: "/usr/bin/yes"), arguments: [], limit: 1024)
            fatalError("unbounded output accepted")
        } catch { }
        let start = ContinuousClock.now
        let task = Task { try await monitorQuery(binary: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"]) }
        try await Task.sleep(for: .milliseconds(150)); task.cancel()
        do { _ = try await task.value; fatalError("cancelled blocked query completed successfully") }
        catch is CancellationError { }
        precondition(start.duration(to: .now) < .seconds(2), "cancel did not interrupt blocked read")
        print("Collector output bound and cancellation of blocked read passed")
    }
}
