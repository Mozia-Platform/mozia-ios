import XCTest
@testable import Mozia

/// Record shapes Core 1.1.2 sends (SDK response contract §3-§5).
///
/// Root cause: `data` and `acl` were decoded as `[String: AnyCodable]` under `try?`. PHP
/// sends a map whose keys are exactly `0..n-1` as a JSON list, so a non-empty list failed
/// the dictionary decode and `try?` turned it into `[:]`: the values were lost without an
/// error. A write by a caller that may write but not read answers with a receipt that has no
/// `data`, which decoded as an ordinary empty record.
final class RecordShapeTests: XCTestCase {
    private let receiptJSON = """
    {"success":true,"data":{"id":9,"app_id":1,"collection_id":2,"readable":false,
      "created_at":"2026-11-29T10:00:00.000000Z","updated_at":"2026-11-29T10:00:00.000000Z"}}
    """

    private func record(_ json: String) throws -> MoziaRecord {
        try JSONDecoder().decode(MoziaRecord.self, from: Data(json.utf8))
    }

    private func row(_ id: Int, data: String, extra: String = "") -> String {
        #"{"id":\#(id),"app_id":1,"collection_id":2,"data":\#(data),\#(extra)"created_at":"c","updated_at":"u"}"#
    }

    func testCreateReceiptDecodesAsUnreadableWithEmptyData() async throws {
        let body = receiptJSON
        let server = StubServer { _ in .json(201, body) }
        let records = RecordsAPI(config: server.config(sessionToken: "s"))

        let receipt = try await records.create(appId: 1.asAppId, collectionId: 2, data: ["title": "t"]).data
        XCTAssertFalse(receipt.readable)
        XCTAssertEqual(receipt.id, 9)
        XCTAssertEqual(receipt.appId, 1)
        XCTAssertEqual(receipt.collectionId, 2)
        XCTAssertTrue(receipt.data.isEmpty)
        XCTAssertNil(receipt.acl)
        XCTAssertNil(receipt.isOwner)
        XCTAssertNil(receipt.createdBy)
        XCTAssertEqual(receipt.createdAt, "2026-11-29T10:00:00.000000Z")
    }

    func testUpdateAndPatchReceiptsDecodeTheSameWay() async throws {
        let body = receiptJSON
        let server = StubServer { _ in .json(200, body) }
        let records = RecordsAPI(config: server.config(sessionToken: "s"))

        let updated = try await records.update(appId: 1.asAppId, collectionId: 2, recordId: 9, data: ["t": 1]).data
        let patched = try await records.patch(appId: 1.asAppId, collectionId: 2, recordId: 9, data: ["t": 1]).data
        XCTAssertFalse(updated.readable)
        XCTAssertTrue(updated.data.isEmpty)
        XCTAssertFalse(patched.readable)
        XCTAssertTrue(patched.data.isEmpty)
        XCTAssertEqual(server.requests.map(\.method), ["PUT", "PATCH"])
    }

    func testReadableCreateBodyKeepsItsData() async throws {
        let body = #"{"success":true,"data":"# + row(3, data: #"{"title":"t","n":2}"#) + "}"
        let server = StubServer { _ in .json(201, body) }
        let records = RecordsAPI(config: server.config(sessionToken: "s"))

        let record = try await records.create(appId: 1.asAppId, collectionId: 2, data: ["title": "t", "n": 2]).data
        XCTAssertTrue(record.readable)
        XCTAssertEqual(record.data.mapValues(\.jsonValue), ["title": "t", "n": 2])
    }

    func testOnlyTheBooleanFalseIsAReceipt() throws {
        XCTAssertTrue(try record(row(1, data: #"{"t":1}"#)).readable, "no flag: readable")
        XCTAssertTrue(try record(row(1, data: "{}", extra: #""readable":true,"#)).readable)
        XCTAssertTrue(try record(row(1, data: "{}", extra: #""readable":"false","#)).readable)
        XCTAssertTrue(try record(row(1, data: "{}", extra: #""readable":null,"#)).readable)
        XCTAssertFalse(try record(row(1, data: "{}", extra: #""readable":false,"#)).readable)
    }

    func testMemberwiseInitDefaultsToReadable() {
        let record = MoziaRecord(id: 1, collectionId: 2, data: [:], createdAt: "c", updatedAt: "u")
        XCTAssertTrue(record.readable)
        XCTAssertFalse(MoziaRecord(id: 1, collectionId: 2, data: [:], createdAt: "c", updatedAt: "u",
                                   readable: false).readable)
    }

    func testEmptyListDataIsAnEmptyObject() throws {
        XCTAssertTrue(try record(row(1, data: "[]")).data.isEmpty)
    }

    func testNonEmptyListDataIsKeyedByIndexWithoutLosingValues() throws {
        let data = try record(row(1, data: #"["a",null,{"k":2}]"#)).data
        XCTAssertEqual(Set(data.keys), ["0", "1", "2"])
        XCTAssertEqual(data["0"]?.jsonValue, "a")
        XCTAssertEqual(data["1"]?.jsonValue, JSONValue.null)
        XCTAssertEqual(data["2"]?.jsonValue, ["k": 2])
    }

    func testNumericStringKeysStayStringKeys() throws {
        let data = try record(row(1, data: #"{"10":"a","1":"b"}"#)).data
        XCTAssertEqual(data.mapValues(\.jsonValue), ["10": "a", "1": "b"])
    }

    func testNestedValuesAreNotTouched() throws {
        let data = try record(row(1, data: #"{"tags":[],"m":["x"]}"#)).data
        XCTAssertEqual(data["tags"]?.jsonValue, JSONValue.array([]))
        XCTAssertEqual(data["m"]?.jsonValue, ["x"])
    }

    func testAbsentNullOrScalarDataIsAnEmptyObject() throws {
        XCTAssertTrue(try record(#"{"id":1,"collection_id":2,"created_at":"c","updated_at":"u"}"#).data.isEmpty)
        XCTAssertTrue(try record(row(1, data: "null")).data.isEmpty)
        XCTAssertTrue(try record(row(1, data: #""oops""#)).data.isEmpty)
    }

    func testAclListBecomesAnObjectNullStaysNilMembersAsSent() throws {
        XCTAssertEqual(try record(row(1, data: "{}", extra: #""acl":[],"#)).acl?.isEmpty, true)
        XCTAssertNil(try record(row(1, data: "{}", extra: #""acl":null,"#)).acl)
        let acl = try record(row(1, data: "{}", extra: #""acl":{"read":{"app_users":[3]},"field_access":[]},"#)).acl
        XCTAssertEqual(acl?["read"]?.jsonValue, ["app_users": [3]])
        XCTAssertEqual(acl?["field_access"]?.jsonValue, JSONValue.array([]), "nested ACL members are not rewritten")
    }

    func testOneListShapedRowDoesNotFailThePage() throws {
        let page = """
        {"success":true,"data":[\(row(1, data: #"{"title":"alpha"}"#)),\(row(2, data: "[]")),\(row(3, data: #"["zero","one"]"#))],
         "meta":{"total":3,"limit":20,"skip":0}}
        """
        let decoded = try JSONDecoder().decode(PaginatedResponse<MoziaRecord>.self, from: Data(page.utf8))
        XCTAssertEqual(decoded.data.count, 3)
        XCTAssertEqual(decoded.data[0].data["title"]?.jsonValue, "alpha")
        XCTAssertTrue(decoded.data[1].data.isEmpty)
        XCTAssertEqual(decoded.data[2].data.mapValues(\.jsonValue), ["0": "zero", "1": "one"])
        XCTAssertEqual(decoded.meta?.total, 3)
    }

    func testRealtimeListDataIsKeyedByIndex() throws {
        let listed = #"{"type":"record.updated","collection_id":4,"record":{"id":9,"data":["a","b"]},"timestamp":"x"}"#
        let empty = #"{"type":"record.updated","collection_id":4,"record":{"id":9,"data":[]},"timestamp":"x"}"#
        let removed = #"{"type":"record.removed","collection_id":4,"record":{"id":9},"timestamp":"x"}"#
        let decoder = JSONDecoder()

        let event = try decoder.decode(LiveQueryEventPayload.self, from: Data(listed.utf8))
        XCTAssertEqual(event.record.data.mapValues(\.jsonValue), ["0": "a", "1": "b"])
        XCTAssertEqual(event.moziaRecord.data.mapValues(\.jsonValue), ["0": "a", "1": "b"])
        XCTAssertTrue(try decoder.decode(LiveQueryEventPayload.self, from: Data(empty.utf8)).record.data.isEmpty)
        XCTAssertTrue(try decoder.decode(LiveQueryEventPayload.self, from: Data(removed.utf8)).record.data.isEmpty)
    }

    func testNullTimestampsDecodeAsEmptyStringsOnShowPageAndRealtime() throws {
        let nullStamps = #"{"id":1,"app_id":1,"collection_id":2,"data":{"t":1},"created_at":null,"updated_at":null}"#
        let shown = try record(nullStamps)
        XCTAssertEqual(shown.createdAt, "")
        XCTAssertEqual(shown.updatedAt, "")

        let page = #"{"success":true,"data":["# + nullStamps + "," + row(2, data: "{}") + "]}"
        let decoded = try JSONDecoder().decode(PaginatedResponse<MoziaRecord>.self, from: Data(page.utf8))
        XCTAssertEqual(decoded.data.map(\.id), [1, 2])

        let event = #"{"type":"record.updated","collection_id":2,"record":{"id":1,"data":{},"created_at":null,"updated_at":null},"timestamp":"x"}"#
        let payload = try JSONDecoder().decode(LiveQueryEventPayload.self, from: Data(event.utf8))
        XCTAssertNil(payload.record.createdAt)
        XCTAssertEqual(payload.moziaRecord.createdAt, "")
    }

    func testRelationDeleteRestrictedKeepsItsCode() async throws {
        let server = StubServer { _ in
            .json(409, #"{"success":false,"message":"Record is still referenced.","code":"RELATION_DELETE_RESTRICTED"}"#)
        }
        let error = await assertMoziaError {
            try await RecordsAPI(config: server.config(sessionToken: "s")).delete(appId: 1.asAppId, collectionId: 2, recordId: 3)
        }
        XCTAssertEqual(error?.status, 409)
        XCTAssertEqual(error?.code, "RELATION_DELETE_RESTRICTED")
    }

    func testCodelessConflictFallsBackToConflict() async throws {
        let server = StubServer { _ in .json(409, "") }
        let error = await assertMoziaError {
            try await RecordsAPI(config: server.config(sessionToken: "s")).delete(appId: 1.asAppId, collectionId: 2, recordId: 3)
        }
        XCTAssertEqual(error?.status, 409)
        XCTAssertEqual(error?.code, "CONFLICT")
    }

    func testEmptyCodeFallsBackToTheStatusTable() async throws {
        let server = StubServer { _ in .json(409, #"{"success":false,"message":"Conflict.","code":""}"#) }
        let error = await assertMoziaError {
            try await RecordsAPI(config: server.config(sessionToken: "s")).delete(appId: 1.asAppId, collectionId: 2, recordId: 3)
        }
        XCTAssertEqual(error?.code, "CONFLICT")
        XCTAssertEqual(error?.message, "Conflict.")
    }
}
