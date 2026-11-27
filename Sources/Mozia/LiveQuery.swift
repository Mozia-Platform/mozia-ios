import Foundation

/// Realtime event types.
public enum LiveQueryEventType: String, Sendable {
    case created = "record.created"
    case updated = "record.updated"
    case deleted = "record.deleted"
    case removed = "record.removed"
}

/// Payload for a realtime record event.
public struct LiveQueryEventPayload: Decodable, Sendable {
    public let type: String
    public let collectionId: Int
    public let record: LiveQueryRecord
    public let timestamp: String

    enum CodingKeys: String, CodingKey {
        case type, record, timestamp
        case collectionId = "collection_id"
    }

    /// The record as a realtime event carries it. Deliberately has no `acl`: a subscriber
    /// must not learn which other app users can read a record (CI guards this).
    public struct LiveQueryRecord: Decodable, Sendable {
        public let id: Int
        public let data: [String: AnyCodable]
        public let createdAt: String?
        public let updatedAt: String?

        enum CodingKeys: String, CodingKey {
            case id, data
            case createdAt = "created_at"
            case updatedAt = "updated_at"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Int.self, forKey: .id)
            data = ((try? container.decodeIfPresent([String: AnyCodable].self, forKey: .data)) ?? nil) ?? [:]
            createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
            updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        }
    }

    /// The event's record as a ``MoziaRecord`` (no `acl`, `appId` or `isOwner`).
    public var moziaRecord: MoziaRecord {
        MoziaRecord(id: record.id, collectionId: collectionId, data: record.data,
                    createdAt: record.createdAt ?? "", updatedAt: record.updatedAt ?? "")
    }
}

/// Callbacks for a LiveQuery subscription.
///
/// They are called on the subscription's own executor, one at a time and in the order the
/// server sent the events; hop to the main actor yourself before touching UI.
public struct LiveQueryCallbacks: Sendable {
    /// `record.created`.
    public var onEnter: (@Sendable (MoziaRecord) -> Void)?
    /// `record.updated`.
    public var onUpdate: (@Sendable (MoziaRecord) -> Void)?
    /// `record.deleted`, and `record.removed` (the record stopped matching the query or
    /// stopped being visible to this subscriber; its `data` is empty).
    public var onLeave: (@Sendable (MoziaRecord) -> Void)?
    /// Every record event, with its type, before the specific callback above.
    public var onEvent: (@Sendable (LiveQueryEventPayload) -> Void)?
    /// Problems after `subscribe` returned. Codes:
    /// - `REALTIME_TRANSPORT_UNAVAILABLE`: the WebSocket dropped or cannot be reached. Reported
    ///   once per outage; the subscription keeps reconnecting (events sent meanwhile are lost).
    /// - `UNAUTHENTICATED` / `FORBIDDEN` / `NOT_FOUND`: the server refused the subscription
    ///   when it was renewed. Permanent: the subscription is closed.
    /// - `REALTIME_UNAVAILABLE`: Core reported no broadcast transport while renewing; retried.
    /// - `REALTIME_PROTOCOL_ERROR`: a `pusher:error` from the WebSocket server.
    public var onError: (@Sendable (MoziaError) -> Void)?
    /// The channel is joined and events can arrive. Called once before `subscribe` returns
    /// and again after every recovery (reconnect or renewal).
    public var onReady: (@Sendable () -> Void)?

    public init(
        onEnter: (@Sendable (MoziaRecord) -> Void)? = nil,
        onUpdate: (@Sendable (MoziaRecord) -> Void)? = nil,
        onLeave: (@Sendable (MoziaRecord) -> Void)? = nil,
        onEvent: (@Sendable (LiveQueryEventPayload) -> Void)? = nil,
        onError: (@Sendable (MoziaError) -> Void)? = nil,
        onReady: (@Sendable () -> Void)? = nil
    ) {
        self.onEnter = onEnter
        self.onUpdate = onUpdate
        self.onLeave = onLeave
        self.onEvent = onEvent
        self.onError = onError
        self.onReady = onReady
    }
}

/// Extended config for LiveQuery (WebSocket).
///
/// Realtime needs the Reverb key, host, port and TLS flag of your deployment. Give all four
/// here, or set ``MoziaConfig/realtime`` and leave these `nil`. Nothing is guessed: a
/// missing value fails the subscription locally with `REALTIME_NOT_CONFIGURED`.
public struct LiveQueryConfig: Sendable {
    public let config: MoziaConfig
    public var reverbKey: String?
    public var reverbHost: String?
    public var reverbPort: Int?
    public var reverbSecure: Bool?

    public init(config: MoziaConfig, reverbKey: String? = nil, reverbHost: String? = nil, reverbPort: Int? = nil, reverbSecure: Bool? = nil) {
        self.config = config
        self.reverbKey = reverbKey
        self.reverbHost = reverbHost
        self.reverbPort = reverbPort
        self.reverbSecure = reverbSecure
    }

    func resolvedOptions() throws -> RealtimeOptions {
        let given: [Any?] = [reverbKey, reverbHost, reverbPort, reverbSecure]
        let options: RealtimeOptions
        if let key = reverbKey, let host = reverbHost, let port = reverbPort, let tls = reverbSecure {
            options = RealtimeOptions(key: key, host: host, port: port, tls: tls)
        } else if given.allSatisfy({ $0 == nil }), let fromConfig = config.realtime {
            options = fromConfig
        } else {
            var missing: [String] = []
            if reverbKey == nil { missing.append("reverbKey") }
            if reverbHost == nil { missing.append("reverbHost") }
            if reverbPort == nil { missing.append("reverbPort") }
            if reverbSecure == nil { missing.append("reverbSecure") }
            throw MoziaError(
                message: "Realtime needs an explicit Reverb key, host, port and TLS flag (MoziaConfig.realtime or LiveQueryConfig); missing: \(missing.joined(separator: ", ")).",
                status: 0,
                code: MoziaError.Code.realtimeNotConfigured
            )
        }
        guard !options.key.isEmpty, !options.host.isEmpty, (1...65535).contains(options.port) else {
            throw MoziaError(message: "Realtime options are invalid: key and host must be non-empty and port 1-65535.",
                             status: 0, code: MoziaError.Code.realtimeNotConfigured)
        }
        return options
    }
}

/// Subscribe to realtime record changes.
///
/// Protocol (Mozia Core 1.0 and 1.1, Laravel Reverb speaking Pusher protocol 7):
/// 1. open `ws(s)://host:port/app/<key>?protocol=7` and wait for
///    `pusher:connection_established` (its `socket_id` identifies the connection);
/// 2. `POST /api/apps/{app}/realtime/subscribe` with `X-Connection-Id: <socket_id>`;
/// 3. `POST /api/apps/{app}/broadcasting/auth` for the returned private channel;
/// 4. `pusher:subscribe` and wait for `pusher_internal:subscription_succeeded`.
///
/// Returns once the channel is joined, so events can arrive from then on. While it runs,
/// the subscription answers `pusher:ping`, pings an idle server, renews itself with
/// `POST /realtime/heartbeat` every 60 s (Core drops it after 120 s), re-subscribes on a new
/// socket after a disconnect (with exponential backoff up to 30 s) and when Core reports it
/// expired. Delivery is best effort and at most once; there is no replay.
///
/// Call the returned closure to stop: it leaves the channel, closes the socket, ends every
/// background task and `POST`s `/realtime/unsubscribe`. Calling it again does nothing.
///
/// - Throws: `MoziaError` `REALTIME_NOT_CONFIGURED` (nothing sent),
///   `REALTIME_TRANSPORT_UNAVAILABLE` (socket unreachable), `REALTIME_UNAVAILABLE` (Core
///   503), `FORBIDDEN`/`UNAUTHENTICATED`/`NOT_FOUND` from Core, or `CancellationError`.
public func subscribe(
    config: LiveQueryConfig,
    appId: AppId,
    collection: String,
    query: [String: Any] = [:],
    callbacks: LiveQueryCallbacks = LiveQueryCallbacks()
) async throws -> @Sendable () async throws -> Void {
    try await subscribe(config: config, appId: appId, collection: collection, query: query,
                        callbacks: callbacks, socketFactory: URLSessionRealtimeSocket.factory(session: config.config.session),
                        timing: RealtimeTiming())
}

func subscribe(
    config: LiveQueryConfig,
    appId: AppId,
    collection: String,
    query: [String: Any],
    callbacks: LiveQueryCallbacks,
    socketFactory: @escaping RealtimeSocketFactory,
    timing: RealtimeTiming
) async throws -> @Sendable () async throws -> Void {
    let options = try config.resolvedOptions()
    _ = try apiPath(appId, "")
    var body: [String: JSONValue] = ["collection": .string(collection)]
    if let w = query["where"] {
        guard let dict = w as? [String: Any] else {
            throw JSONValue.invalid("a `where` that is not a dictionary", path: "query.where")
        }
        body["where"] = try jsonObject(dict, path: "query.where")
    }
    if let o = query["order"] {
        guard let order = o as? String else {
            throw JSONValue.invalid("an `order` that is not a string", path: "query.order")
        }
        body["order"] = .string(order)
    }

    let connection = LiveQueryConnection(
        config: config.config, options: options, appId: appId, collection: collection,
        subscribeBody: body, callbacks: callbacks, socketFactory: socketFactory, timing: timing
    )
    try await connection.start()
    return { try await connection.close() }
}

// MARK: - Transport

/// One WebSocket connection carrying text frames. `close()` makes a pending and every
/// later `receive()` throw.
protocol RealtimeSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

typealias RealtimeSocketFactory = @Sendable (URL) -> RealtimeSocket

final class URLSessionRealtimeSocket: RealtimeSocket, @unchecked Sendable {
    // URLSessionWebSocketTask is thread-safe; it is only sent messages and cancelled.
    private let task: URLSessionWebSocketTask

    init(session: URLSession, url: URL) {
        task = session.webSocketTask(with: url)
        task.resume()
    }

    static func factory(session: URLSession) -> RealtimeSocketFactory {
        { url in URLSessionRealtimeSocket(session: session, url: url) }
    }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// Timers, overridable by tests.
struct RealtimeTiming: Sendable {
    /// Wait for `connection_established` and for `subscription_succeeded`.
    var joinTimeout: Double = 10
    /// `POST /realtime/heartbeat` period (Core's subscription TTL is 120 s).
    var heartbeatInterval: Double = 60
    /// Idle time before the client pings, until the server announces its own
    /// `activity_timeout` (Pusher protocol default 120 s).
    var activityTimeout: Double = 120
    /// Time allowed for a `pusher:pong` before the socket is considered dead.
    var pongTimeout: Double = 30
    /// Delay before reconnect attempt `n` (0-based): 1, 2, 4, 8, 16, 30, 30, ... seconds.
    var backoff: @Sendable (Int) -> Double = { attempt in min(30, pow(2, Double(attempt))) }
}

struct PusherFrame: Sendable {
    let event: String
    let channel: String?
    let data: JSONValue?

    init?(text: String) {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              let event = json["event"]?.stringValue else { return nil }
        self.event = event
        channel = json["channel"]?.stringValue
        // Pusher sends `data` as a JSON string; accept an object too.
        if case .string(let inner)? = json["data"],
           let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(inner.utf8)) {
            data = parsed
        } else {
            data = json["data"]
        }
    }

    static func encode(event: String, data: JSONValue) -> String {
        (try? JSONValue.object(["event": .string(event), "data": data]).encodedString()) ?? ""
    }
}

private struct SubscribeResponse: Decodable {
    let data: SubscribeData
    struct SubscribeData: Decodable {
        let subscription_id: String
        let channel: String
    }
}

private struct AuthResponseBody: Decodable {
    let auth: String
}

private struct HeartbeatResponse: Decodable {
    let data: HeartbeatData
    struct HeartbeatData: Decodable {
        let active: Bool
    }
}

private func sleep(seconds: Double) async throws {
    try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
}

private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

/// A live-query subscription and its WebSocket. All state lives on this actor; the
/// background work is three tasks (reader/reconnect, heartbeat, keepalive), all ended by
/// `close()`.
actor LiveQueryConnection {
    private let config: MoziaConfig
    private let options: RealtimeOptions
    private let appId: AppId
    private let collection: String
    private let subscribeBody: [String: JSONValue]
    private let callbacks: LiveQueryCallbacks
    private let socketFactory: RealtimeSocketFactory
    private let timing: RealtimeTiming

    private var socket: RealtimeSocket?
    private var socketId: String?
    private var subscriptionId: String?
    private var channel: String?
    private var activityTimeout: Double
    private var lastActivity: TimeInterval = now()
    private var closed = false
    private var outageReported = false

    private var readerTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?

    init(config: MoziaConfig, options: RealtimeOptions, appId: AppId, collection: String,
         subscribeBody: [String: JSONValue], callbacks: LiveQueryCallbacks,
         socketFactory: @escaping RealtimeSocketFactory, timing: RealtimeTiming) {
        self.config = config
        self.options = options
        self.appId = appId
        self.collection = collection
        self.subscribeBody = subscribeBody
        self.callbacks = callbacks
        self.socketFactory = socketFactory
        self.timing = timing
        self.activityTimeout = timing.activityTimeout
    }

    var socketURL: URL {
        var c = URLComponents()
        c.scheme = options.tls ? "wss" : "ws"
        c.host = options.host
        c.port = options.port
        c.percentEncodedPath = "/app/\(percentEncode(options.key))"
        c.percentEncodedQuery = queryString([("protocol", "7"), ("client", "mozia-swift"), ("version", moziaSDKVersion), ("flash", "false")])
        return c.url!
    }

    // MARK: Lifecycle

    func start() async throws {
        do {
            try await establish()
        } catch {
            await teardown(unsubscribeRemotely: true)
            throw error
        }
        callbacks.onReady?()
        readerTask = Task { await self.readLoop() }
        heartbeatTask = Task { await self.heartbeatLoop() }
        keepaliveTask = Task { await self.keepaliveLoop() }
    }

    func close() async throws {
        guard !closed else { return }
        await teardown(unsubscribeRemotely: true)
    }

    /// Ends every task, leaves the channel, closes the socket and (optionally) removes the
    /// subscription from Core. Idempotent.
    private func teardown(unsubscribeRemotely: Bool) async {
        closed = true
        let tasks = [readerTask, heartbeatTask, keepaliveTask]
        readerTask = nil; heartbeatTask = nil; keepaliveTask = nil
        tasks.forEach { $0?.cancel() }

        if let socket, let channel {
            try? await socket.send(PusherFrame.encode(event: "pusher:unsubscribe", data: ["channel": .string(channel)]))
        }
        socket?.close()
        socket = nil
        for task in tasks { await task?.value }

        if unsubscribeRemotely, let id = subscriptionId {
            await unsubscribeRemote(subscriptionId: id, connectionId: socketId)
        }
        subscriptionId = nil
        channel = nil
    }

    private func unsubscribeRemote(subscriptionId id: String, connectionId: String?) async {
        var headers: [String: String] = [:]
        if let connectionId { headers["X-Connection-Id"] = connectionId }
        // Best effort: a subscription Core already dropped (404) is the state we want.
        let _: EmptyResponse? = try? await request(
            config: config, path: appPath(appId: appId, path: "/realtime/unsubscribe"),
            method: "POST",
            json: ["collection": .string(collection), "subscription_id": .string(id)],
            headers: headers)
    }

    // MARK: Establishing

    /// Opens a socket, registers the subscription on it and joins the channel. Reads the
    /// socket inline: no reader task runs while this does.
    private func establish() async throws {
        let socket = socketFactory(socketURL)
        self.socket = socket
        lastActivity = now()

        let established = try await awaitFrame(on: socket, event: "pusher:connection_established", channel: nil)
        guard let socketId = established.data?["socket_id"]?.stringValue, !socketId.isEmpty else {
            throw MoziaError(message: "pusher:connection_established carried no socket_id.", status: 0,
                             code: MoziaError.Code.realtimeProtocolError)
        }
        if let timeout = established.data?["activity_timeout"], let seconds = timeout.intValue, seconds > 0 {
            activityTimeout = Double(seconds)
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        // A previous subscription (before a reconnect) belonged to the old socket id.
        if let old = subscriptionId {
            subscriptionId = nil
            await unsubscribeRemote(subscriptionId: old, connectionId: self.socketId)
        }
        self.socketId = socketId
        try await register(on: socket, socketId: socketId)
        _ = try await awaitFrame(on: socket, event: "pusher_internal:subscription_succeeded", channel: channel)
        outageReported = false
    }

    /// REST subscribe + channel auth + `pusher:subscribe` on an open socket.
    private func register(on socket: RealtimeSocket, socketId: String) async throws {
        let sub: SubscribeResponse = try await request(
            config: config, path: appPath(appId: appId, path: "/realtime/subscribe"),
            method: "POST", json: .object(subscribeBody), headers: ["X-Connection-Id": socketId])
        subscriptionId = sub.data.subscription_id
        channel = sub.data.channel

        let auth: AuthResponseBody = try await request(
            config: config, path: appPath(appId: appId, path: "/broadcasting/auth"),
            method: "POST",
            json: ["socket_id": .string(socketId), "channel_name": .string(sub.data.channel)],
            headers: ["X-Connection-Id": socketId])

        try await socket.send(PusherFrame.encode(event: "pusher:subscribe",
            data: ["channel": .string(sub.data.channel), "auth": .string(auth.auth)]))
    }

    /// Reads until the wanted frame arrives, answering pings; times out after
    /// `joinTimeout` by closing the socket.
    private func awaitFrame(on socket: RealtimeSocket, event: String, channel: String?) async throws -> PusherFrame {
        let deadline = timing.joinTimeout
        let timeout = Task {
            try? await sleep(seconds: deadline)
            if !Task.isCancelled { socket.close() }
        }
        defer { timeout.cancel() }
        do {
            while true {
                let text = try await socket.receive()
                lastActivity = now()
                guard let frame = PusherFrame(text: text) else { continue }
                if frame.event == "pusher:ping" {
                    try? await socket.send(PusherFrame.encode(event: "pusher:pong", data: [:]))
                    continue
                }
                if frame.event == "pusher:error" {
                    throw protocolError(frame)
                }
                if frame.event == event && (channel == nil || frame.channel == channel) {
                    return frame
                }
            }
        } catch let error as MoziaError {
            throw error
        } catch {
            if Task.isCancelled || closed { throw CancellationError() }
            throw MoziaError(
                message: "Realtime WebSocket \(socketURL.absoluteString) did not complete \(event): \(error.localizedDescription)",
                status: 0, code: MoziaError.Code.realtimeTransportUnavailable)
        }
    }

    private func protocolError(_ frame: PusherFrame) -> MoziaError {
        let code = frame.data?["code"]?.intValue
        let message = frame.data?["message"]?.stringValue ?? "pusher:error"
        return MoziaError(message: "WebSocket server error\(code.map { " \($0)" } ?? ""): \(message)",
                          status: code ?? 0, code: MoziaError.Code.realtimeProtocolError)
    }

    // MARK: Steady state

    private func readLoop() async {
        while !closed && !Task.isCancelled {
            if let socket {
                do {
                    while !closed {
                        let text = try await socket.receive()
                        try await handle(text, socket: socket)
                    }
                } catch let error as MoziaError where error.code == MoziaError.Code.realtimeProtocolError {
                    if Self.isPermanent(error) {
                        // Pusher 4000-4099: do not reconnect.
                        await fail(error)
                        return
                    }
                    // 4100-4299: reconnect; this report stands for the whole outage.
                    reportOutage(error)
                    socket.close()
                } catch {
                    socket.close()
                }
            }
            guard !closed, !Task.isCancelled else { return }
            await reconnect()
        }
    }

    private func handle(_ text: String, socket: RealtimeSocket) async throws {
        lastActivity = now()
        guard let frame = PusherFrame(text: text) else { return }
        switch frame.event {
        case "pusher:ping":
            try? await socket.send(PusherFrame.encode(event: "pusher:pong", data: [:]))
        case "pusher:error":
            throw protocolError(frame)
        case "pusher_internal:subscription_succeeded":
            if frame.channel == channel { callbacks.onReady?() }
        case LiveQueryEventType.created.rawValue, LiveQueryEventType.updated.rawValue,
             LiveQueryEventType.deleted.rawValue, LiveQueryEventType.removed.rawValue:
            guard frame.channel == channel, let data = frame.data,
                  let payload = try? JSONDecoder().decode(LiveQueryEventPayload.self, from: data.encoded()) else { return }
            deliver(payload, type: LiveQueryEventType(rawValue: frame.event)!)
        default:
            break
        }
    }

    private func deliver(_ payload: LiveQueryEventPayload, type: LiveQueryEventType) {
        callbacks.onEvent?(payload)
        let record = payload.moziaRecord
        switch type {
        case .created: callbacks.onEnter?(record)
        case .updated: callbacks.onUpdate?(record)
        case .deleted, .removed: callbacks.onLeave?(record)
        }
    }

    private func reportOutage(_ error: MoziaError) {
        guard !outageReported else { return }
        outageReported = true
        callbacks.onError?(error)
    }

    /// New socket, new socket id, so a new subscription. Retries with backoff until it
    /// works, the subscription is closed, or Core refuses it for good.
    private func reconnect() async {
        reportOutage(MoziaError(message: "Realtime connection lost; reconnecting. Events published meanwhile are not delivered.",
                                status: 0, code: MoziaError.Code.realtimeTransportUnavailable))
        socket = nil
        var attempt = 0
        while !closed && !Task.isCancelled {
            do {
                try await sleep(seconds: timing.backoff(attempt))
            } catch {
                return
            }
            attempt += 1
            guard !closed else { return }
            do {
                try await establish()
                callbacks.onReady?()
                return
            } catch let error as MoziaError where Self.isPermanent(error) {
                await fail(error)
                return
            } catch is CancellationError {
                return
            } catch let error as MoziaError {
                socket?.close()
                reportOutage(error)
            } catch {
                socket?.close()
            }
        }
    }

    /// Statuses that will not change by retrying: the credential or the collection.
    static func isPermanent(_ error: MoziaError) -> Bool {
        [401, 403, 404, 422].contains(error.status)
            || (error.code == MoziaError.Code.realtimeProtocolError && (4000...4099).contains(error.status))
    }

    /// Permanent failure, from inside one of the background tasks (so it cannot await
    /// them). `closed` stops the other loops; the remote unsubscribe runs before the tasks
    /// are cancelled, or the cancellation would abort it.
    private func fail(_ error: MoziaError) async {
        guard !closed else { return }
        closed = true
        callbacks.onError?(error)
        socket?.close()
        socket = nil
        if let id = subscriptionId {
            subscriptionId = nil
            await unsubscribeRemote(subscriptionId: id, connectionId: socketId)
        }
        channel = nil
        readerTask?.cancel(); heartbeatTask?.cancel(); keepaliveTask?.cancel()
    }

    private func heartbeatLoop() async {
        while !closed && !Task.isCancelled {
            do { try await sleep(seconds: timing.heartbeatInterval) } catch { return }
            guard !closed, let socketId, let socket, channel != nil else { continue }
            do {
                let res: HeartbeatResponse = try await request(
                    config: config, path: appPath(appId: appId, path: "/realtime/heartbeat"),
                    method: "POST", json: [:], headers: ["X-Connection-Id": socketId])
                if !res.data.active && !closed && self.socketId == socketId {
                    // Core dropped the subscription (missed heartbeats, e.g. while the app
                    // was suspended) but the socket is alive: register again on it.
                    if let old = channel {
                        try? await socket.send(PusherFrame.encode(event: "pusher:unsubscribe", data: ["channel": .string(old)]))
                    }
                    subscriptionId = nil
                    try await register(on: socket, socketId: socketId)
                }
            } catch is CancellationError {
                return
            } catch let error as MoziaError {
                if Self.isPermanent(error) {
                    await fail(error)
                    return
                }
                callbacks.onError?(error)
            } catch {
                continue
            }
        }
    }

    /// Pings an idle server and drops a socket that does not answer, which hands it to the
    /// reader's reconnect path.
    private func keepaliveLoop() async {
        while !closed && !Task.isCancelled {
            do { try await sleep(seconds: min(activityTimeout, 5 + activityTimeout / 4)) } catch { return }
            guard !closed, let socket else { continue }
            let idle = now() - lastActivity
            guard idle >= activityTimeout else { continue }
            try? await socket.send(PusherFrame.encode(event: "pusher:ping", data: [:]))
            let pinged = now()
            do { try await sleep(seconds: timing.pongTimeout) } catch { return }
            if !closed, self.socket === socket, lastActivity < pinged {
                socket.close()
            }
        }
    }
}

let moziaSDKVersion = "1.0.0"
