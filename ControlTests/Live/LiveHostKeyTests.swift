import Testing
import Foundation
@testable import Control

/// Host key checking against a real sshd. Part of `LiveIntegrationTests` so it
/// shares that suite's serialization and connection pool.
extension LiveIntegrationTests {

    private static func connect(
        _ transport: LiveEnvironment.Transport,
        host: String, user: String, pass: String,
        expecting expectation: HostKeyExpectation
    ) async -> Result<SSHHostKey, Error> {
        let client: SSHClientProtocol = transport == .streaming ? SSHClient() : LegacySSHClient()
        let result: Result<SSHHostKey, Error> = await withCheckedContinuation { cont in
            client.connect(host: host, username: user, password: pass, expecting: expectation) { cont.resume(returning: $0) }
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
        let result = await Self.connect(transport, host: env.host, user: env.username, pass: env.password,
                                        expecting: .pinned(env.hostKey))
        #expect(try result.get() == env.hostKey)
    }

    /// A wrong password rides along on purpose. If the password were offered
    /// before the key was judged, sshd would refuse it and this would come
    /// back as an authentication failure. A mismatch means the connection
    /// ended first.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func otherKeyIsRefusedBeforeSignIn(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let stranger = SSHHostKey(fingerprint: "SHA256:0000000000000000000000000000000000000000000", keyType: env.hostKey.keyType)
        let result = await Self.connect(transport, host: env.host, user: env.username, pass: env.password + "-wrong",
                                        expecting: .pinned(stranger))
        guard case .failure(let error) = result, case SSHError.hostKeyMismatch(let mismatch) = error else {
            Issue.record("expected hostKeyMismatch over \(transport), got \(result)")
            return
        }
        #expect(mismatch.expected == stranger)
        #expect(mismatch.presented == env.hostKey)
    }
}
