import Foundation

struct HTTPDiagnosticResult {
    let status: Int
    let milliseconds: Int
    var advice: String {
        switch status {
        case 200...299: "HTTP-сервер ответил успешно. Это не проверка всех страниц и функций проекта."
        case 300...399: "Сервер перенаправляет запрос. Диагностика не следует перенаправлениям за пределы туннеля."
        case 401,403: "Сервер требует авторизацию или запрещает доступ. SSH-туннель доставил HTTP-ответ."
        case 405,501: "Сервер не поддерживает HEAD. Откройте проект в браузере для проверки страницы."
        case 400...499: "HTTP-сервер доступен, но отклонил запрос. Проверьте конфигурацию приложения."
        case 500...599: "HTTP-сервер ответил ошибкой. Проверьте журналы проекта на компьютере."
        default: "Получен HTTP-ответ с нестандартным статусом."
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
