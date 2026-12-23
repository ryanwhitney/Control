import Foundation
@testable import Control

/// In-memory `SSHClientProtocol` test double for driving `AppController` without
/// a real Mac or SSH. Records every command it receives and returns canned
/// AppleScript output via `responder`, so tests can assert both what the
/// controller *sent* (channel + script) and how it reacts to a given reply.
///
/// Nothing here connects: `connect` only records the call and plays the host
/// key check, and `disconnect` is a no-op. Commands are recorded
/// and the completion is invoked synchronously, which is enough for
/// `AppController.executeCommand`'s `withCheckedContinuation` to resume in place.
final class FakeSSHClient: SSHClientProtocol {
    struct Call: Equatable {
        let channelKey: String
        let command: String
        let description: String?
    }

    /// Every `executeCommandOnDedicatedChannel` call, in order.
    private(set) var calls: [Call] = []

    /// Maps an incoming `(channelKey, command)` to the reply the controller sees.
    /// Defaults to an empty success so unconfigured channels don't crash a test.
    var responder: (_ channelKey: String, _ command: String) -> Result<String, Error> = { _, _ in .success("") }

    /// Mirrors the transport capability that steers `AppController`'s refresh
    /// strategy; defaults to the streaming value so tests get that path.
    var serializesAppCommands: Bool = true

    struct ConnectCall: Equatable {
        let host: String
        let expectation: HostKeyExpectation
    }

    /// Every `connect` call, in order.
    private(set) var connectCalls: [ConnectCall] = []

    /// The host key the fake server presents.
    var hostKey = SSHHostKey(fingerprint: "SHA256:fakeFAKEfakeFAKEfakeFAKEfakeFAKEfakeFAKEfak", keyType: "ssh-ed25519")

    /// What the connection fails with before any key is exchanged, e.g. a
    /// timeout. Nil reaches the server.
    var failureBeforeKeyExchange: Error?

    /// What sign-in fails with once the host key has passed, e.g. a rejected
    /// password. Nil signs in.
    var signInFailure: Error?

    /// Plays a server that stalls past the connect watchdog: the attempt is
    /// reported as timed out first, and the key passes just after.
    var acceptsKeyAfterTimingOut = false

    /// Judges `hostKey` against the expectation the way the real transport
    /// does: the key first, and sign-in only if it passes.
    func connect(host: String, username: String, password: String, expecting expectation: HostKeyExpectation, onHostKeyAccepted: (@Sendable (SSHHostKey) -> Void)?, completion: @escaping (Result<SSHHostKey, Error>) -> Void) {
        connectCalls.append(ConnectCall(host: host, expectation: expectation))
        if acceptsKeyAfterTimingOut {
            completion(.failure(SSHError.timeout))
            onHostKeyAccepted?(hostKey)
            return
        }
        if let failureBeforeKeyExchange {
            completion(.failure(failureBeforeKeyExchange))
            return
        }
        switch expectation {
        case .pinned(let expected) where expected != hostKey:
            completion(.failure(SSHError.hostKeyMismatch(HostKeyMismatch(expected: expected, presented: hostKey))))
            return
        case .unreadableRecord:
            completion(.failure(SSHError.hostKeyMismatch(HostKeyMismatch(expected: nil, presented: hostKey))))
            return
        case .firstUse, .pinned:
            onHostKeyAccepted?(hostKey)
        }
        if let signInFailure {
            completion(.failure(signInFailure))
        } else {
            completion(.success(hostKey))
        }
    }

    func disconnect() {}

    private var connectionClosedHandler: (@Sendable () -> Void)?

    func setConnectionClosedHandler(_ handler: @escaping @Sendable () -> Void) {
        connectionClosedHandler = handler
    }

    /// Plays the Mac or the network ending the connection.
    func closeFromTheOtherEnd() {
        connectionClosedHandler?()
    }

    func executeCommandOnDedicatedChannel(_ channelKey: String, _ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        calls.append(Call(channelKey: channelKey, command: command, description: description))
        completion(responder(channelKey, command))
    }

    /// A fresh interpreter per call, recorded on the pointer channel.
    func executeJavaScript(_ script: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        executeCommandOnDedicatedChannel("pointer", script, description: description, completion: completion)
    }

    var keepsJavaScriptState: Bool { false }

    // MARK: - Convenience for assertions

    /// Commands recorded for a given channel, in order.
    func commands(on channelKey: String) -> [String] {
        calls.filter { $0.channelKey == channelKey }.map { $0.command }
    }
}
