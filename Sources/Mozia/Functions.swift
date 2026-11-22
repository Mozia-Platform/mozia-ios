import Foundation

public func createFunctions(config: MoziaConfig) -> FunctionsAPI {
    FunctionsAPI(config: config)
}

/// Cloud Functions.
///
/// Mozia Core 1.0 serves `functions/*` only to a server (REST API) key or a
/// dashboard session (and answers 503 `CLOUD_CODE_DISABLED` even then). A client SDK must
/// never hold a server key, so `invoke` is kept for source compatibility but fails on the
/// device with `MoziaError` code `CLIENT_UNSUPPORTED` (status 0) without sending a request.
public struct FunctionsAPI: Sendable {
    let config: MoziaConfig

    /// Always throws `CLIENT_UNSUPPORTED`; no request is sent.
    @available(*, deprecated, message: "Cloud Functions require a server key and are not available to client SDKs in Mozia Core 1.0.")
    public func invoke(appId: AppId, name: String, params: [String: Any] = [:]) async throws -> FunctionResponse {
        throw MoziaError.clientUnsupported("Cloud Functions")
    }
}

public struct FunctionResponse: Decodable, Sendable {
    public let data: FunctionResult
    public struct FunctionResult: Decodable, Sendable {
        public let result: AnyCodable?
    }
}
