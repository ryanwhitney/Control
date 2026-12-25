import Combine
import Foundation
import QuartzCore

/// Sends pointer operations in order, at most once per display frame, with
/// several commands out at once where the transport runs them in order. Ops
/// made between sends merge into the next, so the pointer can't fall behind
/// the finger: a slow network lowers the update rate instead of queueing.
///
/// Sending on the frame clock, rather than when the previous reply lands,
/// gives the Mac a steady stream instead of one jump per round trip. Network
/// jitter still bunches arrivals, which `StreamingPointer` evens out on the
/// Mac's own clock: this is the sender where there's no stream.
///
/// Observable only so a view can own one with `@StateObject`; it publishes
/// nothing.
@MainActor
final class RemotePointer: ObservableObject {
    /// Hands a command to the transport before returning, so commands keep
    /// their order; the reply comes back later, on the main actor.
    typealias Run = (String, @escaping @MainActor (Result<String, Error>) -> Void) -> Void

    /// Bounds one command's line; merging keeps a frame far below it anyway.
    private static let maxOpsPerSend = 16
    /// Just under a 120 Hz frame, so ProMotion sends every frame.
    private static let minSendInterval: CFTimeInterval = 1.0 / 125

    private var pending: [PointerOp] = []
    private var inFlight = 0
    /// The interpreter needs `TP` defined: at first use, and again whenever a
    /// reply suggests a reconnect or rebuild replaced the interpreter.
    private var needsSetup = true
    /// The button state the script has been told, in send order.
    private var held = false
    /// A command carrying a button change was lost, so the Mac's button may
    /// not match `held`; the next command restates it.
    private var resyncButton = false
    /// Restatements sent on their own, with nothing else to carry them. A few,
    /// so a release lost to a passing failure still lands; not forever, or a
    /// dead connection would be sent one every frame.
    private var loneResyncs = 0
    private static let maxLoneResyncs = 3
    private var scrollRemainder: (dx: Double, dy: Double) = (0, 0)
    /// The gestures the script has been told are under way, in send order.
    private var open = OpenGestures()
    /// A command in the middle of these was lost, so the Mac may think one
    /// is still going; the next command ends them.
    private var endings: Set<OpenGestures.Kind> = []
    private var lastSendTime: CFTimeInterval = -.infinity
    private var run: Run?
    private var keepsState = true
    private var stats = RoundTripStats()
    private lazy var ticker = FrameTicker { [weak self] in
        MainActor.assumeIsolated { self?.pump() }
    }

    private let now: () -> CFTimeInterval
    private let ticks: Bool

    /// `ticks` false leaves sending to `pump()` calls, for tests.
    init(now: @escaping () -> CFTimeInterval = CACurrentMediaTime, ticks: Bool = true) {
        self.now = now
        self.ticks = ticks
    }

    /// In-order transports take a pipeline; per-call interpreters run
    /// concurrently, so their commands go one at a time to keep their order.
    private var depth: Int { keepsState ? SSHClient.pointerCommandsInFlight : 1 }

    func send(_ ops: [PointerOp], keepsState: Bool, via run: @escaping Run) {
        self.run = run
        self.keepsState = keepsState
        for op in ops { enqueue(op) }
        loneResyncs = 0
        pump()
    }

    /// The transport reconnected: its interpreter is new, and a button state
    /// the old one never heard can go now. So can the end of a gesture the
    /// old connection dropped under.
    func connectionChanged() {
        needsSetup = true
        loneResyncs = 0
        lost(Set(OpenGestures.Kind.allCases.filter(open.contains)))
        pump()
    }

    private var needsResync: Bool { resyncButton || !endings.isEmpty }

    private var hasSomethingToSend: Bool {
        !pending.isEmpty || (needsResync && loneResyncs < Self.maxLoneResyncs)
    }

    /// Sends what's pending if the frame and the pipeline allow, and keeps the
    /// frame clock running only while there's something left to send.
    func pump() {
        guard hasSomethingToSend, let run else {
            setTicking(false)
            return
        }
        guard inFlight < depth, now() - lastSendTime >= Self.minSendInterval else {
            setTicking(true)
            return
        }

        var batch = Array(pending.prefix(Self.maxOpsPerSend))
        pending.removeFirst(batch.count)
        if needsResync, batch.isEmpty { loneResyncs += 1 }
        if resyncButton {
            // A button change of the batch's own already says it. Restating
            // a lost press ahead of its release would click.
            if !batch.contains(where: \.isButtonChange) {
                batch.insert(held ? .press : .release, at: 0)
            }
            resyncButton = false
        }
        // Ended first, whatever follows: steps after it begin afresh.
        let closers = OpenGestures.Kind.allCases.filter(endings.contains)
        for kind in closers { open.open(kind) }
        batch.insert(contentsOf: closers.map(PointerOp.ending), at: 0)
        endings = []
        let involved = Set(OpenGestures.Kind.allCases.filter(open.contains)).union(batch.compactMap(\.gestureKind))
        guard let line = PointerScript.line(for: batch, held: &held, scrollRemainder: &scrollRemainder, open: &open) else {
            pump()
            return
        }

        let includeSetup = needsSetup || !keepsState
        // Optimistic: commands sent after this one run behind it in the same
        // interpreter, where it has already defined `TP`.
        if keepsState { needsSetup = false }
        let command = PointerScript.command(line, includingSetup: includeSetup, keepsState: keepsState)
        let sentAt = now()
        lastSendTime = sentAt
        inFlight += 1
        stats.noteSend(inFlight: inFlight)
        run(command) { [weak self] result in
            self?.complete(result, batch: batch, involved: involved, sentAt: sentAt)
        }
        setTicking(hasSomethingToSend)
    }

    private func complete(
        _ result: Result<String, Error>,
        batch: [PointerOp],
        involved: Set<OpenGestures.Kind>,
        sentAt: CFTimeInterval
    ) {
        inFlight -= 1
        switch result {
        case .success(let output):
            stats.noteReply(after: now() - sentAt, at: now())
            if output.trimmingCharacters(in: .whitespacesAndNewlines) != PointerScript.successOutput {
                // Usually a fresh interpreter without `TP`. Those ops are lost
                // (a fraction of a second of movement); the next command
                // carries the setup, and the button if this one changed it.
                needsSetup = true
                if batch.contains(where: \.isButtonChange) { resyncButton = true }
                lost(involved)
            } else {
                loneResyncs = 0
            }
        case .failure:
            // The connection dropping, usually. Moves and clicks made since
            // are stale, and replaying them later would fling the pointer or
            // click somewhere unexpected, so they go. Button changes stay: a
            // lost release would leave the Mac's button held.
            needsSetup = true
            if batch.contains(where: \.isButtonChange) { resyncButton = true }
            lost(involved.union(pending.compactMap(\.gestureKind)))
            pending.removeAll { !$0.isButtonChange }
        }
        pump()
    }

    /// Whether the Mac heard these gestures begin or end can't be known, so
    /// each is ended again. An ending for one that isn't going does nothing;
    /// one left going would hold an app mid-zoom or mid-bounce.
    private func lost(_ kinds: Set<OpenGestures.Kind>) {
        endings.formUnion(kinds)
        // A scroll view glides on from a scroll's end unless a coast's end follows.
        if kinds.contains(.scroll) { endings.insert(.coast) }
        for kind in kinds { open.close(kind) }
    }

    private func enqueue(_ op: PointerOp) {
        if let last = pending.last, let merged = last.merged(with: op) {
            pending[pending.count - 1] = merged
        } else {
            pending.append(op)
        }
    }

    private func setTicking(_ on: Bool) {
        guard ticks else { return }
        on ? ticker.start() : ticker.stop()
    }
}

/// A display link that calls back on every frame while started.
private final class FrameTicker: NSObject {
    private var link: CADisplayLink?
    private let onFrame: () -> Void

    init(onFrame: @escaping () -> Void) {
        self.onFrame = onFrame
    }

    /// What the link retains in the ticker's place. A link keeps its target
    /// alive, so with the ticker as target `deinit` could never run and the
    /// link would fire for the rest of the session.
    private final class Target: NSObject {
        weak var ticker: FrameTicker?
        @objc func frame() { ticker?.onFrame() }
    }

    func start() {
        guard link == nil else { return }
        let target = Target()
        target.ticker = self
        let link = CADisplayLink(target: target, selector: #selector(Target.frame))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    deinit { link?.invalidate() }
}

/// Round trips and send rate, summarised in the debug log every few seconds
/// of use: the numbers that say whether the network or the rate is what's
/// uneven.
private struct RoundTripStats {
    private static let window: CFTimeInterval = 5

    private var samples: [CFTimeInterval] = []
    private var sends = 0
    private var maxInFlight = 0
    private var windowStart: CFTimeInterval?

    mutating func noteSend(inFlight: Int) {
        sends += 1
        maxInFlight = max(maxInFlight, inFlight)
    }

    mutating func noteReply(after roundTrip: CFTimeInterval, at time: CFTimeInterval) {
        samples.append(roundTrip)
        guard let start = windowStart else {
            windowStart = time
            return
        }
        // A pause in use isn't part of the rate.
        if time - start > Self.window * 3 {
            reset(at: time)
            return
        }
        guard time - start >= Self.window else { return }
        let sorted = samples.sorted()
        func ms(_ q: Double) -> Int { Int((sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] * 1000).rounded()) }
        let rate = Double(sends) / (time - start)
        appControllerLog("🖱️ Trackpad: \(Int(rate.rounded())) sends/s · round trip median \(ms(0.5)) ms, p90 \(ms(0.9)) ms, max \(ms(1)) ms · up to \(maxInFlight) in flight")
        reset(at: time)
    }

    private mutating func reset(at time: CFTimeInterval) {
        samples.removeAll()
        sends = 0
        maxInFlight = 0
        windowStart = time
    }
}
