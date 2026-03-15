import Foundation

public func createFiles(config: MoziaConfig) -> FilesAPI {
    FilesAPI(config: config)
}

public struct FilesAPI {
    let config: MoziaConfig

    public func list(appId: AppId, limit: Int = 20, offset: Int = 0) async throws -> FileListResponse {
        try await request(config: config, path: appPath(appId: appId, path: "/files?limit=\(limit)&offset=\(offset)"))
    }

    public func upload(appId: AppId, data: Data, filename: String = "file") async throws -> FileResponse {
        let boundary = UUID().uuidString
        var body = Data()
        body.append(("--\(boundary)\r\n").data(using: .utf8)!)
        body.append(("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n").data(using: .utf8)!)
        body.append(("Content-Type: application/octet-stream\r\n\r\n").data(using: .utf8)!)
        body.append(data)
        body.append(("\r\n--\(boundary)--\r\n").data(using: .utf8)!)

        return try await request(config: config, path: appPath(appId: appId, path: "/files"),
            options: RequestOptions(method: "POST", body: body,
                headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"]))
    }

    public func getUrl(appId: AppId, fileId: Int) -> String {
        let base = config.serverURL.hasSuffix("/") ? String(config.serverURL.dropLast()) : config.serverURL
        return base + appPath(appId: appId, path: "/files/\(fileId)")
    }

    public func delete(appId: AppId, fileId: Int) async throws {
        let _: EmptyResponse = try await request(config: config, path: appPath(appId: appId, path: "/files/\(fileId)"),
            options: RequestOptions(method: "DELETE"))
    }
}

public struct FileListResponse: Decodable {
    public let data: [File]
    public let meta: FileListMeta?
    public struct FileListMeta: Decodable {
        public let total: Int?
        public let limit: Int?
        public let skip: Int?
    }
}

public struct FileResponse: Decodable {
    public let data: File
}
