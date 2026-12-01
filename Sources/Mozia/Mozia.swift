import Foundation

/// Main Mozia SDK client. Immutable and `Sendable`: share one instance freely.
public final class Mozia: Sendable {
    public let config: MoziaConfig
    public let auth: AuthAPI
    public let records: RecordsAPI
    public let files: FilesAPI
    /// Refused on the device (`CLIENT_UNSUPPORTED`); see ``PushAPI``.
    public let push: PushAPI
    /// Self-service push installation management for the current device (Core 1.3.0). Uses the
    /// app-user session; see ``InstallationsAPI``.
    public let installations: InstallationsAPI
    /// Refused on the device (`CLIENT_UNSUPPORTED`); see ``FunctionsAPI``.
    public let functions: FunctionsAPI

    public init(config: MoziaConfig) {
        self.config = config
        self.auth = createAuth(config: config)
        self.records = createRecords(config: config)
        self.files = createFiles(config: config)
        self.push = createPush(config: config)
        self.installations = createInstallations(config: config)
        self.functions = createFunctions(config: config)
    }

    /// Create a new client with the given session token. Every other setting (realtime
    /// options, URLSession) is kept.
    public func withSession(_ sessionToken: String) -> Mozia {
        Mozia(config: config.withSessionToken(sessionToken))
    }

    /// Subscribe to realtime record changes for a collection.
    ///
    /// Needs ``MoziaConfig/realtime`` (Reverb key, host, port, TLS); without it this throws
    /// `REALTIME_NOT_CONFIGURED` and sends nothing. See ``subscribe(config:appId:collection:query:callbacks:)``
    /// for the protocol, the callbacks and the errors.
    ///
    /// - Parameter query: optional `"where"` (dictionary) and `"order"` (string).
    /// - Returns: a closure that ends the subscription.
    public func livequerySubscribe(
        appId: AppId,
        collection: String,
        query: [String: Any] = [:],
        callbacks: LiveQueryCallbacks = LiveQueryCallbacks()
    ) async throws -> @Sendable () async throws -> Void {
        let lqConfig = LiveQueryConfig(config: config)
        return try await subscribe(config: lqConfig, appId: appId, collection: collection, query: query, callbacks: callbacks)
    }
}
