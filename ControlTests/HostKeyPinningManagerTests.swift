import Testing
import Foundation
@testable import Control

/// The manager is the one place every connect passes through, so this is
/// where "no screen can skip the check" is held.
@MainActor
struct HostKeyPinningManagerTests {
    private let keyA = SSHHostKey(fingerprint: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", keyType: "ssh-ed25519")
    private let keyB = SSHHostKey(fingerprint: "SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", keyType: "ssh-ed25519")

    @MainActor
    private final class Rig {
        let manager = SSHConnectionManager()
        let store: HostKeyStore
        let suiteName = "HostKeyPinningManagerTests-\(UUID().uuidString)"
        /// One fake per connect, as the manager builds a transport each time.
        private(set) var transports: [FakeSSHClient] = []
        var servedKey: SSHHostKey

        init(serving key: SSHHostKey) {
            store = HostKeyStore(defaults: UserDefaults(suiteName: suiteName)!)
            servedKey = key
            manager.hostKeyStore = store
            manager.transportFactory = { [unowned self] _ in
                let fake = FakeSSHClient()
                fake.hostKey = self.servedKey
                self.transports.append(fake)
                return fake
            }
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
    }

    @Test func firstConnectRecordsTheKey() async throws {
        let rig = Rig(serving: keyA)
        let key = try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        #expect(key == keyA)
        #expect(rig.transports.last?.connectCalls == [.init(host: "mac.local", expectation: .firstUse)])
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyA))
    }

    @Test func laterConnectsDemandTheRecordedKey() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        try await rig.manager.connect(host: "MAC.local", username: "u", password: "p")
        #expect(rig.transports.last?.connectCalls == [.init(host: "MAC.local", expectation: .pinned(keyA))])
    }

    /// One Mac's record must never vouch for another.
    @Test func recordsAreNotSharedBetweenHosts() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB
        try await rig.manager.connect(host: "other.local", username: "u", password: "p")
        #expect(rig.transports.last?.connectCalls.first?.expectation == .firstUse)
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyA))
        #expect(rig.store.expectation(for: "other.local") == .pinned(keyB))
    }

    @Test func changedKeyFailsAndLeavesTheRecordAlone() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB

        do {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
            Issue.record("connected to a Mac presenting a different key")
        } catch SSHError.hostKeyMismatch(let mismatch) {
            #expect(mismatch == HostKeyMismatch(expected: keyA, presented: keyB))
        }
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyA))
        #expect(rig.manager.connectionState != .connected)
    }

    /// The view-level entry point retries transient failures. A mismatch is
    /// not one: each retry is another handshake with the suspect server.
    @Test func mismatchIsNotRetried() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.manager.disconnect()
        rig.servedKey = keyB
        let before = rig.transports.count

        let error: Error = await withCheckedContinuation { continuation in
            rig.manager.handleConnection(
                host: "mac.local", username: "u", password: "p",
                onSuccess: { continuation.resume(returning: SSHError.channelError("connected")) },
                onError: { continuation.resume(returning: $0) }
            )
        }
        guard case SSHError.hostKeyMismatch = error else {
            Issue.record("expected hostKeyMismatch, got \(error)")
            return
        }
        #expect(rig.transports.count - before == 1)
    }

    /// Accepting the change is the store's `replace`; the next connect then
    /// demands the new key and nothing else.
    @Test func acceptedChangeConnectsAndRetiresTheOldKey() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB
        rig.store.replace(with: keyB, for: "mac.local")

        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        #expect(rig.transports.last?.connectCalls == [.init(host: "mac.local", expectation: .pinned(keyB))])

        rig.servedKey = keyA
        do {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
            Issue.record("the retired key was accepted")
        } catch SSHError.hostKeyMismatch(let mismatch) {
            // The retired key coming back is recognizable from the record.
            #expect(rig.store.record(for: "mac.local")?.replaced == mismatch.presented)
        }
    }

    @Test func deletingAMacForgetsItsKey() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        SavedConnections(hostKeyStore: rig.store).remove(hostname: "mac.local")
        #expect(rig.store.expectation(for: "mac.local") == .firstUse)
    }
}
