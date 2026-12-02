import Foundation

/// Serves canned HTTP responses to a URLSession. Each session gets its own handler (keyed by a header), so
/// tests can run in parallel.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data

        var path: String { url.path }
        func query(_ name: String) -> [String] {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == name }.compactMap(\.value) ?? []
        }
        var form: [String: String] {
            Dictionary(uniqueKeysWithValues: String(decoding: body, as: UTF8.self).split(separator: "&").map {
                let parts = $0.split(separator: "=", maxSplits: 1).map(String.init)
                return (parts[0], parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : "")
            })
        }
    }

    enum Reply: Sendable {
        case http(status: Int, json: String, headers: [String: String] = [:])
        case failure(URLError.Code)

        static func ok(_ json: String) -> Reply { .http(status: 200, json: json) }
    }

    typealias Handler = @Sendable (Request) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var logs: [String: [Request]] = [:]
    static let headerName = "X-Stub-Session"

    /// A session whose requests are answered by `handler`.
    static func session(_ handler: @escaping Handler) -> (URLSession, id: String) {
        let id = UUID().uuidString
        lock.withLock { handlers[id] = handler; logs[id] = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpAdditionalHeaders = [headerName: id]
        return (URLSession(configuration: configuration), id)
    }

    static func requests(_ id: String) -> [Request] {
        lock.withLock { logs[id] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.headerName) ?? ""
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        let captured = Request(url: request.url!, method: request.httpMethod ?? "GET",
                               headers: request.allHTTPHeaderFields ?? [:], body: body)
        let handler = Self.lock.withLock { () -> Handler? in
            Self.logs[id, default: []].append(captured)
            return Self.handlers[id]
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        switch handler(captured) {
        case .http(let status, let json, let headers):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: headers.merging(["Content-Type": "application/json"]) { a, _ in a })!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}
