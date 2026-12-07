import Foundation
@main struct HTTPCheck {
    static func main() async throws {
        let port=UInt16(CommandLine.arguments[1])!
        let expected=Int(CommandLine.arguments[2])!
        let result=try await HTTPDiagnostic.check(localPort:port)
        precondition(result.status==expected)
        precondition(result.milliseconds>=0)
        do { _ = try await HTTPDiagnostic.check(localPort:0); fatalError("zero port accepted") } catch {}
        print("HTTP headers status \(expected), bounded HEAD and invalid port passed")
    }
}
