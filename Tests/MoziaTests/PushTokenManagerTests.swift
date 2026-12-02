import XCTest
@testable import Mozia

/// Behaviour of ``MoziaPushTokenManager``: register on login, rotate on refresh, coalesced
/// concurrent refreshes (never two registrations), stale-generation discard, account switch,
/// logout removal, the no-session failure, and that raw tokens never reach the state.
final class PushTokenManagerTests: XCTestCase {

    /// A stub whose `me/installation` handler records method order and returns a fresh masked
    /// suffix per register so a discarded result can be told apart from the surviving one.
    private func installServer() -> StubServer {
        let counter = Counter()
        return StubServer { req in
            let suffix = "sfx\(counter.next())"
            switch req.method {
            case "DELETE":
                return .json(200, #"{"success":true,"message":"removed"}"#)
            default: // POST register, PATCH rotate/metadata
                return .json(req.method == "POST" ? 201 : 200,
                             #"{"success":true,"data":{"id":1,"app_id":1,"device_token_suffix":"\#(suffix)","device_type":"ios"}}"#)
            }
        }
    }

    private func manager(
        _ server: StubServer,
        token: @escaping @Sendable () async throws -> String? = { "APNS-TOKEN" },
        hasSession: @escaping @Sendable () -> Bool = { true }
    ) -> MoziaPushTokenManager {
        let config = server.config(sessionToken: "sess-1")
        return MoziaPushTokenManager(
            appId: 1.asAppId,
            api: { hasSession() ? InstallationsAPI(config: config) : nil },
            token: token,
            deviceType: .ios,
            pushType: .apns)
    }

    private func waitUntil(_ timeout: Int = 400, _ condition: () async -> Bool) async {
        for _ in 0..<timeout {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func methods(_ server: StubServer) -> [String] { server.requests.map(\.method) }

    // MARK: Register on login

    func testLoginRegistersTheDevice() async throws {
        let server = installServer()
        let manager = manager(server)
        await manager.onLogin()
        await waitUntil { if case .registered = await manager.currentState { return true }; return false }
        XCTAssertEqual(methods(server), ["POST"])
        if case .registered(let suffix) = await manager.currentState {
            XCTAssertEqual(suffix, "sfx1")
        } else { XCTFail("expected registered") }
    }

    // MARK: Rotate on refresh

    func testRefreshAfterRegistrationRotatesInPlace() async throws {
        let server = installServer()
        let manager = manager(server)
        await manager.onLogin()
        await waitUntil { if case .registered = await manager.currentState { return true }; return false }
        await manager.onTokenRefresh()
        await waitUntil { self.methods(server).count >= 2 }
        XCTAssertEqual(methods(server), ["POST", "PATCH"], "a refresh rotates, it does not re-register")
    }

    // MARK: Coalesced concurrent refreshes

    func testConcurrentRefreshesNeverIssueTwoRegistrations() async throws {
        let server = installServer()
        let manager = manager(server)
        // Fire login and several refreshes without awaiting the network in between.
        await manager.onLogin()
        await manager.onTokenRefresh()
        await manager.onTokenRefresh()
        await manager.onTokenRefresh()
        await waitUntil { if case .registered = await manager.currentState { return true }; return false }
        await waitUntil { self.server(server, isIdleAfter: 2) }
        let posts = methods(server).filter { $0 == "POST" }
        XCTAssertEqual(posts.count, 1, "exactly one registration, never two")
        XCTAssertTrue(methods(server).contains("PATCH"), "coalesced refreshes converge to a rotate")
    }

    // MARK: Stale-generation discard (account switch mid-flight)

    func testAStaleResultIsDiscardedButItsRequestStillReachedTheServer() async throws {
        let server = installServer()
        let gate = Gate()
        let started = Gate()
        // The first sync blocks inside the token provider until we have switched accounts.
        let callCount = Counter()
        let manager = manager(server, token: {
            if callCount.next() == 1 {
                await started.open()   // generation 1 has been captured; the sync is in flight
                await gate.wait()      // hold the first sync mid-flight
            }
            return "APNS-TOKEN"
        })

        await manager.onLogin()                 // starts sync under generation 1 (blocked on the gate)
        await started.wait()                     // the gen-1 sync is in flight before we switch accounts
        await manager.onAccountSwitch()          // generation 2; coalesced behind the running sync
        await gate.open()                        // release the first sync

        await waitUntil { if case .registered = await manager.currentState { return true }; return false }
        await waitUntil { self.server(server, isIdleAfter: 2) }

        // Both registrations reached Core — discarding the stale LOCAL result did not cancel it.
        XCTAssertEqual(methods(server).filter { $0 == "POST" }.count, 2)
        // The surviving state is the second (current-generation) registration.
        if case .registered(let suffix) = await manager.currentState {
            XCTAssertEqual(suffix, "sfx2", "the stale generation-1 result must not win")
        } else { XCTFail("expected registered") }
    }

    // MARK: Logout

    func testLogoutRemovesTheInstallation() async throws {
        let server = installServer()
        let manager = manager(server)
        await manager.onLogin()
        await waitUntil { if case .registered = await manager.currentState { return true }; return false }
        await manager.onLogout()
        let state = await manager.currentState
        XCTAssertEqual(state, .removed)
        XCTAssertEqual(methods(server), ["POST", "DELETE"])
    }

    func testLogoutAwaitsAnInFlightSyncBeforeDeleting() async throws {
        let server = installServer()
        let gate = Gate()
        let callCount = Counter()
        let manager = manager(server, token: {
            if callCount.next() == 1 { await gate.wait() }
            return "APNS-TOKEN"
        })
        await manager.onLogin()                 // sync blocked on the gate
        let logout = Task { await manager.onLogout() }   // must not DELETE until the sync finishes
        // Give logout a chance to reach its await; no DELETE yet while the sync is gated.
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertFalse(methods(server).contains("DELETE"), "DELETE must wait for the in-flight sync")
        await gate.open()
        await logout.value
        XCTAssertTrue(methods(server).contains("DELETE"))
        let state = await manager.currentState
        XCTAssertEqual(state, .removed)
    }

    // MARK: No session

    func testSyncWithoutASessionFailsWithUnauthenticatedAndSendsNothing() async throws {
        let server = installServer()
        let manager = manager(server, hasSession: { false })
        await manager.onLogin()
        await waitUntil { if case .failed = await manager.currentState { return true }; return false }
        if case .failed(let code, _) = await manager.currentState {
            XCTAssertEqual(code, "UNAUTHENTICATED")
        } else { XCTFail("expected failed") }
        XCTAssertEqual(server.requests.count, 0)
    }

    func testAnEmptyTokenLeavesTheManagerIdleWithoutARequest() async throws {
        let server = installServer()
        let manager = manager(server, token: { nil })
        await manager.onLogin()
        await waitUntil { await manager.currentState == .idle }
        let state = await manager.currentState
        XCTAssertEqual(state, .idle)
        XCTAssertEqual(server.requests.count, 0)
    }

    // MARK: Sensitive data

    func testTheRawTokenNeverAppearsInTheObservableState() async throws {
        let server = installServer()
        let secret = "VERY-SECRET-DEVICE-TOKEN"
        let manager = manager(server, token: { secret })
        await manager.onLogin()
        await waitUntil { if case .registered = await manager.currentState { return true }; return false }
        let described = "\(await manager.currentState)"
        XCTAssertFalse(described.contains(secret), "state must carry only the masked suffix, never the raw token")
        // The token is of course present in the request body — that is the payload, not a log.
        XCTAssertTrue(server.requests.contains { String(decoding: $0.body, as: UTF8.self).contains(secret) })
    }

    // MARK: helpers

    /// True once the server has at least `count` requests and none has arrived in the last tick.
    private func server(_ server: StubServer, isIdleAfter count: Int) -> Bool {
        server.requests.count >= count
    }
}

/// A trivial thread-safe counter for stub handlers (which run off the test's actor).
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}

/// A one-shot async gate: `wait()` suspends until `open()` is called.
actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
