import Foundation
import NIOCore
import NIOSSH

/// A long-running process on the Mac that the phone streams lines to, and
/// hears lines back from, for as long as the channel stays open.
protocol PointerStreaming: AnyObject {
    /// Queued in call order. Writes before the channel is up wait for it.
    func write(_ text: String)
    func close()
}

/// One exec channel running a command for its whole life, with no PTY: the
/// pointer's replay process (see `PointerStreamScript`). Without a PTY there's
/// no canonical-mode line limit, no echo, and nothing flushed at startup;
/// stdout arrives unbuffered because the process writes it with
/// `NSFileHandle`, not stdio.
final class PointerStreamChannel: PointerStreaming, @unchecked Sendable {
    private let channel: EventLoopFuture<Channel>

    private init(channel: EventLoopFuture<Channel>) {
        self.channel = channel
    }

    /// `onLine` gets each line the process writes (stderr prefixed "! "), on
    /// the event loop. `onClose` runs once, when the channel ends or fails to
    /// open.
    static func open(
        on connection: Channel,
        command: String,
        onLine: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) -> PointerStreamChannel {
        let childPromise = connection.eventLoop.makePromise(of: Channel.self)
        let handler = PointerStreamHandler(onLine: onLine, onClose: onClose)
        let ready = connection.pipeline.handler(type: NIOSSHHandler.self)
            .flatMap { sshHandler -> EventLoopFuture<Channel> in
                sshHandler.createChannel(childPromise) { child, type in
                    guard type == .session else {
                        return child.eventLoop.makeFailedFuture(SSHError.invalidChannelType)
                    }
                    return child.pipeline.addHandlers([handler, SSHChannelErrorHandler()])
                }
                return childPromise.futureResult
            }
            .flatMap { channel -> EventLoopFuture<Channel> in
                let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
                return channel.triggerUserOutboundEvent(exec).map { channel }.flatMapErrorThrowing { error in
                    channel.close(promise: nil)
                    throw error
                }
            }
        ready.whenFailure { error in
            sshLog("🖱️ Pointer stream failed to open: \(error)")
            handler.closeOnce()
        }
        return PointerStreamChannel(channel: ready)
    }

    func write(_ text: String) {
        // Callbacks on one future run in the order they were added, so writes
        // keep their order whether or not the channel is up yet.
        channel.whenSuccess { channel in
            let buffer = channel.allocator.buffer(string: text)
            channel.writeAndFlush(NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: nil)
        }
    }

    /// The process sees its input end, lets go of a held button and exits.
    func close() {
        channel.whenSuccess { $0.close(promise: nil) }
    }
}

private final class PointerStreamHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let onLine: @Sendable (String) -> Void
    private let onClose: @Sendable () -> Void
    private var stdout = ""
    private var closed = false
    private let lock = NSLock()

    init(onLine: @escaping @Sendable (String) -> Void, onClose: @escaping @Sendable () -> Void) {
        self.onLine = onLine
        self.onClose = onClose
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data,
              let text = buffer.getString(at: buffer.readerIndex, length: buffer.readableBytes) else { return }
        switch message.type {
        case .channel:
            // The protocol is ASCII, so a read can't split a character.
            stdout += text
            var lines = stdout.components(separatedBy: "\n")
            stdout = lines.removeLast()
            lines.filter { !$0.isEmpty }.forEach(onLine)
        case .stdErr:
            text.components(separatedBy: "\n").filter { !$0.isEmpty }.forEach { onLine("! " + $0) }
        default:
            break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        // The Mac refused to run the command. The channel would otherwise
        // stay open with nothing on the other end.
        if event is ChannelFailureEvent {
            sshLog("🖱️ Pointer stream: the Mac refused the command")
            context.close(promise: nil)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        closeOnce()
        context.fireChannelInactive()
    }

    func closeOnce() {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        if first { onClose() }
    }
}
