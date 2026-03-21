import Foundation

/// App identifier (numeric ID or slug).
public enum AppId: CustomStringConvertible {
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

    public struct PaginationMeta: Decodable {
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
public struct QueryParams {
    /// Parse-style where clause, e.g. ["status": "active"] or ["price": ["$gt": 100]]
    public var `where`: [String: Any]?
    public var order: String?
    public var limit: Int?
    public var skip: Int?
    public var cursor: String?
    public var cursorDirection: String?
    public var includeTotal: Bool?

    public init(
        where: [String: Any]? = nil,
        order: String? = nil,
        limit: Int? = nil,
        skip: Int? = nil,
        cursor: String? = nil,
        cursorDirection: String? = nil,
        includeTotal: Bool? = nil
    ) {
        self.`where` = `where`
        self.order = order
        self.limit = limit
        self.skip = skip
        self.cursor = cursor
        self.cursorDirection = cursorDirection
        self.includeTotal = includeTotal
    }
}

/// Record from the API.
public struct MoziaRecord: Decodable {
    public let id: Int
    public let collectionId: Int
    public let data: [String: AnyCodable]
    public let createdAt: String
    public let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case collectionId = "collection_id"
        case data
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// Type-erased Codable for dynamic JSON.
public struct AnyCodable: Codable {
    public let value: Any

    public init(_ value: Any) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "AnyCodable cannot decode")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull:
            try container.encodeNil()
        case let bool as Bool:
            try container.encode(bool)
        case let int as Int:
            try container.encode(int)
        case let double as Double:
            try container.encode(double)
        case let string as String:
            try container.encode(string)
        case let array as [Any]:
            try container.encode(array.map { AnyCodable($0) })
        case let dict as [String: Any]:
            try container.encode(dict.mapValues { AnyCodable($0) })
        default:
            try container.encodeNil()
        }
    }
}

/// File from the API.
public struct File: Decodable {
    public let id: Int
    public let appId: Int
    public let filename: String
    public let path: String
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

/// Auth signup payload.
public struct SignupParams: Encodable {
    public var email: String?
    public var username: String?
    public var password: String
    public var data: [String: AnyCodable]?

    public init(email: String? = nil, username: String? = nil, password: String, data: [String: AnyCodable]? = nil) {
        self.email = email
        self.username = username
        self.password = password
        self.data = data
    }
}

/// Auth login payload.
public struct LoginParams: Encodable {
    public var email: String?
    public var username: String?
    public var password: String

    public init(email: String? = nil, username: String? = nil, password: String) {
        self.email = email
        self.username = username
        self.password = password
    }
}

/// Push notification payload.
public struct PushPayload: Encodable {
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

/// Installation (push registration).
public struct Installation: Decodable {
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
