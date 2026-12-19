import Testing
import Foundation
@testable import Control

/// The warning flow as the list drives it, against a fake transport: what the
/// user's choices do to the recorded key and the saved password.
@MainActor
struct HostKeyFlowTests {
    private static let keyA = SSHHostKey(fingerprint: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", keyType: "ssh-ed25519")
    private static let keyB = SSHHostKey(fingerprint: "SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", keyType: "ssh-ed25519")

    /// A view model over throwaway storage, a fake transport, and one saved
    /// Mac with a saved password.
    @MainActor
    private final class Rig {
        let suiteName = "HostKeyFlowTests-\(UUID().uuidString)"
        let host = "flow-\(UUID().uuidString.prefix(8)).local"
        let store: HostKeyStore
        let saved: SavedConnections
        let manager = SSHConnectionManager()
        let viewModel: ConnectionsViewModel
        private(set) var transports: [FakeSSHClient] = []
        var servedKey: SSHHostKey
        var failureBeforeKeyExchange: Error?
        var signInFailure: Error?

        var computer: Connection { viewModel.savedComputers.first { $0.host == host }! }

        init(serving key: SSHHostKey) {
            let defaults = UserDefaults(suiteName: suiteName)!
            store = HostKeyStore(defaults: defaults)
            saved = SavedConnections(hostKeyStore: store, defaults: defaults)
            servedKey = key
            manager.hostKeyStore = store
            viewModel = ConnectionsViewModel(connectionManager: manager, savedConnections: saved, hostKeyStore: store)
            manager.transportFactory = { [unowned self] _ in
                let fake = FakeSSHClient()
                fake.hostKey = self.servedKey
                fake.failureBeforeKeyExchange = self.failureBeforeKeyExchange
                fake.signInFailure = self.signInFailure
                self.transports.append(fake)
                return fake
            }
            saved.add(hostname: host, name: "Test Mac", username: "ryan", password: "old-password", saveCredentials: true)
            saved.markAsConnected(host)
        }

        /// The Keychain is the simulator's real one, so the entry is removed
        /// by hand; the defaults suite goes with it.
        func tearDown() {
            saved.remove(hostname: host)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        /// The view model connects in an unstructured task, so tests wait on
        /// what that task changes.
        func wait(for condition: @MainActor () -> Bool, _ what: String) async {
            for _ in 0..<200 {
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("timed out waiting for \(what)")
        }

        /// Taps the Mac and waits for the warning.
        func tapAndExpectWarning() async {
            viewModel.selectComputer(computer)
            await wait(for: { self.viewModel.showingHostKeyAlert }, "the host key warning")
        }

        /// The alert's Learn More, in the order the alert does it: the
        /// button's action, then the alert going away.
        func chooseLearnMore() -> HostKeyIssue? {
            guard let issue = viewModel.hostKeyAlert else {
                Issue.record("no warning to take Learn More from")
                return nil
            }
            viewModel.reviewHostKeyIssue(issue)
            viewModel.showingHostKeyAlert = false
            viewModel.hostKeyAlertDidDismiss()
            return issue
        }

        /// The sign-in error's OK, as the app does it: the closed prompt's
        /// binding is written once more, then the root view asks again.
        func dismissSignInError() {
            viewModel.isAuthenticating = false
            viewModel.showingError = false
            viewModel.password = ""
            viewModel.lastErrorWasAuthFailure = false
            viewModel.isAuthenticating = true
        }

        /// Trust This Mac, then the sheet finishing its dismissal.
        func chooseTrust(_ issue: HostKeyIssue) {
            viewModel.acceptHostKeyChange(issue)
            viewModel.hostKeyReviewDidDismiss()
        }
    }

    // MARK: No record yet

    /// Someone updating from a version without the check has saved Macs and
    /// no recorded keys. Their next connect must look like any other.
    @Test func savedMacWithoutARecordConnectsWithNoWarning() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        #expect(rig.store.record(for: rig.host) == nil)

        rig.viewModel.selectComputer(rig.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")

        #expect(!rig.viewModel.showingHostKeyAlert)
        #expect(rig.viewModel.hostKeyReview == nil)
        #expect(!rig.viewModel.isAuthenticating)
        #expect(!rig.viewModel.showingError)
        #expect(rig.transports.last?.connectCalls == [.init(host: rig.host, expectation: .firstUse)])
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
    }

    // MARK: Changed key

    @Test func changedKeyWarnsAndTouchesNothing() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB

        await rig.tapAndExpectWarning()

        let issue = rig.viewModel.hostKeyAlert
        #expect(issue?.mismatch == HostKeyMismatch(expected: Self.keyA, presented: Self.keyB))
        #expect(issue?.alertTitle == "Couldn’t Verify Test Mac")
        #expect(!rig.viewModel.navigateToControl)
        #expect(!rig.viewModel.showingError)
        #expect(rig.transports.count == 1, "a mismatch must not be retried")
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
    }

    /// OK, and Don't Connect from the sheet, both end with everything as it was.
    @Test func decliningLeavesTheRecordAndPassword() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        #expect(rig.viewModel.hostKeyReview == issue)
        #expect(rig.viewModel.selectedConnection == nil, "the attempt ended with the alert")
        rig.viewModel.declineHostKeyChange()
        rig.viewModel.hostKeyReviewDidDismiss()

        #expect(rig.viewModel.hostKeyReview == nil)
        #expect(!rig.viewModel.isAuthenticating)
        #expect(rig.viewModel.pendingIdentityApproval == nil)
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
    }

    /// Trust only asks for the password. Backing out of that prompt must
    /// leave the Mac exactly as it was: still expecting the old key, still
    /// holding its saved password.
    @Test func trustThenCancellingThePasswordChangesNothing() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }

        rig.chooseTrust(issue)

        #expect(rig.viewModel.isAuthenticating)
        #expect(rig.viewModel.pendingIdentityApproval == issue)
        #expect(rig.viewModel.passwordPromptFollowsIdentityChange)
        #expect(rig.viewModel.username == "ryan")
        #expect(rig.viewModel.password.isEmpty, "the saved password must not be prefilled")
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA), "nothing is recorded until the prompt is submitted")

        // Cancel, or a swipe down: both arrive as the flag going false.
        rig.viewModel.isAuthenticating = false

        #expect(rig.viewModel.pendingIdentityApproval == nil)
        #expect(!rig.viewModel.passwordPromptFollowsIdentityChange)
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
        #expect(rig.transports.count == 1, "nothing connected after the warning")
    }

    @Test func trustThenPasswordRecordsTheNewKeyAndConnects() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        rig.chooseTrust(issue)

        rig.viewModel.password = "new-password"
        rig.viewModel.connectWithNewCredentials(computer: issue.computer)
        // The prompt stays up while it connects, and keeps its explanation.
        #expect(rig.viewModel.isAuthenticating)
        #expect(rig.viewModel.passwordPromptFollowsIdentityChange)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")

        #expect(rig.transports.last?.connectCalls == [.init(host: rig.host, expectation: .pinned(Self.keyB))])
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyB))
        #expect(rig.viewModel.pendingIdentityApproval == nil)
        #expect(!rig.viewModel.passwordPromptFollowsIdentityChange)
        #expect(rig.saved.password(for: rig.host) == "new-password")
    }

    /// A reinstalled Mac often has a new password, and the first try is the
    /// old one. The accepted identity must survive that, and the old saved
    /// password must be gone, so the retry is typed and not sent for them.
    @Test func trustThenWrongPasswordKeepsTheNewKeyAndNoSavedPassword() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        rig.chooseTrust(issue)

        rig.signInFailure = SSHError.authenticationFailed
        rig.viewModel.password = "old-password"
        rig.viewModel.connectWithNewCredentials(computer: issue.computer)
        await rig.wait(for: { rig.viewModel.showingError }, "the sign-in error")

        #expect(rig.viewModel.lastErrorWasAuthFailure)
        #expect(!rig.viewModel.showingHostKeyAlert)
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyB))
        #expect(rig.saved.password(for: rig.host) == nil)

        // The prompt comes back. It is the same prompt, so it still says
        // why it's asking.
        rig.dismissSignInError()
        #expect(rig.viewModel.passwordPromptFollowsIdentityChange)

        // Backing out of it ends that.
        rig.viewModel.isAuthenticating = false
        #expect(!rig.viewModel.passwordPromptFollowsIdentityChange)
        rig.viewModel.isAuthenticating = true

        // The retry goes straight through on the accepted key.
        rig.signInFailure = nil
        rig.viewModel.password = "new-password"
        rig.viewModel.connectWithNewCredentials(computer: issue.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")
        #expect(rig.saved.password(for: rig.host) == "new-password")
        #expect(!rig.viewModel.passwordPromptFollowsIdentityChange)
    }

    /// A wrong password with no identity change behind it gets the plain
    /// prompt back.
    @Test func ordinaryWrongPasswordPromptHasNoIdentityNote() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.signInFailure = SSHError.authenticationFailed
        rig.viewModel.selectComputer(rig.computer)
        await rig.wait(for: { rig.viewModel.showingError }, "the sign-in error")

        #expect(rig.viewModel.lastErrorWasAuthFailure)
        rig.dismissSignInError()
        #expect(rig.viewModel.isAuthenticating)
        #expect(!rig.viewModel.passwordPromptFollowsIdentityChange)
    }

    /// Trusting away from home, on a connection that then drops: the Mac was
    /// never reached, so nothing may have changed. The old record and saved
    /// password stand, and the real Mac connects next time with no warning.
    @Test func trustThenNeverReachingTheMacChangesNothing() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        rig.chooseTrust(issue)

        rig.failureBeforeKeyExchange = SSHError.timeout
        rig.viewModel.password = "typed-password"
        rig.viewModel.connectWithNewCredentials(computer: issue.computer)
        await rig.wait(for: { rig.viewModel.showingError }, "the connection error")

        #expect(rig.viewModel.pendingIdentityApproval == nil, "an approval is for one attempt")
        #expect(!rig.viewModel.passwordPromptFollowsIdentityChange)
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")

        // Back home, the real Mac answers.
        rig.viewModel.showingError = false
        rig.failureBeforeKeyExchange = nil
        rig.servedKey = Self.keyA
        rig.viewModel.selectComputer(rig.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")
        #expect(!rig.viewModel.showingHostKeyAlert)
    }

    /// The real Mac answering the attempt that was meant to accept a new key
    /// is a failed attempt, not a stranger: no warning, and nothing changes.
    @Test func knownMacAnsweringAnAcceptingAttemptIsNotWarnedAbout() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        rig.chooseTrust(issue)

        rig.servedKey = Self.keyA
        rig.viewModel.password = "typed-password"
        rig.viewModel.connectWithNewCredentials(computer: issue.computer)
        await rig.wait(for: { rig.viewModel.showingError }, "the connection error")

        #expect(!rig.viewModel.showingHostKeyAlert)
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
    }

    /// An approval is for one Mac. Signing in to another must not spend it.
    @Test func approvalIsNotAppliedToAnotherMac() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        rig.chooseTrust(issue)

        let other = Connection(id: "other", name: "Other", host: "other-\(UUID().uuidString.prefix(8)).local", type: .manual, lastUsername: nil)
        rig.viewModel.password = "x"
        rig.viewModel.connectWithNewCredentials(computer: other)
        await rig.wait(for: { rig.viewModel.navigateToControl || rig.viewModel.showingSetupFlow }, "the other Mac to connect")
        defer { rig.saved.remove(hostname: other.host) }

        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
    }

    // MARK: Old key again

    /// Nothing is remembered about a key once it is replaced. If it answers
    /// again it gets the same warning as any other key, and nothing changes
    /// without the user.
    @Test func replacedKeyComingBackIsAnOrdinaryMismatch() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.store.replace(with: Self.keyB, for: rig.host)

        await rig.tapAndExpectWarning()

        let issue = rig.viewModel.hostKeyAlert
        #expect(issue?.mismatch == HostKeyMismatch(expected: Self.keyB, presented: Self.keyA))
        #expect(issue?.alertTitle == "Couldn’t Verify Test Mac")
        #expect(issue?.alertMessage == "Control doesn’t recognize the Mac that answered, so it didn’t sign in.")
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyB))
    }

    // MARK: Two rows for one Mac

    /// Rows match by exact spelling; the record ignores case. A Mac typed in
    /// lowercase and later tapped from Bonjour is two rows sharing one
    /// record. Deleting one row must not strip the other of its protection.
    @Test func deletingOneSpellingKeepsTheRecordForTheOther() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        let alias = rig.host.uppercased()
        rig.saved.add(hostname: alias, name: "Test Mac", username: "ryan", password: "alias-password", saveCredentials: true)
        rig.saved.markAsConnected(alias)
        defer { rig.saved.remove(hostname: alias) }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)

        rig.viewModel.deleteConnection(hostname: rig.host)

        #expect(rig.store.expectation(for: alias) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: alias) == "alias-password")

        // Something else answers for the surviving row: still refused.
        rig.servedKey = Self.keyB
        let survivor = rig.viewModel.savedComputers.first { $0.host == alias }!
        rig.viewModel.selectComputer(survivor)
        await rig.wait(for: { rig.viewModel.showingHostKeyAlert }, "the host key warning")
        #expect(rig.transports.last?.connectCalls == [.init(host: alias, expectation: .pinned(Self.keyA))])

        // The last spelling takes the record with it.
        rig.viewModel.deleteConnection(hostname: alias)
        #expect(rig.store.expectation(for: alias) == .firstUse)
    }

    /// An accepted change drops the saved password under every spelling, so
    /// the other row can't send its old one to the new identity untyped.
    @Test func acceptedChangeForgetsThePasswordUnderEverySpelling() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        let alias = rig.host.uppercased()
        rig.saved.add(hostname: alias, name: "Test Mac", username: "ryan", password: "alias-password", saveCredentials: true)
        defer { rig.saved.remove(hostname: alias) }
        rig.store.pinOnFirstUse(Self.keyA, for: rig.host)
        rig.servedKey = Self.keyB
        await rig.tapAndExpectWarning()
        guard let issue = rig.chooseLearnMore() else { return }
        rig.chooseTrust(issue)

        rig.viewModel.password = "new-password"
        rig.viewModel.connectWithNewCredentials(computer: issue.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")

        #expect(rig.saved.password(for: rig.host) == "new-password")
        #expect(rig.saved.password(for: alias) == nil)
    }

    // MARK: Mid-session

    /// A reconnect from the control screen that meets a different key closes
    /// that screen and raises the same warning on the list, and the screen's
    /// own error path stays quiet.
    @Test func mismatchFromAPushedScreenReturnsToTheListAndWarns() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.viewModel.selectComputer(rig.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")
        rig.manager.disconnect()
        rig.servedKey = Self.keyB

        var screenSawError = false
        rig.manager.handleConnection(
            host: rig.host, username: "ryan", password: "old-password",
            onSuccess: {},
            onError: { _ in screenSawError = true }
        )
        await rig.wait(for: { !rig.viewModel.navigateToControl }, "the control screen to close")
        #expect(!rig.viewModel.showingHostKeyAlert, "the warning waits for the pop")

        // The root view calls this when the pushed screen is gone.
        rig.viewModel.resumePendingHostKeyIssue()
        await rig.wait(for: { rig.viewModel.showingHostKeyAlert }, "the host key warning")

        #expect(!screenSawError)
        #expect(rig.viewModel.hostKeyAlert?.computer.host == rig.host)
        #expect(rig.viewModel.hostKeyAlert?.computer.name == "Test Mac")
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
        #expect(rig.saved.password(for: rig.host) == "old-password")
    }

    /// A retry left running for a Mac the user has left must not close the
    /// screen of the Mac they are on now.
    @Test func leftoverMismatchForAnotherMacLeavesTheCurrentScreenAlone() async throws {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.viewModel.selectComputer(rig.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")

        let handler = try #require(rig.manager.hostKeyMismatchHandler)
        let took = handler("some-other-mac.local", HostKeyMismatch(expected: Self.keyA, presented: Self.keyB))

        #expect(took, "the screen that asked is gone, so nothing else should report it")
        #expect(rig.viewModel.navigateToControl)
        rig.viewModel.resumePendingHostKeyIssue()
        try await Task.sleep(for: .milliseconds(600))
        #expect(!rig.viewModel.showingHostKeyAlert)
    }

    /// The warning waits a moment after a pop. If the user has already
    /// started connecting to something else, it stays out of the way.
    @Test func warningAfterAPopYieldsToWhateverTheUserStartedNext() async {
        let rig = Rig(serving: Self.keyA)
        defer { rig.tearDown() }
        rig.viewModel.selectComputer(rig.computer)
        await rig.wait(for: { rig.viewModel.navigateToControl }, "the control screen")
        rig.manager.disconnect()
        rig.servedKey = Self.keyB
        rig.manager.handleConnection(host: rig.host, username: "ryan", password: "old-password", onSuccess: {}, onError: { _ in })
        await rig.wait(for: { !rig.viewModel.navigateToControl }, "the control screen to close")

        rig.viewModel.resumePendingHostKeyIssue()
        rig.viewModel.showingAddDialog = true   // the user opens Add Connection
        try? await Task.sleep(for: .milliseconds(700))

        #expect(!rig.viewModel.showingHostKeyAlert)
        #expect(rig.viewModel.showingAddDialog)
        #expect(rig.store.expectation(for: rig.host) == .pinned(Self.keyA))
    }
}
