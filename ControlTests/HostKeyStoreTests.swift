import Testing
import Foundation
@testable import Control

struct HostKeyStoreTests {
    private let keyA = SSHHostKey(fingerprint: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", keyType: "ssh-ed25519")
    private let keyB = SSHHostKey(fingerprint: "SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", keyType: "ssh-ed25519")

    /// A throwaway suite, so nothing touches the app's real defaults.
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "HostKeyStoreTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func unknownHostIsFirstUse() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        #expect(store.expectation(for: "mac.local") == .firstUse)
        #expect(store.record(for: "mac.local") == nil)
    }

    @Test func firstUsePinPersistsAcrossInstances() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        HostKeyStore(defaults: defaults).pinOnFirstUse(keyA, for: "mac.local")
        #expect(HostKeyStore(defaults: defaults).expectation(for: "mac.local") == .pinned(keyA))
    }

    /// The door a silent downgrade would come through: once a key is
    /// recorded, a "first use" can't overwrite it.
    @Test func firstUsePinNeverOverwrites() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        store.pinOnFirstUse(keyA, for: "mac.local")
        store.pinOnFirstUse(keyB, for: "mac.local")
        #expect(store.expectation(for: "mac.local") == .pinned(keyA))
    }

    /// Bonjour capitalizes, typed hosts don't, and an FQDN can carry the root
    /// dot. A spelling that missed the record would be first use.
    @Test func spellingsOfOneHostShareARecord() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        store.pinOnFirstUse(keyA, for: "Ryans-MacBook-Pro.local")
        for spelling in ["ryans-macbook-pro.local", "RYANS-MACBOOK-PRO.LOCAL", "Ryans-MacBook-Pro.local.", " ryans-macbook-pro.local "] {
            #expect(store.expectation(for: spelling) == .pinned(keyA), "\(spelling) missed the record")
        }
        #expect(store.expectation(for: "ryans-macbook-pro-2.local") == .firstUse)
    }

    @Test func replaceStopsTrustingTheOldKey() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        let first = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        store.pinOnFirstUse(keyA, for: "mac.local", at: first)
        store.replace(with: keyB, for: "mac.local", at: later)

        #expect(store.expectation(for: "mac.local") == .pinned(keyB))
        #expect(store.record(for: "mac.local") == HostKeyStore.Record(key: keyB, pinnedAt: later))
    }

    @Test func replacingWithTheSameKeyChangesNothing() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        let first = Date(timeIntervalSince1970: 1_000)
        store.pinOnFirstUse(keyA, for: "mac.local", at: first)
        store.replace(with: keyA, for: "mac.local", at: Date(timeIntervalSince1970: 2_000))
        #expect(store.record(for: "mac.local") == HostKeyStore.Record(key: keyA, pinnedAt: first))
    }

    // MARK: Stored data that can't be read

    /// The stored shape as this version writes it. If a change to `Record`
    /// stops this decoding, every existing user's records would become
    /// unreadable on update: make the new field optional instead.
    ///
    /// The second record carries two fields that development builds wrote and
    /// nothing reads any more.
    @Test func recordsInTheShippedShapeStillDecode() throws {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let stored = """
        {"mac.local":{"key":{"fingerprint":"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","keyType":"ssh-ed25519"},"pinnedAt":1000},        "other.local":{"key":{"fingerprint":"SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB","keyType":"ssh-ed25519"},"pinnedAt":2000,        "replaced":{"fingerprint":"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","keyType":"ssh-ed25519"},"replacedAt":2000}}
        """
        defaults.set(Data(stored.utf8), forKey: "PinnedHostKeys")
        let store = HostKeyStore(defaults: defaults)
        #expect(store.expectation(for: "mac.local") == .pinned(keyA))
        #expect(store.expectation(for: "other.local") == .pinned(keyB))
    }

    /// A record that can't be read is not "no record". Its Mac must be
    /// accepted again, and a first use must not slip in over it. Other Macs'
    /// records are unaffected, and the unreadable one survives a rewrite.
    @Test func unreadableRecordFailsClosedWithoutDisturbingTheRest() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let stored = """
        {"mac.local":{"someFutureShape":true},        "other.local":{"key":{"fingerprint":"SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB","keyType":"ssh-ed25519"},"pinnedAt":2000}}
        """
        defaults.set(Data(stored.utf8), forKey: "PinnedHostKeys")
        let store = HostKeyStore(defaults: defaults)

        #expect(store.expectation(for: "mac.local") == .unreadableRecord)
        #expect(store.expectation(for: "other.local") == .pinned(keyB))
        #expect(store.expectation(for: "never-seen.local") == .firstUse)

        store.pinOnFirstUse(keyA, for: "mac.local")
        #expect(store.expectation(for: "mac.local") == .unreadableRecord, "a first use must not overwrite it")

        store.pinOnFirstUse(keyA, for: "third.local")   // forces a rewrite
        #expect(HostKeyStore(defaults: defaults).expectation(for: "mac.local") == .unreadableRecord)

        // Accepting a key is the way out.
        store.replace(with: keyA, for: "mac.local")
        #expect(store.record(for: "mac.local") == HostKeyStore(defaults: defaults).record(for: "mac.local"))
        #expect(store.record(for: "mac.local")?.key == keyA)
    }

    /// If the stored data as a whole can't be read, which Macs had records is
    /// unknowable. None may be treated as a first use, then or after.
    @Test func unreadableStoreFailsClosedForEveryHostAndStaysThatWay() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data("not json at all".utf8), forKey: "PinnedHostKeys")
        let store = HostKeyStore(defaults: defaults)

        #expect(store.expectation(for: "mac.local") == .unreadableRecord)
        store.pinOnFirstUse(keyA, for: "mac.local")
        #expect(store.expectation(for: "mac.local") == .unreadableRecord, "there are no first uses any more")
        store.replace(with: keyA, for: "mac.local")   // the user accepts it
        #expect(store.expectation(for: "mac.local") == .pinned(keyA))

        // A later launch reads the rewritten data fine, and still knows.
        let later = HostKeyStore(defaults: defaults)
        #expect(later.expectation(for: "mac.local") == .pinned(keyA))
        #expect(later.expectation(for: "other.local") == .unreadableRecord)
    }

    @Test func forgetReturnsTheHostToFirstUse() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        store.pinOnFirstUse(keyA, for: "mac.local")
        store.pinOnFirstUse(keyB, for: "other.local")
        store.forget(host: "MAC.local")
        #expect(store.expectation(for: "mac.local") == .firstUse)
        #expect(store.expectation(for: "other.local") == .pinned(keyB))
        #expect(HostKeyStore(defaults: defaults).expectation(for: "mac.local") == .firstUse)
    }
}
