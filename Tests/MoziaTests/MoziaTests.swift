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
}
