<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/mozia-wordmark-panel.png">
    <img src=".github/assets/mozia-wordmark.png" alt="Mozia" width="320">
  </picture>
</p>

<p align="center">
  <strong>Your Backend. Your Database. Your Hosting.</strong>
</p>

<p align="center">The Swift client for Mozia — async/await, no dependencies beyond Foundation.</p>

---

> **Availability.** **No release tag**, so Swift Package Manager cannot resolve a version.

Mozia Swift SDK for iOS — a thin wrapper around the Mozia MBaaS API.

## Installation

Once the repository is public and a version is tagged, add the package with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/Mozia-Platform/mozia-ios.git", from: "<tagged version>"),
]
```

The repository is not public and has no tag today, so this will fail to resolve.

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
let downloaded = try await client.files.download(appId: 1.asAppId, fileId: fileId)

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

## Key safety

`appKey` in a client application must be a **public** key type — `javascript_key`,
`client_key` or `dotnet_key`. Never ship a secret key (`rest_api_key`, `master_key`,
`webhook_key`, `file_key`): a key compiled into an app or served in a bundle can be read
from it, and secret keys carry write access to every record in the app.

A public key authorizes analytics and payment intents, and reads plus realtime subscriptions
**only on collections that have been opened to public keys**. It can also list the collections it
is allowed to see. Nothing is open by default: a collection that has not been
granted `public_key_permissions.read` answers 404, the same answer it gives for a collection that
does not exist.

**Record writes and file uploads require an app-user session token** — sign the user in, then use
the session client — and those collections need `app_user_permissions` too. The server applies the
record ACL on top of both.

Grant access with `mozia collections permissions --app <id> --collection <id> --public-read`
(or `--app-user create,read`), or a `PUT /api/apps/{app}/collections/{id}` using a server-side key.

## API

- **Auth**: `signup`, `login`, `logout`, `me`, `withSession`
- **Records**: `query`, `get`, `create`, `update`, `patch`, `delete`
- **Files**: `list`, `upload`, `download`, `getUrl` (deprecated), `delete`

Mobile file operations require an authenticated app-user client created with `withSession(...)`. Public client keys alone cannot list or access files. Trusted server-side keys retain capability-scoped app-wide access.
- **Push**: `send`, `register`
- **Functions**: `invoke`
- **LiveQuery**: `livequerySubscribe` (REST registration returns an opaque private channel; WebSocket events require a separately tested implementation)

## Requirements

- iOS 15+ / macOS 12+
- Swift 5.9+

## License

Apache 2.0
