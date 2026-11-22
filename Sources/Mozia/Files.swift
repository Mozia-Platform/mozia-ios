import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

public func createFiles(config: MoziaConfig) -> FilesAPI {
    FilesAPI(config: config)
}

public struct FilesAPI: Sendable {
    let config: MoziaConfig

    /// Core's upload limit (`UploadFileRequest`: `max:51200` kilobytes = 50 MiB).
    public static let maxUploadBytes = 50 * 1024 * 1024

    public func list(appId: AppId, limit: Int = 20, skip: Int = 0) async throws -> FileListResponse {
        try await request(config: config, path: appPath(appId: appId, path: "/files"),
                          query: [("limit", String(limit)), ("skip", String(skip))])
    }

    /// Uploads a file as multipart field `file`.
    ///
    /// - Parameters:
    ///   - filename: Sent in `Content-Disposition`. `"`, CR and LF are percent-escaped (as
    ///     browsers do) so they cannot break the header.
    ///   - mimeType: Stored by Core as the file's type. Defaults to the type registered for
    ///     the filename's extension, or `application/octet-stream` when there is none.
    /// - Throws: `MoziaError` code `PAYLOAD_TOO_LARGE` (status 0, nothing sent) above
    ///   ``maxUploadBytes``.
    public func upload(appId: AppId, data: Data, filename: String = "file", mimeType: String? = nil) async throws -> FileResponse {
        guard data.count <= Self.maxUploadBytes else {
            throw MoziaError(
                message: "File is \(data.count) bytes; the server accepts at most \(Self.maxUploadBytes) bytes (50 MiB).",
                status: 0,
                code: MoziaError.Code.payloadTooLarge
            )
        }
        let boundary = "mozia-\(UUID().uuidString)"
        let type = sanitizedHeaderValue(mimeType ?? Self.mimeType(forFilename: filename))
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(Self.escapeFilename(filename))\"\r\n".utf8))
        body.append(Data("Content-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        return try await request(config: config, path: appPath(appId: appId, path: "/files"),
            options: RequestOptions(method: "POST", body: body,
                headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"]))
    }

    /// Downloads a file's bytes with the configured app key and session. A failure carries
    /// Core's status, code and message.
    public func download(appId: AppId, fileId: Int) async throws -> Data {
        let url = try makeURL(config: config, path: appPath(appId: appId, path: "/files/\(fileId)"))
        var request = URLRequest(url: url)
        // `*/*` so an error answer can still be Core's JSON envelope.
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        authorize(&request, config: config)
        let (data, _) = try await send(config: config, request: request)
        return data
    }

    @available(*, deprecated, message: "A bare URL is not authenticated. Use download instead.")
    public func getUrl(appId: AppId, fileId: Int) -> String {
        config.serverURL + appPath(appId: appId, path: "/files/\(fileId)")
    }

    public func delete(appId: AppId, fileId: Int) async throws {
        let _: EmptyResponse = try await request(config: config, path: appPath(appId: appId, path: "/files/\(fileId)"),
            options: RequestOptions(method: "DELETE"))
    }

    /// The MIME type registered for the filename's extension, or `application/octet-stream`.
    public static func mimeType(forFilename filename: String) -> String {
        let ext = (filename as NSString).pathExtension
        #if canImport(UniformTypeIdentifiers)
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType {
            return mime
        }
        #endif
        return "application/octet-stream"
    }

    /// WHATWG multipart/form-data escaping for a filename inside a quoted header value.
    static func escapeFilename(_ filename: String) -> String {
        filename
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
            .replacingOccurrences(of: "\"", with: "%22")
    }

    private func sanitizedHeaderValue(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }
}

public struct FileListResponse: Decodable, Sendable {
    public let data: [File]
    public let meta: FileListMeta?
    public struct FileListMeta: Decodable, Sendable {
        public let total: Int?
        public let limit: Int?
        public let skip: Int?
    }
}

public struct FileResponse: Decodable, Sendable {
    public let data: File
}
