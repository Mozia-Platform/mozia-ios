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
public struct DeviceInfo: Encodable {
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
public struct SignupParams: Encodable {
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
public struct LoginParams: Encodable {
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
