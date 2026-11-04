# Changelog

All notable changes to the Mozia iOS SDK are documented here. Pre-1.0, a breaking change bumps the
**minor** version. The package is versioned by git tag; the recommended tag for this work is
`0.2.0`, and it has not been tagged or released.

## [0.2.0] — unreleased

### Breaking

- **Signup now sends the payload the server actually validates.** `SignupParams` changes from
  `(email?, username?, password, data?)` to `(name, email, password, passwordConfirmation,
  deviceInfo?)`. The old shape was rejected with 422 on every call. `LoginParams` becomes
  `(email, password, deviceInfo?)`.
- **`LiveQueryRecord` no longer exposes `acl`** and gains a custom `init(from:)`. Consumers reading
  that property, or re-encoding the type, are affected.
- `MoziaFile.path` is no longer populated: the server does not return storage paths.

### Added

- Optional `acl` on `records.create`, `records.update` and `records.patch`, defaulting to `nil` and
  therefore source-compatible with every existing call. Without it a record created through an
  app-user session is owner-scoped and invisible to everyone else.
- `files.download`, which carries the configured app key and session.
- `record.removed` handling — emitted when a record stops matching the query or stops being visible.

### Changed

- Live queries consume the server-issued opaque channel instead of deriving a channel name
  client-side, and bind the connection so a channel cannot be authorized by an unrelated credential.
- `MoziaConfig` documentation no longer describes `appKey` as the REST API key.

### Server requirement

Needs a server with the collection permission model (FIX-02B / FIX-02B.1). Reads and realtime
subscriptions reach only the collections explicitly granted to the caller.
