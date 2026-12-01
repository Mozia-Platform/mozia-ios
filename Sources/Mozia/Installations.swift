import Foundation

/// Create the installation self-management module.
public func createInstallations(config: MoziaConfig) -> InstallationsAPI {
    InstallationsAPI(config: config)
}

/// Device platform for a push installation. Core accepts exactly these four values.
public enum MoziaDeviceType: String, Sendable, Hashable, CaseIterable {
    case ios
    case android
    case web
    case desktop
}

/// Push transport for an installation. Optional on every call; Core infers it when absent.
///
/// Keep these apart: an ``apns`` installation carries a native **APNs device token** (the
/// hex string built from the `Data` handed to `didRegisterForRemoteNotificationsWithDeviceToken`),
/// an ``fcm`` installation carries a **Firebase registration token**. They are different
/// strings from different systems — never register one under the other's `pushType`.
public enum MoziaPushType: String, Sendable, Hashable, CaseIterable {
    case fcm
    case apns
}

/// Self-service push installation management for the **current device**, scoped to the
/// caller's own app-user session (Core 1.3.0 `me/installation`).
///
/// Every call authenticates with the public app key plus the app-user session token already
/// held by ``MoziaConfig`` — there is no server key and no `app_user_id`: the owner is the
/// session. A push token is **not** an ownership credential, so these endpoints only ever
/// address "my current device"; an arbitrary installation id can never be reached from here.
///
/// The caller supplies the token string (an APNs device token or an application-obtained FCM
/// registration token); the SDK never asks the OS for one. Raw tokens are never logged, and
/// Core never returns a raw token — responses carry only a masked ``MoziaInstallation/deviceTokenSuffix``.
///
/// Local pre-flight (no request is sent): an empty token throws `INVALID_ARGUMENT`; a missing
/// session throws `UNAUTHENTICATED`.
///
/// > Important: This is **not** privileged push sending. Sending a push, and registering a
/// > device on another user's behalf, still require a server key — see ``PushAPI``, which
/// > remains refused on the device.
public struct InstallationsAPI: Sendable {
    let config: MoziaConfig

    private static let path = "/me/installation"

    /// Register (or re-register) the current device. Core answers `201`.
    ///
    /// - Parameters:
    ///   - deviceToken: the push token string. An APNs device token (see the README for the
    ///     correct `Data` → hex conversion) or an FCM registration token. Must be non-empty.
    ///   - deviceType: the platform. Defaults to ``MoziaDeviceType/ios``.
    ///   - pushType: the transport (`apns` or `fcm`). Optional.
    ///   - appVersion: optional app version string (≤ 50 characters server-side).
    ///   - locale: optional locale (≤ 10 characters server-side).
    public func register(
        appId: AppId,
        deviceToken: String,
        deviceType: MoziaDeviceType = .ios,
        pushType: MoziaPushType? = nil,
        appVersion: String? = nil,
        locale: String? = nil
    ) async throws -> MoziaInstallation {
        try requireSession()
        try requireToken(deviceToken)
        var body: [String: JSONValue] = [
            "device_token": .string(deviceToken),
            "device_type": .string(deviceType.rawValue),
        ]
        if let pushType { body["push_type"] = .string(pushType.rawValue) }
        if let appVersion { body["app_version"] = .string(appVersion) }
        if let locale { body["locale"] = .string(locale) }
        let response: MoziaInstallationResponse = try await request(
            config: config, path: try apiPath(appId, Self.path), method: "POST", json: .object(body))
        return response.data
    }

    /// Rotate the current device's token in place (`PATCH`, Core answers `200`). Sends only
    /// `device_token`; every other field is left as it is.
    public func updateToken(appId: AppId, deviceToken: String) async throws -> MoziaInstallation {
        try requireSession()
        try requireToken(deviceToken)
        let response: MoziaInstallationResponse = try await request(
            config: config, path: try apiPath(appId, Self.path), method: "PATCH",
            json: .object(["device_token": .string(deviceToken)]))
        return response.data
    }

    /// Update the current device's metadata (`PATCH`, Core answers `200`). Sends only the
    /// fields passed as non-`nil`; a rotation can also ride along via `deviceToken`.
    ///
    /// Passing nothing to change throws `INVALID_ARGUMENT` locally rather than sending an
    /// empty patch.
    public func updateMetadata(
        appId: AppId,
        deviceToken: String? = nil,
        deviceType: MoziaDeviceType? = nil,
        pushType: MoziaPushType? = nil,
        appVersion: String? = nil,
        locale: String? = nil
    ) async throws -> MoziaInstallation {
        try requireSession()
        var body: [String: JSONValue] = [:]
        if let deviceToken {
            try requireToken(deviceToken)
            body["device_token"] = .string(deviceToken)
        }
        if let deviceType { body["device_type"] = .string(deviceType.rawValue) }
        if let pushType { body["push_type"] = .string(pushType.rawValue) }
        if let appVersion { body["app_version"] = .string(appVersion) }
        if let locale { body["locale"] = .string(locale) }
        guard !body.isEmpty else {
            throw MoziaError.invalidArgument("No installation fields to update.")
        }
        let response: MoziaInstallationResponse = try await request(
            config: config, path: try apiPath(appId, Self.path), method: "PATCH", json: .object(body))
        return response.data
    }

    /// Remove the current device's installation (`DELETE`, Core answers `200`).
    @discardableResult
    public func remove(appId: AppId) async throws -> InstallationRemovalResponse {
        try requireSession()
        return try await request(
            config: config, path: try apiPath(appId, Self.path),
            options: RequestOptions(method: "DELETE"))
    }

    private func requireSession() throws {
        guard let token = config.sessionToken, !token.isEmpty else {
            throw MoziaError.unauthenticated(
                "Push installation self-management requires an app-user session token. Log in first.")
        }
    }

    private func requireToken(_ deviceToken: String) throws {
        if deviceToken.isEmpty {
            throw MoziaError.invalidArgument("A push device token must not be empty.")
        }
    }
}

/// A push installation as Core 1.3.0 returns it from `me/installation`.
///
/// The raw device token is never present: ``deviceTokenSuffix`` is the masked last 6
/// characters (or `nil`), which is all Core ever discloses.
public struct MoziaInstallation: Decodable, Sendable, Hashable {
    public let id: Int
    public let appId: Int
    /// Masked last 6 characters of the stored token (`nil` when Core withholds it). The raw
    /// token is never returned.
    public let deviceTokenSuffix: String?
    public let deviceType: String?
    /// The owning app user's id, as resolved from the session. Never sent by the client.
    public let appUserId: Int?
    public let appVersion: String?
    public let locale: String?
    public let pushType: String?
    public let createdAt: String?
    public let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case appId = "app_id"
        case deviceTokenSuffix = "device_token_suffix"
        case deviceType = "device_type"
        case appUserId = "app_user_id"
        case appVersion = "app_version"
        case locale
        case pushType = "push_type"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: Int,
        appId: Int,
        deviceTokenSuffix: String? = nil,
        deviceType: String? = nil,
        appUserId: Int? = nil,
        appVersion: String? = nil,
        locale: String? = nil,
        pushType: String? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.appId = appId
        self.deviceTokenSuffix = deviceTokenSuffix
        self.deviceType = deviceType
        self.appUserId = appUserId
        self.appVersion = appVersion
        self.locale = locale
        self.pushType = pushType
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Success envelope for a register / rotate / metadata call: `{ "success": true, "data": {...} }`.
public struct MoziaInstallationResponse: Decodable, Sendable {
    public let success: Bool?
    public let data: MoziaInstallation
}

/// Success envelope for a removal: `{ "success": true, "message": "..." }`.
public struct InstallationRemovalResponse: Decodable, Sendable {
    public let success: Bool?
    public let message: String?
}
