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
        var failureBeforeKeyExchange: Error?
        var signInFailure: Error?
        var acceptsKeyAfterTimingOut = false
        private(set) var defaults: UserDefaults

        init(serving key: SSHHostKey) {
            defaults = UserDefaults(suiteName: suiteName)!
            store = HostKeyStore(defaults: defaults)
            servedKey = key
            manager.hostKeyStore = store
            manager.transportFactory = { [unowned self] _ in
                let fake = FakeSSHClient()
                fake.hostKey = self.servedKey
                fake.failureBeforeKeyExchange = self.failureBeforeKeyExchange
                fake.signInFailure = self.signInFailure
                fake.acceptsKeyAfterTimingOut = self.acceptsKeyAfterTimingOut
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

    /// An accepted change is passed to the connect that follows it. That
    /// connect demands the accepted key, and later ones demand it too.
    @Test func acceptedChangeConnectsAndStopsTrustingTheOldKey() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB

        try await rig.manager.connect(host: "mac.local", username: "u", password: "p", accepting: keyB)
        #expect(rig.transports.last?.connectCalls == [.init(host: "mac.local", expectation: .pinned(keyB))])
        #expect(rig.store.record(for: "mac.local")?.key == keyB)

        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        #expect(rig.transports.last?.connectCalls == [.init(host: "mac.local", expectation: .pinned(keyB))])

        rig.servedKey = keyA
        do {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
            Issue.record("the old key was accepted")
        } catch SSHError.hostKeyMismatch(let mismatch) {
            #expect(mismatch == HostKeyMismatch(expected: keyB, presented: keyA))
        }
    }

    /// An accepted key is recorded when the server proves it holds it, and
    /// not before. An attempt that never reaches the Mac must leave the old
    /// record standing, or the real Mac would be the one refused next time.
    @Test func acceptedKeyIsNotRecordedIfTheMacIsNeverReached() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB
        rig.failureBeforeKeyExchange = SSHError.timeout

        await #expect(throws: SSHError.self) {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p", accepting: self.keyB)
        }
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyA))
    }

    /// A server can stall until the watchdog gives up and present its key a
    /// moment later. By then the attempt has been reported as failed and the
    /// old saved password left in place on that basis, so the key must not be
    /// recorded after the fact.
    @Test func keyPassingAfterTheAttemptTimedOutIsNotRecorded() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB
        rig.acceptsKeyAfterTimingOut = true

        await #expect(throws: SSHError.self) {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p", accepting: self.keyB)
        }
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyA))
    }

    /// Once the key has passed, the password is going to its holder whether
    /// or not it is then accepted, so the record must already say so.
    @Test func acceptedKeyIsRecordedEvenIfSignInThenFails() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyB
        rig.signInFailure = SSHError.authenticationFailed

        await #expect(throws: SSHError.self) {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p", accepting: self.keyB)
        }
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyB))
    }

    /// Accepting one key is not accepting any key. A third key answering the
    /// accepting attempt is refused, and the record stays where it was.
    @Test func acceptingOneKeyDoesNotAdmitAnother() async throws {
        let keyC = SSHHostKey(fingerprint: "SHA256:CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC", keyType: "ssh-ed25519")
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        rig.servedKey = keyC

        do {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p", accepting: keyB)
            Issue.record("a key other than the accepted one was admitted")
        } catch SSHError.hostKeyMismatch(let mismatch) {
            #expect(mismatch == HostKeyMismatch(expected: keyB, presented: keyC))
        }
        #expect(rig.store.expectation(for: "mac.local") == .pinned(keyA))
    }

    /// A record that can't be read blocks the connect; it is not a first use.
    @Test func unreadableRecordBlocksTheConnect() async throws {
        let rig = Rig(serving: keyA)
        rig.defaults.set(Data(#"{"mac.local":{"someFutureShape":true}}"#.utf8), forKey: "PinnedHostKeys")
        rig.manager.hostKeyStore = HostKeyStore(defaults: rig.defaults)

        do {
            try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
            Issue.record("connected to a Mac whose record couldn't be read")
        } catch SSHError.hostKeyMismatch(let mismatch) {
            #expect(mismatch == HostKeyMismatch(expected: nil, presented: keyA))
        }
        #expect(rig.transports.last?.connectCalls == [.init(host: "mac.local", expectation: .unreadableRecord)])
    }

    @Test func deletingAMacForgetsItsKey() async throws {
        let rig = Rig(serving: keyA)
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p")
        SavedConnections(hostKeyStore: rig.store, defaults: rig.defaults).remove(hostname: "mac.local")
        #expect(rig.store.expectation(for: "mac.local") == .firstUse)
    }
}
