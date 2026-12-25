import Testing
import Foundation
import SwiftUI
@testable import Control

/// When a Mac is moved from Fast to Compatibility, when it must not be, and
/// when it is moved back.
@MainActor
struct FastFallbackTests {
    @MainActor
    final class Rig {
        let manager = SSHConnectionManager()
        let suiteName = "FastFallbackTests-\(UUID().uuidString)"
        let modes: ConnectionModeStore
        /// One fake per connect, as the manager builds a transport each time.
        private(set) var transports: [(method: ConnectionMethod, client: FakeSSHClient)] = []
        private(set) var reconnects = 0
        /// Sets up each transport as it is built: what the Mac behind it does.
        var mac: (_ method: ConnectionMethod, _ client: FakeSSHClient) -> Void = { _, _ in }

        init() {
            let defaults = UserDefaults(suiteName: suiteName)!
            modes = ConnectionModeStore(defaults: defaults)
            manager.hostKeyStore = HostKeyStore(defaults: defaults)
            manager.modeStore = modes
            manager.appVersion = "2.0"
            manager.fastCheckTiming = FastCheckTiming(
                quietBeforeOneOff: 0.1,
                oneOffLimit: 0.5,
                minimumFinalWait: 0.15,
                finalWaitPerOneOffSecond: 3,
                testDelay: 0.05,
                testLimit: 0.5
            )
            // Weak: a reconnect the manager started can outlive the test.
            manager.transportFactory = { [weak self] method in
                let fake = FakeSSHClient()
                fake.responder = { _, command in
                    command == MacOSVersion.readScript ? .success("27.3") : .success("")
                }
                self?.mac(method, fake)
                self?.transports.append((method, fake))
                return fake
            }
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        /// A Mac whose interactive channels never answer, though a command
        /// run Compatibility's way does.
        static func fastNeverAnswers(_ method: ConnectionMethod, _ client: FakeSSHClient) {
            guard method == .streaming else { return }
            client.replyDelay = .infinity
            client.freshChannelDelay = .infinity
        }

        func connect(to host: String = "mac.local") async throws {
            try await manager.connect(host: host, username: "u", password: "p")
        }

        /// As a screen does once connected.
        func connectAndReadVersion(of host: String = "mac.local") async throws {
            try await connect(to: host)
            manager.loadMacOSVersionIfNeeded()
        }

        /// Stands in for the control screen, which re-drives its own connect.
        func registerReconnect(to host: String = "mac.local") {
            manager.setReconnectHandler { [weak self] in
                self?.reconnects += 1
                Task { try? await self?.connect(to: host) }
            }
        }

        /// Lets the manager's hops to the main actor run.
        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }

        func wait(_ seconds: TimeInterval) async {
            try? await Task.sleep(for: .seconds(seconds))
        }

        @discardableResult
        func wait(until condition: @MainActor () -> Bool) async -> Bool {
            for _ in 0..<150 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }

        var isSettledOnCompatibility: Bool {
            transports.last?.method == .compatibility && manager.connectionState == .connected
        }
    }

    // MARK: - Fast connections

    @Test func aMacThatAnswersOnFastIsLeftAlone() async throws {
        let rig = Rig()
        try await rig.connect()
        await rig.wait(0.6)

        #expect(rig.transports.map(\.method) == [.streaming])
        #expect(rig.transports[0].client.oneOffCommands.isEmpty)
        #expect(rig.modes.record(for: "mac.local") == nil)
        #expect(rig.manager.connectionState == .connected)
    }

    @Test func aMacWhereOnlyFastIsSilentMovesToCompatibility() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        try await rig.connect()

        #expect(await rig.wait(until: { rig.isSettledOnCompatibility }))
        #expect(rig.transports.map(\.method) == [.streaming, .compatibility])
        #expect(rig.manager.compatibilityNoticeHost == "mac.local")
        // The Mac couldn't give its version while Fast was silent; the new
        // connection reads it, and it joins the record.
        let complete = ConnectionModeStore.Record(
            usesCompatibility: true,
            automatic: .init(appVersion: "2.0", macOSVersion: "27.3.0")
        )
        #expect(await rig.wait(until: { rig.modes.record(for: "mac.local") == complete }))

        // Saved, so the next connection doesn't wait to find out again.
        try await rig.connect()
        #expect(rig.transports.last?.method == .compatibility)
    }

    /// The control screen re-drives the connection itself, so its refresh
    /// and heartbeat run on the new one.
    @Test func theScreenShowingReconnectsWhenItsMacIsMoved() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        rig.registerReconnect()
        try await rig.connect()

        #expect(await rig.wait(until: { rig.isSettledOnCompatibility }))
        #expect(rig.reconnects == 1)
        #expect(rig.transports.map(\.method) == [.streaming, .compatibility])
    }

    /// A slow Mac is slow at the one-off command too, and that earns its
    /// interactive channels longer than the shortest wait.
    @Test func aSlowMacIsLeftOnFast() async throws {
        let rig = Rig()
        rig.mac = { _, client in
            client.replyDelay = 0.6
            client.freshChannelDelay = .infinity
            client.oneOffDelay = 0.2
        }
        try await rig.connect()
        await rig.wait(1.3)

        #expect(rig.transports[0].client.oneOffCommands.count == 1)
        #expect(rig.transports.map(\.method) == [.streaming])
        #expect(rig.modes.record(for: "mac.local") == nil)
    }

    /// The connection or the Mac, then: Compatibility would fare no better.
    @Test(arguments: [true, false])
    func silenceOnEveryChannelMovesNothing(oneOffFails: Bool) async throws {
        let rig = Rig()
        rig.mac = { _, client in
            client.replyDelay = .infinity
            client.freshChannelDelay = .infinity
            if oneOffFails {
                client.oneOffResponder = { _ in .failure(SSHError.timeout) }
            } else {
                client.oneOffDelay = .infinity
            }
        }
        try await rig.connect()
        await rig.wait(1.2)

        #expect(rig.transports[0].client.oneOffCommands.count == 1)
        #expect(rig.transports.map(\.method) == [.streaming])
        #expect(rig.modes.record(for: "mac.local") == nil)
        #expect(rig.manager.compatibilityNoticeHost == nil)
    }

    /// A connection that goes quiet during the wait silences Fast just as a
    /// Mac that needs Compatibility does.
    @Test func aConnectionLostDuringTheWaitMovesNothing() async throws {
        let rig = Rig()
        var oneOffs = 0
        rig.mac = { method, client in
            Rig.fastNeverAnswers(method, client)
            client.oneOffResponder = { command in
                oneOffs += 1
                return oneOffs == 1 ? .success(FakeSSHClient.returned(by: command)) : .failure(SSHError.timeout)
            }
        }
        try await rig.connect()
        await rig.wait(0.9)

        #expect(oneOffs == 2)
        #expect(rig.transports.map(\.method) == [.streaming])
        #expect(rig.modes.record(for: "mac.local") == nil)
    }

    /// One stuck channel isn't a Mac where Fast doesn't work.
    @Test func aSecondChannelAnsweringKeepsTheMacOnFast() async throws {
        let rig = Rig()
        rig.mac = { _, client in client.replyDelay = .infinity }
        try await rig.connect()
        await rig.wait(0.8)

        #expect(rig.transports[0].client.freshChannelCommands.count == 1)
        #expect(rig.manager.connectionEverResponded)
        #expect(rig.transports.map(\.method) == [.streaming])
        #expect(rig.modes.record(for: "mac.local") == nil)
    }

    /// Text a shell startup file prints would be in every reply on
    /// Compatibility, so such a Mac is no better off there.
    @Test func aOneOffReplyWithAnythingElseInItMovesNothing() async throws {
        let rig = Rig()
        rig.mac = { method, client in
            Rig.fastNeverAnswers(method, client)
            client.oneOffResponder = { .success("Welcome back\n" + FakeSSHClient.returned(by: $0)) }
        }
        try await rig.connect()
        await rig.wait(0.8)

        #expect(rig.transports.map(\.method) == [.streaming])
        #expect(rig.modes.record(for: "mac.local") == nil)
    }

    @Test func aOneOffReplyDoesNotProveFastWorks() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        try await rig.connect()

        rig.manager.executeCommandIsolated("return 1", description: nil) { _ in }
        await rig.settle()
        #expect(!rig.manager.connectionEverResponded)
    }

    /// Compatibility runs every command as a one-off.
    @Test func onCompatibilityAOneOffReplyCountsLikeAnyOther() async throws {
        let rig = Rig()
        rig.modes.setUsesCompatibility(true, byUserFor: "mac.local")
        try await rig.connect()

        rig.manager.executeCommandIsolated("return 1", description: nil) { _ in }
        await rig.settle()
        #expect(rig.manager.connectionEverResponded)
    }

    @Test func aConnectionClosedFromTheOtherEndIsALossNotAMove() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        rig.registerReconnect()
        try await rig.connect()

        rig.transports[0].client.closeFromTheOtherEnd()
        await rig.settle()
        #expect(rig.manager.connectionState == .recovering)

        #expect(await rig.wait(until: { rig.transports.count == 2 }))
        #expect(rig.reconnects == 1)
        #expect(rig.transports.map(\.method) == [.streaming, .streaming])
        #expect(rig.modes.record(for: "mac.local") == nil)
    }

    @Test func aCloseFromAnEarlierConnectionIsIgnored() async throws {
        let rig = Rig()
        rig.registerReconnect()
        try await rig.connect()
        try await rig.connect()

        rig.transports[0].client.closeFromTheOtherEnd()
        await rig.settle()
        #expect(rig.manager.connectionState == .connected)
        #expect(rig.reconnects == 0)
    }

    /// While Fast is still being judged the heartbeat can't call the
    /// connection lost; once the check has ended without an answer it can.
    @Test func heartbeatSilenceIsTheChecksToJudgeUntilItEnds() async throws {
        let rig = Rig()
        rig.manager.fastCheckTiming.oneOffLimit = 1
        rig.mac = { _, client in
            client.responder = { _, _ in .failure(SSHError.timeout) }
            client.freshChannelResponder = { _ in .failure(SSHError.timeout) }
            client.oneOffDelay = .infinity
        }
        try await rig.connect()
        rig.manager.startHeartbeat()

        await rig.wait(0.7)
        #expect(rig.manager.isCheckingFast)
        #expect(rig.manager.connectionState == .connected)
        #expect(rig.manager.consecutiveHeartbeatFailures == 0)

        #expect(await rig.wait(until: { rig.manager.connectionState != .connected }))
        #expect(rig.modes.record(for: "mac.local") == nil)
        rig.manager.disconnect()
    }

    /// Time spent suspended isn't the Mac's, so a check cut short by leaving
    /// the app decides nothing, and starts over on the way back.
    @Test func leavingTheAppStartsTheCheckAgain() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        try await rig.connect()

        rig.manager.handleScenePhaseChange(from: .active, to: .background)
        await rig.wait(0.8)
        #expect(rig.modes.record(for: "mac.local") == nil)
        #expect(rig.transports.map(\.method) == [.streaming])

        rig.manager.handleScenePhaseChange(from: .background, to: .active)
        #expect(await rig.wait(until: { rig.isSettledOnCompatibility }))
        rig.manager.disconnect()
    }

    @Test func eachMacKeepsItsOwnMode() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        try await rig.connect(to: "old.local")
        #expect(await rig.wait(until: { rig.isSettledOnCompatibility }))

        rig.mac = { _, _ in }
        try await rig.connect(to: "new.local")
        await rig.wait(0.5)

        #expect(rig.transports.last?.method == .streaming)
        #expect(rig.modes.usesCompatibility(for: "old.local"))
        #expect(!rig.modes.usesCompatibility(for: "new.local"))
        // Owed to the first Mac's screen, not this one's.
        #expect(rig.manager.compatibilityNoticeHost == nil)
    }

    @Test func aLiveConnectionIsReusedOnlyInItsMacsMode() async throws {
        let rig = Rig()
        try await rig.connect()
        #expect(!rig.manager.shouldReconnect(host: "mac.local", username: "u", password: "p"))

        rig.modes.setUsesCompatibility(true, byUserFor: "mac.local")
        #expect(rig.manager.shouldReconnect(host: "mac.local", username: "u", password: "p"))
    }

    /// From the trackpad page. Fast is tried at once, and a Mac that does
    /// need Compatibility is moved back the usual way.
    @Test func askingForFastTriesItAndAMacThatNeedsCompatibilityGoesBack() async throws {
        let rig = Rig()
        rig.mac = Rig.fastNeverAnswers
        rig.modes.setUsesCompatibility(true, byUserFor: "mac.local")
        try await rig.connect()

        rig.manager.useFastOnConnectedMac()
        #expect(rig.modes.record(for: "mac.local") == nil)

        #expect(await rig.wait(until: { rig.transports.count == 3 && rig.isSettledOnCompatibility }))
        #expect(rig.transports.map(\.method) == [.compatibility, .streaming, .compatibility])
        #expect(rig.modes.record(for: "mac.local")?.automatic != nil)
    }

    /// A new key is a different Mac, or the same one set up again.
    @Test func acceptingAChangedHostKeyForgetsTheMode() async throws {
        let rig = Rig()
        rig.modes.setUsesCompatibility(true, byUserFor: "mac.local")
        try await rig.connect()

        let newKey = SSHHostKey(fingerprint: "SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", keyType: "ssh-ed25519")
        rig.mac = { _, client in client.hostKey = newKey }
        try await rig.manager.connect(host: "mac.local", username: "u", password: "p", accepting: newKey)

        #expect(rig.modes.record(for: "mac.local") == nil)
        // On Fast already, so the control screen has no reason to reconnect.
        #expect(rig.transports.last?.method == .streaming)
        #expect(!rig.manager.shouldReconnect(host: "mac.local", username: "u", password: "p"))
    }

    // MARK: - Compatibility connections

    private func moved(_ rig: Rig, underApp appVersion: String, macOS: String?) {
        rig.modes.recordFastUnanswered(for: "mac.local", appVersion: appVersion, macOSVersion: macOS)
    }

    @Test func aNewAppVersionTriesFastAgainAndAPassMovesTheMacBack() async throws {
        let rig = Rig()
        moved(rig, underApp: "1.9", macOS: "27.3.0")
        try await rig.connectAndReadVersion()

        #expect(await rig.wait(until: { !rig.modes.usesCompatibility(for: "mac.local") }))
        #expect(rig.modes.record(for: "mac.local") == .init(usesCompatibility: false, automatic: nil, returnedToFast: true))
        // The user carries on where they are; the next connection is Fast.
        #expect(rig.transports.map(\.method) == [.compatibility])
        try await rig.connect()
        #expect(rig.transports.last?.method == .streaming)
    }

    @Test func aMacOSUpdateTriesFastAgain() async throws {
        let rig = Rig()
        moved(rig, underApp: "2.0", macOS: "27.2.0")
        try await rig.connectAndReadVersion()

        #expect(await rig.wait(until: { !rig.modes.usesCompatibility(for: "mac.local") }))
    }

    @Test func aFailedTestWaitsForTheNextVersion() async throws {
        let rig = Rig()
        rig.mac = { _, client in client.freshChannelResponder = { _ in .failure(SSHError.timeout) } }
        moved(rig, underApp: "1.9", macOS: "27.3.0")
        try await rig.connectAndReadVersion()

        #expect(await rig.wait(until: { rig.modes.record(for: "mac.local")?.automatic?.appVersion == "2.0" }))
        #expect(rig.modes.usesCompatibility(for: "mac.local"))

        try await rig.connectAndReadVersion()
        await rig.wait(0.5)
        #expect(rig.transports.last?.client.freshChannelCommands.isEmpty == true)
    }

    /// Silence only counts against Fast on a connection that still answers.
    @Test func aTestOnAConnectionThatHasGoneQuietDecidesNothing() async throws {
        let rig = Rig()
        rig.mac = { _, client in
            client.freshChannelDelay = .infinity
            client.oneOffDelay = .infinity
        }
        moved(rig, underApp: "1.9", macOS: "27.3.0")
        try await rig.connectAndReadVersion()
        await rig.wait(1.4)

        #expect(rig.transports[0].client.freshChannelCommands.count == 1)
        #expect(rig.modes.record(for: "mac.local")?.automatic?.appVersion == "1.9")
    }

    @Test func leavingTheAppDuringATestSendsNothingMore() async throws {
        let rig = Rig()
        rig.mac = { _, client in client.freshChannelDelay = .infinity }
        moved(rig, underApp: "1.9", macOS: "27.3.0")
        try await rig.connectAndReadVersion()
        let client = rig.transports[0].client
        #expect(await rig.wait(until: { !client.freshChannelCommands.isEmpty }))

        rig.manager.handleScenePhaseChange(from: .active, to: .background)
        await rig.wait(0.8)

        #expect(client.oneOffCommands.isEmpty)
        #expect(rig.modes.record(for: "mac.local")?.automatic?.appVersion == "1.9")
        rig.manager.disconnect()
    }

    @Test func nothingIsTestedUnderTheSameVersions() async throws {
        let rig = Rig()
        moved(rig, underApp: "2.0", macOS: "27.3.0")
        try await rig.connectAndReadVersion()
        await rig.wait(0.5)

        #expect(rig.transports[0].client.freshChannelCommands.isEmpty)
        #expect(rig.modes.usesCompatibility(for: "mac.local"))
    }

    @Test func theUsersChoiceIsNeverTested() async throws {
        let rig = Rig()
        rig.modes.setUsesCompatibility(true, byUserFor: "mac.local")
        try await rig.connectAndReadVersion()
        await rig.wait(0.5)

        #expect(rig.transports[0].client.freshChannelCommands.isEmpty)
        #expect(rig.modes.usesCompatibility(for: "mac.local"))
    }

    /// A Mac moved while it couldn't answer has no macOS version on record,
    /// so there is nothing to compare a later one with until it's filled in.
    @Test func aMacMovedBeforeItsVersionWasKnownHasItFilledIn() async throws {
        let rig = Rig()
        moved(rig, underApp: "2.0", macOS: nil)
        try await rig.connectAndReadVersion()

        #expect(await rig.wait(until: { rig.modes.record(for: "mac.local")?.automatic?.macOSVersion == "27.3.0" }))
        #expect(rig.transports[0].client.freshChannelCommands.isEmpty)
    }
}
