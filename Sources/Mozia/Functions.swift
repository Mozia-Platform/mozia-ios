import Foundation

public func createFunctions(config: MoziaConfig) -> FunctionsAPI {
    FunctionsAPI(config: config)
}

public struct FunctionsAPI {
    let config: MoziaConfig

    public func invoke(appId: AppId, name: String, params: [String: Any] = [:]) async throws -> FunctionResponse {
        let body = try JSONSerialization.data(withJSONObject: ["params": params])
        return try await request(config: config, path: appPath(appId: appId, path: "/functions/\(name)"),
            options: RequestOptions(method: "POST", body: body))
    }
}

public struct FunctionResponse: Decodable {
    public let data: FunctionResult
    public struct FunctionResult: Decodable {
        public let result: AnyCodable?
    }
}
