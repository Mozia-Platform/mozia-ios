import Foundation
import XCTest
@testable import Mozia

/// LIVE: the SDK against a running Mozia Core 1.0 (real HTTP, real PostgreSQL, real
/// Reverb WebSocket). Nothing is mocked. See LiveSupport.swift for the environment.
final class LiveCoreTests: XCTestCase {
    override func setUp() async throws {
        _ = try LiveEnv.requireBase()
        if LiveEnv.expectRealtimeUnavailable && name.range(of: "RealtimeUnavailable") == nil {
            throw XCTSkip("server deliberately runs without a broadcast transport for this run")
        }
    }

    // MARK: Init and auth

    func test01_InitAuthValidAndInvalid() async throws {
        let w = try await LiveWorld.shared.get()
        let me = try await w.owner.client.auth.me(appId: w.app.appId.asAppId)
        XCTAssertEqual(me.data.user.id, w.owner.id)
        XCTAssertEqual(me.data.user.email, w.owner.email)

        let login = try await w.anon.auth.login(appId: w.app.appId.asAppId,
                                                params: LoginParams(email: w.owner.email, password: "Password123!"))
        XCTAssertEqual(login.data.user.id, w.owner.id)
        XCTAssertFalse(login.data.sessionToken.isEmpty)

        let bad = await expectError {
            try await w.anon.auth.login(appId: w.app.appId.asAppId, params: LoginParams(email: w.owner.email, password: "wrong-password"))
        }
        XCTAssertTrue([401, 422].contains(bad?.status ?? 0), "\(String(describing: bad))")
        XCTAssertNotNil(bad?.code)

        let badKey = Mozia(config: MoziaConfig(serverURL: w.base, appKey: "mz_client_not_a_real_key"))
        let keyError = await expectError { try await badKey.records.query(appId: w.app.appId.asAppId, collectionId: w.app.collections["notes"]!) }
        XCTAssertEqual(keyError?.status, 401)
        XCTAssertEqual(keyError?.code, "UNAUTHENTICATED")

        // Core answers a non-numeric app id with a code-less 500; the SDK refuses it first.
        let slug = await expectError { try await w.owner.client.auth.me(appId: "not-numeric".asAppId) }
        XCTAssertEqual(slug?.code, "INVALID_ARGUMENT")
        XCTAssertEqual(slug?.status, 0)
        let numericString = try await w.owner.client.auth.me(appId: String(w.app.appId).asAppId)
        XCTAssertEqual(numericString.data.user.id, w.owner.id)

        let signupError = await expectError {
            try await w.anon.auth.signup(appId: w.app.appId.asAppId, params: SignupParams(
                name: "X", email: "not-an-email", password: "Password123!", passwordConfirmation: "different"))
        }
        XCTAssertEqual(signupError?.status, 422)
        XCTAssertEqual(signupError?.code, "VALIDATION_ERROR")
        XCTAssertNotNil(signupError?.errors?["email"])
    }

    // MARK: Records

    func test02_RecordsCRUDRoundTripAndValidation() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let notes = w.app.collections["notes"]!
        let records = w.owner.client.records

        let created = try await records.create(appId: app, collectionId: notes, data: [
            "title": "round trip", "n": 1, "ratio": 2.5, "ok": true, "none": NSNull(),
            "tags": ["a", "b"], "meta": ["nested": ["deep": [1, 2]]],
        ]).data
        XCTAssertEqual(created.isOwner, true)
        XCTAssertEqual(created.appId, w.app.appId)
        XCTAssertNotNil(created.acl, "the creator is shown the ACL")

        let fetched = try await records.get(appId: app, collectionId: notes, recordId: created.id).data
        XCTAssertEqual(fetched.data["meta"]?.jsonValue, ["nested": ["deep": [1, 2]]])

        // E1 live: the record's own data goes straight back in.
        var data: [String: Any] = fetched.data
        data["title"] = "round trip 2"
        let updated = try await records.update(appId: app, collectionId: notes, recordId: created.id, data: data).data
        XCTAssertEqual(updated.data["title"]?.value as? String, "round trip 2")
        XCTAssertEqual(updated.data["meta"]?.jsonValue, ["nested": ["deep": [1, 2]]])
        XCTAssertEqual(updated.data["tags"]?.jsonValue, ["a", "b"])

        let patched = try await records.patch(appId: app, collectionId: notes, recordId: created.id, data: ["ok": false]).data
        XCTAssertEqual(patched.data["ok"]?.value as? Bool, false)
        XCTAssertEqual(patched.data["title"]?.value as? String, "round trip 2", "patch merges")

        let localError = await expectError {
            try await records.create(appId: app, collectionId: notes, data: ["when": Date()])
        }
        XCTAssertEqual(localError?.code, "INVALID_JSON_VALUE")

        let strict = w.app.collections["strict"]!
        let validation = await expectError { try await records.create(appId: app, collectionId: strict, data: ["other": 1]) }
        XCTAssertEqual(validation?.status, 422)
        XCTAssertEqual(validation?.code, "VALIDATION_ERROR")
        XCTAssertNotNil(validation?.errors)

        let badDirection = await expectError {
            try await records.query(appId: app, collectionId: notes, params: QueryParams(cursorDirection: "sideways"))
        }
        XCTAssertEqual(badDirection?.status, 422)
        XCTAssertNotNil(badDirection?.errors?["cursorDirection"])

        try await records.delete(appId: app, collectionId: notes, recordId: created.id)
        let gone = await expectError { try await records.get(appId: app, collectionId: notes, recordId: created.id) }
        XCTAssertEqual(gone?.status, 404)
        XCTAssertEqual(gone?.code, "NOT_FOUND")
    }

    // MARK: Query encoding (E2) against PHP's real query parser

    func test03_QueryEncodingReachesCoreByteExact() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let notes = w.app.collections["notes"]!
        let records = w.owner.client.records
        let batch = LiveEnv.unique("q")
        let titles = ["a&b+c=d", "x y", "مرحبا بالعالم", "& = + ? # / %", "%41%2B", "a+b@x.com", "plain"]
        var ids: [String: Int] = [:]
        for t in titles {
            ids[t] = try await records.create(appId: app, collectionId: notes, data: ["title": t, "batch": batch]).data.id
        }

        for t in titles {
            let res = try await records.query(appId: app, collectionId: notes, params: QueryParams(where: ["title": t, "batch": batch]))
            XCTAssertEqual(res.data.map(\.id), [ids[t]!], "where title == \(t)")
            let filtered = try await records.query(appId: app, collectionId: notes,
                                                   params: QueryParams(filters: ["title": t, "batch": batch]))
            XCTAssertEqual(filtered.data.map(\.id), [ids[t]!], "filter[title] == \(t)")
        }

        let inQuery = try await records.query(appId: app, collectionId: notes, params: QueryParams(
            where: ["batch": batch, "title": ["$in": ["a&b+c=d", "مرحبا بالعالم"]]], order: "title", includeTotal: true))
        XCTAssertEqual(Set(inQuery.data.map(\.id)), [ids["a&b+c=d"]!, ids["مرحبا بالعالم"]!])
        XCTAssertEqual(inQuery.meta?.total, 2)

        let noTotal = try await records.query(appId: app, collectionId: notes, params: QueryParams(
            where: ["batch": batch], limit: 2, skip: 1, includeTotal: false))
        XCTAssertNil(noTotal.meta?.total)
        XCTAssertEqual(noTotal.meta?.limit, 2)
        XCTAssertEqual(noTotal.meta?.skip, 1)

        // Keyset pagination: follow next_cursor (base64, may contain + / =) through the batch.
        var seen: [Int] = []
        var cursor: String? = nil
        var pages = 0
        repeat {
            let page = try await records.query(appId: app, collectionId: notes, params: QueryParams(
                where: ["batch": batch], order: "createdAt", limit: 2, cursor: cursor, cursorDirection: cursor == nil ? nil : "after"))
            seen += page.data.map(\.id)
            cursor = page.meta?.nextCursor
            pages += 1
        } while cursor != nil && pages < 10
        XCTAssertEqual(seen.count, titles.count)
        XCTAssertEqual(Set(seen), Set(ids.values))
        XCTAssertGreaterThanOrEqual(pages, 4)
    }

    // MARK: ACL and isolation

    func test04_ACLDenialAndOwnership() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let notes = w.app.collections["notes"]!
        let mine = try await w.owner.client.records.create(appId: app, collectionId: notes, data: ["title": "owner only"]).data
        XCTAssertEqual(mine.acl?["read"]?.jsonValue, ["app_users": .array([.int(w.owner.id)])])

        let peer = w.peer.client.records
        let read = await expectError { try await peer.get(appId: app, collectionId: notes, recordId: mine.id) }
        XCTAssertEqual(read?.status, 404, "a record the caller cannot read does not exist for it")
        let write = await expectError { try await peer.update(appId: app, collectionId: notes, recordId: mine.id, data: ["title": "x"]) }
        XCTAssertEqual(write?.status, 404)
        let delete = await expectError { try await peer.delete(appId: app, collectionId: notes, recordId: mine.id) }
        XCTAssertEqual(delete?.status, 404)
        let list = try await peer.query(appId: app, collectionId: notes, params: QueryParams(where: ["title": "owner only"]))
        XCTAssertFalse(list.data.contains { $0.id == mine.id })

        // Shared for reading with the peer: readable, not writable, ACL hidden, not the owner.
        let shared = try await w.owner.client.records.create(appId: app, collectionId: notes, data: ["title": "shared"],
            acl: ["read": ["app_users": [w.owner.id, w.peer.id]], "write": ["app_users": [w.owner.id]]]).data
        let seen = try await peer.get(appId: app, collectionId: notes, recordId: shared.id).data
        XCTAssertEqual(seen.isOwner, false)
        XCTAssertNil(seen.acl, "only the creator is shown the ACL")
        let peerWrite = await expectError { try await peer.update(appId: app, collectionId: notes, recordId: shared.id, data: ["title": "x"]) }
        XCTAssertNotNil(peerWrite)
        XCTAssertTrue([403, 404].contains(peerWrite?.status ?? 0))

        // Shared for writing too: the peer may write data but not change the ACL.
        let writable = try await w.owner.client.records.create(appId: app, collectionId: notes, data: ["title": "writable"],
            acl: ["read": ["app_users": [w.owner.id, w.peer.id]], "write": ["app_users": [w.owner.id, w.peer.id]]]).data
        _ = try await peer.update(appId: app, collectionId: notes, recordId: writable.id, data: ["title": "edited by peer"])
        let aclChange = await expectError {
            try await peer.update(appId: app, collectionId: notes, recordId: writable.id, data: ["title": "y"], acl: ["read": ["public": true]])
        }
        XCTAssertEqual(aclChange?.status, 403)

        // Collection gate: app users may create in `sealed` but never read it. A write the
        // caller cannot read comes back as Core 1.1.2's receipt: readable == false, no data.
        let sealed = w.app.collections["sealed"]!
        let receipt = try await w.owner.client.records.create(appId: app, collectionId: sealed, data: ["title": "in"]).data
        XCTAssertFalse(receipt.readable, "a protected write is a receipt, not a readable record")
        XCTAssertGreaterThan(receipt.id, 0, "the receipt still carries the new id")
        XCTAssertTrue(receipt.data.isEmpty, "a receipt carries no data")
        let sealedRead = await expectError { try await w.owner.client.records.query(appId: app, collectionId: sealed) }
        XCTAssertTrue([403, 404].contains(sealedRead?.status ?? 0), "\(String(describing: sealedRead))")

        // A public key alone cannot write.
        let anonWrite = await expectError { try await w.anon.records.create(appId: app, collectionId: notes, data: ["title": "anon"]) }
        XCTAssertTrue([401, 403].contains(anonWrite?.status ?? 0), "\(String(describing: anonWrite))")
    }

    func test05_CrossAppIsolation() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let notes = w.app.collections["notes"]!
        let target = try await w.owner.client.records.create(appId: app, collectionId: notes, data: ["title": "app one"]).data

        // A session from the other app, aimed at this app.
        let outsider = w.outsider.client
        let read = await expectError { try await outsider.records.get(appId: app, collectionId: notes, recordId: target.id) }
        XCTAssertTrue([401, 403, 404].contains(read?.status ?? 0), "\(String(describing: read))")
        let list = await expectError { try await outsider.records.query(appId: app, collectionId: notes) }
        XCTAssertTrue([401, 403, 404].contains(list?.status ?? 0), "\(String(describing: list))")
        let me = await expectError { try await outsider.auth.me(appId: app) }
        XCTAssertTrue([401, 403, 404].contains(me?.status ?? 0), "\(String(describing: me))")

        // The other app's records are invisible through this app's key and ids.
        let theirs = try await outsider.records.create(appId: w.other.appId.asAppId, collectionId: w.other.collections["notes"]!, data: ["title": "app two"]).data
        let crossRead = await expectError { try await w.owner.client.records.get(appId: app, collectionId: notes, recordId: theirs.id) }
        XCTAssertEqual(crossRead?.status, 404)
        let otherCollection = await expectError {
            try await w.owner.client.records.get(appId: w.other.appId.asAppId, collectionId: w.other.collections["notes"]!, recordId: theirs.id)
        }
        XCTAssertTrue([401, 403, 404].contains(otherCollection?.status ?? 0), "\(String(describing: otherCollection))")
    }

    // MARK: Files

    func test06_FilesUploadDownloadDelete() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let files = w.owner.client.files
        let bytes = Data("hello, مرحبا\n".utf8)

        let txt = try await files.upload(appId: app, data: bytes, filename: "note \"quoted\".txt", mimeType: "text/plain").data
        XCTAssertEqual(txt.mimeType, "text/plain", "Core stores the client's MIME type")
        XCTAssertEqual(txt.size, bytes.count)
        XCTAssertEqual(txt.filename, "note %22quoted%22.txt", "quotes are escaped as browsers do")

        let png = try await files.upload(appId: app, data: Data([0x89, 0x50, 0x4E, 0x47]), filename: "pixel.png").data
        XCTAssertEqual(png.mimeType, "image/png", "default MIME type from the extension")

        let down = try await files.download(appId: app, fileId: txt.id)
        XCTAssertEqual(down, bytes)

        let listed = try await files.list(appId: app, limit: 50, skip: 0)
        XCTAssertTrue(listed.data.contains { $0.id == txt.id })

        let peerDownload = await expectError { try await w.peer.client.files.download(appId: app, fileId: txt.id) }
        XCTAssertEqual(peerDownload?.status, 404)
        XCTAssertEqual(peerDownload?.code, "NOT_FOUND")

        try await files.delete(appId: app, fileId: txt.id)
        try await files.delete(appId: app, fileId: png.id)
        let gone = await expectError { try await files.download(appId: app, fileId: txt.id) }
        XCTAssertEqual(gone?.status, 404)
        XCTAssertEqual(gone?.code, "NOT_FOUND")
    }

    // MARK: Realtime

    func test07_RealtimeSubscribeReceiveUnsubscribe() async throws {
        let w = try await LiveWorld.shared.get()
        _ = try LiveEnv.realtime()
        let app = w.app.appId.asAppId
        let notes = w.app.collections["notes"]!
        let batch = LiveEnv.unique("rt")
        let recorder = LiveRecorder()
        let unsubscribe = try await w.owner.client.livequerySubscribe(
            appId: app, collection: "notes", query: ["where": ["batch": batch]], callbacks: recorder.callbacks)
        XCTAssertEqual(recorder.ready, 1)

        let records = w.owner.client.records
        let r = try await records.create(appId: app, collectionId: notes, data: ["title": "live", "batch": batch]).data
        try await recorder.expect(20, "record.created") { recorder.events.contains { $0.0 == "enter" && $0.1.id == r.id } }
        _ = try await records.patch(appId: app, collectionId: notes, recordId: r.id, data: ["title": "live 2"])
        try await recorder.expect(20, "record.updated") { recorder.events.contains { $0.0 == "update" && $0.1.data["title"]?.value as? String == "live 2" } }
        // Leaves the query: record.removed.
        _ = try await records.patch(appId: app, collectionId: notes, recordId: r.id, data: ["batch": "elsewhere"])
        try await recorder.expect(20, "record.removed") { recorder.events.contains { $0.0 == "leave" && $0.1.id == r.id } }

        let d = try await records.create(appId: app, collectionId: notes, data: ["title": "to delete", "batch": batch]).data
        try await recorder.expect(20, "condition") { recorder.events.contains { $0.0 == "enter" && $0.1.id == d.id } }
        try await records.delete(appId: app, collectionId: notes, recordId: d.id)
        try await recorder.expect(20, "record.deleted") { recorder.events.contains { $0.0 == "leave" && $0.1.id == d.id } }

        // Another user's owner-only record is never delivered to this subscriber.
        let hidden = try await w.peer.client.records.create(appId: app, collectionId: notes, data: ["title": "peer", "batch": batch]).data

        try await unsubscribe()
        let count = recorder.events.count
        _ = try await records.create(appId: app, collectionId: notes, data: ["title": "after unsubscribe", "batch": batch])
        try await Task.sleep(nanoseconds: 3_000_000_000)
        XCTAssertEqual(recorder.events.count, count, "nothing arrives after unsubscribe")
        XCTAssertFalse(recorder.events.contains { $0.1.id == hidden.id }, "ACL applies to realtime")
        XCTAssertTrue(recorder.errors.isEmpty, "\(recorder.errors)")
        try await unsubscribe() // idempotent
    }

    func test08_RealtimeReconnectAfterReverbRestart() async throws {
        #if os(macOS)
        let w = try await LiveWorld.shared.get()
        _ = try LiveEnv.realtime()
        guard let stop = LiveEnv.env["MOZIA_LIVE_REVERB_STOP"], let start = LiveEnv.env["MOZIA_LIVE_REVERB_START"] else {
            throw XCTSkip("MOZIA_LIVE_REVERB_STOP / START are not set")
        }
        let app = w.app.appId.asAppId
        let notes = w.app.collections["notes"]!
        let batch = LiveEnv.unique("rc")
        let recorder = LiveRecorder()
        let unsubscribe = try await w.owner.client.livequerySubscribe(
            appId: app, collection: "notes", query: ["where": ["batch": batch]], callbacks: recorder.callbacks)

        try runShell(stop)
        try await recorder.expect(30, "the outage is reported") { recorder.errors.contains { $0.code == "REALTIME_TRANSPORT_UNAVAILABLE" } }
        try runShell(start)
        try await recorder.expect(90, "re-joined after Reverb came back") { recorder.ready >= 2 }

        let r = try await w.owner.client.records.create(appId: app, collectionId: notes, data: ["title": "after restart", "batch": batch]).data
        try await recorder.expect(20, "delivered on the new socket") { recorder.events.contains { $0.0 == "enter" && $0.1.id == r.id } }
        XCTAssertEqual(recorder.errors.filter { $0.code == "REALTIME_TRANSPORT_UNAVAILABLE" }.count, 1, "one report per outage")
        try await unsubscribe()
        #else
        throw XCTSkip("needs a shell to stop and start Reverb (macOS host only)")
        #endif
    }

    func test09_RealtimeRefusals() async throws {
        let w = try await LiveWorld.shared.get()
        _ = try LiveEnv.realtime()
        let app = w.app.appId.asAppId

        let missing = await expectError {
            try await w.owner.client.livequerySubscribe(appId: app, collection: "no_such_collection")
        }
        XCTAssertEqual(missing?.status, 404)
        XCTAssertEqual(missing?.code, "NOT_FOUND")

        let sealed = await expectError {
            try await w.owner.client.livequerySubscribe(appId: app, collection: "sealed")
        }
        XCTAssertEqual(sealed?.status, 404, "a collection the user cannot read is refused like a missing one")

        let anon = await expectError {
            try await w.anon.livequerySubscribe(appId: app, collection: "notes")
        }
        XCTAssertEqual(anon?.status, 404, "the public key has no read grant on notes")

        let unconfigured = Mozia(config: MoziaConfig(serverURL: w.base, appKey: w.app.clientKey))
        let local = await expectError { try await unconfigured.livequerySubscribe(appId: app, collection: "notes") }
        XCTAssertEqual(local?.code, "REALTIME_NOT_CONFIGURED")

        let wrongPort = Mozia(config: MoziaConfig(serverURL: w.base, appKey: w.app.clientKey, sessionToken: nil,
                                                  realtime: RealtimeOptions(key: "k", host: "127.0.0.1", port: 9, tls: false)))
        let unreachable = await expectError { try await wrongPort.livequerySubscribe(appId: app, collection: "notes") }
        XCTAssertEqual(unreachable?.code, "REALTIME_TRANSPORT_UNAVAILABLE")
    }

    /// Run with the instance's BROADCAST_CONNECTION=null and MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE=1.
    func test10_RealtimeUnavailable() async throws {
        guard LiveEnv.expectRealtimeUnavailable else {
            throw XCTSkip("set MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE=1 against a server without a broadcast transport")
        }
        let w = try await LiveWorld.shared.get()
        let error = await expectError {
            try await w.owner.client.livequerySubscribe(appId: w.app.appId.asAppId, collection: "notes")
        }
        XCTAssertEqual(error?.status, 503)
        XCTAssertEqual(error?.code, "REALTIME_UNAVAILABLE")
    }

    // MARK: D1 and session lifecycle

    @available(*, deprecated)
    func test11_PushAndFunctionsAreRefusedOnTheDevice() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let errors = [
            await expectError { try await w.owner.client.push.register(appId: app, deviceToken: "tok") },
            await expectError { try await w.owner.client.push.send(appId: app, payload: PushPayload(title: "t", body: "b", data: nil, userIds: nil, channels: nil)) },
            await expectError { try await w.owner.client.functions.invoke(appId: app, name: "hello") },
        ]
        for e in errors {
            XCTAssertEqual(e?.code, "CLIENT_UNSUPPORTED")
            XCTAssertEqual(e?.status, 0)
        }
    }

    func test12_LogoutInvalidatesTheSessionToken() async throws {
        let w = try await LiveWorld.shared.get()
        let app = w.app.appId.asAppId
        let login = try await w.anon.auth.login(appId: app, params: LoginParams(email: w.peer.email, password: "Password123!"))
        let session = w.anon.withSession(login.data.sessionToken)
        _ = try await session.auth.me(appId: app)
        let out = try await session.auth.logout(appId: app)
        XCTAssertTrue(out.success)
        let after = await expectError { try await session.auth.me(appId: app) }
        XCTAssertEqual(after?.status, 401)
        XCTAssertEqual(after?.code, "UNAUTHENTICATED")
        // The peer's other session is unaffected.
        _ = try await w.peer.client.auth.me(appId: app)
    }
}
