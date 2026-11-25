# Changelog

All notable changes to the Mozia iOS SDK are documented here. Pre-1.0, a breaking change bumps the
**minor** version. The package is versioned by git tag; the recommended tag for this work is
`0.2.0`, and it has not been tagged or released.

## [0.2.0] — unreleased

**Release status.** Not tagged and not released; the repository is private, so Swift Package
Manager cannot resolve the package yet. The release tag will be `0.2.0` (no `v` prefix).
Qualified so far: the unit tests on macOS and in the iOS 17.5 and iOS 18.5 Simulators (Xcode
16.4), and the live suite against the Mozia Core 1.0.0 candidate `3fd73f4` on PostgreSQL 16 with
Reverb. Re-qualification against the tagged Core `v1.0.0` (`fef7f96`) is pending. Physical devices
have not been tested.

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

Needs a server with the collection permission model (FIX-02B / FIX-02B.1). Reads and realtime
subscriptions reach only the collections explicitly granted to the caller.
