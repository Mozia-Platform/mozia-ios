import Foundation
import XCTest
@testable import Mozia

/// Settings for the live suite, from the environment. Every live test is skipped unless
/// `MOZIA_LIVE_URL` is set. Run against a DISPOSABLE Mozia Core (1.0 or 1.1) only: the suite
/// registers a dashboard developer (needs `MOZIA_REGISTRATION_ENABLED=true`), creates two
/// apps, collections and app users.
///
///   MOZIA_LIVE_URL            e.g. http://127.0.0.1:18143
///   MOZIA_LIVE_REVERB_KEY     REVERB_APP_KEY of that server
///   MOZIA_LIVE_REVERB_PORT    Reverb port
///   MOZIA_LIVE_REVERB_HOST    optional, defaults to the host of MOZIA_LIVE_URL
///   MOZIA_LIVE_REVERB_TLS     optional, "1" for wss
///   MOZIA_LIVE_REVERB_STOP / MOZIA_LIVE_REVERB_START   shell commands (macOS only) for the
///                             reconnect test; it is skipped without them
///   MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE=1   the server runs with no broadcast transport;
///                             only the 503 REALTIME_UNAVAILABLE test runs
///
/// In the iOS Simulator pass them as TEST_RUNNER_MOZIA_LIVE_URL etc. to xcodebuild.
enum LiveEnv {
    static let env = ProcessInfo.processInfo.environment
    static var baseURL: String? { env["MOZIA_LIVE_URL"].flatMap { $0.isEmpty ? nil : $0 } }
    static var expectRealtimeUnavailable: Bool { env["MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE"] == "1" }

    static func requireBase() throws -> String {
        guard let base = baseURL else { throw XCTSkip("MOZIA_LIVE_URL is not set") }
        return base
    }

    static func realtime() throws -> RealtimeOptions {
        let base = try requireBase()
        guard let key = env["MOZIA_LIVE_REVERB_KEY"], let portText = env["MOZIA_LIVE_REVERB_PORT"], let port = Int(portText) else {
            throw XCTSkip("MOZIA_LIVE_REVERB_KEY / MOZIA_LIVE_REVERB_PORT are not set")
        }
        let host = env["MOZIA_LIVE_REVERB_HOST"] ?? URL(string: base)?.host ?? "127.0.0.1"
        return RealtimeOptions(key: key, host: host, port: port, tls: env["MOZIA_LIVE_REVERB_TLS"] == "1")
    }

    static func unique(_ prefix: String) -> String {
        "\(prefix)\(Int(Date().timeIntervalSince1970 * 1000))\(UInt32.random(in: 0...0xffff))"
    }
}

/// Throwaway developer, apps, client keys and collections, created over Core's real HTTP
/// API the way the dashboard does (Sanctum cookie session + XSRF token). The keys never
/// leave the process.
struct ProvisionedApp: Sendable {
    let appId: Int
    let clientKey: String
    let collections: [String: Int]
}

final class Provisioner: @unchecked Sendable {
    let base: String
    private let session: URLSession
    private var cookies: [String: String] = [:]

    init(base: String) {
        self.base = base
        let configuration = URLSessionConfiguration.ephemeral
        // Cookies are kept by hand (as the JS harness does), so the session and XSRF
        // cookies are exactly the ones Core set last.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: configuration)
    }

    private var cookieHeader: String { cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") }

    private func absorb(_ response: HTTPURLResponse) {
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { out, pair in
            if let k = pair.key as? String, let v = pair.value as? String { out[k] = v }
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: URL(string: base)!) {
            cookies[cookie.name] = cookie.value
        }
    }

    private func xsrf() -> String {
        cookies["XSRF-TOKEN"]?.removingPercentEncoding ?? ""
    }

    @discardableResult
    private func web(_ method: String, _ path: String, _ body: JSONValue? = nil, accept: String = "application/json") async throws -> (Int, JSONValue?) {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(xsrf(), forHTTPHeaderField: "X-XSRF-TOKEN")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        if let http { absorb(http) }
        return (http?.statusCode ?? 0, try? JSONDecoder().decode(JSONValue.self, from: data))
    }

    func registerDeveloper() async throws {
        _ = try await web("GET", "/login", accept: "text/html")
        let email = LiveEnv.unique("live-ios-dev") + "@example.com"
        let (status, _) = try await web("POST", "/register", [
            "name": "Live iOS Dev", "email": .string(email),
            "password": "Password123!", "password_confirmation": "Password123!",
        ])
        guard [200, 201, 204, 302].contains(status) else {
            throw ProvisionError("dashboard registration refused (\(status)); is MOZIA_REGISTRATION_ENABLED=true?")
        }
    }

    func createApp(collections: [String: JSONValue]) async throws -> ProvisionedApp {
        let (appStatus, app) = try await web("POST", "/api/apps", ["name": .string(LiveEnv.unique("Live iOS App "))])
        guard let appId = app?["data"]?["id"]?.intValue ?? app?["id"]?.intValue else {
            throw ProvisionError("create app -> \(appStatus) \(String(describing: app))")
        }
        let (_, key) = try await web("POST", "/api/apps/\(appId)/keys", ["key_type": "client_key"])
        guard let clientKey = key?["data"]?["raw_key"]?.stringValue ?? key?["raw_key"]?.stringValue else {
            throw ProvisionError("client key not minted")
        }
        var ids: [String: Int] = [:]
        for (name, body) in collections.sorted(by: { $0.key < $1.key }) {
            guard case .object(var fields) = body else { continue }
            fields["name"] = .string(name)
            let (status, res) = try await web("POST", "/api/apps/\(appId)/collections", .object(fields))
            guard let id = res?["data"]?["id"]?.intValue ?? res?["id"]?.intValue else {
                throw ProvisionError("collection \(name) -> \(status) \(String(describing: res))")
            }
            ids[name] = id
        }
        return ProvisionedApp(appId: appId, clientKey: clientKey, collections: ids)
    }
}

struct ProvisionError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

struct LiveUser: Sendable {
    let id: Int
    let email: String
    let client: Mozia
}

/// The shared world for one live run: provisioned once, used by every test.
actor LiveWorld {
    static let shared = LiveWorld()

    struct World: Sendable {
        let base: String
        let app: ProvisionedApp
        let other: ProvisionedApp
        let anon: Mozia
        let owner: LiveUser
        let peer: LiveUser
        let outsider: LiveUser
    }

    private var world: World?

    func get() async throws -> World {
        if let world { return world }
        let base = try LiveEnv.requireBase()
        let provisioner = Provisioner(base: base)
        try await provisioner.registerDeveloper()
        let crud: JSONValue = ["create": true, "read": true, "update": true, "delete": true]
        let app = try await provisioner.createApp(collections: [
            "notes": ["app_user_permissions": crud],
            "strict": ["app_user_permissions": crud,
                       "schema": ["fields": [["name": "title", "type": "string", "required": true]]]],
            "sealed": ["app_user_permissions": ["create": true]],
        ])
        let other = try await provisioner.createApp(collections: ["notes": ["app_user_permissions": crud]])
        let realtime = try? LiveEnv.realtime()
        let anon = Mozia(config: MoziaConfig(serverURL: base, appKey: app.clientKey, realtime: realtime))
        let otherAnon = Mozia(config: MoziaConfig(serverURL: base, appKey: other.clientKey, realtime: realtime))
        let owner = try await Self.signUp(anon, app: app.appId, name: "Owner")
        let peer = try await Self.signUp(anon, app: app.appId, name: "Peer")
        let outsider = try await Self.signUp(otherAnon, app: other.appId, name: "Outsider")
        let built = World(base: base, app: app, other: other, anon: anon, owner: owner, peer: peer, outsider: outsider)
        world = built
        return built
    }

    /// Signs up an app user; waits out Core's signup throttle (10/min per IP) once.
    static func signUp(_ anon: Mozia, app: Int, name: String) async throws -> LiveUser {
        let email = LiveEnv.unique(name.lowercased()) + "@example.com"
        let params = SignupParams(name: name, email: email, password: "Password123!", passwordConfirmation: "Password123!",
                                  deviceInfo: DeviceInfo(deviceName: "Live test", os: "iOS SDK", browser: nil))
        do {
            let res = try await anon.auth.signup(appId: app.asAppId, params: params)
            return LiveUser(id: res.data.user.id, email: email, client: anon.withSession(res.data.sessionToken))
        } catch let error as MoziaError where error.code == "RATE_LIMIT" {
            try await Task.sleep(nanoseconds: UInt64((error.retryAfter ?? 60) + 1) * 1_000_000_000)
            let res = try await anon.auth.signup(appId: app.asAppId, params: params)
            return LiveUser(id: res.data.user.id, email: email, client: anon.withSession(res.data.sessionToken))
        }
    }
}

/// Collects realtime callbacks for assertions.
final class LiveRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [(String, MoziaRecord)] = []
    private var _errors: [MoziaError] = []
    private var _ready = 0

    var events: [(String, MoziaRecord)] { lock.lock(); defer { lock.unlock() }; return _events }
    var errors: [MoziaError] { lock.lock(); defer { lock.unlock() }; return _errors }
    var ready: Int { lock.lock(); defer { lock.unlock() }; return _ready }

    private func add(_ kind: String, _ r: MoziaRecord) { lock.lock(); _events.append((kind, r)); lock.unlock() }
    private func addError(_ e: MoziaError) { lock.lock(); _errors.append(e); lock.unlock() }
    private func addReady() { lock.lock(); _ready += 1; lock.unlock() }

    var callbacks: LiveQueryCallbacks {
        LiveQueryCallbacks(
            onEnter: { self.add("enter", $0) },
            onUpdate: { self.add("update", $0) },
            onLeave: { self.add("leave", $0) },
            onError: { self.addError($0) },
            onReady: { self.addReady() })
    }

    /// Waits for a condition and fails the test if it does not hold in time.
    func expect(_ seconds: Double, _ message: String, file: StaticString = #filePath, line: UInt = #line,
                _ condition: () -> Bool) async throws {
        if try await !waitFor(seconds, condition) {
            XCTFail("timed out after \(seconds) s: \(message)", file: file, line: line)
        }
    }

    func waitFor(_ seconds: Double = 20, _ condition: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return false }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }
}

func expectError<T>(_ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async -> MoziaError? {
    do {
        _ = try await body()
        XCTFail("expected a MoziaError", file: file, line: line)
    } catch let e as MoziaError {
        return e
    } catch {
        XCTFail("expected a MoziaError, got \(error)", file: file, line: line)
    }
    return nil
}

#if os(macOS)
/// Runs one of the instance's REVERB_STOP / REVERB_START commands.
func runShell(_ command: String) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = ["-c", command]
    try p.run()
    p.waitUntilExit()
}
#endif
