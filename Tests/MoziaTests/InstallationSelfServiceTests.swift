import XCTest
@testable import Mozia

/// Wire-level contract for Core 1.3.0 self-service push installations (`me/installation`):
/// REST shape, session auth, the masked response model, ownership conflicts, and the
/// SDK-local pre-flight (empty token, missing session).
final class InstallationSelfServiceTests: XCTestCase {
    private let registered = #"""
    {"success":true,"data":{"id":10,"app_id":1,"device_token_suffix":"abcdef","device_type":"ios","app_user_id":5,"push_type":"apns","app_version":"1.2.3","locale":"en-US","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-02T00:00:00Z"}}
    """#

    private func api(_ server: StubServer, session: String? = "sess-1") -> InstallationsAPI {
        InstallationsAPI(config: server.config(sessionToken: session, appKey: "mz_client_abc"))
    }

    // MARK: Register (POST)

    func testRegisterPostsTheSelfInstallationWithSessionAuthAndNoAppUserId() async throws {
        let body = registered
        let server = StubServer { _ in .json(201, body) }
        let installation = try await api(server).register(
            appId: 1.asAppId, deviceToken: "RAW-APNS-TOKEN", deviceType: .ios,
            pushType: .apns, appVersion: "1.2.3", locale: "en-US")

        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/api/apps/1/me/installation")
        XCTAssertEqual(req.header("X-Mozia-App-Key"), "mz_client_abc")
        XCTAssertEqual(req.header("X-Mozia-Session-Token"), "sess-1")
        XCTAssertNil(req.header("X-Mozia-Api-Key"), "a client never sends a server key")
        XCTAssertEqual(req.header("Content-Type"), "application/json")

        let json = try XCTUnwrap(req.json)
        XCTAssertEqual(json["device_token"]?.stringValue, "RAW-APNS-TOKEN")
        XCTAssertEqual(json["device_type"]?.stringValue, "ios")
        XCTAssertEqual(json["push_type"]?.stringValue, "apns")
        XCTAssertEqual(json["app_version"]?.stringValue, "1.2.3")
        XCTAssertEqual(json["locale"]?.stringValue, "en-US")
        XCTAssertNil(json["app_user_id"], "the owner comes from the session; the client never sends app_user_id")

        XCTAssertEqual(installation.id, 10)
        XCTAssertEqual(installation.appId, 1)
        XCTAssertEqual(installation.deviceTokenSuffix, "abcdef")
        XCTAssertEqual(installation.appUserId, 5)
        XCTAssertEqual(installation.pushType, "apns")
    }

    func testRegisterOmitsAbsentOptionalFieldsAndDefaultsDeviceTypeToIOS() async throws {
        let body = registered
        let server = StubServer { _ in .json(201, body) }
        _ = try await api(server).register(appId: 1.asAppId, deviceToken: "tok")
        let json = try XCTUnwrap(server.requests.first?.json)
        XCTAssertEqual(json["device_type"]?.stringValue, "ios")
        XCTAssertNil(json["push_type"])
        XCTAssertNil(json["app_version"])
        XCTAssertNil(json["locale"])
    }

    func testInstallationModelDecodesAMaskedOrNullSuffixAndNeverARawToken() async throws {
        let server = StubServer { _ in .json(201, #"{"success":true,"data":{"id":1,"app_id":1,"device_token_suffix":null,"device_type":"android"}}"#) }
        let installation = try await api(server).register(appId: 1.asAppId, deviceToken: "tok", deviceType: .android)
        XCTAssertNil(installation.deviceTokenSuffix)
        // The model has no raw-token field at all; its description cannot leak one.
        XCTAssertFalse("\(installation)".contains("tok"))
    }

    // MARK: Rotate / metadata (PATCH)

    func testUpdateTokenPatchesOnlyTheDeviceToken() async throws {
        let body = registered
        let server = StubServer { _ in .json(200, body) }
        _ = try await api(server).updateToken(appId: 1.asAppId, deviceToken: "NEW-TOKEN")
        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.method, "PATCH")
        XCTAssertEqual(req.path, "/api/apps/1/me/installation")
        XCTAssertEqual(String(decoding: req.body, as: UTF8.self), #"{"device_token":"NEW-TOKEN"}"#)
    }

    func testUpdateMetadataPatchesOnlyTheGivenFields() async throws {
        let body = registered
        let server = StubServer { _ in .json(200, body) }
        _ = try await api(server).updateMetadata(appId: 1.asAppId, appVersion: "2.0.0", locale: "fr-FR")
        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.method, "PATCH")
        XCTAssertEqual(String(decoding: req.body, as: UTF8.self), #"{"app_version":"2.0.0","locale":"fr-FR"}"#)
    }

    func testUpdateMetadataWithNothingToChangeFailsLocally() async throws {
        let server = StubServer()
        let error = await assertMoziaError { try await api(server).updateMetadata(appId: 1.asAppId) }
        XCTAssertEqual(error?.code, "INVALID_ARGUMENT")
        XCTAssertEqual(error?.status, 0)
        XCTAssertEqual(server.requests.count, 0)
    }

    // MARK: Remove (DELETE)

    func testRemoveDeletesTheSelfInstallation() async throws {
        let server = StubServer { _ in .json(200, #"{"success":true,"message":"Installation removed."}"#) }
        let response = try await api(server).remove(appId: 1.asAppId)
        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.method, "DELETE")
        XCTAssertEqual(req.path, "/api/apps/1/me/installation")
        XCTAssertEqual(req.header("X-Mozia-Session-Token"), "sess-1")
        XCTAssertEqual(response.success, true)
        XCTAssertEqual(response.message, "Installation removed.")
    }

    // MARK: Ownership / auth errors

    func testOwnershipConflictOnRegisterMapsToTheServerCode() async throws {
        let server = StubServer { _ in .json(409, #"{"success":false,"message":"This device belongs to another user.","code":"INSTALLATION_OWNERSHIP_CONFLICT"}"#) }
        let error = await assertMoziaError { try await api(server).register(appId: 1.asAppId, deviceToken: "tok") }
        XCTAssertEqual(error?.status, 409)
        XCTAssertEqual(error?.code, "INSTALLATION_OWNERSHIP_CONFLICT")
    }

    func testTokenConflictOnRotateMapsToTheServerCode() async throws {
        let server = StubServer { _ in .json(409, #"{"success":false,"message":"That token names another device.","code":"INSTALLATION_TOKEN_CONFLICT"}"#) }
        let error = await assertMoziaError { try await api(server).updateToken(appId: 1.asAppId, deviceToken: "tok") }
        XCTAssertEqual(error?.code, "INSTALLATION_TOKEN_CONFLICT")
    }

    func testExpiredSessionMapsToUnauthenticated() async throws {
        let server = StubServer { _ in .json(401, #"{"success":false,"message":"Unauthenticated.","code":"UNAUTHENTICATED"}"#) }
        let error = await assertMoziaError { try await api(server).register(appId: 1.asAppId, deviceToken: "tok") }
        XCTAssertEqual(error?.status, 401)
        XCTAssertEqual(error?.code, "UNAUTHENTICATED")
    }

    func testNonAppUserPrincipalForbiddenIsMappedEvenWhenCodeLess() async throws {
        let server = StubServer { _ in .json(403, #"{"success":false,"message":"Only app users may manage their installation."}"#) }
        let error = await assertMoziaError { try await api(server).remove(appId: 1.asAppId) }
        XCTAssertEqual(error?.status, 403)
        XCTAssertEqual(error?.code, "FORBIDDEN")
    }

    // MARK: SDK-local pre-flight (no request)

    func testMissingSessionFailsLocallyWithUnauthenticatedAndSendsNothing() async throws {
        let server = StubServer()
        let anon = api(server, session: nil)
        let errors = [
            await assertMoziaError { try await anon.register(appId: 1.asAppId, deviceToken: "tok") },
            await assertMoziaError { try await anon.updateToken(appId: 1.asAppId, deviceToken: "tok") },
            await assertMoziaError { try await anon.updateMetadata(appId: 1.asAppId, locale: "en") },
            await assertMoziaError { try await anon.remove(appId: 1.asAppId) },
        ]
        for error in errors {
            XCTAssertEqual(error?.code, "UNAUTHENTICATED")
            XCTAssertEqual(error?.status, 0)
        }
        XCTAssertEqual(server.requests.count, 0, "no request may leave the device without a session")
    }

    func testEmptyTokenFailsLocallyWithInvalidArgumentAndSendsNothing() async throws {
        let server = StubServer()
        let errors = [
            await assertMoziaError { try await api(server).register(appId: 1.asAppId, deviceToken: "") },
            await assertMoziaError { try await api(server).updateToken(appId: 1.asAppId, deviceToken: "") },
            await assertMoziaError { try await api(server).updateMetadata(appId: 1.asAppId, deviceToken: "") },
        ]
        for error in errors {
            XCTAssertEqual(error?.code, "INVALID_ARGUMENT")
            XCTAssertEqual(error?.status, 0)
        }
        XCTAssertEqual(server.requests.count, 0)
    }

    func testANonNumericAppIdIsStillRefusedLocally() async throws {
        let server = StubServer()
        let error = await assertMoziaError {
            try await api(server).register(appId: "slug".asAppId, deviceToken: "tok")
        }
        XCTAssertEqual(error?.code, "INVALID_ARGUMENT")
        XCTAssertEqual(server.requests.count, 0)
    }
}
