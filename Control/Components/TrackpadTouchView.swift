import UIKit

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
    /// Weak: they are ancestors, and hold this view.
    private let pagers = NSHashTable<UIScrollView>.weakObjects()
    private var lastMoveFed: TimeInterval = 0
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
        // Display links pause in the background, so a coast left running
        // would arrive as one jump on return.
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneDidEnterBackground(_:)),
            name: UIScene.didEnterBackgroundNotification, object: nil
        )
    }

    @objc private func sceneDidEnterBackground(_ notification: Notification) {
        guard notification.object as? UIScene === window?.windowScene else { return }
        cancelGesture()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        elsewhere.view?.removeGestureRecognizer(elsewhere)
        pagers.removeAllObjects()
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
                pagers.add(scrollView)
            }
            ancestor = view.superview
        }
    }

    /// A finger waiting off the surface that the pager is already moving
    /// with is swiping pages, not starting a scroll.
    private var pagerIsSwiping: Bool {
        pagers.allObjects.contains { [.began, .changed].contains($0.panGestureRecognizer.state) }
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
        feed(event)
    }

    fileprivate func ended(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wereActive = !activeTouches.isDisjoint(with: touches)
        admission.ended(touches)
        if wereActive { feed(event) }
    }

    fileprivate func cancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard admission.cancelled(touches) else { return }
        guard !activeTouches.isEmpty else { return cancelGesture() }
        gestures.ruleOutTap()
        feed(event)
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
        if ops.contains(.press) {
            dragFeedback.impactOccurred()
        } else if ops.contains(where: \.isClick) {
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

private extension PointerOp {
    var isClick: Bool {
        if case .click = self { return true }
        return false
    }
}
