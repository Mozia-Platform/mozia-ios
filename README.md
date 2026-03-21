# Mozia iOS SDK

Mozia Swift SDK for iOS — a thin wrapper around the Mozia MBaaS API.

## Installation

Add the package to your project via Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/mozia-platform/mozia-ios.git", from: "0.1.0"),
]
```

## Quick Start

```swift
import Mozia

let mozia = Mozia(config: MoziaConfig(
    serverURL: "https://your-mozia-server.com",
    appKey: "your-app-key"
))

// Auth
let auth = try await mozia.auth.login(appId: 1.asAppId, params: LoginParams(
    email: "user@example.com",
    password: "secret"
))
let client = mozia.withSession(auth.data.sessionToken)

// Records
let records = try await client.records.query(appId: 1.asAppId, collectionId: 1, params: QueryParams(
    where: ["status": "active"],
    limit: 10,
    includeTotal: false
))
try await client.records.create(appId: 1.asAppId, collectionId: 1, data: ["title": "Hello"])
try await client.records.patch(appId: 1.asAppId, collectionId: 1, recordId: 1, data: ["status": "archived"])

// Files
try await client.files.upload(appId: 1.asAppId, data: fileData, filename: "photo.jpg")

// Push
try await client.push.send(appId: 1.asAppId, payload: PushPayload(title: "Hi", body: "Hello!"))
try await client.push.register(appId: 1.asAppId, deviceToken: "fcm-token", deviceType: "ios")

// Cloud Functions
try await client.functions.invoke(appId: 1.asAppId, name: "myFunction", params: ["foo": "bar"])

// LiveQuery (realtime — REST subscribe/unsubscribe)
let unsubscribe = try await mozia.livequerySubscribe(
    appId: 1.asAppId,
    collection: "posts",
    query: ["where": ["status": "published"], "order": "-createdAt"]
)
// later: try await unsubscribe()
```

## API

- **Auth**: `signup`, `login`, `logout`, `me`, `withSession`
- **Records**: `query`, `get`, `create`, `update`, `patch`, `delete`
- **Files**: `list`, `upload`, `getUrl`, `delete`
- **Push**: `send`, `register`
- **Functions**: `invoke`
- **LiveQuery**: `livequerySubscribe` (REST subscription; WebSocket events require custom implementation)

## Requirements

- iOS 15+ / macOS 12+
- Swift 5.9+

## License

Apache 2.0
