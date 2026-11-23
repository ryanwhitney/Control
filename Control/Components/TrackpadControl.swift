import SwiftUI
import UIKit

/// The trackpad page's surface: one rounded rectangle in the key pad's
/// footprint, so the page keeps its shape when swiping between the two.
struct TrackpadControl: View {
    let platform: any AppPlatform
    /// Landscape: sized from the granted space, as the key pad is.
    let isCompact: Bool
    var sizeScale: CGFloat = 1
    /// False when paged away or under a sheet: a drag in progress lets go.
    var isVisible = true
    @EnvironmentObject var controller: AppController
    @State private var pointer = RemotePointer()
    @State private var isTouching = false
    @State private var readoutRefresh: Task<Void, Never>?

    private static let cornerRadius: CGFloat = 28

    var body: some View {
        if isCompact {
            GeometryReader { proxy in
                let size = Self.compactSize(in: proxy.size)
                surface
                    .frame(width: size.width, height: size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        } else {
            surface
                .frame(width: portraitSize.width, height: portraitSize.height)
        }
    }

    private var surface: some View {
        TrackpadSurface(isEnabled: isVisible, onOps: send, onTouchingChanged: { isTouching = $0 })
            .background {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .fill(.tint.opacity(isTouching ? 0.16 : 0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                            .strokeBorder(.tint.opacity(0.25), lineWidth: 1)
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: isTouching)
            .accessibilityElement()
            .accessibilityLabel("Trackpad")
            .accessibilityHint("Moves the pointer on your Mac. Drag to move, tap to click.")
            // VoiceOver passes touches straight through, so the surface works
            // as it does without it; the actions cover clicking without looking.
            .accessibilityAddTraits(.allowsDirectInteraction)
            .accessibilityAction(named: "Click") { send([.click(.left, count: 1)]) }
            .accessibilityAction(named: "Double Click") { send([.click(.left, count: 2)]) }
            .accessibilityAction(named: "Right Click") { send([.click(.right, count: 1)]) }
    }

    private func send(_ ops: [PointerOp]) {
        let controller = controller
        pointer.send(ops, keepsState: controller.keepsJavaScriptState) { script, done in
            controller.submitPointerScript(script, completion: done)
        }
        if ops.contains(where: \.isClick) { refreshReadoutSoon() }
    }

    /// A click can bring another app forward, and the readout names the
    /// frontmost one. Waits for the Mac to switch, and a run of clicks reads
    /// once, after the last.
    private func refreshReadoutSoon() {
        readoutRefresh?.cancel()
        let controller = controller
        let platform = platform
        readoutRefresh = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await controller.updateState(for: platform, force: true)
        }
    }

    /// The key pad's standard portrait footprint: 3 × 4 caps of 84pt, 16pt apart.
    private var portraitSize: CGSize {
        CGSize(width: 3 * 84 * sizeScale + 2 * 16, height: 4 * 84 * sizeScale + 3 * 16)
    }

    /// The key pad's landscape footprint: 4 × 3 caps, 14pt apart, each the
    /// largest the space holds within 44–100pt.
    private static func compactSize(in available: CGSize) -> CGSize {
        let spacing: CGFloat = 14
        let heightDriven = (available.height - 2 * spacing) / 3
        let widthDriven = (available.width - 3 * spacing) / 4
        let cap = min(max(44, min(heightDriven, widthDriven)), 100)
        return CGSize(width: 4 * cap + 3 * spacing, height: 3 * cap + 2 * spacing)
    }
}

/// Hosts the UIKit touch view: SwiftUI gestures can't follow several fingers
/// at once, nor keep the pager from taking a horizontal drag.
private struct TrackpadSurface: UIViewRepresentable {
    let isEnabled: Bool
    let onOps: ([PointerOp]) -> Void
    let onTouchingChanged: (Bool) -> Void

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.onOps = onOps
        view.onTouchingChanged = onTouchingChanged
        return view
    }

    func updateUIView(_ view: TrackpadTouchView, context: Context) {
        view.onOps = onOps
        view.onTouchingChanged = onTouchingChanged
        // Deferred: cancelling reports back into SwiftUI state, which can't
        // change mid-update.
        if !isEnabled {
            DispatchQueue.main.async { view.cancelGesture() }
        }
    }

    static func dismantleUIView(_ view: TrackpadTouchView, coordinator: ()) {
        view.cancelGesture()
    }
}

final class TrackpadTouchView: UIView {
    var onOps: ([PointerOp]) -> Void = { _ in }
    var onTouchingChanged: (Bool) -> Void = { _ in }

    private var gestures = TrackpadGestures()
    private var activeTouches = Set<UITouch>()
    private var coastLink: CADisplayLink?
    private let clickFeedback = UIImpactFeedbackGenerator(style: .light)
    private let dragFeedback = UIImpactFeedbackGenerator(style: .medium)

    /// Never acts on its own. Ancestor scroll views (the pager) wait for it to
    /// fail, which it only does for touches that never move, so a drag that
    /// starts on the surface stays on the surface.
    private lazy var pagerBlocker: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        recognizer.maximumNumberOfTouches = 5
        return recognizer
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        addGestureRecognizer(pagerBlocker)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            cancelGesture()
            return
        }
        var ancestor = superview
        while let view = ancestor {
            if let scrollView = view as? UIScrollView {
                scrollView.panGestureRecognizer.require(toFail: pagerBlocker)
            }
            ancestor = view.superview
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouches.isEmpty {
            stopCoasting()
            clickFeedback.prepare()
        }
        activeTouches.formUnion(touches)
        feed(event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        feed(event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        feed(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelGesture()
    }

    /// Ends whatever is in progress without a click, letting go of a drag.
    func cancelGesture() {
        let wasTouching = gestures.isTouching
        activeTouches.removeAll()
        stopCoasting()
        emit(gestures.cancel())
        if wasTouching { onTouchingChanged(false) }
    }

    private func feed(_ event: UIEvent?) {
        let wasTouching = gestures.isTouching
        let time = event?.timestamp ?? CACurrentMediaTime()
        let points = activeTouches.map { $0.location(in: self) }
        emit(gestures.update(touches: points, at: time))
        if gestures.isTouching != wasTouching { onTouchingChanged(gestures.isTouching) }
        if gestures.coastVelocity != nil { startCoasting() }
    }

    private func emit(_ ops: [PointerOp]) {
        guard !ops.isEmpty else { return }
        if ops.contains(.press) {
            dragFeedback.impactOccurred()
        } else if ops.contains(where: \.isClick) {
            clickFeedback.impactOccurred()
        }
        onOps(ops)
    }

    private func startCoasting() {
        guard coastLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(coastStep(_:)))
        link.add(to: .main, forMode: .common)
        coastLink = link
    }

    private func stopCoasting() {
        coastLink?.invalidate()
        coastLink = nil
    }

    @objc private func coastStep(_ link: CADisplayLink) {
        emit(gestures.coast(at: link.timestamp))
        if gestures.coastVelocity == nil { stopCoasting() }
    }
}

private extension PointerOp {
    var isClick: Bool {
        if case .click = self { return true }
        return false
    }
}

/// Sends pointer operations in order, at most once per display frame, with
/// several commands out at once where the transport runs them in order. Ops
/// made between sends merge into the next, so the pointer can't fall behind
/// the finger: a slow network lowers the update rate instead of queueing.
///
/// Sending on the frame clock, rather than when the previous reply lands,
/// gives the Mac a steady stream instead of one jump per round trip. Network
/// jitter still bunches arrivals; replaying on a clock of the Mac's own would
/// be the next step if that shows.
@MainActor
final class RemotePointer {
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
    private var scrollRemainder: (dx: Double, dy: Double) = (0, 0)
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
        pump()
    }

    /// Sends what's pending if the frame and the pipeline allow, and keeps the
    /// frame clock running only while there's something left to send.
    func pump() {
        guard !pending.isEmpty, let run else {
            setTicking(false)
            return
        }
        guard inFlight < depth, now() - lastSendTime >= Self.minSendInterval else {
            setTicking(true)
            return
        }

        var batch = Array(pending.prefix(Self.maxOpsPerSend))
        pending.removeFirst(batch.count)
        if resyncButton {
            batch.insert(held ? .press : .release, at: 0)
            resyncButton = false
        }
        guard let line = PointerScript.line(for: batch, held: &held, scrollRemainder: &scrollRemainder) else {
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
            self?.complete(result, batch: batch, sentAt: sentAt)
        }
        setTicking(!pending.isEmpty)
    }

    private func complete(_ result: Result<String, Error>, batch: [PointerOp], sentAt: CFTimeInterval) {
        inFlight -= 1
        switch result {
        case .success(let output):
            stats.noteReply(after: now() - sentAt, at: now())
            if output.trimmingCharacters(in: .whitespacesAndNewlines) != PointerScript.successOutput {
                // Usually a fresh interpreter without `TP`. Those ops are lost
                // (a fraction of a second of movement); the next command
                // carries the setup.
                needsSetup = true
            }
        case .failure:
            // The connection dropping, usually. Moves and clicks made since
            // are stale, and replaying them later would fling the pointer or
            // click somewhere unexpected, so they go. Button changes stay: a
            // lost release would leave the Mac's button held.
            needsSetup = true
            if batch.contains(where: \.isButtonChange) { resyncButton = true }
            pending.removeAll { !$0.isButtonChange }
        }
        pump()
    }

    private func enqueue(_ op: PointerOp) {
        switch (pending.last, op) {
        case (.move(let ax, let ay)?, .move(let bx, let by)):
            pending[pending.count - 1] = .move(dx: ax + bx, dy: ay + by)
        case (.scroll(let ax, let ay)?, .scroll(let bx, let by)):
            pending[pending.count - 1] = .scroll(dx: ax + bx, dy: ay + by)
        default:
            pending.append(op)
        }
    }

    private func setTicking(_ on: Bool) {
        guard ticks else { return }
        on ? ticker.start() : ticker.stop()
    }
}

private extension PointerOp {
    var isButtonChange: Bool { self == .press || self == .release }
}

/// A display link that calls back on every frame while started.
private final class FrameTicker: NSObject {
    private var link: CADisplayLink?
    private let onFrame: () -> Void

    init(onFrame: @escaping () -> Void) {
        self.onFrame = onFrame
    }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame() { onFrame() }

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

#Preview("Trackpad") {
    TrackpadControl(platform: TrackpadApp(), isCompact: false)
        .environmentObject(
            AppController(sshClient: SSHClient(), platformRegistry: PlatformRegistry())
        )
        .preferredColorScheme(.dark)
}
