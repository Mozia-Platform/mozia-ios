import Mozia
import SwiftUI

/// A minimal consumer of the Mozia package (Swift 6 language mode, complete concurrency
/// checking). When launched with MOZIA_SMOKE_* environment variables it runs a live smoke
/// against a Mozia Core 1.0 server, prints one line per step to stdout and exits; otherwise it
/// just shows the SDK version it was built against.
///
///   SIMCTL_CHILD_MOZIA_SMOKE_URL=http://127.0.0.1:18143 \
///   SIMCTL_CHILD_MOZIA_SMOKE_APP_ID=… SIMCTL_CHILD_MOZIA_SMOKE_APP_KEY=mz_client_… \
///   SIMCTL_CHILD_MOZIA_SMOKE_COLLECTION=notes SIMCTL_CHILD_MOZIA_SMOKE_COLLECTION_ID=… \
///   SIMCTL_CHILD_MOZIA_SMOKE_REVERB_KEY=… SIMCTL_CHILD_MOZIA_SMOKE_REVERB_PORT=… \
///   xcrun simctl launch --console-pty <device> io.mozia.examples.MoziaSmoke
@main
struct MoziaSmokeApp: App {
    @State private var status = "Mozia SDK linked (0.2.0)."

    init() {
        // Started here rather than from a view, so it runs even when no scene is shown
        // (a headless simulator).
        SmokeRun.log("launched configured=\(SmokeRun.configured)")
        if SmokeRun.configured {
            Task.detached {
                let ok = await SmokeRun.run()
                exit(ok ? 0 : 1)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            Text(status).padding()
        }
    }
}

enum SmokeRun {
    static let env = ProcessInfo.processInfo.environment
    static var configured: Bool { env["MOZIA_SMOKE_URL"] != nil }

    static let started = Date()

    static func log(_ line: String) {
        print(String(format: "MOZIA_SMOKE +%.2fs ", Date().timeIntervalSince(started)) + line)
        fflush(stdout)
    }

    /// Thread-safe event box for the realtime callbacks.
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    static func run() async -> Bool {
        guard let url = env["MOZIA_SMOKE_URL"], let appText = env["MOZIA_SMOKE_APP_ID"], let appId = Int(appText),
              let key = env["MOZIA_SMOKE_APP_KEY"], let collection = env["MOZIA_SMOKE_COLLECTION"],
              let collectionText = env["MOZIA_SMOKE_COLLECTION_ID"], let collectionId = Int(collectionText),
              let reverbKey = env["MOZIA_SMOKE_REVERB_KEY"], let portText = env["MOZIA_SMOKE_REVERB_PORT"], let port = Int(portText)
        else {
            log("FAIL missing MOZIA_SMOKE_* environment")
            return false
        }
        let host = URL(string: url)?.host ?? "127.0.0.1"
        let mozia = Mozia(config: MoziaConfig(serverURL: url, appKey: key,
                                              realtime: RealtimeOptions(key: reverbKey, host: host, port: port, tls: false)))
        let app = appId.asAppId
        do {
            let email = "smoke\(Int(Date().timeIntervalSince1970))\(Int.random(in: 0...9999))@example.com"
            let signup = try await mozia.auth.signup(appId: app, params: SignupParams(
                name: "Smoke", email: email, password: "Password123!", passwordConfirmation: "Password123!",
                deviceInfo: DeviceInfo(deviceName: "Simulator", os: "iOS", browser: nil)))
            log("PASS signup user=\(signup.data.user.id)")
            let client = mozia.withSession(signup.data.sessionToken)
            let me = try await client.auth.me(appId: app)
            log("PASS me user=\(me.data.user.id)")

            let events = Events()
            let batch = "smoke-\(UUID().uuidString.prefix(8))"
            let unsubscribe = try await client.livequerySubscribe(
                appId: app, collection: collection, query: ["where": ["batch": batch]],
                callbacks: LiveQueryCallbacks(
                    onEnter: { events.add("enter:\($0.id)") },
                    onUpdate: { events.add("update:\($0.id)") },
                    onLeave: { events.add("leave:\($0.id)") },
                    onError: { events.add("error:\($0.code ?? "")") }))
            log("PASS realtime joined")

            let created = try await client.records.create(appId: app, collectionId: collectionId,
                                                          data: ["title": "a&b+c=d مرحبا", "batch": batch])
            log("PASS create record=\(created.data.id) isOwner=\(created.data.isOwner.map(String.init) ?? "nil")")
            var data: [String: Any] = created.data.data
            data["title"] = "updated"
            _ = try await client.records.update(appId: app, collectionId: collectionId, recordId: created.data.id, data: data)
            log("PASS record.data round trip through update")
            let found = try await client.records.query(appId: app, collectionId: collectionId,
                                                       params: QueryParams(where: ["batch": batch, "title": "updated"]))
            guard found.data.map(\.id) == [created.data.id] else { throw SmokeFailure("query returned \(found.data.map(\.id))") }
            log("PASS query encoded where")

            try await waitFor { events.all.contains("enter:\(created.data.id)") && events.all.contains("update:\(created.data.id)") }
            try await client.records.delete(appId: app, collectionId: collectionId, recordId: created.data.id)
            try await waitFor { events.all.contains("leave:\(created.data.id)") }
            log("PASS realtime events \(events.all.joined(separator: ","))")
            try await unsubscribe()
            log("PASS realtime unsubscribed")

            let bytes = Data("smoke file".utf8)
            let file = try await client.files.upload(appId: app, data: bytes, filename: "smoke.txt")
            log("PASS files upload")
            let down = try await client.files.download(appId: app, fileId: file.data.id)
            log("PASS files download")
            guard down == bytes, file.data.mimeType == "text/plain" else { throw SmokeFailure("file mismatch \(file.data.mimeType)") }
            try await client.files.delete(appId: app, fileId: file.data.id)
            log("PASS files upload/download/delete mime=\(file.data.mimeType)")

            _ = try await client.auth.logout(appId: app)
            do {
                _ = try await client.auth.me(appId: app)
                throw SmokeFailure("session still valid after logout")
            } catch let error as MoziaError where error.status == 401 {
                log("PASS logout invalidates session (\(error.code ?? ""))")
            }
            log("RESULT PASS")
            return true
        } catch {
            log("FAIL \(error)")
            log("RESULT FAIL")
            return false
        }
    }

    struct SmokeFailure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    static func waitFor(_ seconds: Double = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { throw SmokeFailure("timed out waiting for realtime events") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
