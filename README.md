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

Mozia Swift SDK for iOS and macOS — a client for the Mozia Core app API (minimum compatible
Mozia Core 1.2.0; 1.1.0 is qualified against Core 1.2.0): app-user auth, records, files and realtime live queries.

## Installation

Add the package with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/Mozia-Platform/mozia-ios.git", from: "1.2.0"),
]
```

The package is SwiftPM only (no CocoaPods podspec, no Carthage or XCFramework).

## Quick Start

```swift
import Mozia

let mozia = Mozia(config: MoziaConfig(
    serverURL: "https://your-mozia-server.com",
    appKey: "mz_client_…"            // a PUBLIC key; see "Key safety"
))

// Auth
let auth = try await mozia.auth.login(appId: 1.asAppId, params: LoginParams(
    email: "user@example.com",
    password: "secret"
))
let client = mozia.withSession(auth.data.sessionToken)

// Records
let page = try await client.records.query(appId: 1.asAppId, collectionId: 1, params: QueryParams(
    where: ["status": "active", "price": ["$gt": 100]],
    order: "-createdAt",
    limit: 10,
    includeTotal: false
))
let created = try await client.records.create(appId: 1.asAppId, collectionId: 1, data: ["title": "Hello"])
var data: [String: Any] = created.data.data       // a record's data can be written back as read
data["status"] = "archived"
try await client.records.update(appId: 1.asAppId, collectionId: 1, recordId: created.data.id, data: data)

// Files
let file = try await client.files.upload(appId: 1.asAppId, data: jpegData, filename: "photo.jpg")
// mimeType defaults to the extension's type (image/jpeg here); pass mimeType: to override.
let bytes = try await client.files.download(appId: 1.asAppId, fileId: file.data.id)
```

### Realtime (live queries, Beta)

Realtime runs over Laravel Reverb (Pusher protocol 7). Ask your server operator for the
Reverb key, host, port and whether it uses TLS. There are no defaults: without them a
subscription fails on the device with `REALTIME_NOT_CONFIGURED`.

```swift
let mozia = Mozia(config: MoziaConfig(
    serverURL: "https://api.example.com",
    appKey: "mz_client_…",
    realtime: RealtimeOptions(key: "your-reverb-app-key", host: "ws.example.com", port: 443, tls: true)
))
let client = mozia.withSession(sessionToken)

let unsubscribe = try await client.livequerySubscribe(
    appId: 1.asAppId,
    collection: "posts",
    query: ["where": ["status": "published"], "order": "-createdAt"],
    callbacks: LiveQueryCallbacks(
        onEnter: { record in print("created", record.id) },
        onUpdate: { record in print("updated", record.id) },
        onLeave: { record in print("deleted or no longer matching", record.id) },
        onError: { error in print(error.code ?? "", error.message) },
        onReady: { print("joined") }
    )
)
// later:
try await unsubscribe()
```

`livequerySubscribe` returns once the channel is joined. While it runs, the subscription
answers server pings, renews itself with Core every 60 s, and reconnects with backoff (up to
30 s) after a disconnect, re-subscribing on the new connection. Callbacks run on the
subscription's own executor, one at a time; hop to the main actor before touching UI.
Delivery is best effort and at most once: events published while the socket is down are not
replayed. Always call the returned closure when you are done.

Realtime errors (thrown by `livequerySubscribe`, or passed to `onError` later):

| Code | Meaning |
|---|---|
| `REALTIME_NOT_CONFIGURED` | No explicit Reverb key/host/port/TLS. Nothing was sent. |
| `REALTIME_UNAVAILABLE` (503) | The server has no broadcast transport configured. |
| `REALTIME_TRANSPORT_UNAVAILABLE` | The WebSocket cannot be reached or dropped. Reported once per outage; the subscription keeps retrying. |
| `NOT_FOUND` / `FORBIDDEN` / `UNAUTHENTICATED` | The collection does not exist or is not readable, or the channel or session was refused. Permanent. |
| `REALTIME_PROTOCOL_ERROR` | A `pusher:error` from the WebSocket server. |

### Errors

Every failure is a `MoziaError` with `status` (HTTP status, or `0` when raised on the device),
`code` (Core's code such as `VALIDATION_ERROR`, `FORBIDDEN`, `RATE_LIMIT`, or an SDK code),
`message`, `errors` (field validation messages) and `retryAfter` (seconds, on 429). SDK codes:
`INVALID_JSON_VALUE` (a payload value JSON cannot carry, e.g. a `Date`; nothing is sent),
`PAYLOAD_TOO_LARGE` (upload over 50 MiB; nothing is sent), `NETWORK_ERROR`,
`INVALID_RESPONSE`, `CLIENT_UNSUPPORTED`, and the realtime codes above. Cancelling the calling
task cancels the request and throws `CancellationError`.

## Push notifications and Cloud Functions

**Sending** a push and **Cloud Functions** are not available from a client app. Mozia Core serves
push sending and Cloud Functions only to a server (REST API) key or a dashboard session, and a
client must never hold a server key. `push.send` and `functions.invoke` remain for source
compatibility, are deprecated, and throw `MoziaError` code `CLIENT_UNSUPPORTED` (status 0) without
sending any request. Call those endpoints from your own server. The privileged `push.register`
(registering an arbitrary device on another user's behalf) is likewise refused on the device.

### Self-service push installations (`installations`, requires Mozia Core 1.3.0)

> **Unreleased.** The `installations` API and `MoziaPushTokenManager` below target **Mozia Core
> 1.3.0** and are **not** part of the published 1.1.0 package. They need a Core build that serves
> `me/installation`.

An app user can manage **their own current device** with their app-user session — no server key,
no `app_user_id` (the owner is the session). A push token is not an ownership credential: these
calls only ever address "my current device".

```swift
let client = Mozia(config: config).withSession(sessionToken)

// Register this device. You pass the token string; the SDK never obtains one from the OS.
let installation = try await client.installations.register(
    appId: appId,
    deviceToken: apnsTokenHex,      // or an FCM registration token
    deviceType: .ios,
    pushType: .apns                 // or .fcm
)
print(installation.deviceTokenSuffix ?? "—")   // masked last 6 chars; the raw token is never returned

// Rotate the token in place when it changes.
_ = try await client.installations.updateToken(appId: appId, deviceToken: newApnsTokenHex)

// Update metadata only (any subset).
_ = try await client.installations.updateMetadata(appId: appId, appVersion: "2.0.0", locale: "en-US")

// Remove this device (e.g. on logout).
try await client.installations.remove(appId: appId)
```

Pre-flight, on the device, no request sent: an **empty token** throws `INVALID_ARGUMENT`; **no
session** throws `UNAUTHENTICATED`. Server errors surface with Core's code, notably `409
INSTALLATION_OWNERSHIP_CONFLICT` (registering a token owned by another logged-in user) and `409
INSTALLATION_TOKEN_CONFLICT` (rotating onto a token that names another device). Account switching
requires removing/logging out the prior session before reclaiming a token.

### Token lifecycle manager (`MoziaPushTokenManager`)

An optional, provider-agnostic coordinator that drives the calls above from your app's lifecycle.
It ties together the current push **token** (APNs or FCM — it does not care which) and the current
app-user **session**, and is an `actor`: at most one network call at a time, concurrent refreshes
coalesced so two near-simultaneous refreshes converge to register-then-rotate (never two
registrations), every session change bumps a generation so a late result from a superseded session
is discarded (discarding the local result does **not** cancel the request Core already processed),
and `onLogout()` awaits any in-flight sync before the `DELETE`. Raw tokens are never logged; the
observable `MoziaPushSyncState` carries only the masked suffix.

```swift
let manager = MoziaPushTokenManager(
    appId: appId,
    api: { await currentSessionToken().map { InstallationsAPI(config: config.withSessionToken($0)) } },
    token: { await currentPushToken() },     // your stored APNs hex or FCM token, or nil
    deviceType: .ios,
    pushType: .apns
)

Task { for await state in await manager.states() { render(state) } }

await manager.onLogin()          // register
await manager.onTokenRefresh()   // rotate in place
await manager.onAccountSwitch()  // re-register under the new user
await manager.onLogout()         // await in-flight sync, then remove
```

### Native setup is the app's responsibility (examples only)

The SDK never asks for notification permission, never calls `registerForRemoteNotifications`, and
never touches entitlements, Firebase, your app delegate or notification delegates. You do that, then
hand the resulting token string to the SDK. Distinguish the two token kinds: a native **APNs device
token** is built from the `Data` in `didRegisterForRemoteNotificationsWithDeviceToken`; an **FCM
registration token** is a string from the Firebase SDK. Never register one under the other's
`pushType`.

```swift
// 1. Ask the app to register (your code, e.g. after permission is granted):
//      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
//      DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }

// 2. In your AppDelegate, convert the APNs Data token to hex CORRECTLY and register it:
func application(_ application: UIApplication,
                 didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    // "%02x" per byte — plain String(data:) or description does NOT yield a valid token.
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    Task {
        try? await client.installations.register(appId: appId, deviceToken: hex, deviceType: .ios, pushType: .apns)
        // or, with the manager: push the token into your store, then `await manager.onTokenRefresh()`
    }
}

// 3. Optional FCM (Firebase owns the token; you only forward the string):
//      func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
//          guard let fcmToken else { return }
//          Task { try? await client.installations.register(appId: appId, deviceToken: fcmToken, deviceType: .ios, pushType: .fcm) }
//      }

// 4. On logout: try? await client.installations.remove(appId: appId)   // or await manager.onLogout()
```

## Key safety

`appKey` in a client application must be a **public** key type — `javascript_key`,
`client_key` or `dotnet_key`. Never ship a secret key (`rest_api_key`, `master_key`,
`webhook_key`, `file_key`): a key compiled into an app or served in a bundle can be read
from it, and secret keys carry write access to every record in the app. This SDK only ever
sends `X-Mozia-App-Key` and the app-user `X-Mozia-Session-Token`.

A public key authorizes analytics and payment intents, and reads plus realtime subscriptions
**only on collections that have been opened to public keys**. It can also list the collections it
is allowed to see. Nothing is open by default: a collection that has not been
granted `public_key_permissions.read` answers 404, the same answer it gives for a collection that
does not exist.

**Record writes and file uploads require an app-user session token** — sign the user in, then use
the session client — and those collections need `app_user_permissions` too. The server applies the
record ACL on top of both. Without an `acl`, a record an app user creates is owner-only;
`record.isOwner` tells the client whether it created a record (only the creator may change the
ACL), and `record.acl` is returned only to the creator.

A caller that may write a record but not read it (a write-only ACL grant or an "inbox"
collection) gets a receipt from `create`/`update`/`patch` with Core 1.1.2: `record.readable` is
`false`, `data` is empty and `acl`/`isOwner`/`createdBy` are nil. That does not mean the record is
empty; keep what you sent. A record whose keys are exactly `"0"`, `"1"`, ... can arrive from Core
as a JSON list; the SDK decodes it back to that index-keyed dictionary.

Grant access with `mozia collections permissions --app <id> --collection <id> --public-read`
(or `--app-user create,read`), or a `PUT /api/apps/{app}/collections/{id}` using a server-side key.

## API

- **Auth**: `signup`, `login`, `logout`, `me`, `withSession`
- **Records**: `query` (`where`, `filters`, `order`, `limit`, `skip`, `cursor`, `cursorDirection`,
  `includeTotal`), `get`, `create`, `update`, `patch`, `delete`. Query values are percent-encoded
  with the RFC 3986 unreserved set, so `&`, `+`, `=`, `#`, `%` and non-ASCII text arrive exactly.
- **Files**: `list`, `upload(data:filename:mimeType:)`, `download`, `getUrl` (deprecated), `delete`.
  Mobile file operations require an authenticated app-user client created with `withSession(...)`.
  Public client keys alone cannot list or access files.
- **LiveQuery**: `livequerySubscribe` (see above), or `subscribe(config: LiveQueryConfig, …)`
- **Installations** (self-service, needs Core 1.3.0): `register`, `updateToken`, `updateMetadata`,
  `remove` for the current device, plus the optional `MoziaPushTokenManager` (see above)
- **Push** (`send`, `register`), **Functions**: deprecated, refused on the device (see above)

`Mozia`, `MoziaConfig`, the API structs, `MoziaRecord`, `AnyCodable` and `JSONValue` are
`Sendable`; share one client freely across tasks.

## Requirements

- iOS 17+ / macOS 12+ (the package declares these deployment targets). iOS 15 and 16 are not
  supported.
- `swift-tools-version: 5.9`. CircleCI builds and tests with Xcode 16.4 (Swift 6.1): the unit
  tests on macOS and in the iOS 17.5 and iOS 18.5 Simulators. Also verified locally with Xcode
  26.0.1 (Swift 6.2), including Swift 6 language mode. Not verified on a physical device.

## Development

```sh
swift build
swift test --skip MoziaLiveTests          # unit tests (URLProtocol stub, fake WebSocket)
scripts/check-livequery-acl.sh --self-test && scripts/check-livequery-acl.sh
```

The live suite runs against a disposable Mozia Core 1.0 or 1.1 (it registers a developer and creates
apps): set `MOZIA_LIVE_URL`, `MOZIA_LIVE_REVERB_KEY`, `MOZIA_LIVE_REVERB_PORT` (and optionally
`MOZIA_LIVE_REVERB_STOP` / `MOZIA_LIVE_REVERB_START` for the reconnect test), then
`swift test --filter MoziaLiveTests`. See `Tests/MoziaLiveTests/LiveSupport.swift`. CircleCI's
approval-gated macOS job runs the same suite against a disposable Mozia Core on PostgreSQL 16 with
Reverb (`scripts/ci-live-core.sh`), built from the Core commit in the pipeline parameter
`core_sha`.

`Examples/MoziaSmoke` is a minimal iOS app that depends on this package by local path.

## License

Apache-2.0 © 2026 Mokhlas Hussein. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
