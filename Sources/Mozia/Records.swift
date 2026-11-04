import Foundation

public func createRecords(config: MoziaConfig) -> RecordsAPI {
    RecordsAPI(config: config)
}

public struct RecordsAPI {
    let config: MoziaConfig

    public func query(appId: AppId, collectionId: Int, params: QueryParams = QueryParams()) async throws -> PaginatedResponse<MoziaRecord> {
        var qs: [String] = []
        if let w = params.`where`, let data = try? JSONSerialization.data(withJSONObject: w),
           let str = String(data: data, encoding: .utf8),
           let encoded = str.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            qs.append("where=\(encoded)")
        }
        if let o = params.order { qs.append("order=\(o)") }
        if let l = params.limit { qs.append("limit=\(l)") }
        if let s = params.skip { qs.append("skip=\(s)") }
        if let c = params.cursor { qs.append("cursor=\(c)") }
        if let d = params.cursorDirection { qs.append("cursorDirection=\(d)") }
        if params.includeTotal == false { qs.append("includeTotal=false") }
        let suffix = qs.isEmpty ? "" : "?" + qs.joined(separator: "&")
        let path = appPath(appId: appId, path: "/collections/\(collectionId)/records" + suffix)
        return try await request(config: config, path: path)
    }

    public func get(appId: AppId, collectionId: Int, recordId: Int) async throws -> RecordResponse {
        try await request(config: config, path: appPath(appId: appId, path: "/collections/\(collectionId)/records/\(recordId)"))
    }

    /// Creates a record.
    ///
    /// Requires an app-user session token — a public app key alone is not authorized to
    /// write. Without `acl` the record is owner-scoped: readable and writable by its
    /// creator only.
    public func create(appId: AppId, collectionId: Int, data: [String: Any], acl: [String: Any]? = nil) async throws -> RecordResponse {
        var payload: [String: Any] = ["data": data]
        if let acl { payload["acl"] = acl }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let opts = RequestOptions(method: "POST", body: body)
        return try await request(config: config, path: appPath(appId: appId, path: "/collections/\(collectionId)/records"), options: opts)
    }

    /// Updates a record. Only the record's creator may pass `acl`.
    public func update(appId: AppId, collectionId: Int, recordId: Int, data: [String: Any], acl: [String: Any]? = nil) async throws -> RecordResponse {
        var payload: [String: Any] = ["data": data]
        if let acl { payload["acl"] = acl }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let opts = RequestOptions(method: "PUT", body: body)
        return try await request(config: config, path: appPath(appId: appId, path: "/collections/\(collectionId)/records/\(recordId)"), options: opts)
    }

    /// Partial update. Resolves to the same server-side handler as `update`, so only the
    /// record's creator may pass `acl`.
    public func patch(appId: AppId, collectionId: Int, recordId: Int, data: [String: Any], acl: [String: Any]? = nil) async throws -> RecordResponse {
        var payload: [String: Any] = ["data": data]
        if let acl { payload["acl"] = acl }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let opts = RequestOptions(method: "PATCH", body: body)
        return try await request(config: config, path: appPath(appId: appId, path: "/collections/\(collectionId)/records/\(recordId)"), options: opts)
    }

    public func delete(appId: AppId, collectionId: Int, recordId: Int) async throws {
        let opts = RequestOptions(method: "DELETE")
        let _: EmptyResponse = try await request(config: config, path: appPath(appId: appId, path: "/collections/\(collectionId)/records/\(recordId)"), options: opts)
    }
}

public struct RecordResponse: Decodable {
    public let data: MoziaRecord
}
