import Foundation

/// API error with status code and optional validation errors.
///
/// Built from Core's envelope `{success:false, message, code, errors?}`. `status` is the HTTP
/// status, or `0` for an error raised on the device before or instead of a response (an
/// invalid argument, an unsupported client feature, a network failure). A missing or
/// `null` message, a non-JSON body or an unexpected `errors` shape never fails the mapping.
public struct MoziaError: Error, Sendable {
    public let message: String
    public let status: Int
    public let code: String?
    public let errors: [String: [String]]?
    /// Seconds to wait before retrying, from a `Retry-After` header (429 responses).
    public let retryAfter: Int?

    public init(message: String, status: Int, code: String? = nil, errors: [String: [String]]? = nil, retryAfter: Int? = nil) {
        self.message = message
        self.status = status
        self.code = code
        self.errors = errors
        self.retryAfter = retryAfter
    }

    /// Codes the SDK itself assigns. Server codes (`VALIDATION_ERROR`, `FORBIDDEN`, ...)
    /// arrive unchanged in ``MoziaError/code``.
    public enum Code {
        /// A feature that needs a server key and is refused on the device (no request sent).
        public static let clientUnsupported = "CLIENT_UNSUPPORTED"
        /// An argument the server cannot accept, such as a non-numeric app id (no request sent).
        public static let invalidArgument = "INVALID_ARGUMENT"
        /// A payload value that JSON cannot carry (no request sent).
        public static let invalidJSONValue = "INVALID_JSON_VALUE"
        /// An upload larger than the server's 50 MiB limit (no request sent).
        public static let payloadTooLarge = "PAYLOAD_TOO_LARGE"
        /// The request never produced an HTTP response (offline, DNS, TLS, refused).
        public static let networkError = "NETWORK_ERROR"
        /// A success response whose body is not what the endpoint documents.
        public static let invalidResponse = "INVALID_RESPONSE"
        /// Realtime was used without an explicit reverb key, host, port and TLS flag.
        public static let realtimeNotConfigured = "REALTIME_NOT_CONFIGURED"
        /// Core has no broadcast transport configured (HTTP 503 from Core).
        public static let realtimeUnavailable = "REALTIME_UNAVAILABLE"
        /// The WebSocket server cannot be reached or dropped the connection.
        public static let realtimeTransportUnavailable = "REALTIME_TRANSPORT_UNAVAILABLE"
        /// The WebSocket server sent something outside the Pusher protocol, or a `pusher:error`.
        public static let realtimeProtocolError = "REALTIME_PROTOCOL_ERROR"
    }

    /// The code Core assigns to a status when it builds the error itself. Used only when
    /// the body carries no `code`, typically a 413 or 429 answered by a proxy in front of
    /// Core whose body is HTML.
    static let statusCodes: [Int: String] = [
        400: "BAD_REQUEST",
        401: "UNAUTHENTICATED",
        403: "FORBIDDEN",
        404: "NOT_FOUND",
        409: "CONFLICT",
        413: "PAYLOAD_TOO_LARGE",
        422: "VALIDATION_ERROR",
        429: "RATE_LIMIT",
        500: "SERVER_ERROR",
        503: "SERVICE_UNAVAILABLE",
    ]

    /// Maps a non-2xx response.
    static func from(response: HTTPURLResponse, body: Data) -> MoziaError {
        let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: body)
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return MoziaError(
            message: envelope?.message ?? "Request failed: \(response.statusCode)",
            status: response.statusCode,
            // Only a non-empty string is a code (SDK response contract §6.1); otherwise the
            // status decides, so `"code": ""` on a 409 still reads as CONFLICT.
            code: envelope?.code.flatMap { $0.isEmpty ? nil : $0 } ?? statusCodes[response.statusCode],
            errors: envelope?.errors,
            retryAfter: retryAfter
        )
    }

    static func clientUnsupported(_ feature: String) -> MoziaError {
        MoziaError(
            message: "\(feature) requires a server key and is not available to client SDKs.",
            status: 0,
            code: Code.clientUnsupported
        )
    }

    /// A call refused on the device because no app-user session is configured. No request is
    /// sent; `status` is `0` and `code` is `UNAUTHENTICATED` (the same code Core assigns a 401,
    /// so a caller can branch on the code without caring whether the session was missing or
    /// rejected).
    static func unauthenticated(_ message: String) -> MoziaError {
        MoziaError(message: message, status: 0, code: statusCodes[401])
    }

    /// An argument the SDK rejects before sending anything (an empty push token, nothing to
    /// update). `status` is `0` and `code` is `INVALID_ARGUMENT`.
    static func invalidArgument(_ message: String) -> MoziaError {
        MoziaError(message: message, status: 0, code: Code.invalidArgument)
    }
}

extension MoziaError: LocalizedError {
    public var errorDescription: String? { message }
}

/// Core's error envelope, decoded field by field so one unexpected field cannot hide the
/// others (an `errors` map of a different shape must not lose the message and code).
private struct ErrorEnvelope: Decodable {
    let message: String?
    let code: String?
    let errors: [String: [String]]?

    enum CodingKeys: String, CodingKey { case message, code, errors }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? nil
        code = (try? c.decodeIfPresent(String.self, forKey: .code)) ?? nil
        errors = (try? c.decodeIfPresent([String: [String]].self, forKey: .errors)) ?? nil
    }
}

/// Explicit WebSocket (Laravel Reverb, Pusher protocol 7) settings for realtime.
///
/// There are no defaults: take every value from the server operator (`REVERB_APP_KEY`,
/// the public Reverb host and port, and whether it is served over TLS).
public struct RealtimeOptions: Sendable, Equatable {
    /// Reverb application key (`REVERB_APP_KEY`). Public: it is not a secret.
    public var key: String
    /// Host the WebSocket server is reachable at, e.g. `ws.example.com`.
    public var host: String
    /// Port of the WebSocket server, e.g. `443`.
    public var port: Int
    /// `true` for `wss://`, `false` for `ws://`.
    public var tls: Bool

    public init(key: String, host: String, port: Int, tls: Bool) {
        self.key = key
        self.host = host
        self.port = port
        self.tls = tls
    }
}

/// Configuration for the Mozia client.
public struct MoziaConfig: Sendable {
    /// Base URL of the Mozia API (e.g. https://your-mozia-server.com)
    public let serverURL: String
    /// App key for authentication.
    ///
    /// In a client application this must be a PUBLIC key type (`javascript_key`,
    /// `client_key` or `dotnet_key`). Never ship a secret key — `rest_api_key`,
    /// `master_key`, `webhook_key` or `file_key` — in an app binary: it can be read out
    /// of the shipped code and carries write access to every record in the app.
    public let appKey: String
    /// App-user session token. Required for record writes and file uploads, which a
    /// public key is never authorized to perform, and it reaches collections granted to
    /// app users rather than those granted to public keys. Neither is granted by default.
    public let sessionToken: String?
    /// WebSocket settings for live queries. `nil` (the default) makes every live-query
    /// subscription fail locally with `REALTIME_NOT_CONFIGURED`.
    public let realtime: RealtimeOptions?
    /// The session every request uses. Defaults to `URLSession.shared`.
    public let session: URLSession

    public init(
        serverURL: String,
        appKey: String,
        sessionToken: String? = nil,
        realtime: RealtimeOptions? = nil,
        session: URLSession = .shared
    ) {
        self.serverURL = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.appKey = appKey
        self.sessionToken = sessionToken
        self.realtime = realtime
        self.session = session
    }

    /// The same configuration with another session token (or none).
    public func withSessionToken(_ token: String?) -> MoziaConfig {
        MoziaConfig(serverURL: serverURL, appKey: appKey, sessionToken: token, realtime: realtime, session: session)
    }
}

/// Low-level request options.
public struct RequestOptions: Sendable {
    public var method: String
    public var body: Data?
    public var headers: [String: String]

    public init(method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) {
        self.method = method
        self.body = body
        self.headers = headers
    }
}

/// Builds an app-scoped API path. A string app id (slug) is percent-encoded as one path
/// segment.
public func appPath(appId: AppId, path: String) -> String {
    "/api/apps/\(percentEncode(appId.description))\(path)"
}

/// `appPath` for the SDK's own calls: Core resolves `{app}` by numeric id only (1.0 answered a
/// non-numeric id with a code-less HTTP 500, 1.1 with 404), so it is refused on the device.
func apiPath(_ appId: AppId, _ path: String) throws -> String {
    if case .string(let s) = appId, s.isEmpty || !s.allSatisfy({ $0.isASCII && $0.isNumber }) {
        throw MoziaError(
            message: "App id \"\(s)\" is not numeric; Mozia Core addresses apps by numeric id only.",
            status: 0,
            code: MoziaError.Code.invalidArgument
        )
    }
    return appPath(appId: appId, path: path)
}

/// RFC 3986 unreserved characters, ASCII only. Everything else — including `&`, `=`, `+`,
/// `#`, `/`, `?`, `%`, spaces and every non-ASCII byte — is percent-encoded, so a value
/// reaches PHP's `parse_str` exactly as it was given. (`CharacterSet.urlQueryAllowed`
/// leaves `&`, `=` and `+` alone, which truncated `where` and turned `+` into a space;
/// `.alphanumerics` would leave non-ASCII letters unencoded.)
let unreservedCharacters = CharacterSet(charactersIn:
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

func percentEncode(_ value: String) -> String {
    // Cannot fail for a valid Swift String: every scalar is encodable as UTF-8.
    value.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? ""
}

/// Ordered query string, each name and value encoded exactly once.
func queryString(_ items: [(String, String)]) -> String {
    items.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
}

/// Builds the absolute URL for an API path plus query items (encoded here, once).
func makeURL(config: MoziaConfig, path: String, query: [(String, String)] = []) throws -> URL {
    guard var components = URLComponents(string: config.serverURL + path) else {
        throw MoziaError(message: "Invalid URL: \(config.serverURL)\(path)", status: 0)
    }
    if !query.isEmpty {
        // Already strictly encoded; URLComponents must not encode it again.
        components.percentEncodedQuery = queryString(query)
    }
    guard let url = components.url else {
        throw MoziaError(message: "Invalid URL: \(config.serverURL)\(path)", status: 0)
    }
    return url
}

/// Adds the Mozia credential headers. A client only ever sends the public app key and the
/// app-user session; this SDK has no way to send a server key.
func authorize(_ request: inout URLRequest, config: MoziaConfig) {
    request.setValue(config.appKey, forHTTPHeaderField: "X-Mozia-App-Key")
    if let token = config.sessionToken {
        request.setValue(token, forHTTPHeaderField: "X-Mozia-Session-Token")
    }
}

/// Sends a request and returns the body of a 2xx response, mapping everything else to
/// `MoziaError`. Task cancellation surfaces as `CancellationError`.
func send(config: MoziaConfig, request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    let data: Data
    let response: URLResponse
    do {
        (data, response) = try await config.session.data(for: request)
    } catch let error as URLError {
        if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
        throw MoziaError(message: error.localizedDescription, status: 0, code: MoziaError.Code.networkError)
    }

    guard let httpResponse = response as? HTTPURLResponse else {
        throw MoziaError(message: "Invalid response", status: 0, code: MoziaError.Code.invalidResponse)
    }
    guard (200...299).contains(httpResponse.statusCode) else {
        throw MoziaError.from(response: httpResponse, body: data)
    }
    return (data, httpResponse)
}

/// Thin URLSession wrapper for Mozia API requests.
public func request<T: Decodable>(
    config: MoziaConfig,
    path: String,
    options: RequestOptions = RequestOptions()
) async throws -> T {
    let url = try makeURL(config: config, path: path)
    return try await perform(config: config, url: url, options: options)
}

func request<T: Decodable>(
    config: MoziaConfig,
    path: String,
    query: [(String, String)],
    options: RequestOptions = RequestOptions()
) async throws -> T {
    let url = try makeURL(config: config, path: path, query: query)
    return try await perform(config: config, url: url, options: options)
}

/// Sends a JSON body built from a `JSONValue` (encoded with `JSONEncoder`).
func request<T: Decodable>(
    config: MoziaConfig,
    path: String,
    method: String,
    json: JSONValue,
    headers: [String: String] = [:]
) async throws -> T {
    try await request(config: config, path: path,
                      options: RequestOptions(method: method, body: try json.encoded(), headers: headers))
}

private func perform<T: Decodable>(config: MoziaConfig, url: URL, options: RequestOptions) async throws -> T {
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = options.method
    urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
    authorize(&urlRequest, config: config)

    for (key, value) in options.headers {
        urlRequest.setValue(value, forHTTPHeaderField: key)
    }

    if let body = options.body, !body.isEmpty {
        if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        urlRequest.httpBody = body
    }

    let (data, httpResponse) = try await send(config: config, request: urlRequest)

    if T.self == EmptyResponse.self, httpResponse.statusCode == 204 || data.isEmpty {
        return EmptyResponse() as! T
    }

    do {
        return try JSONDecoder().decode(T.self, from: data)
    } catch {
        throw MoziaError(
            message: "Unexpected response body from \(url.path) (HTTP \(httpResponse.statusCode)): \(error)",
            status: httpResponse.statusCode,
            code: MoziaError.Code.invalidResponse
        )
    }
}

/// Used for 204 No Content responses and bodies the caller does not need.
public struct EmptyResponse: Decodable, Sendable {
    public init() {}
    public init(from decoder: Decoder) throws {
        self.init()
    }
}
