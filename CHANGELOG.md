## 1.2.0

- Push notifications: session-scoped installation self-management + MoziaPushTokenManager (provider-agnostic token lifecycle; APNs/FCM). Additive, no new dependencies (no Firebase). Qualified against Core 1.3.0.

> **Push notifications ship as BETA / experimental.** Real-device APNs/FCM delivery has not been
> independently verified. `provider_accepted` means the provider accepted the request, not that the
> device received the notification; duplicate delivery is possible and there is no exactly-once
> guarantee. Push is not production-stable in this release.
- Fixes the 1.1.0 RecordsAPI.search() compilation defect (also shipped as the 1.1.1 maintenance patch).

# Changelog

All notable changes to the Mozia iOS SDK are documented here. The package follows semantic
versioning and is versioned by git tag (no `v` prefix): from 1.0.0, a breaking change bumps the
**major** version.

## [Unreleased]

Requires an upcoming **Mozia Core 1.3.0** that serves app-user self-service push installations
(`me/installation`). Not part of any published tag; source added, unit tests written and not yet
run in CI.

### Added

- **Self-service push installations** (`Mozia.installations`, `InstallationsAPI`): `register`,
  `updateToken`, `updateMetadata` and `remove` manage the **current device** with the app-user
  session only — public app key plus `X-Mozia-Session-Token`, no server key and no `app_user_id`
  (the owner is the session). The caller supplies the token string (an APNs device token or an
  application-obtained FCM registration token); the SDK never obtains one from the OS. New typed
  model `MoziaInstallation` exposes only the masked `deviceTokenSuffix` (the raw token is never
  returned), with `MoziaDeviceType` (`ios`/`android`/`web`/`desktop`) and `MoziaPushType`
  (`fcm`/`apns`). Local pre-flight sends no request: an empty token throws `INVALID_ARGUMENT`, a
  missing session throws `UNAUTHENTICATED`. Server `409 INSTALLATION_OWNERSHIP_CONFLICT` /
  `INSTALLATION_TOKEN_CONFLICT`, `403` and `401` surface with their codes.
- **`MoziaPushTokenManager`**: an optional, provider-agnostic token lifecycle `actor` that drives
  the installation calls from app lifecycle events (`onLogin`, `onTokenRefresh`, `onAccountSwitch`,
  `onLogout`). One network call at a time; concurrent refreshes are coalesced (register-then-rotate,
  never two registrations); a session-generation bump discards a stale result without cancelling the
  already-issued request; `onLogout()` awaits the in-flight sync before the `DELETE`. Observable via
  `states()` (`AsyncStream<MoziaPushSyncState>`), which carries only the masked suffix — raw tokens
  are never logged. No new dependencies; preserves the package's Sendable/concurrency posture.

### Unchanged

- `push.send`, `push.register` (arbitrary/privileged) and `functions.invoke` still require a server
  key and remain refused on the device with `CLIENT_UNSUPPORTED`. Deployment targets, supported
  platforms, Swift tools version and every existing public API are unchanged.

## [1.1.0] - 2026-11-30

Release qualifying the Mozia Swift SDK against Mozia Core 1.2.0. **Minimum compatible Mozia Core: 1.1.2 (qualified against 1.2.0).**
Source-level fixes for the Core response shapes, pending runtime qualification (unit tests
written, not yet run in CI; no live run).

### Fixed

- **A record `data` or `acl` sent as a non-empty JSON list no longer loses its values.** Core sends
  a map whose keys are exactly `0..n-1` as a list. It was decoded as a dictionary under `try?`, so
  the decode failed and `data` silently became `[:]`. A list now decodes as an index-keyed
  dictionary (`["a","b"]` -> `["0": "a", "1": "b"]`), on records and on realtime records; `[]`
  stays an empty dictionary and values nested inside `data` are not changed. This follows the SDK
  response contract for Core 1.1.2 (§4.2, §5.1).
- **An empty `"code": ""` in an error body no longer becomes `MoziaError.code` `""`.** Only a
  non-empty string counts as a code (SDK response contract §6.1); otherwise the status table
  decides, so a 409 with an empty code reports `CONFLICT`.

### Added

- **`MoziaRecord.readable`** (`Bool`, default `true`): `false` on a Core 1.1.2 write receipt
  (`{id, app_id, collection_id, readable:false, created_at, updated_at}`, no `data`), so an app can
  tell a withheld body from an empty record. Only the JSON boolean `false` counts. The public
  memberwise `init` gains a trailing `readable: Bool = true` parameter, so existing calls compile
  unchanged.

### Documented

- A `null` `created_at`/`updated_at` (possible for imported rows) decodes as `""` on
  `MoziaRecord`, as before, and as `nil` on `LiveQueryRecord`.

## [1.0.0]

**First public release**, tag `1.0.0`. It works with Mozia Core 1.0.0 and later and was qualified
against Mozia Core **1.1.0** (tag `v1.1.0`): the unit tests on macOS and in the iOS 26.0
Simulator (Xcode 26.0.1), and the live suite against a disposable Core 1.1.0 with Reverb on
macOS (12/12, including a server without a broadcast transport) and in the Simulator. Earlier,
0.2.0 was qualified in the iOS 17.5 and 18.5 Simulators (Xcode 16.4) against the Core 1.0.0
candidate. Physical devices have not been tested. 0.2.0 was never tagged; its changes, listed
below, ship in 1.0.0.

### Changed since 0.2.0

- Version 1.0.0; the realtime handshake reports `version=1.0.0`.
- `CLIENT_UNSUPPORTED` and deprecation messages no longer name a Core version, and the
  non-numeric app id message says Core addresses apps by numeric id only.

## [0.2.0] — never tagged (its changes ship in 1.0.0)

### Breaking

- **The minimum iOS version is now iOS 17** (was iOS 15). `Package.swift` declares `.iOS(.v17)`;
  macOS stays at 12. Apps that still deploy to iOS 15 or 16 cannot resolve this version. CI runs
  the unit tests in the iOS 17.5 and iOS 18.5 Simulators.
- **Signup now sends the payload the server actually validates.** `SignupParams` changes from
  `(email?, username?, password, data?)` to `(name, email, password, passwordConfirmation,
  deviceInfo?)`. The old shape was rejected with 422 on every call. `LoginParams` becomes
  `(email, password, deviceInfo?)`.
- **`LiveQueryRecord` no longer exposes `acl`** and gains a custom `init(from:)`. Consumers reading
  that property, or re-encoding the type, are affected.
- `MoziaFile.path` is no longer populated: the server does not return storage paths.
- **Push, installations and Cloud Functions are refused on the device.** `push.send`,
  `push.register` and `functions.invoke` keep their signatures but are deprecated and throw
  `MoziaError` code `CLIENT_UNSUPPORTED` (status 0) without sending a request. Mozia Core 1.0
  serves them only to a server key, which a client must never hold.
- **Realtime needs explicit Reverb settings.** `livequerySubscribe` now opens a real WebSocket
  and fails locally with `REALTIME_NOT_CONFIGURED` unless `MoziaConfig.realtime` (or all four
  `LiveQueryConfig.reverb*` values) is set. It returns once the channel is joined, and the
  returned unsubscribe closure is `@Sendable`.
- `LiveQueryCallbacks` closures are `@Sendable`; `Mozia` is a `final class` and `Sendable`.
- A non-numeric `AppId.string` throws `INVALID_ARGUMENT` without a request (Core 1.0 addresses
  apps by numeric id only and answers a slug with HTTP 500).
- `AnyCodable` stores a `JSONValue`. `value` still returns Foundation types; wrapping a value
  JSON cannot carry no longer encodes as `null` silently, it throws.
- `MoziaRecord` decodes `created_at`/`updated_at` leniently (empty string when absent).

### Added

- Optional `acl` on `records.create`, `records.update` and `records.patch`, defaulting to `nil` and
  therefore source-compatible with every existing call. Without it a record created through an
  app-user session is owner-scoped and invisible to everyone else.
- `files.download`, which carries the configured app key and session.
- `record.removed` handling — emitted when a record stops matching the query or stops being visible.
- **Realtime delivery.** A Pusher-protocol-7 client over `URLSessionWebSocketTask`: socket id
  binding (`X-Connection-Id`), `/broadcasting/auth`, `pusher:subscribe`, `record.created` /
  `updated` / `deleted` / `removed` to `onEnter` / `onUpdate` / `onLeave` / `onEvent`, ping/pong,
  60 s `/realtime/heartbeat` (re-registering an expired subscription), reconnect with backoff
  and re-subscribe, `onError` and `onReady`, and a full cleanup on unsubscribe.
- `JSONValue`, the SDK's JSON model, with `JSONValue(validating:)`.
- `QueryParams.filters` (`filter[field]=value`); `includeTotal: true` is now sent too.
- `files.upload(..., mimeType:)`, defaulting to the type of the filename's extension.
- `MoziaRecord.appId`, `acl`, `isOwner`, `createdBy`.
- `MoziaError.retryAfter` (from `Retry-After`; Core 1.0's own 429 sends none) and SDK codes in
  `MoziaError.Code`.
- `MoziaConfig.session` (a `URLSession`, default `.shared`) and `MoziaConfig.realtime`.
- An env-gated live test suite against a running Mozia Core 1.0 (`MoziaLiveTests`).
- `NOTICE`.

### Fixed

- Writing a record's own `data` back into `create`/`update`/`patch` crashed the app with an
  uncatchable Objective-C exception from `JSONSerialization`. Payloads are now encoded from a
  `JSONValue` with `JSONEncoder`; unsupported values throw `INVALID_JSON_VALUE`.
- Query strings: `&` truncated `where`, `+` became a space, and `order`/`cursor` were not encoded.
  Every value is now percent-encoded once with the RFC 3986 unreserved set.
- Uploads were always stored as `application/octet-stream`; filenames with `"`, CR or LF broke the
  multipart header; uploads over 50 MiB were sent only to be refused (now `PAYLOAD_TOO_LARGE`
  locally); `download` errors lost Core's code.
- Error mapping never fails on a `null` message, a non-JSON body or an unexpected `errors` shape,
  and falls back to Core's code for the status. Transport failures are `NETWORK_ERROR`;
  cancelling the task cancels the request (`CancellationError`).
- The CI ACL guard for the realtime record type was vacuous (it grepped the wrong file); it is
  now a script with a self-test.

### Changed

- Live queries consume the server-issued opaque channel instead of deriving a channel name
  client-side, and bind the connection so a channel cannot be authorized by an unrelated credential.
- `MoziaConfig` documentation no longer describes `appKey` as the REST API key.

### Server requirement

Needs Mozia Core 1.0.0 or later (qualified against 1.1.0). Reads and realtime subscriptions reach
only the collections explicitly granted to the caller.
