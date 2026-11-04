import Foundation

/// Realtime event types.
public enum LiveQueryEventType: String {
    case created = "record.created"
    case updated = "record.updated"
    case deleted = "record.deleted"
    case removed = "record.removed"
}

/// Payload for a realtime record event.
public struct LiveQueryEventPayload: Decodable {
    public let type: String
    public let collectionId: Int
    public let record: LiveQueryRecord
    public let timestamp: String

    enum CodingKeys: String, CodingKey {
        case type, record, timestamp
        case collectionId = "collection_id"
    }

    public struct LiveQueryRecord: Decodable {
        public let id: Int
        public let data: [String: AnyCodable]
        public let createdAt: String?
        public let updatedAt: String?

        enum CodingKeys: String, CodingKey {
            case id, data
            case createdAt = "created_at"
            case updatedAt = "updated_at"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Int.self, forKey: .id)
            data = try container.decodeIfPresent([String: AnyCodable].self, forKey: .data) ?? [:]
            createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
            updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        }
    }
}

/// Callbacks for LiveQuery subscription.
public struct LiveQueryCallbacks {
    public var onEnter: ((MoziaRecord) -> Void)?
    public var onUpdate: ((MoziaRecord) -> Void)?
    public var onLeave: ((MoziaRecord) -> Void)?
    public init() {}
}

/// Extended config for LiveQuery (WebSocket).
public struct LiveQueryConfig {
    public let config: MoziaConfig
    public var reverbKey: String?
    public var reverbHost: String?
    public var reverbPort: Int?
    public var reverbSecure: Bool?

    public init(config: MoziaConfig, reverbKey: String? = nil, reverbHost: String? = nil, reverbPort: Int? = nil, reverbSecure: Bool? = nil) {
        self.config = config
        self.reverbKey = reverbKey
        self.reverbHost = reverbHost
        self.reverbPort = reverbPort
        self.reverbSecure = reverbSecure
    }
}

/// Subscribe to realtime record changes. Creates a subscription via REST and returns an unsubscribe function.
/// WebSocket integration (Pusher/Reverb) can be added via a separate package or custom implementation.
public func subscribe(
    config: LiveQueryConfig,
    appId: AppId,
    collection: String,
    query: [String: Any] = [:],
    callbacks: LiveQueryCallbacks = LiveQueryCallbacks()
) async throws -> () async throws -> Void {
    var payload: [String: Any] = ["collection": collection]
    if let w = query["where"] as? [String: Any] { payload["where"] = w }
    if let o = query["order"] as? String { payload["order"] = o }

    let body = try JSONSerialization.data(withJSONObject: payload)
    struct SubResponse: Decodable {
        let data: SubData
        struct SubData: Decodable {
            let subscription_id: String
            let channel: String
            let collection: String
        }
    }
    let res: SubResponse = try await request(
        config: config.config,
        path: appPath(appId: appId, path: "/realtime/subscribe"),
        options: RequestOptions(method: "POST", body: body)
    )
    let subId = res.data.subscription_id

    return {
        let unsubPayload: [String: Any] = ["collection": collection, "subscription_id": subId]
        let unsubBody = try JSONSerialization.data(withJSONObject: unsubPayload)
        let _: EmptyResponse = try await request(
            config: config.config,
            path: appPath(appId: appId, path: "/realtime/unsubscribe"),
            options: RequestOptions(method: "POST", body: unsubBody)
        )
    }
}
