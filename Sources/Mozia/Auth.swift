import Foundation

public struct AuthResponse: Decodable {
    public let success: Bool
    public let data: AuthData
    public let message: String?

    public struct AuthData: Decodable {
        public let user: AuthUser
        public let sessionToken: String
        public let session: SessionInfo?
        public let installation: InstallationInfo?

        enum CodingKeys: String, CodingKey {
            case user, session, installation
            case sessionToken = "session_token"
        }

        public struct AuthUser: Decodable {
            public let id: Int
            public let name: String?
            public let email: String?
        }

        public struct SessionInfo: Decodable {
            public let id: Int
            public let expiresAt: String?
            enum CodingKeys: String, CodingKey { case id; case expiresAt = "expires_at" }
        }

        public struct InstallationInfo: Decodable {
            public let id: Int
            public let deviceType: String?
            enum CodingKeys: String, CodingKey { case id; case deviceType = "device_type" }
        }
    }
}

public struct MeResponse: Decodable {
    public let success: Bool
    public let data: MeData
    public struct MeData: Decodable {
        public let user: AuthResponse.AuthData.AuthUser
    }
}

public struct LogoutResponse: Decodable {
    public let success: Bool
    public let message: String?
}

public func createAuth(config: MoziaConfig) -> AuthAPI {
    AuthAPI(config: config)
}

public struct AuthAPI {
    let config: MoziaConfig

    public func signup(appId: AppId, params: SignupParams) async throws -> AuthResponse {
        let body = try JSONEncoder().encode(params)
        return try await request(config: config, path: appPath(appId: appId, path: "/auth/signup"),
            options: RequestOptions(method: "POST", body: body))
    }

    public func login(appId: AppId, params: LoginParams) async throws -> AuthResponse {
        let body = try JSONEncoder().encode(params)
        return try await request(config: config, path: appPath(appId: appId, path: "/auth/login"),
            options: RequestOptions(method: "POST", body: body))
    }

    public func logout(appId: AppId, deleteInstallation: Bool = false) async throws -> LogoutResponse {
        let payload = ["delete_installation": deleteInstallation]
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await request(config: config, path: appPath(appId: appId, path: "/auth/logout"),
            options: RequestOptions(method: "POST", body: body))
    }

    public func me(appId: AppId) async throws -> MeResponse {
        try await request(config: config, path: appPath(appId: appId, path: "/auth/me"))
    }
}
