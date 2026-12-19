import Foundation

struct HTTPDiagnosticResult {
    let status: Int
    let milliseconds: Int
    var advice: String {
        switch status {
        case 200...299: L("The HTTP server responded successfully. Individual pages and features weren’t tested.")
        case 300...399: L("The server returned a redirect. Diagnostics won’t follow redirects outside the tunnel.")
        case 401,403: L("The server requires authentication or denied access. The HTTP response reached you through SSH.")
        case 405,501: L("The server doesn’t support HEAD. Open the project in a browser to check the page.")
        case 400...499: L("The HTTP server rejected the request. Check the app configuration.")
        case 500...599: L("The HTTP server returned an error. Check the project logs on the computer.")
        default: L("Received a nonstandard HTTP status.")
        }
    }
}
private final class DiagnosticRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
enum HTTPDiagnostic {
    static func check(localPort: UInt16) async throws -> HTTPDiagnosticResult {
        guard localPort != 0, let url = URL(string: "http://127.0.0.1:\(localPort)/") else { throw URLError(.badURL) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 6; configuration.timeoutIntervalForResource = 6
        let session = URLSession(configuration: configuration, delegate: DiagnosticRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 6)
        request.httpMethod = "HEAD"
        let started = ContinuousClock.now
        let (_, response) = try await session.bytes(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let seconds = started.duration(to: .now).components
        return HTTPDiagnosticResult(status: http.statusCode, milliseconds: Int(seconds.seconds * 1000 + seconds.attoseconds / 1_000_000_000_000_000))
    }
}
