import Foundation

/// API error with status code and optional validation errors.
public struct MoziaError: Error {
    public let message: String
    public let status: Int
    public let code: String?
    public let errors: [String: [String]]?

    public init(message: String, status: Int, code: String? = nil, errors: [String: [String]]? = nil) {
        self.message = message
        self.status = status
        self.code = code
        self.errors = errors
    }
}

extension MoziaError: LocalizedError {
    public var errorDescription: String? { message }
}

/// Configuration for the Mozia client.
public struct MoziaConfig {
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

    public init(serverURL: String, appKey: String, sessionToken: String? = nil) {
        self.serverURL = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.appKey = appKey
        self.sessionToken = sessionToken
    }
}

/// Low-level request options.
public struct RequestOptions {
    public var method: String
    public var body: Data?
    public var headers: [String: String]

    public init(method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) {
        self.method = method
        self.body = body
        self.headers = headers
    }
}

/// Builds an app-scoped API path.
public func appPath(appId: AppId, path: String) -> String {
    "/api/apps/\(appId)\(path)"
}

/// Thin URLSession wrapper for Mozia API requests.
public func request<T: Decodable>(
    config: MoziaConfig,
    path: String,
    options: RequestOptions = RequestOptions()
) async throws -> T {
    let base = config.serverURL.hasSuffix("/") ? String(config.serverURL.dropLast()) : config.serverURL
    guard let url = URL(string: base + path) else {
        throw MoziaError(message: "Invalid URL", status: 0)
    }

    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = options.method
    urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
    urlRequest.setValue(config.appKey, forHTTPHeaderField: "X-Mozia-App-Key")

    if let token = config.sessionToken {
        urlRequest.setValue(token, forHTTPHeaderField: "X-Mozia-Session-Token")
    }

    for (key, value) in options.headers {
        urlRequest.setValue(value, forHTTPHeaderField: key)
    }

    if let body = options.body, !body.isEmpty {
        if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        urlRequest.httpBody = body
    }

    let (data, response) = try await URLSession.shared.data(for: urlRequest)

    guard let httpResponse = response as? HTTPURLResponse else {
        throw MoziaError(message: "Invalid response", status: 0)
    }

    if !(200...299).contains(httpResponse.statusCode) {
        let errorBody = try? JSONDecoder().decode(ErrorResponse.self, from: data)
        throw MoziaError(
            message: errorBody?.message ?? "Request failed: \(httpResponse.statusCode)",
            status: httpResponse.statusCode,
            code: errorBody?.code,
            errors: errorBody?.errors
        )
    }

    if httpResponse.statusCode == 204 {
        return EmptyResponse() as! T
    }

    return try JSONDecoder().decode(T.self, from: data)
}

/// Used for 204 No Content responses.
public struct EmptyResponse: Decodable {
    public init() {}
    public init(from decoder: Decoder) throws {
        self.init()
    }
}

private struct ErrorResponse: Decodable {
    let message: String?
    let code: String?
    let errors: [String: [String]]?
}
