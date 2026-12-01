import Foundation

/// Observable state of a ``MoziaPushTokenManager``.
///
/// `Equatable` and free of the raw token: a failure carries the server/SDK `code` and
/// message, a success carries only the masked suffix.
public enum MoziaPushSyncState: Sendable, Equatable {
    /// No token synced and nothing in flight.
    case idle
    /// A register / rotate / remove is in flight.
    case syncing
    /// The current device is registered; `suffix` is the masked token suffix Core returned.
    case registered(suffix: String?)
    /// The installation was removed (logout).
    case removed
    /// The last operation failed. `code` is the ``MoziaError`` code when there was one.
    case failed(code: String?, message: String)
}

/// Provider-agnostic push-token lifecycle coordinator for the current device.
///
/// It ties together two things the application owns and the SDK does not: the current push
/// **token** (an APNs device token or an FCM registration token — this type does not care
/// which, and never obtains one itself) and the current app-user **session** (surfaced as an
/// ``InstallationsAPI`` bound to that session, or `nil` when logged out). From those it drives
/// ``InstallationsAPI`` register / rotate / remove calls in response to the application's
/// lifecycle events.
///
/// Behaviour:
/// - **login** → register the device under the new session;
/// - **token refresh** → rotate the token in place (or register first if not yet registered);
/// - **account switch** → re-register under the new session (the app must have removed or
///   logged out the prior session first — otherwise Core answers `409
///   INSTALLATION_OWNERSHIP_CONFLICT`, surfaced as ``MoziaPushSyncState/failed(code:message:)``);
/// - **logout** → await any in-flight sync, then remove the installation.
///
/// Concurrency: an `actor`, so its state is race-free without locks. At most one network
/// operation runs at a time; concurrent refreshes are **coalesced** into a single follow-up,
/// so two near-simultaneous refreshes converge to register-then-rotate and never issue two
/// registrations. Every session change **bumps a generation**; a sync whose generation is no
/// longer current when its request returns has its **local result discarded** — note this does
/// not cancel the already-issued server request, which Core has already processed. The managed
/// sync `Task` is stored (never an unmanaged detached task) and `remove()` awaits it before
/// issuing the `DELETE`. Cancellation is preserved and never recorded as a failure.
///
/// Raw tokens are never logged and never leave ``MoziaPushSyncState`` (which exposes only the
/// masked suffix).
public actor MoziaPushTokenManager {
    /// Supplies an ``InstallationsAPI`` bound to the current app-user session, or `nil` when no
    /// session is active. Called afresh on every operation so a rotated session is picked up.
    public typealias APIProvider = @Sendable () async -> InstallationsAPI?
    /// Supplies the current push token, or `nil`/empty when none is available yet.
    public typealias TokenProvider = @Sendable () async throws -> String?

    private let appId: AppId
    private let apiProvider: APIProvider
    private let tokenProvider: TokenProvider
    private let deviceType: MoziaDeviceType
    private let pushType: MoziaPushType?
    private let appVersion: String?
    private let locale: String?

    /// Bumped on every session change (login, account switch, logout). A sync tags itself with
    /// the generation it started under and discards its local result if that is no longer current.
    private var generation = 0
    /// The token last successfully registered or rotated. Held only to decide register-vs-rotate;
    /// never logged.
    private var registeredToken: String?
    /// The generation the current registration belongs to, so a fresh session registers anew.
    private var registeredGeneration: Int?

    private var state: MoziaPushSyncState = .idle
    /// The one in-flight sync, if any. Stored (not detached) so `remove()` can await it and a
    /// follow-up refresh can be serialized behind it.
    private var running: Task<Void, Never>?
    /// At most one coalesced refresh waiting behind the running sync.
    private var pendingRefresh = false

    private var observers: [UUID: AsyncStream<MoziaPushSyncState>.Continuation] = [:]

    public init(
        appId: AppId,
        api: @escaping APIProvider,
        token: @escaping TokenProvider,
        deviceType: MoziaDeviceType = .ios,
        pushType: MoziaPushType? = nil,
        appVersion: String? = nil,
        locale: String? = nil
    ) {
        self.appId = appId
        self.apiProvider = api
        self.tokenProvider = token
        self.deviceType = deviceType
        self.pushType = pushType
        self.appVersion = appVersion
        self.locale = locale
    }

    // MARK: Observation

    /// The current state.
    public var currentState: MoziaPushSyncState { state }

    /// An async stream of state changes. It yields the current state immediately, then every
    /// subsequent change. Multiple concurrent observers are supported; each is dropped when its
    /// iteration ends.
    public func states() -> AsyncStream<MoziaPushSyncState> {
        // The builder closure is non-escaping and runs synchronously here, inside the actor,
        // so it may register the continuation directly.
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
            continuation.yield(state)
        }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func emit(_ newState: MoziaPushSyncState) {
        state = newState
        for continuation in observers.values { continuation.yield(newState) }
    }

    // MARK: Lifecycle events

    /// Call after a successful login with a fresh app-user session. Registers the device.
    public func onLogin() {
        bumpGeneration()
        scheduleSync()
    }

    /// Call when the push token has changed. Rotates the token in place (registering first if
    /// the device is not yet registered for the current session).
    public func onTokenRefresh() {
        scheduleSync()
    }

    /// Call after switching to a different app user. Re-registers under the new session; the
    /// prior session's installation must already have been removed / logged out.
    public func onAccountSwitch() {
        bumpGeneration()
        scheduleSync()
    }

    /// Call on logout. Awaits any in-flight sync (so its result cannot land after removal),
    /// then removes the current device's installation.
    public func onLogout() async {
        bumpGeneration()
        pendingRefresh = false
        await running?.value
        emit(.syncing)
        guard let api = await apiProvider() else {
            // No session to remove against; treat the local installation as gone.
            registeredToken = nil
            registeredGeneration = nil
            emit(.removed)
            return
        }
        do {
            _ = try await api.remove(appId: appId)
            registeredToken = nil
            registeredGeneration = nil
            emit(.removed)
        } catch is CancellationError {
            return
        } catch let error as MoziaError {
            emit(.failed(code: error.code, message: error.message))
        } catch {
            emit(.failed(code: nil, message: "\(error)"))
        }
    }

    // MARK: Sync engine

    private func bumpGeneration() {
        generation += 1
        registeredToken = nil
        registeredGeneration = nil
    }

    private func scheduleSync() {
        guard running == nil else {
            // Coalesce: one follow-up is enough — it will read the latest token.
            pendingRefresh = true
            return
        }
        startRun()
    }

    private func startRun() {
        running = Task { [weak self] in
            await self?.runSync()
            await self?.runFinished()
        }
    }

    private func runFinished() {
        running = nil
        if pendingRefresh {
            pendingRefresh = false
            startRun()
        }
    }

    private func runSync() async {
        let gen = generation
        emit(.syncing)

        let token: String?
        do {
            token = try await tokenProvider()
        } catch is CancellationError {
            return
        } catch {
            if gen == generation { emit(.failed(code: nil, message: "\(error)")) }
            return
        }

        guard let token, !token.isEmpty else {
            if gen == generation { emit(.idle) }
            return
        }

        guard let api = await apiProvider() else {
            if gen == generation {
                emit(.failed(code: "UNAUTHENTICATED",
                             message: "No active session; cannot register the push installation."))
            }
            return
        }

        do {
            let installation: MoziaInstallation
            if registeredGeneration == gen, registeredToken != nil {
                // Already registered under this session: rotate the token in place.
                installation = try await api.updateToken(appId: appId, deviceToken: token)
            } else {
                installation = try await api.register(
                    appId: appId, deviceToken: token, deviceType: deviceType,
                    pushType: pushType, appVersion: appVersion, locale: locale)
            }
            // The request has already reached Core. If the session changed while it was in
            // flight, discard the LOCAL result only — do not cancel or undo the server call.
            guard gen == generation else { return }
            registeredToken = token
            registeredGeneration = gen
            emit(.registered(suffix: installation.deviceTokenSuffix))
        } catch is CancellationError {
            return
        } catch let error as MoziaError {
            guard gen == generation else { return }
            emit(.failed(code: error.code, message: error.message))
        } catch {
            guard gen == generation else { return }
            emit(.failed(code: nil, message: "\(error)"))
        }
    }
}
