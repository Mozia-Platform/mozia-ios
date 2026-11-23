import XCTest
@testable import Mozia

// MARK: - Fakes

/// A WebSocket whose other end is a scripted Pusher server.
final class FakeSocket: RealtimeSocket, @unchecked Sendable {
    let url: URL
    let socketId: String
    private let lock = NSLock()
    private var buffer: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var _closed = false
    private var _sent: [String] = []
    var onSend: (@Sendable (FakeSocket, String) -> Void)?

    init(url: URL, socketId: String) {
        self.url = url
        self.socketId = socketId
    }

    var closed: Bool { lock.sync { _closed } }
    var sent: [String] { lock.sync { _sent } }
    var sentEvents: [String] { sent.compactMap { PusherFrame(text: $0)?.event } }

    func send(_ text: String) async throws {
        let handler: (@Sendable (FakeSocket, String) -> Void)? = try lock.sync {
            if _closed { throw URLError(.networkConnectionLost) }
            _sent.append(text)
            return onSend
        }
        handler?(self, text)
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            lock.sync {
                if !buffer.isEmpty { c.resume(returning: buffer.removeFirst()) }
                else if _closed { c.resume(throwing: URLError(.networkConnectionLost)) }
                else { waiter = c }
            }
        }
    }

    /// Server → client frame.
    func push(_ text: String) {
        lock.sync {
            if _closed { return }
            if let w = waiter { waiter = nil; w.resume(returning: text) } else { buffer.append(text) }
        }
    }

    func push(event: String, channel: String? = nil, data: JSONValue) {
        var frame: [String: JSONValue] = ["event": .string(event), "data": .string(try! data.encodedString())]
        if let channel { frame["channel"] = .string(channel) }
        push(try! JSONValue.object(frame).encodedString())
    }

    func close() {
        lock.sync {
            _closed = true
            waiter?.resume(throwing: URLError(.networkConnectionLost))
            waiter = nil
        }
    }
}

/// Scripted Reverb: hands out sockets, greets them, answers pusher:subscribe and pings.
final class FakeReverb: @unchecked Sendable {
    private let lock = NSLock()
    private var _sockets: [FakeSocket] = []
    var greet = true
    var refuse = false
    var answerPings = true
    var activityTimeout: Int?

    var sockets: [FakeSocket] { lock.sync { _sockets } }
    var current: FakeSocket? { sockets.last }

    var factory: RealtimeSocketFactory {
        { url in self.open(url) }
    }

    private func open(_ url: URL) -> FakeSocket {
        let socket: FakeSocket = lock.sync {
            let s = FakeSocket(url: url, socketId: "\(_sockets.count + 1)00.\(_sockets.count + 7)")
            _sockets.append(s)
            return s
        }
        socket.onSend = { [weak self] socket, text in
            guard let self, let frame = PusherFrame(text: text) else { return }
            switch frame.event {
            case "pusher:subscribe":
                if let channel = frame.data?["channel"]?.stringValue {
                    socket.push(event: "pusher_internal:subscription_succeeded", channel: channel, data: [:])
                }
            case "pusher:ping":
                if self.answerPings { socket.push(event: "pusher:pong", data: [:]) }
            default: break
            }
        }
        if refuse {
            socket.close()
        } else if greet {
            var data: [String: JSONValue] = ["socket_id": .string(socket.socketId)]
            if let t = activityTimeout { data["activity_timeout"] = .int(t) }
            socket.push(event: "pusher:connection_established", data: .object(data))
        }
        return socket
    }
}

/// The Core REST side of realtime.
final class FakeCore: @unchecked Sendable {
    private let lock = NSLock()
    private var counter = 0
    var subscribeResponse: StubResponse?
    var authResponse: StubResponse?
    var heartbeatActive = true
    var hangSubscribe = false

    func handle(_ req: CapturedRequest) -> StubResponse {
        let path = req.path
        if path.hasSuffix("/realtime/subscribe") {
            if hangSubscribe { return StubResponse(hang: true) }
            if let r = lock.sync({ subscribeResponse }) { return r }
            let n = lock.sync { counter += 1; return counter }
            let token = String(repeating: "t", count: 40) + "\(n)"
            return .json(201, #"{"success":true,"data":{"subscription_id":"sub_\#(n)","channel":"private-realtime.\#(token)","collection":"notes"}}"#)
        }
        if path.hasSuffix("/broadcasting/auth") {
            if let r = lock.sync({ authResponse }) { return r }
            return .json(200, #"{"auth":"key:abc123"}"#)
        }
        if path.hasSuffix("/realtime/heartbeat") {
            let active = lock.sync { heartbeatActive }
            return .json(200, #"{"success":true,"data":{"message":"ok","active":\#(active)}}"#)
        }
        if path.hasSuffix("/realtime/unsubscribe") {
            return .json(200, #"{"success":true,"data":{"message":"Unsubscribed successfully."}}"#)
        }
        return .json(404, #"{"success":false,"message":"no route","code":"NOT_FOUND"}"#)
    }
    func set(_ body: (FakeCore) -> Void) { lock.sync { body(self) } }
}

/// Thread-safe record of callback invocations.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _log: [String] = []
    private var _errors: [MoziaError] = []
    var log: [String] { lock.sync { _log } }
    var errors: [MoziaError] { lock.sync { _errors } }
    func add(_ s: String) { lock.sync { _log.append(s) } }
    func add(_ e: MoziaError) { lock.sync { _errors.append(e) } }

    var callbacks: LiveQueryCallbacks {
        LiveQueryCallbacks(
            onEnter: { self.add("enter:\($0.id):\($0.data["title"]?.value as? String ?? "")") },
            onUpdate: { self.add("update:\($0.id):\($0.data["title"]?.value as? String ?? "")") },
            onLeave: { self.add("leave:\($0.id)") },
            onEvent: { self.add("event:\($0.type)") },
            onError: { self.add($0) },
            onReady: { self.add("ready") })
    }
}

func waitUntil(_ timeout: Double = 10, _ condition: () -> Bool) async throws {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > end { return }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
}

// MARK: - Tests

final class RealtimeTests: XCTestCase {
    let options = RealtimeOptions(key: "app-key", host: "ws.example.test", port: 6001, tls: false)
    var fastTiming: RealtimeTiming {
        var t = RealtimeTiming()
        t.joinTimeout = 2
        t.heartbeatInterval = 3600
        t.activityTimeout = 3600
        t.pongTimeout = 0.2
        t.backoff = { _ in 0.01 }
        return t
    }

    private func start(
        core: FakeCore = FakeCore(), reverb: FakeReverb = FakeReverb(), recorder: Recorder = Recorder(),
        timing: RealtimeTiming? = nil, query: [String: Any] = ["where": ["status": "open"], "order": "-createdAt"]
    ) async throws -> (StubServer, FakeReverb, Recorder, @Sendable () async throws -> Void) {
        let server = StubServer { core.handle($0) }
        let config = LiveQueryConfig(config: server.config(sessionToken: "sess", realtime: options))
        let unsubscribe = try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: query,
                                              callbacks: recorder.callbacks, socketFactory: reverb.factory,
                                              timing: timing ?? fastTiming)
        return (server, reverb, recorder, unsubscribe)
    }

    private func paths(_ server: StubServer) -> [String] {
        server.requests.map { $0.path.replacingOccurrences(of: "/api/apps/4", with: "") }
    }

    func testRealtimeWithoutExplicitOptionsFailsLocally() async throws {
        let server = StubServer()
        let reverb = FakeReverb()
        let mozia = Mozia(config: server.config(sessionToken: "s"))
        let error = await assertMoziaError {
            try await mozia.livequerySubscribe(appId: 1.asAppId, collection: "notes")
        }
        XCTAssertEqual(error?.code, "REALTIME_NOT_CONFIGURED")
        XCTAssertEqual(error?.status, 0)

        let partial = LiveQueryConfig(config: server.config(), reverbKey: "k", reverbHost: "h")
        let partialError = await assertMoziaError {
            try await subscribe(config: partial, appId: 1.asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: self.fastTiming)
        }
        XCTAssertEqual(partialError?.code, "REALTIME_NOT_CONFIGURED")
        XCTAssertTrue(partialError?.message.contains("reverbPort, reverbSecure") ?? false)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(reverb.sockets.count, 0)
    }

    func testHandshakeFollowsThePusherProtocolAndCoreContract() async throws {
        let (server, reverb, recorder, unsubscribe) = try await start()
        defer { Task { try? await unsubscribe() } }
        let socket = try XCTUnwrap(reverb.current)

        XCTAssertEqual(socket.url.absoluteString, "ws://ws.example.test:6001/app/app-key?protocol=7&client=mozia-swift&version=0.2.0&flash=false")
        XCTAssertEqual(recorder.log, ["ready"], "subscribe returns after the channel is joined")
        XCTAssertEqual(paths(server), ["/realtime/subscribe", "/broadcasting/auth"])

        let sub = server.requests[0]
        XCTAssertEqual(sub.header("X-Connection-Id"), socket.socketId)
        XCTAssertEqual(sub.header("X-Mozia-App-Key"), "mz_client_test")
        XCTAssertEqual(sub.header("X-Mozia-Session-Token"), "sess")
        XCTAssertEqual(sub.json, ["collection": "notes", "where": ["status": "open"], "order": "-createdAt"])

        let auth = server.requests[1]
        XCTAssertEqual(auth.header("X-Connection-Id"), socket.socketId)
        XCTAssertEqual(auth.header("X-Mozia-Session-Token"), "sess")
        let channel = "private-realtime." + String(repeating: "t", count: 40) + "1"
        XCTAssertEqual(auth.json, ["socket_id": .string(socket.socketId), "channel_name": .string(channel)])

        let subscribeFrame = try XCTUnwrap(socket.sent.compactMap { PusherFrame(text: $0) }.first { $0.event == "pusher:subscribe" })
        XCTAssertEqual(subscribeFrame.data, ["channel": .string(channel), "auth": "key:abc123"])
    }

    func testTLSUsesWss() async throws {
        let server = StubServer { FakeCore().handle($0) }
        let reverb = FakeReverb()
        let config = LiveQueryConfig(config: server.config(), reverbKey: "k", reverbHost: "rt.example.test", reverbPort: 443, reverbSecure: true)
        let unsubscribe = try await subscribe(config: config, appId: 1.asAppId, collection: "c", query: [:],
                                              callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: fastTiming)
        XCTAssertEqual(reverb.current?.url.absoluteString, "wss://rt.example.test:443/app/k?protocol=7&client=mozia-swift&version=0.2.0&flash=false")
        try await unsubscribe()
    }

    func testRecordEventsReachTheCallbacks() async throws {
        let (_, reverb, recorder, unsubscribe) = try await start()
        let socket = try XCTUnwrap(reverb.current)
        let channel = "private-realtime." + String(repeating: "t", count: 40) + "1"
        func record(_ type: String, _ id: Int, _ title: String?) -> JSONValue {
            var rec: [String: JSONValue] = ["id": .int(id)]
            if let title { rec["data"] = ["title": .string(title)]; rec["created_at"] = "c"; rec["updated_at"] = "u" }
            return ["subscription_id": "sub_1", "type": .string(type), "collection_id": 9, "record": .object(rec), "timestamp": "t"]
        }
        socket.push(event: "record.created", channel: channel, data: record("record.created", 1, "first"))
        socket.push(event: "record.created", channel: "private-realtime.other", data: record("record.created", 99, "x"))
        socket.push("not json")
        socket.push(event: "record.updated", channel: channel, data: record("record.updated", 1, "second"))
        socket.push(event: "record.deleted", channel: channel, data: record("record.deleted", 1, "second"))
        socket.push(event: "record.removed", channel: channel, data: record("record.removed", 2, nil))
        try await waitUntil { recorder.log.count >= 9 }
        XCTAssertEqual(recorder.log, [
            "ready",
            "event:record.created", "enter:1:first",
            "event:record.updated", "update:1:second",
            "event:record.deleted", "leave:1",
            "event:record.removed", "leave:2",
        ])
        try await unsubscribe()
    }

    func testServerPingIsAnsweredWithPong() async throws {
        let (_, reverb, _, unsubscribe) = try await start()
        let socket = try XCTUnwrap(reverb.current)
        socket.push(event: "pusher:ping", data: [:])
        try await waitUntil { socket.sentEvents.contains("pusher:pong") }
        XCTAssertTrue(socket.sentEvents.contains("pusher:pong"))
        try await unsubscribe()
    }

    func testIdleConnectionIsPingedAndADeadOneReplaced() async throws {
        let reverb = FakeReverb()
        reverb.activityTimeout = 1
        let (server, _, recorder, unsubscribe) = try await start(reverb: reverb)
        let first = try XCTUnwrap(reverb.current)
        try await waitUntil(4) { first.sentEvents.contains("pusher:ping") }
        XCTAssertTrue(first.sentEvents.contains("pusher:ping"), "an idle server is pinged after activity_timeout")
        XCTAssertFalse(first.closed, "a pong keeps the socket")

        reverb.answerPings = false
        try await waitUntil(6) { reverb.sockets.count >= 2 && recorder.log.filter { $0 == "ready" }.count >= 2 }
        XCTAssertTrue(first.closed, "no pong: the socket is dropped")
        XCTAssertGreaterThanOrEqual(reverb.sockets.count, 2, "and replaced")
        XCTAssertEqual(recorder.errors.first?.code, "REALTIME_TRANSPORT_UNAVAILABLE")
        XCTAssertGreaterThanOrEqual(paths(server).filter { $0 == "/realtime/subscribe" }.count, 2)
        try await unsubscribe()
    }

    func testHeartbeatRenewsAndReRegistersAnExpiredSubscription() async throws {
        var timing = fastTiming
        timing.heartbeatInterval = 0.05
        let core = FakeCore()
        let (server, reverb, recorder, unsubscribe) = try await start(core: core, timing: timing)
        let socket = try XCTUnwrap(reverb.current)
        try await waitUntil { self.paths(server).filter { $0 == "/realtime/heartbeat" }.count >= 2 }
        let beats = server.requests.filter { $0.path.hasSuffix("/realtime/heartbeat") }
        XCTAssertGreaterThanOrEqual(beats.count, 2)
        XCTAssertTrue(beats.allSatisfy { $0.header("X-Connection-Id") == socket.socketId })

        core.set { $0.heartbeatActive = false }
        try await waitUntil { self.paths(server).filter { $0 == "/realtime/subscribe" }.count >= 2 }
        core.set { $0.heartbeatActive = true }
        try await waitUntil { recorder.log.filter { $0 == "ready" }.count >= 2 }
        XCTAssertGreaterThanOrEqual(paths(server).filter { $0 == "/realtime/subscribe" }.count, 2)
        XCTAssertTrue(socket.sentEvents.contains("pusher:unsubscribe"), "the stale channel is left")
        XCTAssertEqual(reverb.sockets.count, 1, "the live socket is reused")
        XCTAssertGreaterThanOrEqual(recorder.log.filter { $0 == "ready" }.count, 2)
        try await unsubscribe()
    }

    func testReconnectsWithANewSocketIdAndResubscribes() async throws {
        let (server, reverb, recorder, unsubscribe) = try await start()
        let first = try XCTUnwrap(reverb.current)
        first.close() // the server goes away

        try await waitUntil { recorder.log.filter { $0 == "ready" }.count >= 2 }
        let second = try XCTUnwrap(reverb.current)
        XCTAssertNotEqual(first.socketId, second.socketId)
        XCTAssertEqual(recorder.errors.map(\.code), ["REALTIME_TRANSPORT_UNAVAILABLE"], "one report per outage")

        let subs = server.requests.filter { $0.path.hasSuffix("/realtime/subscribe") }
        XCTAssertEqual(subs.map { $0.header("X-Connection-Id") }, [first.socketId, second.socketId])
        let unsubs = server.requests.filter { $0.path.hasSuffix("/realtime/unsubscribe") }
        XCTAssertEqual(unsubs.first?.json, ["collection": "notes", "subscription_id": "sub_1"], "the old subscription is released")

        let channel2 = "private-realtime." + String(repeating: "t", count: 40) + "2"
        second.push(event: "record.created", channel: channel2, data: [
            "type": "record.created", "collection_id": 9, "record": ["id": 5, "data": ["title": "after"]], "timestamp": "t"])
        try await waitUntil { recorder.log.contains("enter:5:after") }
        XCTAssertTrue(recorder.log.contains("enter:5:after"))
        try await unsubscribe()
    }

    func testReconnectRetriesWhileTheServerIsDown() async throws {
        let (_, reverb, recorder, unsubscribe) = try await start()
        reverb.refuse = true
        reverb.current?.close()
        try await waitUntil { reverb.sockets.count >= 4 }
        XCTAssertGreaterThanOrEqual(reverb.sockets.count, 4, "keeps retrying")
        XCTAssertEqual(recorder.errors.count, 1, "but reports the outage once")
        reverb.refuse = false
        try await waitUntil { recorder.log.filter { $0 == "ready" }.count >= 2 }
        XCTAssertEqual(recorder.log.filter { $0 == "ready" }.count, 2)
        try await unsubscribe()
    }

    func testRefusalWhileReconnectingIsPermanent() async throws {
        let core = FakeCore()
        let (server, reverb, recorder, unsubscribe) = try await start(core: core)
        core.set { $0.authResponse = .json(403, #"{"success":false,"message":"Realtime channel access denied.","code":"FORBIDDEN"}"#) }
        reverb.current?.close()
        try await waitUntil { recorder.errors.contains { $0.code == "FORBIDDEN" } }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(recorder.errors.map(\.code), ["REALTIME_TRANSPORT_UNAVAILABLE", "FORBIDDEN"])
        XCTAssertEqual(paths(server), ["/realtime/subscribe", "/broadcasting/auth",
                                       "/realtime/unsubscribe", "/realtime/subscribe", "/broadcasting/auth",
                                       "/realtime/unsubscribe"],
                       "one renewal attempt, refused, released; no retry after a refusal")
        XCTAssertTrue(reverb.current?.closed ?? false)
        try await unsubscribe() // a no-op now
    }

    func testChannelAuthFailureIsATypedErrorAndCleansUp() async throws {
        let core = FakeCore()
        core.authResponse = .json(403, #"{"success":false,"message":"Realtime channel access denied.","code":"FORBIDDEN"}"#)
        let server = StubServer { core.handle($0) }
        let reverb = FakeReverb()
        let config = LiveQueryConfig(config: server.config(sessionToken: "s", realtime: options))
        let error = await assertMoziaError {
            try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: self.fastTiming)
        }
        XCTAssertEqual(error?.status, 403)
        XCTAssertEqual(error?.code, "FORBIDDEN")
        XCTAssertTrue(reverb.current?.closed ?? false)
        XCTAssertEqual(paths(server), ["/realtime/subscribe", "/broadcasting/auth", "/realtime/unsubscribe"])
    }

    func testRealtimeUnavailableIsATypedError() async throws {
        let core = FakeCore()
        core.subscribeResponse = .json(503, #"{"success":false,"message":"Realtime is not available on this deployment.","code":"REALTIME_UNAVAILABLE"}"#)
        let server = StubServer { core.handle($0) }
        let reverb = FakeReverb()
        let config = LiveQueryConfig(config: server.config(sessionToken: "s", realtime: options))
        let error = await assertMoziaError {
            try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: self.fastTiming)
        }
        XCTAssertEqual(error?.status, 503)
        XCTAssertEqual(error?.code, "REALTIME_UNAVAILABLE")
        XCTAssertTrue(reverb.current?.closed ?? false)
    }

    func testUnreachableWebSocketIsATypedErrorBeforeAnyRESTCall() async throws {
        let server = StubServer { FakeCore().handle($0) }
        let reverb = FakeReverb()
        reverb.refuse = true
        let config = LiveQueryConfig(config: server.config(sessionToken: "s", realtime: options))
        let error = await assertMoziaError {
            try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: self.fastTiming)
        }
        XCTAssertEqual(error?.code, "REALTIME_TRANSPORT_UNAVAILABLE")
        XCTAssertEqual(server.requests.count, 0)
    }

    func testNoConnectionEstablishedTimesOut() async throws {
        let server = StubServer { FakeCore().handle($0) }
        let reverb = FakeReverb()
        reverb.greet = false
        var timing = fastTiming
        timing.joinTimeout = 0.2
        let config = LiveQueryConfig(config: server.config(sessionToken: "s", realtime: options))
        let started = Date()
        let error = await assertMoziaError {
            try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: timing)
        }
        XCTAssertEqual(error?.code, "REALTIME_TRANSPORT_UNAVAILABLE")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertTrue(reverb.current?.closed ?? false)
    }

    func testPusherError4000RangeStopsWithoutReconnecting() async throws {
        let (_, reverb, recorder, unsubscribe) = try await start()
        reverb.current?.push(event: "pusher:error", data: ["code": 4001, "message": "Application does not exist"])
        try await waitUntil { !recorder.errors.isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recorder.errors.map(\.code), ["REALTIME_PROTOCOL_ERROR"])
        XCTAssertEqual(recorder.errors.first?.status, 4001)
        XCTAssertEqual(reverb.sockets.count, 1)
        try await unsubscribe()
    }

    func testUnsubscribeLeavesClosesStopsAndIsIdempotent() async throws {
        var timing = fastTiming
        timing.heartbeatInterval = 0.05
        let (server, reverb, recorder, unsubscribe) = try await start(timing: timing)
        let socket = try XCTUnwrap(reverb.current)
        try await unsubscribe()

        XCTAssertTrue(socket.closed)
        XCTAssertEqual(socket.sentEvents.last, "pusher:unsubscribe")
        let unsub = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(unsub.path, "/api/apps/4/realtime/unsubscribe")
        XCTAssertEqual(unsub.json, ["collection": "notes", "subscription_id": "sub_1"])
        XCTAssertEqual(unsub.header("X-Connection-Id"), socket.socketId)

        let count = server.requests.count
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(server.requests.count, count, "no heartbeat or other task survives unsubscribe")
        try await unsubscribe()
        XCTAssertEqual(server.requests.count, count, "a second unsubscribe does nothing")
        XCTAssertEqual(reverb.sockets.count, 1)
        XCTAssertEqual(recorder.errors.count, 0)
    }

    func testCancellingSubscribeClosesTheSocket() async throws {
        let core = FakeCore()
        core.hangSubscribe = true
        let server = StubServer { core.handle($0) }
        let reverb = FakeReverb()
        let config = LiveQueryConfig(config: server.config(sessionToken: "s", realtime: options))
        let timing = fastTiming
        let task = Task {
            try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: timing)
        }
        try await waitUntil { !server.requests.isEmpty }
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancellation") } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertTrue(reverb.current?.closed ?? false)
    }

    func testInvalidQueryShapesAreRefusedLocally() async throws {
        let server = StubServer()
        let reverb = FakeReverb()
        let config = LiveQueryConfig(config: server.config(realtime: options))
        for query: [String: Any] in [["where": "status=open"], ["order": 1], ["where": ["when": Date()]]] {
            let error = await assertMoziaError {
                try await subscribe(config: config, appId: 4.asAppId, collection: "notes", query: query,
                                    callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: self.fastTiming)
            }
            XCTAssertEqual(error?.code, "INVALID_JSON_VALUE")
        }
        let slug = await assertMoziaError {
            try await subscribe(config: config, appId: "my-app".asAppId, collection: "notes", query: [:],
                                callbacks: LiveQueryCallbacks(), socketFactory: reverb.factory, timing: self.fastTiming)
        }
        XCTAssertEqual(slug?.code, "INVALID_ARGUMENT")
        XCTAssertEqual(reverb.sockets.count, 0)
        XCTAssertEqual(server.requests.count, 0)
    }

    /// IOS-P2-4: the realtime record type must not expose a record ACL (who else may read
    /// it). Decoding a payload that carries one must not surface it anywhere.
    func testLiveQueryRecordHasNoAcl() throws {
        let payload = #"{"type":"record.updated","collection_id":4,"record":{"id":9,"data":{"t":1},"acl":{"read":{"app_users":[1,2]}}},"timestamp":"x"}"#
        let event = try JSONDecoder().decode(LiveQueryEventPayload.self, from: Data(payload.utf8))
        let labels = Mirror(reflecting: event.record).children.compactMap(\.label)
        XCTAssertEqual(Set(labels), ["id", "data", "createdAt", "updatedAt"])
        XCTAssertNil(event.moziaRecord.acl)
        XCTAssertNil(event.record.data["acl"])
    }
}
