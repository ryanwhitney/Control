import Testing
import Foundation
@testable import Control

/// The manager asks each Mac for its macOS version, and the permission screens
/// are chosen from the answer. What matters here is whose answer it is: one
/// Mac's version must never decide what another Mac is shown.
@MainActor
struct MacOSVersionLoadTests {
    @MainActor
    private final class Rig {
        let manager = SSHConnectionManager()
        let suiteName = "MacOSVersionLoadTests-\(UUID().uuidString)"
        /// What the next Mac connected to says it runs.
        var reply = "27.3"
        /// One fake per connect, as the manager builds a transport each time.
        private(set) var transports: [FakeSSHClient] = []

        init() {
            manager.hostKeyStore = HostKeyStore(defaults: UserDefaults(suiteName: suiteName)!)
            manager.transportFactory = { [unowned self] _ in
                let fake = FakeSSHClient()
                let reply = self.reply
                fake.responder = { _, command in
                    command == MacOSVersion.readScript ? .success(reply) : .success("")
                }
                self.transports.append(fake)
                return fake
            }
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        func connect(to host: String) async throws {
            try await manager.connect(host: host, username: "u", password: "p")
            manager.loadMacOSVersionIfNeeded()
        }

        /// The load runs in its own task; this waits for it to land.
        func version() async -> MacOSVersion? {
            for _ in 0..<100 where manager.macOSVersion == nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return manager.macOSVersion
        }

        var versionRequests: Int {
            transports.flatMap(\.calls).filter { $0.command == MacOSVersion.readScript }.count
        }
    }

    @Test func versionIsReadOncePerConnection() async throws {
        let rig = Rig()
        #expect(rig.manager.macOSVersion == nil)

        try await rig.connect(to: "mac.local")
        #expect(await rig.version() == MacOSVersion(major: 27, minor: 3))

        // Each screen in a flow asks as it connects.
        rig.manager.loadMacOSVersionIfNeeded()
        rig.manager.loadMacOSVersionIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.versionRequests == 1)
    }

    @Test func anotherSpellingOfTheSameMacKeepsTheVersion() async throws {
        let rig = Rig()
        try await rig.connect(to: "Mac.local")
        _ = await rig.version()

        try await rig.manager.connect(host: "mac.local.", username: "u", password: "p")
        #expect(rig.manager.macOSVersion == MacOSVersion(major: 27, minor: 3))
    }

    @Test func nothingIsAskedBeforeConnecting() async throws {
        let rig = Rig()
        rig.manager.loadMacOSVersionIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.manager.macOSVersion == nil)
        #expect(rig.versionRequests == 0)
    }

    /// A drop and reconnect shouldn't flicker the screens back to the earlier
    /// steps, but the Mac may have been updated in between, so it's asked again.
    @Test func reconnectingToTheSameMacKeepsTheVersionAndAsksAgain() async throws {
        let rig = Rig()
        try await rig.connect(to: "mac.local")
        _ = await rig.version()

        rig.reply = "27.4"
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        #expect(rig.manager.macOSVersion == MacOSVersion(major: 27, minor: 3))

        rig.manager.loadMacOSVersionIfNeeded()
        for _ in 0..<100 where rig.manager.macOSVersion != MacOSVersion(major: 27, minor: 4) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rig.manager.macOSVersion == MacOSVersion(major: 27, minor: 4))
    }

    /// A heartbeat can take the connection into recovery and back without a
    /// new connect, so nothing else would start the read again.
    @Test func aRecoveringConnectionIsWaitedOut() async throws {
        let rig = Rig()
        rig.reply = "not a version"
        try await rig.connect(to: "mac.local")
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.versionRequests == 1)

        // The retry, a second after the first read, finds this.
        rig.manager.connectionState = .recovering
        try await Task.sleep(for: .milliseconds(1100))
        rig.transports.last?.responder = { _, _ in .success("27.3") }
        rig.manager.connectionState = .connected

        for _ in 0..<400 where rig.manager.macOSVersion == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rig.manager.macOSVersion == MacOSVersion(major: 27, minor: 3))
    }

    @Test func anotherMacStartsUnknown() async throws {
        let rig = Rig()
        try await rig.connect(to: "new-mac.local")
        _ = await rig.version()

        rig.reply = "26.2"
        try await rig.manager.connect(host: "old-mac.local", username: "u", password: "p")
        #expect(rig.manager.macOSVersion == nil)

        rig.manager.loadMacOSVersionIfNeeded()
        #expect(await rig.version() == MacOSVersion(major: 26, minor: 2))
        #expect(rig.manager.macOSVersion?.usesProtectionOverride == false)
    }
}
