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

    @Test func replaceStopsTrustingTheOldKeyButRemembersIt() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HostKeyStore(defaults: defaults)
        let first = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        store.pinOnFirstUse(keyA, for: "mac.local", at: first)
        store.replace(with: keyB, for: "mac.local", at: later)

        #expect(store.expectation(for: "mac.local") == .pinned(keyB))
        let record = store.record(for: "mac.local")
        #expect(record?.replaced == keyA)
        #expect(record?.replacedAt == later)
        #expect(record?.pinnedAt == later)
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
