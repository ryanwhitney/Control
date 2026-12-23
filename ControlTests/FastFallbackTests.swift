import Testing
import Foundation
@testable import Control

/// When a Mac is moved from Fast to Compatibility, and when it must not be.
@MainActor
struct FastFallbackTests {
    @MainActor
    final class Rig {
        let manager = SSHConnectionManager()
        let suiteName = "FastFallbackTests-\(UUID().uuidString)"
        /// One fake per connect, as the manager builds a transport each time.
        private(set) var transports: [FakeSSHClient] = []
        private(set) var reconnects = 0
        private(set) var fallbacks = 0

        init() {
            manager.hostKeyStore = HostKeyStore(defaults: UserDefaults(suiteName: suiteName)!)
            manager.transportFactory = { [unowned self] _ in
                let fake = FakeSSHClient()
                self.transports.append(fake)
                return fake
            }
            manager.setReconnectHandler { [unowned self] in self.reconnects += 1 }
            manager.setTransportFallbackHandler { [unowned self] in self.fallbacks += 1 }
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        func connect(to host: String = "mac.local") async throws {
            try await manager.connect(host: host, username: "u", password: "p")
        }

        /// Lets the manager's hops to the main actor run.
        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }

        func wait(_ seconds: TimeInterval) async {
            try? await Task.sleep(for: .seconds(seconds))
        }
    }

    @Test func aOneOffReplyDoesNotProveFastWorks() async throws {
        let rig = Rig()
        try await rig.connect()

        rig.manager.executeCommandIsolated("return 1", description: nil) { _ in }
        await rig.settle()
        #expect(!rig.manager.connectionEverResponded)

        rig.manager.executeCommand("return 1") { _ in }
        await rig.settle()
        #expect(rig.manager.connectionEverResponded)
    }

    @Test func aConnectionClosedFromTheOtherEndIsALossNotAFallback() async throws {
        let rig = Rig()
        try await rig.connect()

        rig.transports[0].closeFromTheOtherEnd()
        await rig.settle()
        #expect(rig.manager.connectionState == .recovering)

        await rig.wait(0.7)
        #expect(rig.reconnects == 1)
        #expect(rig.fallbacks == 0)
    }

    @Test func aCloseFromAnEarlierConnectionIsIgnored() async throws {
        let rig = Rig()
        try await rig.connect()
        try await rig.connect()

        rig.transports[0].closeFromTheOtherEnd()
        await rig.settle()
        #expect(rig.manager.connectionState == .connected)
        #expect(rig.reconnects == 0)
    }
}
