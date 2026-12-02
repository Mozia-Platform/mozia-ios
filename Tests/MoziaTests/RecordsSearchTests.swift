import XCTest
@testable import Mozia

/// Regression coverage for `RecordsAPI.search` (1.1.1). The 1.1.0 release shipped
/// `search()` building `[URLQueryItem]` while `request()`/`makeURL()` take
/// `[(String, String)]`, so the package did not compile. These tests lock the
/// wire shape: `GET /search` with `q` plus the optional, snake-cased parameters.
final class RecordsSearchTests: XCTestCase {
    private let pageBody = #"{"data":[],"meta":{"current_page":1,"last_page":1,"per_page":20,"total":0}}"#

    func testSearchIssuesAGetToTheSearchPathWithQueryOnly() async throws {
        let server = StubServer { _ in .json(200, self.pageBody) }
        _ = try await RecordsAPI(config: server.config(sessionToken: "s"))
            .search(appId: 1.asAppId, q: "hello world")
        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.method, "GET")
        XCTAssertEqual(req.path, "/api/apps/1/search")
        XCTAssertEqual(req.rawQuery, "q=hello%20world")
    }

    func testSearchAppendsLimitSkipAndSnakeCasedCollectionId() async throws {
        let server = StubServer { _ in .json(200, self.pageBody) }
        _ = try await RecordsAPI(config: server.config(sessionToken: "s"))
            .search(appId: 1.asAppId, q: "q", limit: 10, skip: 5, collectionId: 3)
        let req = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(req.rawQuery, "q=q&limit=10&skip=5&collection_id=3")
    }
}
