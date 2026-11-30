import Foundation

public func createRecords(config: MoziaConfig) -> RecordsAPI {
    RecordsAPI(config: config)
}

/// Record payloads (`data`, `acl`) are `[String: Any]` for convenience and are converted
/// with ``JSONValue/init(validating:)`` before anything is sent: a record's own `data`
/// (`[String: AnyCodable]`) can be written back as read, and a value JSON cannot carry
/// throws `MoziaError` code `INVALID_JSON_VALUE` instead of terminating the app.
public struct RecordsAPI: Sendable {
    let config: MoziaConfig

    public func query(appId: AppId, collectionId: Int, params: QueryParams = QueryParams()) async throws -> PaginatedResponse<MoziaRecord> {
        try await request(
            config: config,
            path: apiPath(appId, "/collections/\(collectionId)/records"),
            query: try params.queryItems()
        )
    }

    /// Full-text search across the caller's readable records (`GET /search`). Returns a page
    /// in the same shape as `query`; hidden fields never contribute a match.
    public func search(appId: AppId, q: String, limit: Int? = nil, skip: Int? = nil, collectionId: Int? = nil) async throws -> PaginatedResponse<MoziaRecord> {
        var items: [URLQueryItem] = [URLQueryItem(name: "q", value: q)]
        if let limit = limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let skip = skip { items.append(URLQueryItem(name: "skip", value: String(skip))) }
        if let collectionId = collectionId { items.append(URLQueryItem(name: "collection_id", value: String(collectionId))) }
        return try await request(config: config, path: apiPath(appId, "/search"), query: items)
    }

    public func get(appId: AppId, collectionId: Int, recordId: Int) async throws -> RecordResponse {
        try await request(config: config, path: apiPath(appId, "/collections/\(collectionId)/records/\(recordId)"))
    }

    /// Creates a record.
    ///
    /// Requires an app-user session token — a public app key alone is not authorized to
    /// write. Without `acl` the record is owner-scoped: readable and writable by its
    /// creator only.
    public func create(appId: AppId, collectionId: Int, data: [String: Any], acl: [String: Any]? = nil) async throws -> RecordResponse {
        try await request(config: config, path: apiPath(appId, "/collections/\(collectionId)/records"),
                          method: "POST", json: try Self.payload(data: data, acl: acl))
    }

    /// Updates a record. Only the record's creator may pass `acl`.
    public func update(appId: AppId, collectionId: Int, recordId: Int, data: [String: Any], acl: [String: Any]? = nil) async throws -> RecordResponse {
        try await request(config: config, path: apiPath(appId, "/collections/\(collectionId)/records/\(recordId)"),
                          method: "PUT", json: try Self.payload(data: data, acl: acl))
    }

    /// Partial update. Resolves to the same server-side handler as `update`, so only the
    /// record's creator may pass `acl`.
    public func patch(appId: AppId, collectionId: Int, recordId: Int, data: [String: Any], acl: [String: Any]? = nil) async throws -> RecordResponse {
        try await request(config: config, path: apiPath(appId, "/collections/\(collectionId)/records/\(recordId)"),
                          method: "PATCH", json: try Self.payload(data: data, acl: acl))
    }

    public func delete(appId: AppId, collectionId: Int, recordId: Int) async throws {
        let opts = RequestOptions(method: "DELETE")
        let _: EmptyResponse = try await request(config: config, path: apiPath(appId, "/collections/\(collectionId)/records/\(recordId)"), options: opts)
    }

    static func payload(data: [String: Any], acl: [String: Any]?) throws -> JSONValue {
        var body: [String: JSONValue] = ["data": try jsonObject(data, path: "data")]
        if let acl { body["acl"] = try jsonObject(acl, path: "acl") }
        return .object(body)
    }
}

public struct RecordResponse: Decodable, Sendable {
    public let data: MoziaRecord
}
