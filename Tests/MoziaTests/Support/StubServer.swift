import Foundation
import XCTest
@testable import Mozia

/// A request as it left the SDK: method, URL (byte-exact), headers and body.
struct CapturedRequest: Sendable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data

    /// The query string exactly as sent (still percent-encoded).
    var rawQuery: String? { URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery }
    var path: String { URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "" }
    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    var json: JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: body) }
}

struct StubResponse: Sendable {
    var status: Int = 200
    var headers: [String: String] = ["Content-Type": "application/json"]
    var body: Data = Data("{}".utf8)
    /// Never answer (for cancellation tests).
    var hang = false

    static func json(_ status: Int, _ text: String, headers: [String: String] = [:]) -> StubResponse {
        StubResponse(status: status, headers: ["Content-Type": "application/json"].merging(headers) { $1 }, body: Data(text.utf8))
    }
}

typealias StubHandler = @Sendable (CapturedRequest) -> StubResponse

/// An in-process HTTP server for one test: a unique host routed through `StubURLProtocol`.
final class StubServer: @unchecked Sendable {
    let host = "stub-\(UUID().uuidString.lowercased()).test"
    var baseURL: String { "https://\(host)" }
    private let lock = NSLock()
    private var _requests: [CapturedRequest] = []
    private var _stopped = 0
    private var handler: StubHandler

    init(handler: @escaping StubHandler = { _ in StubResponse() }) {
        self.handler = handler
        StubURLProtocol.register(self)
    }

    deinit { StubURLProtocol.unregister(host) }

    var requests: [CapturedRequest] { lock.sync { _requests } }
    var stoppedCount: Int { lock.sync { _stopped } }
    func setHandler(_ h: @escaping StubHandler) { lock.sync { handler = h } }

    func respond(_ request: CapturedRequest) -> StubResponse {
        lock.sync {
            _requests.append(request)
            return handler
        }(request)
    }

    func noteStopped() { lock.sync { _stopped += 1 } }

    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }()

    func config(sessionToken: String? = nil, appKey: String = "mz_client_test", realtime: RealtimeOptions? = nil) -> MoziaConfig {
        MoziaConfig(serverURL: baseURL, appKey: appKey, sessionToken: sessionToken, realtime: realtime, session: session)
    }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: StubServer] = [:]

    static func register(_ server: StubServer) { lock.sync { servers[server.host] = server } }
    static func unregister(_ host: String) { lock.sync { _ = servers.removeValue(forKey: host) } }
    static func server(for host: String?) -> StubServer? { lock.sync { host.flatMap { servers[$0] } } }

    override class func canInit(with request: URLRequest) -> Bool { server(for: request.url?.host) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let server = Self.server(for: request.url?.host), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let captured = CapturedRequest(
            method: request.httpMethod ?? "GET",
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Self.read(request.httpBodyStream)
        )
        let response = server.respond(captured)
        if response.hang { return }
        let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.server(for: request.url?.host)?.noteStopped()
    }

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

extension NSLock {
    func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}

/// Asserts an async call throws a MoziaError and returns it.
func assertMoziaError<T>(_ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async -> MoziaError? {
    do {
        _ = try await body()
        XCTFail("expected a MoziaError, got success", file: file, line: line)
    } catch let error as MoziaError {
        return error
    } catch {
        XCTFail("expected a MoziaError, got \(error)", file: file, line: line)
    }
    return nil
}
