import Testing
import Foundation
@testable import Control

/// Host key checking against a real sshd. Part of `LiveIntegrationTests` so it
/// shares that suite's serialization and connection pool.
extension LiveIntegrationTests {

    /// What the transport reported while connecting, in order.
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        func note(_ event: String) {
            lock.lock()
            log.append(event)
            lock.unlock()
        }
        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return log
        }
    }

    private static func connect(
        _ transport: LiveEnvironment.Transport,
        host: String, user: String, pass: String,
        expecting expectation: HostKeyExpectation,
        events: Events = Events()
    ) async -> Result<SSHHostKey, Error> {
        let client: SSHClientProtocol = transport == .streaming ? SSHClient() : LegacySSHClient()
        let result: Result<SSHHostKey, Error> = await withCheckedContinuation { cont in
            client.connect(
                host: host, username: user, password: pass, expecting: expectation,
                onHostKeyAccepted: { events.note("accepted \($0.fingerprint)") }
            ) { result in
                events.note("finished")
                cont.resume(returning: result)
            }
        }
        client.disconnect()
        return result
    }

    /// The fingerprint Control computes must be the one the Mac prints for
    /// itself, since that comparison is how a person verifies a changed key.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func reportedHostKeyMatchesTheMacsOwn(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let path = try #require(env.hostKey.pathOnMac, "no file known for \(env.hostKey.keyType)")
        let printed = try await env.run("do shell script \"ssh-keygen -lf \(path)\"")
        #expect(printed.contains(env.hostKey.fingerprint),
                "Control saw \(env.hostKey.fingerprint); the Mac printed \(printed)")
    }

    @Test(arguments: LiveEnvironment.Transport.allCases)
    func pinnedKeyConnects(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let events = Events()
        let result = await Self.connect(transport, host: env.host, user: env.username, pass: env.password,
                                        expecting: .pinned(env.hostKey), events: events)
        #expect(try result.get() == env.hostKey)
        // An accepted change is recorded from this report, so it has to come
        // exactly once and before sign-in finishes.
        #expect(events.all == ["accepted \(env.hostKey.fingerprint)", "finished"])
    }

    /// A key that passes is reported even when sign-in then fails: by then
    /// the password has gone to that key's holder.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func acceptedKeyIsReportedEvenWhenSignInFails(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let events = Events()
        let result = await Self.connect(transport, host: env.host, user: env.username, pass: env.password + "-wrong",
                                        expecting: .pinned(env.hostKey), events: events)
        guard case .failure(let error) = result, case SSHError.authenticationFailed = error else {
            Issue.record("expected authenticationFailed over \(transport), got \(result)")
            return
        }
        #expect(events.all == ["accepted \(env.hostKey.fingerprint)", "finished"])
    }

    /// A wrong password rides along on purpose. If the password were offered
    /// before the key was judged, sshd would refuse it and this would come
    /// back as an authentication failure. A mismatch means the connection
    /// ended first.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func otherKeyIsRefusedBeforeSignIn(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let stranger = SSHHostKey(fingerprint: "SHA256:0000000000000000000000000000000000000000000", keyType: env.hostKey.keyType)
        let events = Events()
        let result = await Self.connect(transport, host: env.host, user: env.username, pass: env.password + "-wrong",
                                        expecting: .pinned(stranger), events: events)
        guard case .failure(let error) = result, case SSHError.hostKeyMismatch(let mismatch) = error else {
            Issue.record("expected hostKeyMismatch over \(transport), got \(result)")
            return
        }
        #expect(events.all == ["finished"], "a refused key must never be reported as accepted")
        #expect(mismatch.expected == stranger)
        #expect(mismatch.presented == env.hostKey)
    }
}
