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
    @State private var stream = StreamingPointer()
    @State private var isTouching = false
    /// As the Mac's own trackpad is set, asked each time the page shows.
    @State private var threeFingerDrags = false
    @ObservedObject private var preferences = UserPreferences.shared

    private static let cornerRadius: CGFloat = 30

    var body: some View {
        sized
            // Up before the first touch, so it isn't spent starting the
            // Mac's process; gone when the page is, so nothing runs there.
            .onAppear { if isVisible { becameVisible() } }
            .onChange(of: isVisible) { _, visible in
                if visible { becameVisible() } else { stream.close() }
            }
            // A new connection has new interpreters, and the stream may work
            // where the last one's didn't.
            .onChange(of: controller.connectionGeneration) {
                pointer.connectionChanged()
                if isVisible { becameVisible() }
            }
            .onDisappear { stream.close() }
    }

    @ViewBuilder
    private var sized: some View {
        if isCompact {
            GeometryReader { proxy in
                let size = Self.compactSize(in: proxy.size)
                surface(sideBand: Self.sideBand(for: size, in: proxy.size))
                    .frame(width: size.width, height: size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        } else {
            GeometryReader { proxy in
                let size = Self.stackedSize(in: proxy.size, scale: sizeScale)
                surface(sideBand: Self.sideBand(for: size, in: proxy.size))
                    .frame(width: size.width, height: size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            // As the key pad: no taller than its full size, so portrait can
            // centre a surface of real height; shorter when that is all the
            // page has.
            .frame(idealHeight: fullStackedHeight, maxHeight: fullStackedHeight)
        }
    }

    /// The second finger of a scroll often lands just off the surface, so
    /// touches are taken from this far beside it too (see
    /// `TrackpadTouchAdmission`). Short of the screen's edge, where the hand
    /// holding the phone rests.
    private static let maxSideBand: CGFloat = 44

    private static func sideBand(for surface: CGSize, in available: CGSize) -> CGFloat {
        min(maxSideBand, max(0, (available.width - surface.width) / 2))
    }

    private func surface(sideBand: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            .fill(.tint.opacity(isTouching ? 0.20 : 0.15))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(.tint.opacity(0.05), lineWidth: 1)
            }
            .overlay {
                TrackpadSurface(
                    isEnabled: isVisible,
                    glowTint: UIColor(preferences.tintColorValue),
                    sideBand: sideBand,
                    cornerRadius: Self.cornerRadius,
                    threeFingerDrags: threeFingerDrags,
                    onOps: send,
                    onTouchingChanged: { isTouching = $0 }
                )
                .padding(.horizontal, -sideBand)
            }
            .animation(.easeOut(duration: 0.12), value: isTouching)
            .accessibilityElement()
            .accessibilityLabel("Trackpad")
            .accessibilityHint("Moves the pointer on your Mac. Drag to move, tap to click.")
            // VoiceOver passes touches straight through, so the surface works
            // as it does without it; the actions cover clicking without looking.
            .accessibilityAddTraits(.allowsDirectInteraction)
            .accessibilityAction(named: "Click") { send([.click(.left, count: 1)], at: CACurrentMediaTime()) }
            .accessibilityAction(named: "Double Click") { send([.click(.left, count: 2)], at: CACurrentMediaTime()) }
            .accessibilityAction(named: "Right Click") { send([.click(.right, count: 1)], at: CACurrentMediaTime()) }
    }

    private func becameVisible() {
        stream.prepare(via: openStream)
        controller.submitPointerScript(PointerScript.settingsCommand) { result in
            guard case .success(let output) = result else { return }
            threeFingerDrags = output.trimmingCharacters(in: .whitespacesAndNewlines) == PointerScript.threeFingerDragOutput
        }
    }

    /// Streamed where the transport can hold the Mac's replay process open
    /// (Fast); otherwise, or if it won't start, as commands (`RemotePointer`).
    private func send(_ ops: [PointerOp], at time: CFTimeInterval) {
        let controller = controller
        if !stream.send(ops, at: time, via: openStream) {
            pointer.send(ops, keepsState: controller.keepsJavaScriptState) { script, done in
                controller.submitPointerScript(script, completion: done)
            }
        }
    }

    private var openStream: StreamingPointer.Open {
        let controller = controller
        return { command, onLine, onClose in
            controller.openPointerStream(command: command, onLine: onLine, onClose: onClose)
        }
    }

    private var fullStackedHeight: CGFloat {
        Self.stackedSize(in: CGSize(width: CGFloat.infinity, height: .infinity), scale: sizeScale).height
    }

    /// The key pad's standard portrait footprint: 3 × 4 caps, 16pt apart, of
    /// 84pt each or as much of that as the space holds, down to 44pt.
    static func stackedSize(in available: CGSize, scale: CGFloat) -> CGSize {
        let spacing: CGFloat = 16
        let heightDriven = (available.height - 3 * spacing) / 4
        let widthDriven = (available.width - 2 * spacing) / 3
        let cap = min(max(44, min(heightDriven, widthDriven)), 84 * scale)
        return CGSize(width: 3 * cap + 2 * spacing, height: 4 * cap + 3 * spacing)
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
    let glowTint: UIColor
    let sideBand: CGFloat
    let cornerRadius: CGFloat
    let threeFingerDrags: Bool
    let onOps: ([PointerOp], CFTimeInterval) -> Void
    let onTouchingChanged: (Bool) -> Void

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.glowTint = glowTint
        view.sideBand = sideBand
        view.surfaceCornerRadius = cornerRadius
        view.threeFingerDrags = threeFingerDrags
        view.onOps = onOps
        view.onTouchingChanged = onTouchingChanged
        view.observesTouchesElsewhere = isEnabled
        return view
    }

    func updateUIView(_ view: TrackpadTouchView, context: Context) {
        if view.glowTint != glowTint { view.glowTint = glowTint }
        if view.sideBand != sideBand { view.sideBand = sideBand }
        if view.threeFingerDrags != threeFingerDrags { view.threeFingerDrags = threeFingerDrags }
        view.onOps = onOps
        view.onTouchingChanged = onTouchingChanged
        // Deferred: cancelling reports back into SwiftUI state, which can't
        // change mid-update.
        view.observesTouchesElsewhere = isEnabled
        if !isEnabled {
            DispatchQueue.main.async { view.cancelGesture() }
        }
    }

    static func dismantleUIView(_ view: TrackpadTouchView, coordinator: ()) {
        view.cancelGesture()
    }
}

/// Watches the touches that land anywhere but on the trackpad's own view,
/// from the window. It stays out of their way until the trackpad takes one
/// as a scroll's second finger; then it claims that finger, so the button or
/// page under it doesn't act on it too.
private final class ElsewhereTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var owner: TrackpadTouchView?
    private var tracked = Set<UITouch>()
    private var claimed = Set<UITouch>()

    init(owner: TrackpadTouchView) {
        self.owner = owner
        super.init(target: nil, action: nil)
        delegate = self
        // Only watching: nothing may wait on this to make up its mind.
        delaysTouchesEnded = false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.view !== owner
    }

    /// The pager or a button taking a finger mustn't stop this watching the rest.
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    /// The trackpad is acting on these. Any that are this recognizer's are
    /// taken from whatever they landed on.
    func claimIfTracking(_ touches: Set<UITouch>) {
        let mine = touches.intersection(tracked)
        guard !mine.isEmpty else { return }
        claimed.formUnion(mine)
        if state == .possible { state = .began }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        tracked.formUnion(touches)
        owner?.began(touches.map { ($0, .away) }, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        owner?.moved(touches, with: event)
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        owner?.ended(touches, with: event)
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        owner?.cancelled(touches, with: event)
        finish(touches, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        tracked.subtract(touches)
        claimed.subtract(touches)
        if state == .began || state == .changed {
            if claimed.isEmpty { state = cancelled ? .cancelled : .ended }
        } else if tracked.isEmpty, state == .possible {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        if !tracked.isEmpty { owner?.ended(tracked, with: nil) }
        tracked.removeAll()
        claimed.removeAll()
    }
}

final class TrackpadTouchView: UIView, UIGestureRecognizerDelegate {
    /// With the time they happened, on the touch clock (`CACurrentMediaTime`).
    var onOps: ([PointerOp], CFTimeInterval) -> Void = { _, _ in }
    var onTouchingChanged: (Bool) -> Void = { _ in }
    /// The theme color, which `Color.accentColor` doesn't follow in UIKit.
    var glowTint: UIColor = .tintColor {
        didSet { prepareGlow() }
    }

    /// How far the view reaches past the surface on each side.
    var sideBand: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }
    var surfaceCornerRadius: CGFloat = 0 {
        didSet { glowClip.cornerRadius = surfaceCornerRadius }
    }

    /// Off while the page isn't the one showing: its neighbours in the
    /// pager stay in the window.
    var observesTouchesElsewhere = true {
        didSet { elsewhere.isEnabled = observesTouchesElsewhere }
    }

    var threeFingerDrags = false {
        didSet { gestures.threeFingerDrags = threeFingerDrags }
    }

    private var gestures = TrackpadGestures()
    private var admission = TrackpadTouchAdmission<UITouch>()
    private var activeTouches: Set<UITouch> { admission.active }
    /// Touches on the rest of the screen: the second finger of a scroll can
    /// land well off the surface.
    private lazy var elsewhere = ElsewhereTouchRecognizer(owner: self)
    private var pagers: [UIScrollView] = []
    private var lastMoveFed: TimeInterval = 0
    private var trace: TouchTrace?
    /// The surface's own shape: the view is wider, and the glows aren't.
    private let glowClip: CALayer = {
        let layer = CALayer()
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        return layer
    }()
    private var glows: [ObjectIdentifier: JellyGlow] = [:]
    private var glowImage: CGImage?
    private var glowImageColor: UIColor?
    /// Lifted, still fading, and still settling as they fade.
    private var leavingGlows: [JellyGlow] = []
    private var glowLink: CADisplayLink?
    private var lastGlowStep: CFTimeInterval?
    private static let glowRadius: CGFloat = 500
    /// The tint's opacity from the center (0) out to the radius (1).
    private static let glowStops: [(location: Double, alpha: Double)] = [(0, 0.025), (0.45, 0.0025), (1, 0)]
    /// The surface's own fill change on touch, so both arrive together.
    private static let glowFadeIn: CFTimeInterval = 0.12
    /// Lingers after the finger lifts.
    private static let glowFadeOut: CFTimeInterval = 0.36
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
        recognizer.delegate = self
        return recognizer
    }()

    private var surfaceFrame: CGRect { bounds.insetBy(dx: sideBand, dy: 0) }

    private func isOnSurface(_ touch: UITouch) -> Bool {
        surfaceFrame.contains(touch.location(in: self))
    }

    /// A finger alone beside the surface isn't held back from the pager.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        admission.claims(onSurface: isOnSurface(touch))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowClip.frame = surfaceFrame
        CATransaction.commit()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        layer.addSublayer(glowClip)
        addGestureRecognizer(pagerBlocker)
        // The tint can differ between light and dark.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TrackpadTouchView, _) in
            view.prepareGlow()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        elsewhere.view?.removeGestureRecognizer(elsewhere)
        pagers = []
        guard let window else {
            cancelGesture()
            glowLink?.invalidate()
            glowLink = nil
            return
        }
        window.addGestureRecognizer(elsewhere)
        prepareGlow()
        var ancestor = superview
        while let view = ancestor {
            if let scrollView = view as? UIScrollView {
                scrollView.panGestureRecognizer.require(toFail: pagerBlocker)
                pagers.append(scrollView)
            }
            ancestor = view.superview
        }
    }

    /// A finger waiting off the surface that the pager is already moving
    /// with is swiping pages, not starting a scroll.
    private var pagerIsSwiping: Bool {
        pagers.contains { [.began, .changed].contains($0.panGestureRecognizer.state) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        began(touches.map { ($0, isOnSurface($0) ? .surface : .beside) }, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        moved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        ended(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelled(touches, with: event)
    }

    fileprivate func began(_ touches: [(touch: UITouch, place: TrackpadTouchAdmission<UITouch>.Place)], with event: UIEvent?) {
        let wasIdle = activeTouches.isEmpty
        admission.began(
            touches,
            at: event?.timestamp ?? CACurrentMediaTime(),
            adoptsWaiting: !pagerIsSwiping,
            most: gestures.isCommitted ? TrackpadTouchAdmission<UITouch>.pair : 4
        )
        guard !activeTouches.isEmpty else { return }
        note(event, landed: touches.count)
        elsewhere.claimIfTracking(activeTouches)
        if wasIdle {
            stopCoasting()
            clickFeedback.prepare()
        }
        feed(event)
        if !admission.extra.isEmpty { gestures.ruleOutTap() }
    }

    fileprivate func moved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !activeTouches.isDisjoint(with: touches) else { return }
        // One event reaches here twice when fingers on and off the view both
        // moved. A second reading would count as a moment of standing still.
        if let time = event?.timestamp {
            guard time != lastMoveFed else { return }
            lastMoveFed = time
        }
        note(event)
        feed(event)
    }

    fileprivate func ended(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wereActive = !activeTouches.isDisjoint(with: touches)
        admission.ended(touches)
        if wereActive { feed(event) }
        finishTrace()
    }

    fileprivate func cancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        trace?.cancels += 1
        defer { finishTrace() }
        guard admission.cancelled(touches) else { return }
        guard !activeTouches.isEmpty else { return cancelGesture() }
        gestures.ruleOutTap()
        feed(event)
    }

    /// For the debug log: whether the phone hands over the touches of three
    /// or more fingers as they happen, and what was made of them.
    private struct TouchTrace {
        let start: CFTimeInterval
        var landings: [Int] = []
        var most = 0
        var mostCounted = 0
        var updates = 0
        var lastUpdate: CFTimeInterval
        var longestGap: TimeInterval = 0
        var worstLag: TimeInterval = 0
        var pressedAfter: TimeInterval?
        var cancels = 0
        var did: Set<String> = []
    }

    private func note(_ event: UIEvent?, landed: Int = 0) {
        let now = CACurrentMediaTime()
        var trace = trace ?? TouchTrace(start: now, lastUpdate: now)
        if landed > 0 { trace.landings += Array(repeating: Int(((now - trace.start) * 1000).rounded()), count: landed) }
        trace.most = max(trace.most, admission.active.count + admission.extra.count)
        trace.mostCounted = max(trace.mostCounted, admission.active.count)
        trace.updates += 1
        trace.longestGap = max(trace.longestGap, now - trace.lastUpdate)
        trace.lastUpdate = now
        if let time = event?.timestamp { trace.worstLag = max(trace.worstLag, now - time) }
        self.trace = trace
    }

    private func finishTrace() {
        guard let trace, admission.active.isEmpty, admission.extra.isEmpty else { return }
        self.trace = nil
        guard trace.most >= 3 else { return }
        func ms(_ interval: TimeInterval) -> Int { Int((interval * 1000).rounded()) }
        let press = trace.pressedAfter.map { "pressed after \(ms($0)) ms" } ?? "no press"
        appControllerLog("🖱️ Trackpad: \(trace.most) fingers, \(trace.mostCounted) counted, landed at \(trace.landings) ms, \(press), did \(trace.did.sorted()), \(trace.updates) updates over \(ms(trace.lastUpdate - trace.start)) ms, longest gap \(ms(trace.longestGap)) ms, worst delivery lag \(ms(trace.worstLag)) ms, \(trace.cancels) cancelled, threeFingerDrags \(threeFingerDrags)")
    }

    /// Ends whatever is in progress without a click, letting go of a drag.
    func cancelGesture() {
        let wasTouching = gestures.isTouching
        admission.reset()
        stopCoasting()
        emit(gestures.cancel(), at: CACurrentMediaTime())
        updateGlows()
        if wasTouching { onTouchingChanged(false) }
    }

    private func feed(_ event: UIEvent?) {
        let wasTouching = gestures.isTouching
        let time = event?.timestamp ?? CACurrentMediaTime()
        // In one order for as long as the same fingers are down.
        let points = activeTouches
            .sorted { ObjectIdentifier($0) < ObjectIdentifier($1) }
            .map { $0.location(in: self) }
        emit(gestures.update(touches: points, at: time), at: time)
        if let followUp = gestures.takeTapFollowUp() {
            func ms(_ interval: TimeInterval) -> Int { Int((interval * 1000).rounded()) }
            appControllerLog("🖱️ Trackpad: touched \(ms(followUp.sinceTap)) ms after a tap, moved after \(ms(followUp.heldFor)) ms: \(followUp.dragged ? "drag" : "pointer")")
        }
        updateGlows()
        if gestures.isTouching != wasTouching { onTouchingChanged(gestures.isTouching) }
        if gestures.coastVelocity != nil { startCoasting() }
    }

    /// Layers, not SwiftUI, so following a finger costs no view updates. Each
    /// glow chases its finger on `glowLink`; this only moves the targets.
    private func updateGlows() {
        let live = Dictionary(uniqueKeysWithValues: activeTouches.map { (ObjectIdentifier($0), $0) })
        for (id, touch) in live {
            let location = touch.location(in: self).applying(CGAffineTransform(translationX: -sideBand, y: 0))
            if let glow = glows[id] {
                glow.target = location
            } else {
                glows[id] = addGlow(at: location)
            }
        }
        for (id, glow) in glows where live[id] == nil {
            glows[id] = nil
            leavingGlows.append(glow)
            fade(glow.layer, in: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.glowFadeOut) { [weak self] in
                glow.layer.removeFromSuperlayer()
                self?.leavingGlows.removeAll { $0 === glow }
            }
        }
        if !glows.isEmpty || !leavingGlows.isEmpty { startGlowLink() }
    }

    private func addGlow(at location: CGPoint) -> JellyGlow {
        let layer = CALayer()
        // Until it's drawn, an empty layer: the glow appears when it is.
        layer.contents = glowImage
        layer.contentsScale = 1
        // Linear filtering would average the dither away.
        layer.magnificationFilter = .nearest
        layer.compositingFilter = "plusL"
        layer.bounds = CGRect(x: 0, y: 0, width: Self.glowRadius * 2, height: Self.glowRadius * 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = location
        glowClip.addSublayer(layer)
        CATransaction.commit()
        fade(layer, in: true)
        return JellyGlow(layer: layer, at: location)
    }

    private var glowColor: UIColor {
        glowTint.resolvedColor(with: traitCollection)
    }

    /// Draws the glow for the current color, if it isn't already. The old
    /// color's glow stays meanwhile.
    private func prepareGlow() {
        let color = glowColor
        guard color != glowImageColor else { return }
        glowImageColor = color
        GlowImage.image(color: color, radius: Self.glowRadius, stops: Self.glowStops) { [weak self] image in
            guard let self, self.glowImageColor == color else { return }
            self.glowImage = image
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for glow in Array(self.glows.values) + self.leavingGlows { glow.layer.contents = image }
            CATransaction.commit()
        }
    }

    private func fade(_ glow: CALayer, in fadingIn: Bool) {
        let animation = CABasicAnimation(keyPath: "opacity")
        // A finger lifted mid fade-in fades out from where it got to.
        animation.fromValue = fadingIn ? 0 : glow.presentation()?.opacity ?? 1
        animation.toValue = fadingIn ? 1 : 0
        animation.duration = fadingIn ? Self.glowFadeIn : Self.glowFadeOut
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        glow.opacity = fadingIn ? 1 : 0
        glow.add(animation, forKey: "fade")
    }

    private func startGlowLink() {
        guard glowLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(glowStep(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        glowLink = link
        lastGlowStep = nil
    }

    @objc private func glowStep(_ link: CADisplayLink) {
        let all = Array(glows.values) + leavingGlows
        guard !all.isEmpty else {
            link.invalidate()
            glowLink = nil
            return
        }
        // Where this frame will be shown, so the glow keeps up with the finger.
        let dt = lastGlowStep.map { link.targetTimestamp - $0 } ?? link.targetTimestamp - link.timestamp
        lastGlowStep = link.targetTimestamp
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for glow in all { glow.step(by: dt) }
        CATransaction.commit()
    }

    private func emit(_ ops: [PointerOp], at time: CFTimeInterval) {
        guard !ops.isEmpty else { return }
        if var trace {
            if ops.contains(.press), trace.pressedAfter == nil { trace.pressedAfter = CACurrentMediaTime() - trace.start }
            for op in ops {
                switch op {
                case .move: trace.did.insert(gestures.isDragging ? "drag" : "move")
                case .scroll: trace.did.insert("scroll")
                case .magnify: trace.did.insert("zoom")
                case .rotate: trace.did.insert("rotate")
                case .missionControl: trace.did.insert("mission control")
                case .click, .press, .release: break
                }
            }
            self.trace = trace
        }
        if ops.contains(.press) {
            dragFeedback.impactOccurred()
        } else if ops.contains(where: \.isClick) || ops.contains(.missionControl) {
            clickFeedback.impactOccurred()
        }
        onOps(ops, time)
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
        emit(gestures.coast(at: link.timestamp), at: link.timestamp)
        if gestures.coastVelocity == nil { stopCoasting() }
    }
}

/// The glow's falloff, drawn here rather than by `CAGradientLayer` so it can
/// be dithered. A 10% tint fading out over hundreds of points spans only a
/// couple dozen 8-bit steps, which show as rings; noise of about a step,
/// added before rounding, turns them into grain too fine to see. Drawn at
/// one pixel per point, the size of the dither's grain, and kept per color.
@MainActor
enum GlowImage {
    typealias Stops = [(location: Double, alpha: Double)]

    private static var cache: [String: CGImage] = [:]
    private static var waiting: [String: [(CGImage?) -> Void]] = [:]

    /// Drawn off the main thread: a debug build takes a good fraction of a
    /// second, and touches can't wait for it. `ready` runs on the main
    /// thread, at once if it's drawn already.
    static func image(color: UIColor, radius: CGFloat, stops: Stops, ready: @escaping (CGImage?) -> Void) {
        let (key, rgb, size) = describe(color, radius, stops)
        if let image = cache[key] { return ready(image) }
        let first = waiting[key] == nil
        waiting[key, default: []].append(ready)
        guard first else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let image = render(rgb: rgb, size: size, stops: stops)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    cache[key] = image
                    waiting.removeValue(forKey: key)?.forEach { $0(image) }
                }
            }
        }
    }

    private static func describe(
        _ color: UIColor, _ radius: CGFloat, _ stops: Stops
    ) -> (key: String, rgb: [Double], size: Int) {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let components = color.cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let rgb = components.prefix(3).map { min(max(Double($0), 0), 1) }
        let size = Int((radius * 2).rounded(.up))
        let key = "\(rgb) \(size) \(stops.map { "\($0.location):\($0.alpha)" })"
        return (key, rgb, size)
    }

    nonisolated private static func render(rgb: [Double], size: Int, stops: Stops) -> CGImage? {
        guard size > 0, stops.count >= 2 else { return nil }
        let half = Double(size) / 2
        // The falloff by distance, in quarter pixels, so the loop below only
        // looks it up: it runs a million times, unoptimized in debug builds.
        let steps = Int(half * 4) + 1
        let profile = (0..<steps).map { step -> Double in
            let r = Double(step) / Double(steps - 1)
            for (low, high) in zip(stops, stops.dropFirst()) where r <= high.location {
                let t = (r - low.location) / max(high.location - low.location, .ulpOfOne)
                return (low.alpha + (high.alpha - low.alpha) * t) * 255
            }
            return stops.last!.alpha * 255
        }
        let (red, green, blue) = (rgb[0], rgb[1], rgb[2])
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        // xorshift: fast, and any noise will do.
        var seed: UInt32 = 0x9E37_79B9
        pixels.withUnsafeMutableBufferPointer { buffer in
            let out = buffer.baseAddress!
            profile.withUnsafeBufferPointer { profile in
                for y in 0..<size {
                    let dy = Double(y) + 0.5 - half
                    let reach = (half * half - dy * dy)
                    guard reach > 0 else { continue }
                    // Only the pixels inside the circle.
                    let span = reach.squareRoot()
                    let first = max(0, Int(half - span))
                    let last = min(size - 1, Int(half + span))
                    for x in first...last {
                        let dx = Double(x) + 0.5 - half
                        let index = Int((dx * dx + dy * dy).squareRoot() * 4)
                        guard index < steps else { continue }
                        let a = profile[index]
                        // Triangular noise of ±1 step, the same in every
                        // channel so the color stays put and premultiplied.
                        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                        let u1 = Double(seed & 0xFFFF)
                        let u2 = Double(seed >> 16)
                        let noise = (u1 + u2) / 65535 - 1 + 0.5
                        let i = (y * size + x) * 4
                        out[i] = byte(red * a + noise)
                        out[i + 1] = byte(green * a + noise)
                        out[i + 2] = byte(blue * a + noise)
                        out[i + 3] = byte(a + noise)
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Rounded down, with the half already added: the value plus noise,
    /// clamped to a byte.
    @inline(__always)
    nonisolated private static func byte(_ value: Double) -> UInt8 {
        value <= 0 ? 0 : value >= 255 ? 255 : UInt8(value)
    }
}

/// A glow that follows its finger on a spring, so it trails a little behind
/// a fast swipe, and stretches along its motion on a second, looser spring,
/// so it squashes and wobbles back to round when the finger stops.
private final class JellyGlow {
    let layer: CALayer
    var target: CGPoint
    private var position: CGPoint
    private var velocity = CGVector.zero
    /// How far it's stretched, as a traceless symmetric tensor: (a, b) is a
    /// stretch of length √(a²+b²) along the angle atan2(b, a) / 2. Springing
    /// the components lets it overshoot through round into a squash.
    private var deformation = CGVector.zero
    private var deformationVelocity = CGVector.zero

    /// Stiff and nearly critical: close behind the finger, barely overshooting.
    private static let follow = (frequency: 38.0, damping: 0.8)
    /// Loose and underdamped, for the wobble.
    private static let jelly = (frequency: 16.0, damping: 0.5)
    /// The most it stretches, on the log scale `deformation` is in.
    private static let maxStretch = 0.28
    /// The speed, in points per second, that gets most of the way there.
    private static let stretchSpeed = 2200.0

    init(layer: CALayer, at location: CGPoint) {
        self.layer = layer
        target = location
        position = location
    }

    func step(by elapsed: CFTimeInterval) {
        // Small steps keep the stiff spring stable through a dropped frame.
        var remaining = min(max(elapsed, 0), 1.0 / 20)
        while remaining > 0 {
            let dt = min(remaining, 1.0 / 240)
            remaining -= dt
            integrate(dt)
        }
        layer.position = position
        layer.setAffineTransform(transform)
    }

    private func integrate(_ dt: Double) {
        velocity = Self.spring(
            Self.follow, from: CGVector(dx: position.x, dy: position.y),
            to: CGVector(dx: target.x, dy: target.y), velocity: velocity, dt: dt
        )
        position.x += velocity.dx * dt
        position.y += velocity.dy * dt

        let speed = hypot(velocity.dx, velocity.dy)
        let stretch = Self.maxStretch * tanh(speed / Self.stretchSpeed)
        let angle = 2 * atan2(velocity.dy, velocity.dx)
        let goal = speed > 0 ? CGVector(dx: stretch * cos(angle), dy: stretch * sin(angle)) : .zero
        deformationVelocity = Self.spring(
            Self.jelly, from: deformation, to: goal, velocity: deformationVelocity, dt: dt
        )
        deformation.dx += deformationVelocity.dx * dt
        deformation.dy += deformationVelocity.dy * dt
    }

    /// Semi-implicit Euler: the new velocity, to move by.
    private static func spring(
        _ spring: (frequency: Double, damping: Double),
        from value: CGVector, to goal: CGVector, velocity: CGVector, dt: Double
    ) -> CGVector {
        let k = spring.frequency * spring.frequency
        let c = 2 * spring.damping * spring.frequency
        return CGVector(
            dx: velocity.dx + (k * (goal.dx - value.dx) - c * velocity.dx) * dt,
            dy: velocity.dy + (k * (goal.dy - value.dy) - c * velocity.dy) * dt
        )
    }

    /// Stretched by e^s along the axis and e^-s across it, so its area holds.
    private var transform: CGAffineTransform {
        let s = hypot(deformation.dx, deformation.dy)
        guard s > 0.0001 else { return .identity }
        let axis = atan2(deformation.dy, deformation.dx) / 2
        let (c, n) = (cos(axis), sin(axis))
        let (along, across) = (exp(s), exp(-s))
        let shear = c * n * (along - across)
        return CGAffineTransform(
            a: c * c * along + n * n * across, b: shear,
            c: shear, d: n * n * along + c * c * across,
            tx: 0, ty: 0
        )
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

/// Streams pointer operations to the Mac's replay process (see
/// `PointerStreamScript`) as timestamped lines, never waiting on a reply: the
/// Mac paces them, so the phone only has to say what happened and when.
@MainActor
final class StreamingPointer {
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
        keepAlive = Timer.scheduledTimer(withTimeInterval: Self.keepAliveInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepAliveTick() }
        }
    }

    private func keepAliveTick() {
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

#Preview("Trackpad") {
    TrackpadControl(platform: TrackpadApp(), isCompact: false)
        .environmentObject(
            AppController(sshClient: SSHClient(), platformRegistry: PlatformRegistry())
        )
        .preferredColorScheme(.dark)
}
