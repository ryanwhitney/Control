import Combine
import Foundation
import QuartzCore

/// Streams pointer operations to the Mac's replay process (see
/// `PointerStreamScript`) as timestamped lines, never waiting on a reply: the
/// Mac paces them, so the phone only has to say what happened and when.
///
/// Observable only so a view can own one with `@StateObject`; it publishes
/// nothing.
@MainActor
final class StreamingPointer: ObservableObject {
    typealias Open = (
        _ command: String,
        _ onLine: @escaping @Sendable (String) -> Void,
        _ onClose: @escaping @Sendable () -> Void
    ) -> PointerStreaming?

    /// A stream that closes before saying it's ready, twice running, means
    /// this Mac can't run it; the queued path takes over until the page goes.
    private static let maxStartFailures = 2
    /// Well inside the Mac's 1.5 s release-after-silence.
    private static let keepAliveInterval: TimeInterval = 0.3
    /// The Mac's process says it's ready well inside a second. One that
    /// hasn't by now won't, and nothing else would end the wait.
    private static let readyDeadline: TimeInterval = 4
    /// Touches older than this when the Mac is ready are dropped, not caught
    /// up: a click this late would land wherever the pointer has since gone.
    static let maxCatchUpAge: CFTimeInterval = 1

    private var stream: PointerStreaming?
    /// Bumped per stream, so a late close from an old one can't touch the next.
    private var generation = 0
    private var isReady = false
    private var startFailures = 0
    private var gaveUp = false
    /// The page has gone and taken its stream with it.
    private var isSuspended = false
    /// Whether the transport handed over a stream the last time it was asked.
    private var transportStreams = false
    /// The button as the gestures last left it, whichever way that was sent.
    private var held = false
    /// The gestures under way, likewise. The Mac ends them itself after
    /// 1.5 s of silence, so while one is, it has to keep hearing from here.
    private var underWay = OpenGestures()
    /// A new process starts with the button up, so a drag still on is said
    /// first.
    private var heldNeedsRestating = false
    private var keepAlive: Timer?
    private var readyTimer: Timer?
    private var stats = StreamStats()
    /// Made before the Mac's process was ready. Written as they came, they'd
    /// reach it in one late burst that it replays behind the finger, so they
    /// wait, and go as one catch-up when it's ready.
    private var heldBack: [PointerOp] = []
    private var heldBackSince: CFTimeInterval = 0
    private var openedAt: CFTimeInterval = 0

    private let now: () -> CFTimeInterval

    init(now: @escaping () -> CFTimeInterval = CACurrentMediaTime) {
        self.now = now
    }

    /// Opens the stream ahead of use, if it isn't open. Each showing of the
    /// page, and each new connection, tries afresh: a stream that failed to
    /// start may only have met a connection on its way out.
    func prepare(via open: Open) {
        isSuspended = false
        if gaveUp {
            gaveUp = false
            startFailures = 0
        }
        guard stream == nil else { return }
        startStream(via: open)
    }

    /// False when there's no stream to send on, so the caller sends another way.
    func send(_ ops: [PointerOp], at time: CFTimeInterval, via open: Open) -> Bool {
        for op in ops {
            if op.isButtonChange { held = op == .press }
            underWay.note(op)
        }
        guard !gaveUp else { return false }
        if stream == nil {
            // Nothing opens for a page that's gone. Where its stream carried
            // the button, the Mac's process let go on its way out, so a late
            // release has nowhere it needs to go; where commands did, they
            // still have to carry it.
            guard !isSuspended else { return transportStreams }
            startStream(via: open)
        }
        guard let stream else { return false }

        if isReady {
            write(ops, at: time, to: stream)
        } else {
            if heldBack.isEmpty { heldBackSince = now() }
            heldBack += ops
        }
        updateKeepAlive()
        return true
    }

    /// Moves and scrolls in a row add up into one: they're already scaled
    /// and accelerated, so the sum lands where the finger is.
    static func coalesced(_ ops: [PointerOp]) -> [PointerOp] {
        var result: [PointerOp] = []
        for op in ops {
            if let last = result.last, let merged = last.merged(with: op) {
                result[result.count - 1] = merged
            } else {
                result.append(op)
            }
        }
        return result
    }

    private func write(_ ops: [PointerOp], at time: CFTimeInterval, to stream: PointerStreaming) {
        var text = ""
        if heldNeedsRestating {
            // A button change of the batch's own already says it. A press
            // restated ahead of a release would click.
            if held, !ops.contains(where: \.isButtonChange) {
                text += PointerStreamScript.line(for: .press, at: time)
            }
            heldNeedsRestating = false
        }
        for op in ops {
            text += PointerStreamScript.line(for: op, at: time)
        }
        guard !text.isEmpty else { return }
        stream.write(text)
        stats.noteSamples(ops.count, at: now())
    }

    /// The Mac's process sees its input end and exits, letting go of a
    /// held button on its way out.
    func close() {
        generation += 1
        stream?.close()
        stream = nil
        isReady = false
        isSuspended = true
        heldBack = []
        updateTimers()
    }

    private func startStream(via open: Open) {
        generation += 1
        let generation = generation
        let deliver: @Sendable (@escaping @MainActor (StreamingPointer) -> Void) -> Void = { [weak self] work in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                work(self)
            }
        }
        stream = open(
            PointerStreamScript.launchCommand,
            { line in deliver { $0.received(line) } },
            { deliver { $0.streamClosed() } }
        )
        transportStreams = stream != nil
        isReady = false
        heldNeedsRestating = true
        openedAt = now()
        updateTimers()
    }

    /// The stream opened and has said nothing since. Its touches are waiting
    /// on it, so the wait has to end: commands take over.
    func readyDeadlinePassed() {
        guard stream != nil, !isReady else { return }
        generation += 1
        stream?.close()
        stream = nil
        heldBack = []
        gaveUp = true
        appControllerLog("🖱️ Trackpad stream never said it was ready; sending commands instead")
        updateTimers()
    }

    private func received(_ line: String) {
        let fields = line.split(separator: " ")
        switch fields.first {
        case "r":
            isReady = true
            startFailures = 0
            let time = now()
            appControllerLog("🖱️ Trackpad stream ready after \(Int((time - openedAt) * 1000)) ms")
            if let stream, !heldBack.isEmpty {
                // Stamped now: they're due now, and their real times would
                // read to the Mac as a network stall.
                if time - heldBackSince <= Self.maxCatchUpAge {
                    write(Self.coalesced(heldBack), at: time, to: stream)
                }
                heldBack = []
            }
            updateTimers()
        case "e":
            guard fields.count >= 4, let id = Int(fields[1]), let delay = Int(fields[2]), let late = Int(fields[3]) else { return }
            stats.noteEcho(id, macDelay: delay, late: late, at: now())
        default:
            appControllerLog("🖱️ Trackpad stream: \(line)")
        }
    }

    private func streamClosed() {
        if !isReady {
            startFailures += 1
            if startFailures >= Self.maxStartFailures {
                gaveUp = true
                heldBack = []
                appControllerLog("🖱️ Trackpad stream didn't start; sending commands instead")
            }
        }
        stream = nil
        isReady = false
        // Made for a process that never ran. Sent to the next one, whenever
        // that starts, a tap among them would click out of nowhere.
        heldBack = []
        updateTimers()
    }

    private func updateTimers() {
        updateKeepAlive()
        readyTimer?.invalidate()
        readyTimer = nil
        guard stream != nil, !isReady else { return }
        readyTimer = Timer.scheduledTimer(withTimeInterval: Self.readyDeadline, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.readyDeadlinePassed() }
        }
    }

    /// Runs while a stream is open: keep-alives while the button is held or
    /// a gesture is under way, and an echo a second while in use, for the
    /// debug log's numbers.
    private func updateKeepAlive() {
        guard stream != nil else {
            keepAlive?.invalidate()
            keepAlive = nil
            return
        }
        guard keepAlive == nil else { return }
        keepAlive = Timer.scheduledTimer(withTimeInterval: Self.keepAliveInterval, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.keepAliveTick() }
        }
    }

    /// Nothing is written while the trackpad is idle: a write counts as use
    /// to the connection's heartbeat, which would then never slow down.
    func keepAliveTick() {
        guard let stream, isReady else { return }
        let time = now()
        if held || !underWay.isEmpty { stream.write(PointerStreamScript.keepAlive(at: time)) }
        if let id = stats.echoDue(at: time) { stream.write(PointerStreamScript.echo(id)) }
    }
}

/// Round trips and the Mac's jitter buffer, summarised in the debug log every
/// few seconds of use: whether the stream is keeping up, and how much of the
/// network's unevenness the Mac is absorbing.
private struct StreamStats {
    private static let window: CFTimeInterval = 5
    private static let echoInterval: CFTimeInterval = 1

    private var samples = 0
    private var windowStart: CFTimeInterval?
    private var lastSample: CFTimeInterval = -.infinity
    private var lastEcho: CFTimeInterval = -.infinity
    private var nextEchoID = 0
    private var echoesOut: [Int: CFTimeInterval] = [:]
    private var roundTrips: [CFTimeInterval] = []
    private var macDelay = 0
    private var late = 0

    mutating func noteSamples(_ count: Int, at time: CFTimeInterval) {
        if time - lastSample > Self.window { reset(at: time) }
        samples += count
        lastSample = time
    }

    /// An echo id to send, when the stream has been in use since the last.
    mutating func echoDue(at time: CFTimeInterval) -> Int? {
        guard time - lastSample < Self.echoInterval, time - lastEcho >= Self.echoInterval else { return nil }
        lastEcho = time
        nextEchoID += 1
        echoesOut[nextEchoID] = time
        return nextEchoID
    }

    mutating func noteEcho(_ id: Int, macDelay: Int, late: Int, at time: CFTimeInterval) {
        guard let sent = echoesOut.removeValue(forKey: id) else { return }
        roundTrips.append(time - sent)
        self.macDelay = macDelay
        self.late = late
        guard let start = windowStart, time - start >= Self.window else { return }
        let sorted = roundTrips.sorted()
        func ms(_ q: Double) -> Int { Int((sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] * 1000).rounded()) }
        let rate = Double(samples) / (time - start)
        appControllerLog("🖱️ Trackpad stream: \(Int(rate.rounded())) samples/s · round trip median \(ms(0.5)) ms, max \(ms(1)) ms · Mac buffer \(macDelay) ms · \(late) late so far")
        reset(at: time)
    }

    private mutating func reset(at time: CFTimeInterval) {
        samples = 0
        roundTrips.removeAll()
        windowStart = time
    }
}
