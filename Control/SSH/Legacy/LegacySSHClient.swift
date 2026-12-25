import Foundation
import NIOSSH
import NIOCore
import NIOPosix

/// **Compatibility transport.** Opens a fresh SSH channel and runs one
/// `osascript` per command — no PTY, no persistent interpreter, no sentinels.
/// Used for a Mac with Compatibility mode on: by the user's choice, or
/// because Fast went unanswered there.
///
/// Conforms to `SSHClientProtocol` by ignoring `channelKey` and bash-wrapping the
/// raw AppleScript (`AppController` sends the same raw scripts to both transports;
/// only the framing/execution differs). The connect sequence, auth handling, and
/// error classification are shared with the streaming client via
/// `SSHTransportConnector` / `SSHError.classify`, so they are not redeclared here.
class LegacySSHClient: SSHClientProtocol {
    private var group: EventLoopGroup
    /// Guards the three below: the main thread, the event loop and the
    /// command gate's queue all reach them.
    private let stateLock = NSLock()
    private var connection: Channel?
    private var session: Channel?
    private var connectionClosedHandler: (@Sendable () -> Void)?
    private let commandGate = CommandGate(maxInFlight: 5)

    init() {
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    deinit {
        disconnect()
        try? group.syncShutdownGracefully()
    }

    func connect(host: String, username: String, password: String, expecting expectation: HostKeyExpectation, onHostKeyAccepted: (@Sendable (SSHHostKey) -> Void)?, completion: @escaping (Result<SSHHostKey, Error>) -> Void) {
        let connectionId = String(UUID().uuidString.prefix(8))
        sshLog("🆔 [\(connectionId)] LegacySSHClient: Starting connection process")

        if currentConnection != nil {
            sshLog("Cleaning up existing connection before reconnecting")
            disconnect()
        }

        let isLocal = host.contains(".local")
        let connectionType = isLocal ? "SSH over Bonjour (.local)" : "SSH over TCP/IP"
        sshLog("Attempting TCP connection: \(connectionType)")

        SSHTransportConnector.connect(
            group: group,
            host: host,
            username: username,
            password: password,
            expecting: expectation,
            onHostKeyAccepted: onHostKeyAccepted,
            connectionId: connectionId,
            makeChildHandlers: { [SSHCommandHandler(), SSHChannelErrorHandler()] }
        ) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let established):
                // Keep the auth-gating session channel as the long-lived session.
                let connection = established.connection
                self.stateLock.lock()
                self.connection = connection
                self.session = established.session
                self.stateLock.unlock()
                connection.closeFuture.whenComplete { [weak self] _ in
                    self?.connectionDidClose(connection)
                }
                sshLog("✓ [\(connectionId)] SSH connection fully established")
                completion(.success(established.hostKey))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // MARK: - SSHClientProtocol

    func setConnectionClosedHandler(_ handler: @escaping @Sendable () -> Void) {
        stateLock.lock()
        connectionClosedHandler = handler
        stateLock.unlock()
    }

    /// `disconnect()` lets go of the connection before closing it, so one
    /// still held here was closed from the other end.
    private func connectionDidClose(_ closed: Channel) {
        stateLock.lock()
        let handler = connection === closed ? connectionClosedHandler : nil
        stateLock.unlock()
        handler?()
    }

    private var currentConnection: Channel? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connection
    }

    /// Each command opens its own channel and runs concurrently, so a bulk
    /// status refresh doesn't queue behind itself — unlike the streaming transport.
    var serializesAppCommands: Bool { false }

    /// Likewise a fresh JavaScript interpreter for every call.
    var keepsJavaScriptState: Bool { false }

    /// The streaming transport reuses channels keyed by `channelKey`; the legacy
    /// transport ignores it (fresh channel per command) via the shared
    /// `EphemeralCommandChannel`.
    func executeCommandOnDedicatedChannel(_ channelKey: String, _ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        // The heartbeat is the health signal — it must never queue behind a
        // status sweep, so it bypasses the gate (worst case 5 + 1 sessions,
        // still well under sshd's MaxSessions).
        if channelKey == "heartbeat" {
            runOnEphemeralChannel(command, description: description, completion: completion)
            return
        }
        commandGate.run { [weak self] finished in
            guard let self else {
                finished()
                completion(.failure(SSHError.channelNotConnected))
                return
            }
            self.runOnEphemeralChannel(command, description: description) { result in
                finished()
                completion(result)
            }
        }
    }

    func executeCommandAsCompatibility(_ command: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        runOnEphemeralChannel(command, description: description, completion: completion)
    }

    func executeCommandOnFreshInteractiveChannel(_ command: String, completion: @escaping (Result<String, Error>) -> Void) {
        guard let connection = currentConnection else {
            completion(.failure(SSHError.channelNotConnected))
            return
        }
        InteractiveChannelProbe.run(command, on: connection, completion: completion)
    }

    /// A fresh `osascript -l JavaScript` per call, through the same gate as
    /// everything else. No state carries over, so `keepsJavaScriptState` stays
    /// false and the setup rides along each time.
    func executeJavaScript(_ script: String, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        commandGate.run { [weak self] finished in
            guard let self else {
                finished()
                completion(.failure(SSHError.channelNotConnected))
                return
            }
            self.runOnEphemeralChannel(script, language: .javaScript, description: description) { result in
                finished()
                completion(result)
            }
        }
    }

    private func runOnEphemeralChannel(_ command: String, language: ScriptLanguage = .appleScript, description: String?, completion: @escaping (Result<String, Error>) -> Void) {
        guard let connection = currentConnection else {
            completion(.failure(SSHError.channelNotConnected))
            return
        }
        EphemeralCommandChannel.run(
            command,
            language: language,
            on: connection,
            description: description,
            completion: completion
        )
    }

    func disconnect() {
        stateLock.lock()
        let session = session
        let connection = connection
        self.session = nil
        self.connection = nil
        stateLock.unlock()

        if let session {
            let exitRequest = SSHChannelRequestEvent.ExecRequest(command: "exit", wantReply: false)
            _ = session.triggerUserOutboundEvent(exitRequest)
            session.pipeline.handler(type: SSHCommandHandler.self).whenSuccess { handler in
                handler.pendingCommandPromise?.fail(SSHError.channelError("Connection closed"))
            }
        }

        session?.close(promise: nil)
        connection?.close(promise: nil)
        sshLog("⚰︎ LegacySSHClient disconnected and cleaned up")
    }
}
