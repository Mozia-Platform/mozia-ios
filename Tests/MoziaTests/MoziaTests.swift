import XCTest
@testable import Mozia

final class MoziaTests: XCTestCase {
    func testAppPath() {
        XCTAssertEqual(appPath(appId: 1.asAppId, path: "/auth/login"), "/api/apps/1/auth/login")
        XCTAssertEqual(appPath(appId: "my-app".asAppId, path: "/collections/1/records"), "/api/apps/my-app/collections/1/records")
    }

    func testMoziaConfig() {
        let config = MoziaConfig(serverURL: "https://your-mozia-server.com", appKey: "key")
        XCTAssertEqual(config.serverURL, "https://your-mozia-server.com")
        XCTAssertEqual(config.appKey, "key")
        XCTAssertNil(config.sessionToken)
    }

    func testMoziaClient() {
        let config = MoziaConfig(serverURL: "https://your-mozia-server.com", appKey: "key")
        let mozia = Mozia(config: config)
        XCTAssertNotNil(mozia.auth)
        XCTAssertNotNil(mozia.records)
        XCTAssertNotNil(mozia.files)
        XCTAssertNotNil(mozia.push)
        XCTAssertNotNil(mozia.functions)
    }

    func testQueryParamsSupportFrozenContractFields() {
        let params = QueryParams(
            where: ["status": "active"],
            order: "-createdAt",
            limit: 10,
            skip: 5,
            cursor: "opaque-token",
            cursorDirection: "before",
            includeTotal: false
        )

        XCTAssertEqual(params.order, "-createdAt")
        XCTAssertEqual(params.limit, 10)
        XCTAssertEqual(params.skip, 5)
        XCTAssertEqual(params.cursor, "opaque-token")
        XCTAssertEqual(params.cursorDirection, "before")
        XCTAssertEqual(params.includeTotal, false)
    }

    func testMoziaErrorSupportsOptionalCode() {
        let error = MoziaError(message: "Quota exceeded", status: 429, code: "RATE_LIMIT")
        XCTAssertEqual(error.message, "Quota exceeded")
        XCTAssertEqual(error.status, 429)
        XCTAssertEqual(error.code, "RATE_LIMIT")
    }

    func testLiveQueryRemovalPayloadDoesNotRequireRecordData() throws {
        let payload = """
        {
          "type": "record.removed",
          "collection_id": 4,
          "record": {"id": 9},
          "timestamp": "2026-10-26T12:00:00Z"
        }
        """.data(using: .utf8)!

        let event = try JSONDecoder().decode(LiveQueryEventPayload.self, from: payload)

        XCTAssertEqual(event.type, LiveQueryEventType.removed.rawValue)
        XCTAssertEqual(event.record.id, 9)
        XCTAssertTrue(event.record.data.isEmpty)
    }

    func testFilePayloadDoesNotRequirePrivateStoragePath() throws {
        let payload = """
        {
          "id": 7,
          "app_id": 3,
          "filename": "report.pdf",
          "mime_type": "application/pdf",
          "size": 4096,
          "created_at": "2026-10-26T12:00:00Z"
        }
        """.data(using: .utf8)!

        let file = try JSONDecoder().decode(File.self, from: payload)

        XCTAssertEqual(file.id, 7)
        XCTAssertNil(file.path)
    }
}

// MARK: - FIX-02C signup contract

/// The server validates signup with `name`, `email`, `password` and `confirmed`, so the
/// exact encoded body matters: a missing `password_confirmation` is a 422, not a soft
/// warning. These assert what actually goes on the wire.
final class SignupContractTests: XCTestCase {
    private func encoded(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testSignupEncodesExactlyTheFieldsTheServerValidates() throws {
        let params = SignupParams(
            name: "Ada Lovelace",
            email: "ada@example.test",
            password: "correct-horse",
            passwordConfirmation: "correct-horse"
        )

        let body = try encoded(params)

        XCTAssertEqual(body["name"] as? String, "Ada Lovelace")
        XCTAssertEqual(body["email"] as? String, "ada@example.test")
        XCTAssertEqual(body["password"] as? String, "correct-horse")
        XCTAssertEqual(body["password_confirmation"] as? String, "correct-horse")
        XCTAssertNil(body["device_info"])
    }

    func testPasswordConfirmationIsSentUnderItsWireName() throws {
        let params = SignupParams(
            name: "Ada",
            email: "ada@example.test",
            password: "correct-horse",
            passwordConfirmation: "correct-horse"
        )

        let body = try encoded(params)

        // The whole defect was that this key never reached the server.
        XCTAssertNotNil(body["password_confirmation"])
        XCTAssertNil(body["passwordConfirmation"])
    }

    func testMismatchedConfirmationIsSentAsGiven() throws {
        let params = SignupParams(
            name: "Ada",
            email: "ada@example.test",
            password: "correct-horse",
            passwordConfirmation: "something-else"
        )

        let body = try encoded(params)

        // The SDK must not paper over a mismatch by copying password across.
        XCTAssertEqual(body["password"] as? String, "correct-horse")
        XCTAssertEqual(body["password_confirmation"] as? String, "something-else")
    }

    func testNoLegacyUsernameOrDataFieldIsSent() throws {
        let params = SignupParams(
            name: "Ada",
            email: "ada@example.test",
            password: "correct-horse",
            passwordConfirmation: "correct-horse"
        )

        let body = try encoded(params)

        // These were the fields the SDK used to send, and the server never accepted them.
        XCTAssertNil(body["username"])
        XCTAssertNil(body["data"])
    }

    func testDeviceInfoIsEncodedAsSnakeCase() throws {
        let params = SignupParams(
            name: "Ada",
            email: "ada@example.test",
            password: "correct-horse",
            passwordConfirmation: "correct-horse",
            deviceInfo: DeviceInfo(deviceName: "iPhone 15", os: "iOS 17", browser: nil)
        )

        let body = try encoded(params)
        let device = try XCTUnwrap(body["device_info"] as? [String: Any])

        XCTAssertEqual(device["device_name"] as? String, "iPhone 15")
        XCTAssertEqual(device["os"] as? String, "iOS 17")
        XCTAssertNil(device["deviceName"])
    }

    func testLoginEncodesEmailAndPasswordOnly() throws {
        let params = LoginParams(email: "ada@example.test", password: "correct-horse")

        let body = try encoded(params)

        XCTAssertEqual(body["email"] as? String, "ada@example.test")
        XCTAssertEqual(body["password"] as? String, "correct-horse")
        XCTAssertNil(body["username"])
    }
}
