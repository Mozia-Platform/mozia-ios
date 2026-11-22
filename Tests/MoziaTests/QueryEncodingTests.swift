import XCTest
@testable import Mozia

/// E2 / IOS-P1-2: `where` was encoded with `.urlQueryAllowed` (leaving `&`, `=`, `+`) and
/// `order`/`cursor` not at all, so PHP's parse_str truncated `where` at `&` and turned `+`
/// into a space. Pre-fix log: mozia-ios-logs/02-prefix-E2-query-encoding.log.
///
/// Every expectation is the byte-exact query string on the wire. Core reads it with PHP's
/// query parser (`RecordQueryParser::fromRequest`: where JSON, filter[], order, limit, skip,
/// cursor, cursorDirection, includeTotal); `scripts/verify-query-encoding.php` decodes these
/// literal strings with parse_str to prove they round-trip.
final class QueryEncodingTests: XCTestCase {
    private func sentQuery(_ params: QueryParams, file: StaticString = #filePath, line: UInt = #line) async throws -> String? {
        let server = StubServer { _ in .json(200, #"{"data":[],"meta":{"limit":20,"skip":0}}"#) }
        let records = RecordsAPI(config: server.config())
        _ = try await records.query(appId: 1.asAppId, collectionId: 2, params: params)
        XCTAssertEqual(server.requests.count, 1, file: file, line: line)
        XCTAssertEqual(server.requests.first?.path, "/api/apps/1/collections/2/records", file: file, line: line)
        return server.requests.first?.rawQuery
    }

    func testReservedCharactersInWhereAreEncodedNotTruncated() async throws {
        let q = try await sentQuery(QueryParams(where: ["name": "a&b+c=d"]))
        XCTAssertEqual(q, "where=%7B%22name%22%3A%22a%26b%2Bc%3Dd%22%7D")
    }

    func testEveryReservedCharacter() async throws {
        let q = try await sentQuery(QueryParams(where: ["t": "& = + ? # / %"]))
        XCTAssertEqual(q, "where=%7B%22t%22%3A%22%26%20%3D%20%2B%20%3F%20%23%20%2F%20%25%22%7D")
    }

    func testSpacesAreEncodedAsPercent20() async throws {
        let q = try await sentQuery(QueryParams(where: ["t": "a b"]))
        XCTAssertEqual(q, "where=%7B%22t%22%3A%22a%20b%22%7D")
    }

    func testUnicodeAndArabicAreUTF8PercentEncoded() async throws {
        let q = try await sentQuery(QueryParams(where: ["t": "مرحبا é"]))
        XCTAssertEqual(q, "where=%7B%22t%22%3A%22%D9%85%D8%B1%D8%AD%D8%A8%D8%A7%20%C3%A9%22%7D")
    }

    func testArraysNestedObjectsNullNumbersAndBooleans() async throws {
        let q = try await sentQuery(QueryParams(where: [
            "$or": [["a": 1], ["b": ["$gt": 2.5]]],
            "c": NSNull(),
            "d": true,
            "e": ["$in": ["x", "y"]],
        ]))
        XCTAssertEqual(q, "where=%7B%22%24or%22%3A%5B%7B%22a%22%3A1%7D%2C%7B%22b%22%3A%7B%22%24gt%22%3A2.5%7D%7D%5D%2C%22c%22%3Anull%2C%22d%22%3Atrue%2C%22e%22%3A%7B%22%24in%22%3A%5B%22x%22%2C%22y%22%5D%7D%7D")
    }

    func testPercentSignsAreEncodedExactlyOnce() async throws {
        let q = try await sentQuery(QueryParams(where: ["p": "%41%2B"], cursor: "%3D"))
        XCTAssertEqual(q, "where=%7B%22p%22%3A%22%2541%252B%22%7D&cursor=%253D")
    }

    func testFiltersUseBracketNamesSortedByField() async throws {
        let q = try await sentQuery(QueryParams(filters: ["status": "a&b", "name": "x y"]))
        XCTAssertEqual(q, "filter%5Bname%5D=x%20y&filter%5Bstatus%5D=a%26b")
    }

    func testOrderLimitSkip() async throws {
        let q = try await sentQuery(QueryParams(order: "-createdAt,title", limit: 10, skip: 5))
        XCTAssertEqual(q, "order=-createdAt%2Ctitle&limit=10&skip=5")
    }

    func testCursorWithBase64CharactersAndDirection() async throws {
        let q = try await sentQuery(QueryParams(cursor: "eyJpZCI6MX0+/==", cursorDirection: "before"))
        XCTAssertEqual(q, "cursor=eyJpZCI6MX0%2B%2F%3D%3D&cursorDirection=before")
    }

    func testIncludeTotalIsSentWhenSet() async throws {
        let off = try await sentQuery(QueryParams(includeTotal: false))
        let on = try await sentQuery(QueryParams(includeTotal: true))
        XCTAssertEqual(off, "includeTotal=false")
        XCTAssertEqual(on, "includeTotal=true")
    }

    func testAllParametersInTheirFixedOrder() async throws {
        let q = try await sentQuery(QueryParams(
            where: ["n": 1], order: "title", limit: 3, skip: 0, cursor: "c+", cursorDirection: "after",
            includeTotal: false, filters: ["k": "v"]))
        XCTAssertEqual(q, "where=%7B%22n%22%3A1%7D&filter%5Bk%5D=v&order=title&limit=3&skip=0&cursor=c%2B&cursorDirection=after&includeTotal=false")
    }

    func testNoParametersMeansNoQueryString() async throws {
        let server = StubServer { _ in .json(200, #"{"data":[]}"#) }
        _ = try await RecordsAPI(config: server.config()).query(appId: 1.asAppId, collectionId: 2)
        XCTAssertNil(server.requests.first?.rawQuery)
        XCTAssertFalse(server.requests.first?.url.absoluteString.contains("?") ?? true)
    }

    func testInvalidWhereValueThrowsBeforeSending() async throws {
        let server = StubServer()
        let error = await assertMoziaError {
            try await RecordsAPI(config: server.config()).query(appId: 1.asAppId, collectionId: 2,
                params: QueryParams(where: ["when": Date()]))
        }
        XCTAssertEqual(error?.code, "INVALID_JSON_VALUE")
        XCTAssertEqual(server.requests.count, 0)
    }

    func testNumericStringAppIdIsAccepted() async throws {
        let server = StubServer { _ in .json(200, #"{"data":[]}"#) }
        _ = try await RecordsAPI(config: server.config()).query(appId: "42".asAppId, collectionId: 2)
        XCTAssertEqual(server.requests.first?.path, "/api/apps/42/collections/2/records")
    }

    /// Core 1.0 answers a non-numeric `{app}` with a code-less HTTP 500, so the SDK refuses
    /// it on the device.
    func testNonNumericAppIdIsRefusedLocally() async throws {
        let server = StubServer()
        for slug in ["my-app", "my app/x", "", "4 2", "٤٢"] {
            let error = await assertMoziaError {
                try await RecordsAPI(config: server.config()).query(appId: slug.asAppId, collectionId: 2)
            }
            XCTAssertEqual(error?.code, "INVALID_ARGUMENT", slug)
            XCTAssertEqual(error?.status, 0, slug)
            let authError = await assertMoziaError { try await AuthAPI(config: server.config()).me(appId: slug.asAppId) }
            XCTAssertEqual(authError?.code, "INVALID_ARGUMENT", slug)
            let fileError = await assertMoziaError {
                try await FilesAPI(config: server.config(sessionToken: "s")).download(appId: slug.asAppId, fileId: 1)
            }
            XCTAssertEqual(fileError?.code, "INVALID_ARGUMENT", slug)
        }
        XCTAssertEqual(server.requests.count, 0)
        // The public path helper still percent-encodes whatever it is given.
        XCTAssertEqual(appPath(appId: "my app/x".asAppId, path: "/x"), "/api/apps/my%20app%2Fx/x")
    }

    func testFileListQuery() async throws {
        let server = StubServer { _ in .json(200, #"{"data":[],"meta":{"total":0,"limit":5,"skip":10}}"#) }
        _ = try await FilesAPI(config: server.config(sessionToken: "s")).list(appId: 1.asAppId, limit: 5, skip: 10)
        XCTAssertEqual(server.requests.first?.rawQuery, "limit=5&skip=10")
    }
}
