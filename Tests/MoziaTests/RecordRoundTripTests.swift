import XCTest
@testable import Mozia

/// E1 / IOS-P1-3: passing `record.data` back into a write raised NSInvalidArgumentException
/// inside JSONSerialization ("Invalid type in JSON write (__SwiftValue)"), which Swift cannot
/// catch: the app terminated. Pre-fix log: mozia-ios-logs/03-prefix-E1-roundtrip-crash.log.
final class RecordRoundTripTests: XCTestCase {
    private let recordJSON = """
    {"data":{"id":11,"app_id":3,"collection_id":2,
      "data":{"title":"t","n":1,"ratio":1.5,"ok":true,"none":null,"tags":["a",2,false,null],
              "meta":{"nested":{"deep":[{"x":"y"}]},"empty":{}},"emptyList":[]},
      "acl":{"read":{"app_users":[7]},"write":{"app_users":[7]}},
      "is_owner":true,"created_by":7,
      "created_at":"2026-11-22T10:00:00.000000Z","updated_at":"2026-11-22T10:00:00.000000Z"}}
    """

    func testDecodedRecordExposesAclOwnershipAndApp() throws {
        let record = try JSONDecoder().decode(RecordResponse.self, from: Data(recordJSON.utf8)).data
        XCTAssertEqual(record.appId, 3)
        XCTAssertEqual(record.isOwner, true)
        XCTAssertEqual(record.createdBy, 7)
        XCTAssertEqual(record.acl?["read"]?.jsonValue, ["app_users": [7]])
    }

    func testRecordWithoutAclOrOwnershipStillDecodes() throws {
        let json = #"{"id":1,"collection_id":2,"data":[],"created_at":"c","updated_at":"u"}"#
        let record = try JSONDecoder().decode(MoziaRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.acl)
        XCTAssertNil(record.isOwner)
        XCTAssertTrue(record.data.isEmpty, "PHP's empty array [] is an empty object")
    }

    func testRecordDataRoundTripsThroughUpdateUnchanged() async throws {
        let body = recordJSON
        let server = StubServer { _ in .json(200, body) }
        let records = RecordsAPI(config: server.config(sessionToken: "s"))
        let record = try JSONDecoder().decode(RecordResponse.self, from: Data(recordJSON.utf8)).data

        _ = try await records.update(appId: 1.asAppId, collectionId: 2, recordId: 11, data: record.data)
        _ = try await records.create(appId: 1.asAppId, collectionId: 2, data: record.data, acl: record.acl)
        _ = try await records.patch(appId: 1.asAppId, collectionId: 2, recordId: 11, data: record.data)

        let original = try JSONDecoder().decode(JSONValue.self, from: Data(recordJSON.utf8))["data"]?["data"]
        XCTAssertEqual(server.requests.count, 3)
        for sent in server.requests {
            XCTAssertEqual(sent.json?["data"], original, "\(sent.method) changed the data")
        }
        XCTAssertEqual(server.requests[1].json?["acl"], ["read": ["app_users": [7]], "write": ["app_users": [7]]])
        XCTAssertEqual(server.requests.map(\.method), ["PUT", "POST", "PATCH"])
    }

    func testRecordDataValuesAsFoundationTypesAlsoRoundTrip() async throws {
        let body = recordJSON
        let server = StubServer { _ in .json(200, body) }
        let records = RecordsAPI(config: server.config(sessionToken: "s"))
        let record = try JSONDecoder().decode(RecordResponse.self, from: Data(recordJSON.utf8)).data
        // The pre-0.2.0 idiom: unwrap every AnyCodable to its Foundation value.
        let unwrapped = record.data.mapValues(\.value)
        _ = try await records.update(appId: 1.asAppId, collectionId: 2, recordId: 11, data: unwrapped)
        let original = try JSONDecoder().decode(JSONValue.self, from: Data(recordJSON.utf8))["data"]?["data"]
        XCTAssertEqual(server.requests.first?.json?["data"], original)
    }

    func testValuesJSONCannotCarryThrowATypedErrorAndSendNothing() async throws {
        let server = StubServer()
        let records = RecordsAPI(config: server.config(sessionToken: "s"))
        struct Custom {}
        let cases: [(String, [String: Any])] = [
            ("Date", ["when": Date()]),
            ("Data", ["blob": Data([1, 2])]),
            ("URL", ["link": URL(string: "https://example.com")!]),
            ("custom struct", ["x": Custom()]),
            ("nested Date", ["a": ["b": [1, Date()]]]),
            ("NaN", ["n": Double.nan]),
            ("infinity", ["n": Float.infinity]),
            ("UInt64 overflow", ["n": UInt64.max]),
            ("Set", ["s": Set([1])]),
            ("AnyCodable wrapping a Date", ["w": AnyCodable(Date())]),
        ]
        for (name, data) in cases {
            let error = await assertMoziaError {
                try await records.create(appId: 1.asAppId, collectionId: 2, data: data)
            }
            XCTAssertEqual(error?.code, "INVALID_JSON_VALUE", name)
            XCTAssertEqual(error?.status, 0, name)
        }
        let aclError = await assertMoziaError {
            try await records.update(appId: 1.asAppId, collectionId: 2, recordId: 1, data: [:], acl: ["read": Date()])
        }
        XCTAssertEqual(aclError?.code, "INVALID_JSON_VALUE")
        XCTAssertTrue(aclError?.message.contains("acl.read") ?? false, aclError?.message ?? "")
        XCTAssertEqual(server.requests.count, 0, "nothing may be sent for an invalid payload")
    }

    func testSupportedScalarTypesConvertExactly() throws {
        let value: [String: Any] = [
            "bool": true, "int": 42, "neg": Int64(-7), "u8": UInt8(255), "double": 2.5,
            "float": Float(0.5), "decimal": Decimal(string: "1.25")!, "string": "s",
            "substring": "abc".dropFirst(), "nsnumberBool": NSNumber(value: false),
            "nsnumberInt": NSNumber(value: 9), "nsnumberDouble": NSNumber(value: 0.25),
            "null": NSNull(), "optionalNil": Optional<Int>.none as Any, "optional": Optional(3) as Any,
            "nsstring": NSString(string: "ns"), "array": [1, "two"], "json": JSONValue.int(5),
        ]
        let json = try JSONValue(validating: value)
        XCTAssertEqual(json, [
            "bool": true, "int": 42, "neg": -7, "u8": 255, "double": 2.5, "float": 0.5,
            "decimal": 1.25, "string": "s", "substring": "bc", "nsnumberBool": false,
            "nsnumberInt": 9, "nsnumberDouble": 0.25, "null": nil, "optionalNil": nil,
            "optional": 3, "nsstring": "ns", "array": [1, "two"], "json": 5,
        ])
    }

    func testAnyCodableEncodingOfAnUnsupportedValueThrowsInsteadOfSendingNull() {
        XCTAssertThrowsError(try JSONEncoder().encode(["x": AnyCodable(Date())]))
        XCTAssertNoThrow(try JSONEncoder().encode(["x": AnyCodable([1, "a", NSNull()] as [Any])]))
    }

    func testAnyCodableIsSendableAndHashable() {
        let a: any Sendable = AnyCodable(["k": 1])
        XCTAssertEqual(a as? AnyCodable, AnyCodable(["k": 1]))
    }
}
