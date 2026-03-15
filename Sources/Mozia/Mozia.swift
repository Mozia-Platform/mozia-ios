import Foundation

/// Main Mozia SDK client.
public class Mozia {
    public let config: MoziaConfig
    public let auth: AuthAPI
    public let records: RecordsAPI
    public let files: FilesAPI
    public let push: PushAPI
    public let functions: FunctionsAPI

    public init(config: MoziaConfig) {
        self.config = config
        self.auth = createAuth(config: config)
        self.records = createRecords(config: config)
        self.files = createFiles(config: config)
        self.push = createPush(config: config)
        self.functions = createFunctions(config: config)
    }

    /// Create a new client with the given session token.
    public func withSession(_ sessionToken: String) -> Mozia {
        Mozia(config: MoziaConfig(
            serverURL: config.serverURL,
            appKey: config.appKey,
            sessionToken: sessionToken
        ))
    }

    /// Subscribe to realtime record changes for a collection.
    public func livequerySubscribe(
        appId: AppId,
        collection: String,
        query: [String: Any] = [:],
        callbacks: LiveQueryCallbacks = LiveQueryCallbacks()
    ) async throws -> () async throws -> Void {
        let lqConfig = LiveQueryConfig(config: config)
        return try await subscribe(config: lqConfig, appId: appId, collection: collection, query: query, callbacks: callbacks)
    }
}
