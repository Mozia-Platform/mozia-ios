import Foundation

/// App identifier. Mozia Core addresses apps by numeric id only: a `.string` must hold
/// the id's digits (e.g. read from configuration), or every call throws `INVALID_ARGUMENT`
/// without sending a request.
public enum AppId: CustomStringConvertible, Sendable, Hashable {
    case int(Int)
    case string(String)

    public var description: String {
        switch self {
        case .int(let i): return "\(i)"
        case .string(let s): return s
        }
    }
}

extension Int {
    /// Convenience to use Int as AppId.
    public var asAppId: AppId { .int(self) }
}

extension String {
    /// Convenience to use String as AppId.
    public var asAppId: AppId { .string(self) }
}

/// Paginated API response.
public struct PaginatedResponse<T: Decodable>: Decodable {
    public let data: [T]
    public let meta: PaginationMeta?

    public struct PaginationMeta: Decodable, Sendable {
        public let total: Int?
        public let limit: Int?
        public let skip: Int?
        public let nextCursor: String?
        public let prevCursor: String?

        enum CodingKeys: String, CodingKey {
            case total, limit, skip
            case nextCursor = "next_cursor"
            case prevCursor = "prev_cursor"
        }
    }
}

/// Query parameters for record listing.
/// Aligns with JS/Android: use `where` (matches API query param).
///
/// Every value is percent-encoded with the RFC 3986 unreserved set only, so `&`, `=`, `+`,
/// `#`, `%`, spaces and non-ASCII text reach the server exactly as given.
public struct QueryParams {
    /// Parse-style where clause, e.g. ["status": "active"] or ["price": ["$gt": 100]].
    /// Sent as compact JSON with sorted keys. A value JSON cannot carry throws
    /// `INVALID_JSON_VALUE` before any request is made.
    public var `where`: [String: Any]?
    /// Simple equality filters, sent as `filter[field]=value` (Core treats them as `$eq`).
    public var filters: [String: String]?
    /// Sort order, e.g. `"-createdAt"` or `"title,-updatedAt"`.
    public var order: String?
    public var limit: Int?
    public var skip: Int?
    /// Opaque keyset cursor from `meta.next_cursor` / `meta.prev_cursor`, sent unchanged.
    public var cursor: String?
    /// `"after"` (default on the server) or `"before"`.
    public var cursorDirection: String?
    /// `false` skips the server's count query (`meta.total` is then absent).
    public var includeTotal: Bool?

    public init(
        where: [String: Any]? = nil,
        order: String? = nil,
        limit: Int? = nil,
        skip: Int? = nil,
        cursor: String? = nil,
        cursorDirection: String? = nil,
        includeTotal: Bool? = nil,
        filters: [String: String]? = nil
    ) {
        self.`where` = `where`
        self.filters = filters
        self.order = order
        self.limit = limit
        self.skip = skip
        self.cursor = cursor
        self.cursorDirection = cursorDirection
        self.includeTotal = includeTotal
    }

    /// The query items in a fixed order: where, filter[...] (by field name), order, limit,
    /// skip, cursor, cursorDirection, includeTotal.
    func queryItems() throws -> [(String, String)] {
        var items: [(String, String)] = []
        if let w = self.`where` {
            items.append(("where", try jsonObject(w, path: "where").encodedString()))
        }
        for (field, value) in (filters ?? [:]).sorted(by: { $0.key < $1.key }) {
            items.append(("filter[\(field)]", value))
        }
        if let order { items.append(("order", order)) }
        if let limit { items.append(("limit", String(limit))) }
        if let skip { items.append(("skip", String(skip))) }
        if let cursor { items.append(("cursor", cursor)) }
        if let cursorDirection { items.append(("cursorDirection", cursorDirection)) }
        if let includeTotal { items.append(("includeTotal", includeTotal ? "true" : "false")) }
        return items
    }
}

/// Record from the API.
public struct MoziaRecord: Decodable, Sendable {
    public let id: Int
    public let collectionId: Int
    public let data: [String: AnyCodable]
    public let createdAt: String
    public let updatedAt: String
    /// The app the record belongs to. Absent from realtime events.
    public let appId: Int?
    /// The record ACL. Core returns it only to principals entitled to see it: the record's
    /// creator, and server-side or dashboard principals.
    public let acl: [String: AnyCodable]?
    /// Whether the signed-in app user created this record (only the creator may change
    /// the ACL). Present only on responses to an app-user session.
    public let isOwner: Bool?
    /// The creating app user's id; returned alongside `acl` to the same principals.
    public let createdBy: Int?
    /// `false` when Core withheld the record's content.
    ///
    /// Core 1.1.2 answers a create, update or patch by a caller that may write the record but
    /// not read it (a write-only ACL grant, a write-only "inbox" collection) with a receipt:
    /// the record's identity and timestamps only. `data` is then empty and `acl`, `isOwner`
    /// and `createdBy` are nil. That does not mean the record is empty: keep what you sent,
    /// or read the record with a principal that may. `true` for every other response.
    public let readable: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case collectionId = "collection_id"
        case data
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case appId = "app_id"
        case acl
        case isOwner = "is_owner"
        case createdBy = "created_by"
        case readable
    }

    public init(
        id: Int,
        collectionId: Int,
        data: [String: AnyCodable],
        createdAt: String,
        updatedAt: String,
        appId: Int? = nil,
        acl: [String: AnyCodable]? = nil,
        isOwner: Bool? = nil,
        createdBy: Int? = nil,
        readable: Bool = true
    ) {
        self.id = id
        self.collectionId = collectionId
        self.data = data
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.appId = appId
        self.acl = acl
        self.isOwner = isOwner
        self.createdBy = createdBy
        self.readable = readable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        collectionId = try c.decode(Int.self, forKey: .collectionId)
        // A list (PHP's encoding of keys 0..n-1, `[]` when every field is hidden) becomes an
        // index-keyed object; a receipt has no `data` at all.
        data = try c.decodeRecordObject(forKey: .data) ?? [:]
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        appId = try c.decodeIfPresent(Int.self, forKey: .appId)
        acl = try c.decodeRecordObject(forKey: .acl)
        isOwner = try c.decodeIfPresent(Bool.self, forKey: .isOwner)
        createdBy = try c.decodeIfPresent(Int.self, forKey: .createdBy)
        // Only the boolean `false` marks a receipt; Core never sends the flag otherwise.
        readable = ((try? c.decodeIfPresent(Bool.self, forKey: .readable)) ?? nil) != false
    }
}

/// File from the API.
public struct File: Decodable, Sendable {
    public let id: Int
    public let appId: Int
    public let filename: String
    /// Storage paths are private and omitted by the API.
    public let path: String?
    public let mimeType: String
    public let size: Int
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, filename, path, size
        case appId = "app_id"
        case mimeType = "mime_type"
        case createdAt = "created_at"
    }
}

/// Optional device metadata recorded against the session and used to create or update
/// a push installation. Only these three fields are accepted by the server.
public struct DeviceInfo: Encodable, Sendable {
    public var deviceName: String?
    public var os: String?
    public var browser: String?

    public init(deviceName: String? = nil, os: String? = nil, browser: String? = nil) {
        self.deviceName = deviceName
        self.os = os
        self.browser = browser
    }

    private enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case os
        case browser
    }
}

/// App-user signup payload.
///
/// Everything but `deviceInfo` is required, and `passwordConfirmation` is not a
/// formality: the server validates `password` with `confirmed`, so a signup without it
/// is rejected with 422 rather than quietly accepted.
public struct SignupParams: Encodable, Sendable {
    public var name: String
    public var email: String
    public var password: String

    /// Must equal `password`. Sent as `password_confirmation`.
    public var passwordConfirmation: String
    public var deviceInfo: DeviceInfo?

    public init(
        name: String,
        email: String,
        password: String,
        passwordConfirmation: String,
        deviceInfo: DeviceInfo? = nil
    ) {
        self.name = name
        self.email = email
        self.password = password
        self.passwordConfirmation = passwordConfirmation
        self.deviceInfo = deviceInfo
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case email
        case password
        case passwordConfirmation = "password_confirmation"
        case deviceInfo = "device_info"
    }
}

/// Auth login payload.
public struct LoginParams: Encodable, Sendable {
    public var email: String
    public var password: String
    public var deviceInfo: DeviceInfo?

    public init(email: String, password: String, deviceInfo: DeviceInfo? = nil) {
        self.email = email
        self.password = password
        self.deviceInfo = deviceInfo
    }

    private enum CodingKeys: String, CodingKey {
        case email
        case password
        case deviceInfo = "device_info"
    }
}

/// Push notification payload. Kept for source compatibility; `PushAPI.send` is refused on the device.
public struct PushPayload: Encodable, Sendable {
    public var title: String
    public var body: String
    public var data: [String: AnyCodable]?
    public var userIds: [Int]?
    public var channels: [String]?

    enum CodingKeys: String, CodingKey {
        case title, body, data, channels
        case userIds = "user_ids"
    }
}

/// Installation (push registration). Kept for source compatibility; `PushAPI.register` is refused on the device.
public struct Installation: Decodable, Sendable {
    public let id: Int
    public let appId: Int
    public let platform: String
    public let token: String
    public let userId: Int?
    public let channels: [String]?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, platform, token, channels
        case appId = "app_id"
        case userId = "user_id"
        case createdAt = "created_at"
    }
}

extension PaginatedResponse: Sendable where T: Sendable {}
