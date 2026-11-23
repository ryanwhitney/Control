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
        pointer.send(ops, keepsState: controller.keepsJavaScriptState) { script in
            await controller.runPointerScript(script)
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

/// Sends pointer operations in order with one command in flight. Whatever
/// arrives meanwhile is merged into the next send, so the pointer never falls
/// behind the finger: its update rate settles at the connection's round trip
/// instead of a queue building up (and overflowing the channel's bounded one).
@MainActor
final class RemotePointer {
    typealias Run = (String) async -> Result<String, Error>

    /// Bounds one command's line; merging keeps a burst far below it anyway.
    private static let maxOpsPerSend = 16

    private var pending: [PointerOp] = []
    private var isSending = false
    /// The interpreter needs `TP` defined: at first use, and again whenever a
    /// reply suggests a reconnect or rebuild replaced the interpreter.
    private var needsSetup = true
    /// The button state the script has been told, in send order.
    private var held = false
    private var scrollRemainder: (dx: Double, dy: Double) = (0, 0)

    func send(_ ops: [PointerOp], keepsState: Bool, via run: @escaping Run) {
        for op in ops { enqueue(op) }
        guard !isSending, !pending.isEmpty else { return }
        isSending = true
        Task {
            while !pending.isEmpty {
                let batch = Array(pending.prefix(Self.maxOpsPerSend))
                pending.removeFirst(batch.count)
                guard await deliver(batch, keepsState: keepsState, via: run) else {
                    recover(from: batch)
                    break
                }
            }
            isSending = false
        }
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

    /// The transport failed (the connection dropping, usually). Moves made
    /// since are stale, and replaying them later would fling the pointer, so
    /// they go. A button change doesn't: a lost release would leave the Mac's
    /// button held, so the last one rides with the next command. The loop
    /// stops rather than retrying, so a dead connection can't spin it.
    private func recover(from batch: [PointerOp]) {
        needsSetup = true
        let lastButtonChange = (batch + pending).last { $0 == .press || $0 == .release }
        pending = lastButtonChange.map { [$0] } ?? []
    }

    /// False only when the transport failed; a script error counts as
    /// delivered, since retrying it would fail the same way.
    private func deliver(_ batch: [PointerOp], keepsState: Bool, via run: Run) async -> Bool {
        let heldBefore = held
        let remainderBefore = scrollRemainder
        guard let line = PointerScript.line(for: batch, held: &held, scrollRemainder: &scrollRemainder) else { return true }

        let includeSetup = needsSetup || !keepsState
        let result = await run(PointerScript.command(line, includingSetup: includeSetup, keepsState: keepsState))
        guard case .success(let output) = result else { return false }
        if output.trimmingCharacters(in: .whitespacesAndNewlines) == PointerScript.successOutput {
            needsSetup = false
            return true
        }
        needsSetup = true
        // A missing `TP` fails on the first call, before anything posts, so
        // the batch can go again with the setup in front.
        guard !includeSetup, output.contains("Can't find variable") else { return true }
        held = heldBefore
        scrollRemainder = remainderBefore
        let retry = PointerScript.line(for: batch, held: &held, scrollRemainder: &scrollRemainder) ?? line
        let retried = await run(PointerScript.command(retry, includingSetup: true, keepsState: keepsState))
        guard case .success(let retriedOutput) = retried else { return false }
        if retriedOutput.trimmingCharacters(in: .whitespacesAndNewlines) == PointerScript.successOutput {
            needsSetup = false
        }
        return true
    }
}

#Preview("Trackpad") {
    TrackpadControl(platform: TrackpadApp(), isCompact: false)
        .environmentObject(
            AppController(sshClient: SSHClient(), platformRegistry: PlatformRegistry())
        )
        .preferredColorScheme(.dark)
}
