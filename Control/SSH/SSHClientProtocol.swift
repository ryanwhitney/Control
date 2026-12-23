import Foundation

protocol SSHClientProtocol {
    /// Connects and signs in, completing with the host key the server
    /// presented. A key that doesn't meet `expectation` fails with
    /// `SSHError.hostKeyMismatch` before the password is offered.
    ///
    /// `onHostKeyAccepted` runs when the server's key passes, before the
    /// password is offered to it, on whatever thread the transport checks
    /// keys on. Sign-in may still fail afterwards.
    func connect(host: String, username: String, password: String, expecting expectation: HostKeyExpectation, onHostKeyAccepted: (@Sendable (SSHHostKey) -> Void)?, completion: @escaping (Result<SSHHostKey, Error>) -> Void)
    func disconnect()

    /// `handler` runs, on any thread, when the connection closes without
    /// `disconnect()` having been called: the Mac or the network ended it.
    func setConnectionClosedHandler(_ handler: @escaping @Sendable () -> Void)

    /// Execute a command on a long-lived, dedicated SSH channel identified by `channelKey`.
    /// The same channel is reused for subsequent calls with the same key.
    func executeCommandOnDedicatedChannel(_ channelKey: String, _ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void)

    /// Execute a command on its own throwaway channel, isolated from every
    /// other command: it can block (e.g. on a macOS permission dialog) without
    /// delaying anything else. Behaves the same on both transports.
    func executeCommandIsolated(_ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void)

    /// Runs `command` the way Compatibility runs every command: on a channel
    /// of its own with no terminal, ahead of anything queued. Asked on a Fast
    /// connection, it says whether Compatibility would work there.
    func executeCommandAsCompatibility(_ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void)

    /// Runs `command` on an interactive channel opened for it and closed
    /// after, the kind Fast runs every command on. Asked on a Compatibility
    /// connection, it says whether Fast would work there.
    func executeCommandOnFreshInteractiveChannel(_ command: String, completion: @escaping (Result<String, Error>) -> Void)

    /// True when app commands share one serial channel (streaming): callers
    /// should prefer refreshing only what's visible, since a bulk refresh would
    /// queue behind itself. False when each command gets its own channel
    /// (legacy), where a bulk refresh runs concurrently and is fine.
    var serializesAppCommands: Bool { get }

    /// Runs JavaScript for Automation on the pointer channel, apart from the
    /// AppleScript channels so pointer traffic never queues behind a status
    /// read. Its output comes back the way AppleScript's does.
    func executeJavaScript(_ script: String, description: String?, completion: @escaping (Result<String, Error>) -> Void)

    /// True when one JavaScript interpreter serves every `executeJavaScript`
    /// call, in the order they were made, so what a script defines is there for
    /// the next and calls can be sent without waiting for replies. Callers must
    /// still cope with losing it: a reconnect or rebuild starts a fresh one.
    /// False when each call gets its own interpreter: they run concurrently
    /// and can finish in any order.
    var keepsJavaScriptState: Bool { get }

    /// Starts `command` as a long-running process on its own channel, for the
    /// trackpad's replay stream. Nil when the transport can't hold one open,
    /// and the trackpad falls back to `executeJavaScript`.
    func openPointerStream(
        command: String,
        onLine: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) -> PointerStreaming?
}

// Default implementation for optional description parameter
extension SSHClientProtocol {
    func connect(host: String, username: String, password: String, expecting expectation: HostKeyExpectation, completion: @escaping (Result<SSHHostKey, Error>) -> Void) {
        connect(host: host, username: username, password: password, expecting: expectation, onHostKeyAccepted: nil, completion: completion)
    }

    func executeCommandOnDedicatedChannel(_ channelKey: String, _ command: String, completion: @escaping (Result<String, Error>) -> Void) {
        executeCommandOnDedicatedChannel(channelKey, command, description: nil, completion: completion)
    }

    func setConnectionClosedHandler(_ handler: @escaping @Sendable () -> Void) {}

    /// Transports whose dedicated channels are already one-per-command
    /// (legacy) are inherently isolated; the streaming client overrides this.
    func executeCommandIsolated(_ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        executeCommandOnDedicatedChannel("isolated", command, description: description, completion: completion)
    }

    func executeCommandAsCompatibility(_ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        executeCommandIsolated(command, description: description, completion: completion)
    }

    func executeCommandOnFreshInteractiveChannel(_ command: String, completion: @escaping (Result<String, Error>) -> Void) {
        completion(.failure(SSHError.channelNotConnected))
    }

    /// Streaming is the default transport and serialises app commands on one
    /// channel. Transports that open a channel per command override this.
    var serializesAppCommands: Bool { true }

    /// Compatibility opens a fresh channel per command by design, so it has no
    /// stream to offer.
    func openPointerStream(
        command: String,
        onLine: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) -> PointerStreaming? {
        nil
    }
}
