import Foundation

/// Create push API module.
public func createPush(config: MoziaConfig) -> PushAPI {
    PushAPI(config: config)
}

/// Push sending and device registration.
///
/// Mozia Core 1.0 serves `push/send` and `installations` only to a server (REST API)
/// key or a dashboard session, and a client SDK must never hold a server
/// key. Both methods are kept for source compatibility, but fail on the device with
/// `MoziaError` code `CLIENT_UNSUPPORTED` (status 0) without sending any request. Register
/// devices and send pushes from your own server.
public struct PushAPI: Sendable {
    let config: MoziaConfig

    /// Always throws `CLIENT_UNSUPPORTED`; no request is sent.
    @available(*, deprecated, message: "Push sending requires a server key and is not available to client SDKs in Mozia Core 1.0. Send pushes from your server.")
    public func send(appId: AppId, payload: PushPayload) async throws -> PushSendResponse {
        throw MoziaError.clientUnsupported("Push sending")
    }

    /// Always throws `CLIENT_UNSUPPORTED`; no request is sent.
    @available(*, deprecated, message: "Device installations require a server key and are not available to client SDKs in Mozia Core 1.0. Register devices from your server.")
    public func register(
        appId: AppId,
        deviceToken: String,
        deviceType: String = "ios",
        appUserId: Int? = nil,
        appVersion: String? = nil,
        locale: String? = nil,
        pushType: String? = nil
    ) async throws -> InstallationResponse {
        throw MoziaError.clientUnsupported("Device installation registration")
    }
}

public struct PushSendResponse: Decodable, Sendable {
    public let data: PushSendData

    public struct PushSendData: Decodable, Sendable {
        public let queued: Int
        public let message: String
    }
}

public struct InstallationResponse: Decodable, Sendable {
    public let data: Installation
}
