import Foundation
import NIOSSH
import NIOCore
import os

/// The language an executor's interpreter speaks. JavaScript replies in the
/// same `=> value` / `!! error` lines, and the sentinel is a string literal in
/// both, so only the interpreter and the comment syntax differ.
enum ScriptLanguage: Sendable {
    case appleScript
    case javaScript

    fileprivate var interpreterCommand: String {
        switch self {
        case .appleScript: return "/usr/bin/osascript -s s -l AppleScript -i"
        case .javaScript: return "/usr/bin/osascript -s s -l JavaScript -i"
        }
    }

    fileprivate var commentPrefix: String {
        switch self {
        case .appleScript: return "--"
        case .javaScript: return "//"
        }
    }

    fileprivate var warmUpCommand: String {
        switch self {
        case .appleScript: return "return 0"
        case .javaScript: return "0"
        }
    }
}

/// Actor that serialises script commands on a dedicated SSH *child-channel*.
/// For each physical key (`system`, `heartbeat`, `app-0`, …) we open an interactive
/// session – a PTY running `osascript -i` (AppleScript, or JavaScript for the
/// pointer channel) and keep it alive for the lifetime of the executor.  Every command is streamed into that
/// interpreter, demarcated with a unique sentinel so responses can be matched back
/// to their promises.
///
/// A hung script can only be unstuck by killing the interpreter, but the queue
/// survives: on a fatal timeout burst the executor rebuilds its shell channel
/// and keeps working through the same queue, so one wedged command (e.g. a
/// System Events call against a mid-launch app) costs only itself — not every
/// command queued behind it. After `maxConsecutiveRebuilds` back-to-back
/// rebuilds with no completed command the executor gives up and fails the
/// queue, so a genuinely dead connection still errors out promptly.
@available(iOS 16.0, *) // OSAllocatedUnfairLock requires iOS 16
actor ChannelExecutor {
    /// Monotonic executor id for logging. Guarded by a lock rather than a
    /// `DispatchQueue.sync` so it can be assigned from async contexts without
    /// the "unsafeForcedSync called from Swift Concurrent context" warning.
    private static let idCounter = OSAllocatedUnfairLock(initialState: 1)
    
    private let executorId: Int
    private unowned let connection: Channel
    private var shellChannel: Channel?
    /// True once shell setup failed or the executor was closed: commands fail
    /// immediately instead of waiting on a channel that will never arrive.
    private var shellFailed = false
    /// Callers awaiting the shell channel, resumed by `setShellChannel` /
    /// `markShellFailed` (or individually by their own watchdog).
    private var shellWaiters: [Int: CheckedContinuation<Channel?, Never>] = [:]
    private var nextShellWaiterId = 0
    private var shellHandler: StreamingShellHandler
    private let channelKey: String
    private let language: ScriptLanguage
    /// Bumped on every rebuild so a late setup callback from a torn-down
    /// channel can't set or fail the shell that replaced it.
    private var shellGeneration = 0
    
    // MARK: - Queue support
    private struct WorkItem {
        let payload: String
        let sentinel: String
        let description: String?
        let complete: @Sendable (Result<String, Error>) -> Void
    }

    /// A command handed to `submit`, waiting to join `workQueue`.
    private struct Submission: Sendable {
        let command: String
        let description: String?
        let complete: @Sendable (Result<String, Error>) -> Void
    }

    /// `submit`'s commands in call order. Each call schedules a drain, and
    /// drains reach the actor in any order, but each takes everything waiting
    /// here at once, so the order survives.
    private let intake = OSAllocatedUnfairLock<[Submission]>(initialState: [])

    private var workQueue: [WorkItem] = []
    /// Commands written to the shell and not yet answered. The interpreter
    /// runs them in the order written and the parser matches replies in that
    /// order, so more than one can be out at once.
    private var inFlight = 0
    /// 1 for the AppleScript channels: a command written behind a slow status
    /// read would wait inside its interpreter, where a rebuild would fail it
    /// instead of carrying it over. The pointer's commands take a fraction of
    /// a millisecond on the Mac, so its limit is about the network.
    private let maxInFlight: Int
    private var commandCounter: UInt32 = 0
    
    // Warm-up flag – we send a no-op AppleScript (`return 0`) once per channel
    // before the very first real command to make sure the interpreter has
    // finished its prompt/initialisation handshake.  This greatly reduces the
    // likelihood of the first user command timing out.
    private var isWarmedUp = false
    /// True while `drainIntake` waits on the warm-up. Other drains leave the
    /// intake alone meanwhile: anything written before the interpreter has
    /// answered once can be lost, and they'd also jump the queue.
    private var isWarmingUp = false
    
    // MARK: - Reliability tuning
    /// Maximum number of commands that can be queued when the executor is busy,
    /// so rapid taps (e.g. ▶︎ six times quickly) queue instead of erroring.
    private let maxQueuedCommands = 20

    /// Number of consecutive timeouts observed.  We only tear the channel down after
    /// a small burst of timeouts to avoid over-aggressive reconnects on a momentary stall.
    private var consecutiveTimeouts = 0
    private let maxConsecutiveTimeouts = 2

    /// Back-to-back shell rebuilds without a completed command in between.
    /// Distinguishes "one wedged script" (rebuild and carry on) from "the
    /// connection is dead" (every command times out — give up).
    private var consecutiveRebuilds = 0
    private let maxConsecutiveRebuilds: Int

    /// Command watchdog duration.  AppleScript can legitimately take >2 s under load.
    private let commandTimeoutSeconds: TimeAmount = .seconds(6)
    
    init(connection: Channel, channelKey: String, language: ScriptLanguage = .appleScript, maxInFlight: Int = 1, maxConsecutiveRebuilds: Int = 3) {
        self.executorId = ChannelExecutor.idCounter.withLock { next in
            let value = next
            next += 1
            return value
        }

        self.connection = connection
        self.channelKey = channelKey
        self.language = language
        self.maxInFlight = max(1, maxInFlight)
        self.maxConsecutiveRebuilds = maxConsecutiveRebuilds
        let handler = StreamingShellHandler()
        self.shellHandler = handler
        setupShellChannel(connection: connection, handler: handler, generation: 0, language: language)
    }

    /// Opens the interactive shell session for the given handler/generation.
    /// Called from init and from every rebuild. `nonisolated` (dependencies are
    /// passed in) so the actor init can call it synchronously.
    private nonisolated func setupShellChannel(connection: Channel, handler: StreamingShellHandler, generation: Int, language: ScriptLanguage) {
        let promise = connection.eventLoop.makePromise(of: Channel.self)
        connection.pipeline.handler(type: NIOSSHHandler.self)
            .flatMap { sshHandler -> EventLoopFuture<Channel> in
                sshHandler.createChannel(promise) { child, type in
                    guard type == .session else {
                        return child.eventLoop.makeFailedFuture(SSHError.invalidChannelType)
                    }
                    return child.pipeline.addHandlers([handler])
                }
                return promise.futureResult
            }
            .flatMap { [weak self] (chan: Channel) -> EventLoopFuture<Void> in
                // Persist the channel reference as soon as it's available
                Task { [weak self] in
                    guard let self else {
                        // Nobody is left to close it.
                        chan.close(mode: .all, promise: nil)
                        return
                    }
                    await self.setShellChannel(chan, generation: generation)
                }
                return setupInteractiveShell(channel: chan, command: language.interpreterCommand)
            }
            .whenComplete { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success: break
                case .failure(let error):
                    sshLog("☄︎ [E\(self.executorId)] ChannelExecutor: ❌ Failed to start interactive shell: \(error)")
                    Task { await self.markShellFailed(generation: generation) }
                }
            }
    }

    /// Tears down the (presumed wedged) shell and opens a fresh one. The work
    /// queue is untouched: queued commands were never sent, so they carry over
    /// and run on the new interpreter via `ensureShellChannelReady`.
    private func rebuildShellChannel() {
        sshLog("☄︎ [E\(executorId):\(channelKey)] ♻️ Rebuilding shell channel (\(consecutiveRebuilds)/\(maxConsecutiveRebuilds)) – \(workQueue.count) queued commands carry over")
        shellGeneration += 1
        if let chan = shellChannel {
            chan.close(mode: .all, promise: nil)
        }
        shellChannel = nil
        shellFailed = false
        shellHandler = StreamingShellHandler()
        setupShellChannel(connection: connection, handler: shellHandler, generation: shellGeneration, language: language)
    }

    /// Executes `command` by queueing it, with at most `maxInFlight` commands
    /// written to the interactive shell at once.
    func run(command: String, description: String?) async -> Result<String, Error> {
        // Perform a one-time warm-up if this is the first command on the channel.
        if !isWarmedUp {
            // Mark as warmed-up immediately to avoid recursion.
            isWarmedUp = true
            // Fire a synchronous warm-up round-trip and ignore the result.
            _ = await run(command: language.warmUpCommand, description: "warm-up")
            // After the warm-up completes, proceed with the actual command below.
        }

        if let rejection = queueFullRejection(for: command, description: description) {
            return .failure(rejection)
        }
        let (payload, sentinel) = makePayload(command: command, description: description)

        return await withCheckedContinuation { [weak self] continuation in
            guard let self = self else {
                continuation.resume(returning: .failure(SSHError.channelError("Executor deallocated")))
                return
            }
            let item = WorkItem(payload: payload, sentinel: sentinel, description: description) {
                continuation.resume(returning: $0)
            }
            Task { await self.enqueue(item) }
        }
    }

    /// Queues `command` in call order, which `run` can't promise: its callers'
    /// tasks reach the actor in whatever order they're scheduled. That only
    /// matters with more than one in flight — one at a time, each caller waits
    /// for the last — so this is the pipelined pointer's way in.
    nonisolated func submit(command: String, description: String?, completion: @escaping @Sendable (Result<String, Error>) -> Void) {
        intake.withLock { $0.append(Submission(command: command, description: description, complete: completion)) }
        Task { await self.drainIntake() }
    }

    private func drainIntake() async {
        if !isWarmedUp {
            isWarmedUp = true
            isWarmingUp = true
            _ = await run(command: language.warmUpCommand, description: "warm-up")
            isWarmingUp = false
        }
        guard !isWarmingUp else { return }
        let submissions = intake.withLock { waiting in
            defer { waiting.removeAll() }
            return waiting
        }
        guard !submissions.isEmpty else { return }
        for submission in submissions {
            // A whole burst lands at once, before any of it starts; the ones
            // about to take a free slot aren't waiting.
            let waiting = workQueue.count - max(0, maxInFlight - inFlight)
            if waiting >= maxQueuedCommands {
                sshLog("☄︎ [E\(executorId):\(channelKey)] ⚠️ Queue full – rejecting cmd \(submission.description ?? String(submission.command.prefix(30)))")
                submission.complete(.failure(SSHError.channelError("Executor queue full")))
                continue
            }
            let (payload, sentinel) = makePayload(command: submission.command, description: submission.description)
            workQueue.append(WorkItem(payload: payload, sentinel: sentinel, description: submission.description, complete: submission.complete))
        }
        await processNext()
    }

    /// The bounded queue: up to `maxQueuedCommands` wait behind a busy shell.
    private func queueFullRejection(for command: String, description: String?) -> Error? {
        guard inFlight >= maxInFlight || !workQueue.isEmpty, workQueue.count >= maxQueuedCommands else { return nil }
        let dropPreview = description ?? String(command.prefix(30))
        sshLog("☄︎ [E\(executorId):\(channelKey)] ⚠️ Queue full – rejecting cmd \(dropPreview)")
        return SSHError.channelError("Executor queue full")
    }

    private func makePayload(command: String, description: String?) -> (payload: String, sentinel: String) {
        let cleanCommand = stripSpacesAndEmptyLines(command)
        let cmdId = commandCounter
        commandCounter &+= 1
        let cmdIdHex = String(format: "%04X", cmdId & 0xFFFF)
        let sentinel = ScriptTokens.sentinel(cmdId)

        // The sentinel is [A-Z0-9_] only, so it needs no escaping inside the
        // AppleScript string literal appended after the command.
        let payload = "\(language.commentPrefix) \(cmdIdHex) \(description ?? "")\n\(cleanCommand)\n\n\"\(sentinel)\"\n\n"
        return (payload, sentinel)
    }

    private func stripSpacesAndEmptyLines(_ input: String) -> String {
        return input
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func enqueue(_ item: WorkItem) async {
        workQueue.append(item)
        await processNext()
    }

    // MARK: - Internal queue processor
    private func processNext() async {
        while inFlight < maxInFlight, !workQueue.isEmpty {
            // Claim the flight slot before suspending: the await below is an
            // actor reentrancy point, and an unclaimed second caller would race
            // `removeFirst` on the same queue.
            inFlight += 1
            guard let chan = await ensureShellChannelReady() else {
                // Channel never became ready — fail everything queued so callers
                // don't hang forever on a continuation that would never resume.
                // The channelError makes SSHClient drop and recreate this executor.
                inFlight -= 1
                let pending = workQueue
                workQueue.removeAll()
                for item in pending {
                    item.complete(.failure(SSHError.channelError("Shell channel unavailable")))
                }
                return
            }
            // close() may have drained the queue while we were suspended.
            guard !workQueue.isEmpty else {
                inFlight -= 1
                return
            }
            // So may a rebuild have replaced the shell, between this waiter
            // being resumed and running. Written to the old channel, the
            // command's sentinel would sit unanswered at the head of the new
            // handler and every reply after it would be misread.
            guard chan === shellChannel else {
                inFlight -= 1
                continue
            }
            start(workQueue.removeFirst(), on: chan)
        }
    }

    private func start(_ item: WorkItem, on chan: Channel) {
        // Capture immutable locals so the event-loop closures never touch actor
        // state or the (event-loop-confined) handler off its own loop.
        let handler = shellHandler
        let generation = shellGeneration
        let eid = executorId
        let key = channelKey
        let sentinel = item.sentinel
        let payload = item.payload
        let promise = chan.eventLoop.makePromise(of: String.self)

        // Register the pending command and write its payload atomically on the
        // event loop: the handler is only mutated on its own loop, and the
        // sentinel is registered before any response bytes can arrive.
        chan.eventLoop.execute {
            handler.addCommand(sentinel: sentinel, promise: promise)
            let buffer = chan.allocator.buffer(string: payload)
            chan.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
        }

        // Watchdog: on timeout, fail *this* command on the event loop so a stale
        // head can never misroute the response meant for the next command.
        let timeoutTask = chan.eventLoop.scheduleTask(in: commandTimeoutSeconds) {
            sshLog("☄︎ [E\(eid):\(key)] ⏰ Cmd \(sentinel.prefix(12)) timed out")
            handler.failCommand(sentinel: sentinel, error: SSHError.timeout)
        }

        promise.futureResult.whenComplete { [weak self] result in
            timeoutTask.cancel()
            // Complete directly: CheckedContinuation.resume is thread-safe, and
            // hopping through the main actor here put every command completion
            // (heartbeats included) on the main thread for no benefit.
            item.complete(result)
            Task { await self?.finish(result: result, generation: generation) }
        }
    }

    /// Post-command bookkeeping: count consecutive timeouts, rebuild the shell
    /// after a small burst (queue survives), give up after too many rebuilds,
    /// otherwise process the next queued command.
    ///
    /// With several commands out, a stalled shell times them all out. Only
    /// the current shell's results are counted: the stragglers from one
    /// already torn down would otherwise tear down its replacement too.
    private func finish(result: Result<String, Error>, generation: Int) async {
        if generation != shellGeneration {
            // Nothing to learn about the shell that replaced it.
        } else if case .failure(let error) = result, case SSHError.timeout = error {
            consecutiveTimeouts += 1
            if consecutiveTimeouts >= maxConsecutiveTimeouts {
                consecutiveTimeouts = 0
                guard consecutiveRebuilds < maxConsecutiveRebuilds else {
                    sshLog("☄︎ [E\(executorId):\(channelKey)] ⚠️ Still timing out after \(maxConsecutiveRebuilds) rebuilds – closing")
                    close()
                    return
                }
                consecutiveRebuilds += 1
                rebuildShellChannel()
            }
        } else {
            consecutiveTimeouts = 0
            if case .success = result {
                consecutiveRebuilds = 0
            }
        }
        // Floored: close() zeroes the count while commands are still out.
        inFlight = max(0, inFlight - 1)
        await processNext()
    }

    /// Waits for the interactive shell channel. Resolved the moment channel
    /// setup succeeds or fails (no polling); a per-waiter watchdog covers a
    /// setup that hangs without ever completing, so callers can't be stranded.
    private func ensureShellChannelReady() async -> Channel? {
        if let chan = shellChannel { return chan }
        if shellFailed {
            sshLog("☄︎ [E\(executorId):\(channelKey)] ❌ No shell channel available")
            return nil
        }

        let waiterId = nextShellWaiterId
        nextShellWaiterId += 1
        let channel = await withCheckedContinuation { (continuation: CheckedContinuation<Channel?, Never>) in
            shellWaiters[waiterId] = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await self?.timeoutShellWaiter(waiterId)
            }
        }
        if channel == nil {
            sshLog("☄︎ [E\(executorId):\(channelKey)] ❌ No shell channel available")
        }
        return channel
    }

    private func timeoutShellWaiter(_ id: Int) {
        guard let continuation = shellWaiters.removeValue(forKey: id) else { return }
        continuation.resume(returning: nil)
    }

    private func resumeShellWaiters(with channel: Channel?) {
        let waiters = shellWaiters
        shellWaiters.removeAll()
        for (_, continuation) in waiters {
            continuation.resume(returning: channel)
        }
    }

    /// True once the executor has permanently given up (closed); the owner
    /// should evict it so the next command gets a fresh executor.
    var isDefunct: Bool { shellFailed }

    /// Close shell channel permanently. Idempotent: two teardown paths can
    /// race here (the executor's own give-up and SSHClient's eviction).
    func close() {
        guard !(shellFailed && shellChannel == nil) else { return }
        sshLog("☄︎ [E\(executorId)] ChannelExecutor: Closing shell channel")
        shellGeneration += 1
        if let chan = self.shellChannel {
            chan.close(mode: .all, promise: nil)
        }
        // Fail any not-yet-started work so awaiting callers don't hang forever.
        // (The in-flight command, if any, is resolved separately by its promise.)
        let pendingWork = workQueue
        workQueue.removeAll()
        for item in pendingWork {
            item.complete(.failure(SSHError.channelError("Executor closed")))
        }
        // Reset internal state so this executor cannot be reused accidentally.
        self.shellChannel = nil
        self.shellFailed = true
        self.inFlight = 0
        resumeShellWaiters(with: nil)
    }

    /// Set shell channel from async context. `generation` guards against a
    /// late callback from a torn-down channel touching its replacement.
    private func setShellChannel(_ channel: Channel, generation: Int) {
        // A stale generation, failure, or close may already have been recorded
        // — don't resurrect.
        guard generation == shellGeneration, !shellFailed else {
            channel.close(mode: .all, promise: nil)
            return
        }
        self.shellChannel = channel
        resumeShellWaiters(with: channel)
    }

    /// Shell setup failed: fail fast for current and future commands instead of
    /// making every batch wait out a watchdog before erroring.
    private func markShellFailed(generation: Int) {
        guard generation == shellGeneration else { return }
        shellFailed = true
        if let chan = shellChannel {
            chan.close(mode: .all, promise: nil)
            shellChannel = nil
        }
        resumeShellWaiters(with: nil)
    }
}
