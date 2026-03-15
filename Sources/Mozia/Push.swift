import Foundation

/// Create push API module.
public func createPush(config: MoziaConfig) -> PushAPI {
    PushAPI(config: config)
}

public struct PushAPI {
    let config: MoziaConfig

    /// Send a push notification.
    public func send(appId: AppId, payload: PushPayload) async throws -> PushSendResponse {
        let body = try JSONEncoder().encode(payload)
        return try await request(
            config: config,
            path: appPath(appId: appId, path: "/push/send"),
            options: RequestOptions(method: "POST", body: body)
        )
    }

    /// Register a device for push notifications.
    public func register(
        appId: AppId,
        deviceToken: String,
        deviceType: String = "ios",
        appUserId: Int? = nil,
        appVersion: String? = nil,
        locale: String? = nil,
        pushType: String? = nil
    ) async throws -> InstallationResponse {
        var params: [String: Any] = [
            "device_token": deviceToken,
            "device_type": deviceType,
        ]
        if let uid = appUserId { params["app_user_id"] = uid }
        if let v = appVersion { params["app_version"] = v }
        if let l = locale { params["locale"] = l }
        if let p = pushType { params["push_type"] = p }

        let body = try JSONSerialization.data(withJSONObject: params)
        return try await request(
            config: config,
            path: appPath(appId: appId, path: "/installations"),
            options: RequestOptions(method: "POST", body: body)
        )
    }
}

public struct PushSendResponse: Decodable {
    public let data: PushSendData

    public struct PushSendData: Decodable {
        public let queued: Int
        public let message: String
    }
}

public struct InstallationResponse: Decodable {
    public let data: Installation
}
