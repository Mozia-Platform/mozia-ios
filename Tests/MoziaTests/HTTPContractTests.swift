import XCTest
@testable import Mozia

/// Wire-level contract with Mozia Core 1.0 through a URLProtocol stub: headers, error
/// mapping (D3), files, cancellation, and the client-unsupported features (D1).
final class HTTPContractTests: XCTestCase {
    private let recordBody = #"{"data":{"id":1,"collection_id":2,"data":{},"created_at":"c","updated_at":"u"}}"#

    // MARK: Headers

    func testEveryRequestCarriesTheAppKeyAndSessionWhenSet() async throws {
        let body = recordBody
        let server = StubServer { _ in .json(200, body) }
        let anon = Mozia(config: server.config(appKey: "mz_client_abc"))
        _ = try? await anon.records.get(appId: 1.asAppId, collectionId: 2, recordId: 1)
        let user = anon.withSession("sess-1")
        _ = try? await user.records.get(appId: 1.asAppId, collectionId: 2, recordId: 1)
        _ = try? await user.files.download(appId: 1.asAppId, fileId: 9)
        _ = try? await user.auth.me(appId: 1.asAppId)

        let r = server.requests
        XCTAssertEqual(r.count, 4)
        for req in r {
            XCTAssertEqual(req.header("X-Mozia-App-Key"), "mz_client_abc")
            XCTAssertNil(req.header("X-Mozia-Api-Key"), "a client must never send a server key header")
        }
        XCTAssertNil(r[0].header("X-Mozia-Session-Token"))
        XCTAssertEqual(r[1].header("X-Mozia-Session-Token"), "sess-1")
        XCTAssertEqual(r[2].header("X-Mozia-Session-Token"), "sess-1")
        XCTAssertEqual(r[3].path, "/api/apps/1/auth/me")
    }

    func testWithSessionKeepsRealtimeOptionsAndURLSession() {
        let server = StubServer()
        let options = RealtimeOptions(key: "k", host: "h", port: 1, tls: true)
        let client = Mozia(config: server.config(realtime: options)).withSession("t")
        XCTAssertEqual(client.config.realtime, options)
        XCTAssertTrue(client.config.session === server.session)
        XCTAssertEqual(client.config.sessionToken, "t")
    }

    func testJSONBodiesAreSentWithContentType() async throws {
        let body = recordBody
        let server = StubServer { _ in .json(201, body) }
        _ = try await RecordsAPI(config: server.config(sessionToken: "s"))
            .create(appId: 1.asAppId, collectionId: 2, data: ["title": "Hello"], acl: ["read": ["public": true]])
        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.header("Content-Type"), "application/json")
        XCTAssertEqual(req.header("Accept"), "application/json")
        XCTAssertEqual(String(decoding: req.body, as: UTF8.self), #"{"acl":{"read":{"public":true}},"data":{"title":"Hello"}}"#)
    }

    func testLogoutBody() async throws {
        let server = StubServer { _ in .json(200, #"{"success":true,"message":"Logged out"}"#) }
        _ = try await AuthAPI(config: server.config(sessionToken: "s")).logout(appId: 1.asAppId, deleteInstallation: true)
        XCTAssertEqual(String(decoding: server.requests[0].body, as: UTF8.self), #"{"delete_installation":true}"#)
    }

    // MARK: Errors (D3)

    func testCoreErrorEnvelopesMapToMoziaError() async throws {
        let cases: [(Int, String, String)] = [
            (401, #"{"success":false,"message":"Unauthenticated.","code":"UNAUTHENTICATED"}"#, "UNAUTHENTICATED"),
            (403, #"{"success":false,"message":"Forbidden.","code":"FORBIDDEN"}"#, "FORBIDDEN"),
            (404, #"{"success":false,"message":"Record not found.","code":"NOT_FOUND"}"#, "NOT_FOUND"),
            (413, #"{"success":false,"message":"Too large","code":"PAYLOAD_TOO_LARGE"}"#, "PAYLOAD_TOO_LARGE"),
            (503, #"{"success":false,"message":"Realtime is not available on this deployment.","code":"REALTIME_UNAVAILABLE"}"#, "REALTIME_UNAVAILABLE"),
        ]
        for (status, body, code) in cases {
            let server = StubServer { _ in .json(status, body) }
            let error = await assertMoziaError {
                try await RecordsAPI(config: server.config()).get(appId: 1.asAppId, collectionId: 2, recordId: 3)
            }
            XCTAssertEqual(error?.status, status)
            XCTAssertEqual(error?.code, code)
            XCTAssertFalse(error?.message.isEmpty ?? true)
        }
    }

    func testValidationErrorsAreExposed() async throws {
        let server = StubServer { _ in .json(422, #"{"success":false,"message":"The given data was invalid.","code":"VALIDATION_ERROR","errors":{"data.title":["The title field is required."]}}"#) }
        let error = await assertMoziaError {
            try await RecordsAPI(config: server.config(sessionToken: "s")).create(appId: 1.asAppId, collectionId: 2, data: [:])
        }
        XCTAssertEqual(error?.code, "VALIDATION_ERROR")
        XCTAssertEqual(error?.errors?["data.title"], ["The title field is required."])
    }

    func testRateLimitExposesRetryAfter() async throws {
        let server = StubServer { _ in .json(429, #"{"success":false,"message":"Too Many Attempts.","code":"RATE_LIMIT"}"#, headers: ["Retry-After": "42"]) }
        let error = await assertMoziaError {
            try await AuthAPI(config: server.config()).me(appId: 1.asAppId)
        }
        XCTAssertEqual(error?.status, 429)
        XCTAssertEqual(error?.code, "RATE_LIMIT")
        XCTAssertEqual(error?.retryAfter, 42)
    }

    /// Core 1.0's throttled 429 carries no Retry-After header (bootstrap/app.php); the
    /// field is then nil, never a crash or a guess.
    func testRateLimitWithoutRetryAfterHeader() async throws {
        let server = StubServer { _ in .json(429, #"{"success":false,"message":"Too Many Attempts.","code":"RATE_LIMIT"}"#) }
        let error = await assertMoziaError { try await AuthAPI(config: server.config()).me(appId: 1.asAppId) }
        XCTAssertEqual(error?.code, "RATE_LIMIT")
        XCTAssertNil(error?.retryAfter)
    }

    func testNullMessageNonJSONBodyAndOddErrorsShapeNeverCrash() async throws {
        let bodies: [(Int, String, [String: String], String?, String)] = [
            (500, #"{"success":false,"message":null,"code":null}"#, ["Content-Type": "application/json"], "SERVER_ERROR", "Request failed: 500"),
            (413, "<html><body>413 Request Entity Too Large</body></html>", ["Content-Type": "text/html"], "PAYLOAD_TOO_LARGE", "Request failed: 413"),
            (429, "", [:], "RATE_LIMIT", "Request failed: 429"),
            (422, #"{"message":"Bad","code":"VALIDATION_ERROR","errors":["not","a","map"]}"#, ["Content-Type": "application/json"], "VALIDATION_ERROR", "Bad"),
            (418, "teapot", [:], nil, "Request failed: 418"),
            // Core 1.0's answer to a non-numeric route id: no `success`, no `code`.
            (500, "{\n    \"message\": \"Server Error\"\n}", ["Content-Type": "application/json"], "SERVER_ERROR", "Server Error"),
        ]
        for (status, body, headers, code, message) in bodies {
            let server = StubServer { _ in StubResponse(status: status, headers: headers, body: Data(body.utf8)) }
            let error = await assertMoziaError {
                try await AuthAPI(config: server.config()).me(appId: 1.asAppId)
            }
            XCTAssertEqual(error?.status, status)
            XCTAssertEqual(error?.code, code, "\(status)")
            XCTAssertEqual(error?.message, message, "\(status)")
        }
    }

    func testUnexpectedSuccessBodyIsATypedErrorNotACrash() async throws {
        let server = StubServer { _ in StubResponse(status: 204, headers: [:], body: Data()) }
        let error = await assertMoziaError {
            try await AuthAPI(config: server.config()).me(appId: 1.asAppId)
        }
        XCTAssertEqual(error?.code, "INVALID_RESPONSE")
        // ...while an empty answer is fine where none is expected.
        try await RecordsAPI(config: server.config(sessionToken: "s")).delete(appId: 1.asAppId, collectionId: 2, recordId: 3)
    }

    func testNetworkFailureIsATypedError() async throws {
        let config = MoziaConfig(serverURL: "http://127.0.0.1:9", appKey: "k")
        let error = await assertMoziaError { try await AuthAPI(config: config).me(appId: 1.asAppId) }
        XCTAssertEqual(error?.code, "NETWORK_ERROR")
        XCTAssertEqual(error?.status, 0)
    }

    // MARK: Cancellation

    func testCancellingTheTaskCancelsTheRequest() async throws {
        let server = StubServer { _ in StubResponse(hang: true) }
        let api = AuthAPI(config: server.config())
        let task = Task { try await api.me(appId: 1.asAppId) }
        while server.requests.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        for _ in 0..<200 where server.stoppedCount == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(server.stoppedCount, 1, "the URL loading must be stopped")
    }

    func testAnAlreadyCancelledTaskSendsNothing() async throws {
        let server = StubServer()
        let api = AuthAPI(config: server.config())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await api.me(appId: 1.asAppId)
        }
        do { _ = try await task.value; XCTFail("expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(server.requests.count, 0)
    }

    // MARK: Files

    func testUploadUsesFieldFileAndTheCallersMimeType() async throws {
        let server = StubServer { _ in .json(201, #"{"data":{"id":5,"app_id":1,"filename":"a.bin","mime_type":"image/png","size":3,"created_at":"c"}}"#) }
        let files = FilesAPI(config: server.config(sessionToken: "s"))
        _ = try await files.upload(appId: 1.asAppId, data: Data([1, 2, 3]), filename: "a.bin", mimeType: "image/png")
        let req = try XCTUnwrap(server.requests.first)
        let contentType = try XCTUnwrap(req.header("Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        var expected = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.bin\"\r\nContent-Type: image/png\r\n\r\n".utf8)
        expected.append(Data([1, 2, 3]))
        expected.append(Data("\r\n--\(boundary)--\r\n".utf8))
        XCTAssertEqual(req.body, expected)
    }

    func testUploadDefaultsTheMimeTypeFromTheExtension() async throws {
        XCTAssertEqual(FilesAPI.mimeType(forFilename: "photo.jpg"), "image/jpeg")
        XCTAssertEqual(FilesAPI.mimeType(forFilename: "doc.pdf"), "application/pdf")
        XCTAssertEqual(FilesAPI.mimeType(forFilename: "notes.txt"), "text/plain")
        XCTAssertEqual(FilesAPI.mimeType(forFilename: "noextension"), "application/octet-stream")
        XCTAssertEqual(FilesAPI.mimeType(forFilename: "x.unknownext123"), "application/octet-stream")

        let server = StubServer { _ in .json(201, #"{"data":{"id":5,"app_id":1,"filename":"p.png","mime_type":"image/png","size":1,"created_at":"c"}}"#) }
        _ = try await FilesAPI(config: server.config(sessionToken: "s")).upload(appId: 1.asAppId, data: Data([0]), filename: "p.png")
        XCTAssertTrue(String(decoding: server.requests[0].body, as: UTF8.self).contains("Content-Type: image/png\r\n"))
    }

    func testUploadEscapesQuotesAndLineBreaksInTheFilename() async throws {
        XCTAssertEqual(FilesAPI.escapeFilename("my \"report\"\r\nx.txt"), "my %22report%22%0D%0Ax.txt")
        let server = StubServer { _ in .json(201, #"{"data":{"id":5,"app_id":1,"filename":"f","mime_type":"text/plain","size":1,"created_at":"c"}}"#) }
        _ = try await FilesAPI(config: server.config(sessionToken: "s"))
            .upload(appId: 1.asAppId, data: Data("x".utf8), filename: "a\"b\nc.txt", mimeType: "text/plain\r\nX-Injected: 1")
        let body = String(decoding: server.requests[0].body, as: UTF8.self)
        XCTAssertTrue(body.contains("filename=\"a%22b%0Ac.txt\"\r\n"), body)
        XCTAssertFalse(body.contains("\r\nX-Injected"), "a MIME type cannot add a header")
    }

    func testUploadAboveFiftyMiBIsRefusedLocally() async throws {
        let server = StubServer()
        let tooBig = Data(count: FilesAPI.maxUploadBytes + 1)
        let error = await assertMoziaError {
            try await FilesAPI(config: server.config(sessionToken: "s")).upload(appId: 1.asAppId, data: tooBig, filename: "big.bin")
        }
        XCTAssertEqual(error?.code, "PAYLOAD_TOO_LARGE")
        XCTAssertEqual(error?.status, 0)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(FilesAPI.maxUploadBytes, 52_428_800, "Core UploadFileRequest max:51200 KB")
    }

    func testDownloadReturnsBytesAndMapsErrorsWithTheirCode() async throws {
        let server = StubServer { req in
            req.path.hasSuffix("/files/1")
                ? StubResponse(status: 200, headers: ["Content-Type": "image/png"], body: Data([9, 8, 7]))
                : .json(404, #"{"success":false,"message":"File not found.","code":"NOT_FOUND"}"#)
        }
        let files = FilesAPI(config: server.config(sessionToken: "s"))
        let bytes = try await files.download(appId: 1.asAppId, fileId: 1)
        XCTAssertEqual(bytes, Data([9, 8, 7]))
        let error = await assertMoziaError { try await files.download(appId: 1.asAppId, fileId: 2) }
        XCTAssertEqual(error?.status, 404)
        XCTAssertEqual(error?.code, "NOT_FOUND")
        XCTAssertEqual(error?.message, "File not found.")
    }

    // MARK: D1 — push / functions / installations

    @available(*, deprecated)
    func testPushFunctionsAndInstallationsFailLocallyWithoutARequest() async throws {
        let server = StubServer()
        let mozia = Mozia(config: server.config(sessionToken: "s"))
        let errors = [
            await assertMoziaError { try await mozia.push.register(appId: 1.asAppId, deviceToken: "tok") },
            await assertMoziaError { try await mozia.functions.invoke(appId: 1.asAppId, name: "hello", params: ["a": 1]) },
            await assertMoziaError { try await mozia.push.send(appId: 1.asAppId, payload: PushPayload(title: "t", body: "b", data: nil, userIds: nil, channels: nil)) },
        ]
        let messages = [
            "Device installation registration requires a server key and is not available to client SDKs in Mozia Core 1.0.",
            "Cloud Functions requires a server key and is not available to client SDKs in Mozia Core 1.0.",
            "Push sending requires a server key and is not available to client SDKs in Mozia Core 1.0.",
        ]
        for (error, message) in zip(errors, messages) {
            XCTAssertEqual(error?.code, "CLIENT_UNSUPPORTED")
            XCTAssertEqual(error?.status, 0)
            XCTAssertEqual(error?.message, message)
        }
        XCTAssertEqual(server.requests.count, 0, "no request may be sent")
    }

    /// No source file can send a server key: the header name does not appear anywhere in
    /// the library.
    func testNoServerKeyHeaderExistsInTheClient() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Mozia")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.range(of: "X-Mozia-Api-Key", options: .caseInsensitive) != nil, file.lastPathComponent)
        }
    }
}
