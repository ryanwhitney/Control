import Testing
import Foundation
@testable import Control

/// What a line from the trackpad's stream says about the connection: that one
/// which has answered before is still alive, and nothing about one which hasn't.
@MainActor
struct PointerStreamLivenessTests {
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func aStreamAloneDoesNotProveFastWorks() async {
        let manager = SSHConnectionManager()
        manager.consecutiveHeartbeatFailures = 1
        manager.notePointerStreamResponded()
        await settle()
        #expect(!manager.connectionEverResponded)
        #expect(manager.consecutiveHeartbeatFailures == 1)
    }

    @Test func aStreamKeepsAnAnsweringConnectionAlive() async {
        let manager = SSHConnectionManager()
        manager.connectionEverResponded = true
        manager.consecutiveHeartbeatFailures = 1
        manager.notePointerStreamResponded()
        await settle()
        #expect(manager.consecutiveHeartbeatFailures == 0)
    }
}
