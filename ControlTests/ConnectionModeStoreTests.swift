import Testing
import Foundation
@testable import Control

/// Which Macs use Compatibility, and who decided.
struct ConnectionModeStoreTests {
    private final class Rig {
        let suiteName = "ConnectionModeStoreTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        var store: ConnectionModeStore

        init() {
            defaults = UserDefaults(suiteName: suiteName)!
            store = ConnectionModeStore(defaults: defaults)
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        func reload() { store = ConnectionModeStore(defaults: defaults) }
    }

    @Test func aMacWithNothingRecordedUsesFast() {
        let rig = Rig()
        #expect(rig.store.method(for: "mac.local") == .streaming)
    }

    /// The setting was once one for every Mac. It isn't read, so a Mac that
    /// was on Compatibility under it starts again on Fast.
    @Test func theOldSettingForEveryMacIsNotRead() {
        let rig = Rig()
        rig.defaults.set("compatibility", forKey: "connectionMethod")
        rig.reload()
        #expect(rig.store.method(for: "mac.local") == .streaming)
    }

    @Test func aModeIsKeptAndSharedBySpellingsOfOneHostname() {
        let rig = Rig()
        rig.store.setUsesCompatibility(true, byUserFor: "Ryans-Mac.local")
        rig.reload()
        #expect(rig.store.method(for: "ryans-mac.local.") == .compatibility)
        #expect(rig.store.method(for: "other.local") == .streaming)
    }

    @Test func choosingFastLeavesNothingRecorded() {
        let rig = Rig()
        rig.store.recordFastUnanswered(for: "mac.local", appVersion: "2.0", macOSVersion: "27.3.0")
        rig.store.setUsesCompatibility(false, byUserFor: "mac.local")
        #expect(rig.store.record(for: "mac.local") == nil)
    }

    @Test func aMacTheUserPutOnCompatibilityIsNeverTested() {
        let rig = Rig()
        rig.store.setUsesCompatibility(true, byUserFor: "mac.local")
        #expect(!rig.store.isFastTestDue(for: "mac.local", appVersion: "9.9", macOSVersion: "99.0.0"))
        rig.store.recordFastTest(passed: true, for: "mac.local", appVersion: "9.9", macOSVersion: "99.0.0")
        #expect(rig.store.usesCompatibility(for: "mac.local"))
    }

    @Test func aMacControlMovedIsTestedOncePerNewVersion() {
        let rig = Rig()
        rig.store.recordFastUnanswered(for: "mac.local", appVersion: "2.0", macOSVersion: "27.3.0")
        #expect(!rig.store.isFastTestDue(for: "mac.local", appVersion: "2.0", macOSVersion: "27.3.0"))
        #expect(rig.store.isFastTestDue(for: "mac.local", appVersion: "2.1", macOSVersion: "27.3.0"))
        #expect(rig.store.isFastTestDue(for: "mac.local", appVersion: "2.0", macOSVersion: "27.4.0"))

        rig.store.recordFastTest(passed: false, for: "mac.local", appVersion: "2.1", macOSVersion: "27.4.0")
        #expect(rig.store.usesCompatibility(for: "mac.local"))
        #expect(!rig.store.isFastTestDue(for: "mac.local", appVersion: "2.1", macOSVersion: "27.4.0"))
        #expect(rig.store.isFastTestDue(for: "mac.local", appVersion: "2.2", macOSVersion: "27.4.0"))
    }

    /// Back and forth once is enough to know the Mac needs Compatibility.
    @Test func aMacMovedBackThatFailsAgainIsNotTestedAgain() {
        let rig = Rig()
        rig.store.recordFastUnanswered(for: "mac.local", appVersion: "2.0", macOSVersion: "27.3.0")
        rig.store.recordFastTest(passed: true, for: "mac.local", appVersion: "2.1", macOSVersion: "27.3.0")
        #expect(rig.store.method(for: "mac.local") == .streaming)

        rig.store.recordFastUnanswered(for: "mac.local", appVersion: "2.1", macOSVersion: "27.3.0")
        rig.reload()
        #expect(rig.store.method(for: "mac.local") == .compatibility)
        #expect(!rig.store.isFastTestDue(for: "mac.local", appVersion: "3.0", macOSVersion: "28.0.0"))

        // The user's own choices don't reopen it either.
        rig.store.setUsesCompatibility(false, byUserFor: "mac.local")
        rig.store.recordFastUnanswered(for: "mac.local", appVersion: "3.0", macOSVersion: "28.0.0")
        #expect(!rig.store.isFastTestDue(for: "mac.local", appVersion: "3.1", macOSVersion: "28.0.0"))
    }

    @Test func aForgottenMacStartsOnFastAgain() {
        let rig = Rig()
        rig.store.recordFastUnanswered(for: "mac.local", appVersion: "2.0", macOSVersion: nil)
        rig.store.forget(host: "MAC.local")
        rig.reload()
        #expect(rig.store.record(for: "mac.local") == nil)
    }

    @Test func recordsThatCannotBeReadMeanFast() {
        let rig = Rig()
        rig.defaults.set(Data("not json".utf8), forKey: "ConnectionModes")
        rig.reload()
        #expect(rig.store.method(for: "mac.local") == .streaming)
    }

    /// Saving the Edit dialog with its toggle untouched must not turn a mode
    /// Control picked into the user's choice, which is never tested again.
    @Test @MainActor func savingAMacsSettingsWritesTheModeOnlyIfTheToggleMoved() {
        let rig = Rig()
        let host = "edit-\(UUID().uuidString.prefix(8)).local"
        let hostKeys = HostKeyStore(defaults: rig.defaults)
        let saved = SavedConnections(hostKeyStore: hostKeys, modeStore: rig.store, defaults: rig.defaults)
        saved.add(hostname: host, saveCredentials: false)
        let viewModel = ConnectionsViewModel(
            connectionManager: SSHConnectionManager(),
            savedConnections: saved,
            hostKeyStore: hostKeys,
            modeStore: rig.store
        )
        let computer = Connection.fromSavedConnection(saved.items[0])
        func save() {
            viewModel.updateCredentials(
                hostname: host, name: nil, username: "u", password: nil,
                saveCredentials: false, opensOnLaunch: false, usesCompatibility: viewModel.usesCompatibility
            )
        }
        rig.store.recordFastUnanswered(for: host, appVersion: "2.0", macOSVersion: nil)

        viewModel.editConnection(computer)
        #expect(viewModel.usesCompatibility)
        save()
        #expect(rig.store.record(for: host)?.automatic != nil)

        viewModel.editConnection(computer)
        viewModel.usesCompatibility = false
        save()
        #expect(rig.store.record(for: host) == nil)

        viewModel.editConnection(computer)
        viewModel.usesCompatibility = true
        save()
        #expect(rig.store.record(for: host) == .init(usesCompatibility: true, automatic: nil))
    }

    @Test func deletingAMacForgetsItsModeWithItsLastSpelling() {
        let rig = Rig()
        let saved = SavedConnections(
            hostKeyStore: HostKeyStore(defaults: rig.defaults),
            modeStore: rig.store,
            defaults: rig.defaults
        )
        saved.add(hostname: "mac.local", saveCredentials: false)
        saved.add(hostname: "MAC.local", saveCredentials: false)
        rig.store.setUsesCompatibility(true, byUserFor: "mac.local")

        saved.remove(hostname: "mac.local")
        #expect(rig.store.usesCompatibility(for: "mac.local"))
        saved.remove(hostname: "MAC.local")
        #expect(!rig.store.usesCompatibility(for: "mac.local"))
    }
}
