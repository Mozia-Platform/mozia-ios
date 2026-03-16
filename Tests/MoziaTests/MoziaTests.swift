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
}
