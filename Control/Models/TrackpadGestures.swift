import CoreGraphics
import Foundation

/// Turns touches on the trackpad surface into pointer operations. Fed every
/// touch change with the positions of the fingers still down; pure, so the
/// gestures are testable without UIKit.
///
/// The gestures follow a Mac trackpad with tap to click:
///  * one finger moves the pointer, faster movement travelling further;
///  * a tap clicks, and taps in quick succession double- and triple-click;
///  * tap, then touch again, hold a moment and move, drags (the button lifts
///    with the finger);
///  * a two-finger tap right-clicks;
///  * two fingers scroll, content following them, and coast after a flick;
///  * two fingers moving apart or together zoom, and turning about each
///    other rotate;
///  * three fingers drag, where the Mac's own trackpad is set to;
///  * otherwise three fingers, or four, swiped up open Mission Control.
struct TrackpadGestures {
    struct Tuning {
        /// Movement under this, early in a touch, is still a tap.
        var tapSlop: CGFloat = 8
        /// Once a touch has lasted too long to be a tap, this little movement
        /// points: slow, deliberate nudges shouldn't have to break the tap
        /// slop first. Not sooner, or a tap's own roll on the glass would
        /// count as a nudge and the click would be lost.
        var restingSlop: CGFloat = 2
        var tapMaxDuration: TimeInterval = 0.3
        /// Between one tap's end and the next's, for a double click.
        var multiClickInterval: TimeInterval = 0.4
        var multiClickDistance: CGFloat = 40
        /// After a tap, a touch starting this soon, in about the same place,
        /// can drag: the second half of a double tap. A finger coming back
        /// to move the pointer takes longer.
        var dragWindow: TimeInterval = 0.2
        var dragDistance: CGFloat = 25
        /// It has to rest this long where it landed first. A finger that
        /// lands already moving is going somewhere else after a click, not
        /// picking something up.
        var dragHold: TimeInterval = 0.12
        /// Movement that counts as resting. Less than the tap slop, or a
        /// finger setting off slowly would pass for one that waited.
        var dragHoldSlop: CGFloat = 4
        var minimumPointerGain = 1.1
        var maximumPointerGain = 4.0
        /// Gain added per point-per-second of finger speed.
        var pointerAcceleration = 0.0022
        /// How long a change of finger speed takes to reach the gain. In
        /// seconds, not samples, so 60 and 120 Hz touches feel alike and a
        /// swipe's gain doesn't outlast a pause.
        var pointerSpeedSmoothing: TimeInterval = 0.033
        var scrollGain = 1.4
        var maximumScrollGain = 3.0
        /// Finger speed (points per second) past which scrolling speeds up;
        /// below it, content keeps an even pace with the fingers.
        var scrollAccelerationSpeed = 600.0
        /// Gain added per point-per-second beyond that.
        var scrollAcceleration = 0.001
        /// The stretch of movement a scroll's speed is measured over.
        var velocityWindow: TimeInterval = 0.06
        /// Below this release speed (points per second), a scroll just stops.
        var minimumCoastSpeed = 120.0
        /// A release this long after the last movement is a stop, not a flick.
        var coastStaleness: TimeInterval = 0.05
        /// Two fingers rarely leave the glass in the same instant. Lifting
        /// this far apart still ends the scroll as one flick.
        var liftStagger: TimeInterval = 0.1
        /// A tap on content coasting faster than this (Mac pixels per second)
        /// stops it and doesn't click: what it would hit is still moving.
        var coastCatchSpeed = 150.0
        /// How much further each finger of two must go apart, together or
        /// around than the pair travels as one, to zoom or rotate instead
        /// of scroll. A scroll's fingers never keep perfect step, and a
        /// scroll is what two fingers usually mean.
        var pinchOverScroll = 0.75
        var rotateOverScroll = 1.5
        /// Closer than this, the finger pads touch and their spacing means
        /// nothing.
        var minimumPinchSpacing: CGFloat = 20
        /// Three or four fingers wait this long after the last one lands
        /// before meaning anything, so a fourth isn't taken for a late start.
        var multiFingerSettle: TimeInterval = 0.05
        /// How far up three or four fingers go to open Mission Control.
        var swipeDistance: CGFloat = 50
    }

    private enum Mode {
        case undecided
        case pointing
        case scrolling
        /// One finger of a scroll has lifted. The one still down mustn't jump
        /// the pointer, and the scroll resumes if the other comes back.
        case scrollEnding
        case pinching
        case rotating
        /// Three or four fingers, not dragging: waiting to see where they go.
        case swiping
        /// Fingers left over from a gesture that's done: they mustn't jump
        /// the pointer.
        case ignoring
    }

    var tuning = Tuning()
    /// Whether three fingers drag, as the Mac's own trackpad is set.
    var threeFingerDrags = false

    /// How a touch soon after a tap was read, with the two times the drag is
    /// decided on. For the debug log: these are the numbers to tune it by.
    struct TapFollowUp: Equatable {
        var sinceTap: TimeInterval
        var heldFor: TimeInterval
        var dragged: Bool
    }

    private(set) var isDragging = false
    private(set) var tapFollowUp: TapFollowUp?
    /// Speed and direction a scroll is coasting at, in Mac pixels per second.
    private(set) var coastVelocity: CGVector?

    private var touchCount = 0
    private var maxTouches = 0
    private var mode = Mode.undecided
    private var startTime: TimeInterval = 0
    private var startCentroid = CGPoint.zero
    private var startPoints: [CGPoint] = []
    private var lastCentroid = CGPoint.zero
    private var lastMoveTime: TimeInterval = 0
    private var lastCountChange: TimeInterval = 0
    private var travel: CGFloat = 0
    private var smoothedSpeed = 0.0
    /// The latest movement, back to `velocityWindow` ago.
    private var recentMoves: [(time: TimeInterval, elapsed: TimeInterval, delta: CGVector)] = []
    private var dragArmed = false
    private var sinceTap: TimeInterval?
    /// False when lifting won't be a tap: a second finger joined a moving
    /// one, the touch caught a coasting scroll, the system took a finger, or
    /// more came down than a tap uses.
    private var canTap = true
    /// A second finger joined a pointing one. If it leaves again without
    /// scrolling, the first goes back to pointing.
    private var resumesPointing = false
    private var scrollLiftTime: TimeInterval = 0
    /// The scroll's speed as its first finger lifted. The other often slows
    /// or stops on its way off, which says nothing about the flick.
    private var scrollLiftVelocity = CGVector.zero
    private var lastSpacing: CGFloat = 0
    private var lastAngle: CGFloat = 0

    private var lastTapTime: TimeInterval?
    private var lastTapLocation = CGPoint.zero
    private var clickCount = 0
    private var glide = ScrollGlide(velocity: .zero)
    private var coastStartTime: TimeInterval = 0
    /// How far the coast has been sent of the way the glide goes.
    private var coasted = CGVector.zero
    /// The Mac has been told the coast began, so it has to be told it ended.
    private var coastHasBegun = false

    var isTouching: Bool { touchCount > 0 }

    /// The fingers down have settled what they're doing, so another landing
    /// now isn't part of it.
    var isCommitted: Bool {
        guard touchCount > 0 else { return false }
        if isDragging { return true }
        switch mode {
        case .scrolling, .scrollEnding, .pinching, .rotating, .swiping: return true
        case .undecided, .pointing, .ignoring: return false
        }
    }

    /// `touches` in the same order for as long as the same fingers are down:
    /// telling a pinch from a scroll takes knowing which finger went where.
    mutating func update(touches: [CGPoint], at time: TimeInterval) -> [PointerOp] {
        let count = touches.count
        guard count > 0 else {
            guard touchCount > 0 else { return [] }
            touchCount = 0
            return end(at: time)
        }
        let centroid = Self.centroid(of: touches)

        if touchCount == 0 {
            return begin(touches, at: centroid, time: time)
        }

        if count != touchCount {
            // The centroid jumps when a finger lands or lifts; restart from it,
            // or the jump would read as movement.
            let landed = count > touchCount
            touchCount = count
            maxTouches = max(maxTouches, count)
            lastCentroid = centroid
            lastCountChange = time
            if landed {
                recentMoves = []
                lastMoveTime = time
            }
            switch mode {
            case .undecided:
                if count == 1, resumesPointing {
                    mode = .pointing
                } else {
                    startCentroid = centroid
                    startPoints = touches
                    travel = 0
                }
            case .scrolling:
                if count == 1 {
                    mode = .scrollEnding
                    scrollLiftTime = time
                    scrollLiftVelocity = releaseVelocity(at: time)
                }
            case .scrollEnding:
                if count >= 2 { mode = .scrolling }
            case .pinching:
                mode = .ignoring
                return [.magnify(0, phase: .ended)]
            case .rotating:
                mode = .ignoring
                return [.rotate(0, phase: .ended)]
            case .swiping:
                mode = .ignoring
            case .pointing, .ignoring:
                // Fingers seldom land together, and the first is often
                // already moving. More fingers decide again, from here, so
                // they can scroll.
                if count >= 2, !isDragging {
                    resumesPointing = mode == .pointing
                    mode = .undecided
                    canTap = false
                    startTime = time
                    startCentroid = centroid
                    startPoints = touches
                    travel = 0
                }
            }
            return []
        }

        return move(touches, to: centroid, at: time)
    }

    /// The system took the touches (a call, a sheet). Lets go of a held
    /// button and ends whatever the Mac was in the middle of, and nothing in
    /// progress becomes a click.
    mutating func cancel() -> [PointerOp] {
        var ops: [PointerOp] = isDragging ? [.release] : []
        var stopsCoast = coastVelocity != nil
        if touchCount > 0 {
            switch mode {
            case .scrolling, .scrollEnding:
                ops.append(.scroll(dx: 0, dy: 0, phase: .ended))
                stopsCoast = true
            case .pinching: ops.append(.magnify(0, phase: .ended))
            case .rotating: ops.append(.rotate(0, phase: .ended))
            case .undecided, .pointing, .swiping, .ignoring: break
            }
        }
        if stopsCoast { ops.append(.scroll(dx: 0, dy: 0, phase: .coastEnded)) }
        touchCount = 0
        isDragging = false
        dragArmed = false
        resumesPointing = false
        mode = .undecided
        lastTapTime = nil
        coastVelocity = nil
        coastHasBegun = false
        return ops
    }

    mutating func takeTapFollowUp() -> TapFollowUp? {
        defer { tapFollowUp = nil }
        return tapFollowUp
    }

    /// Lifting won't click: the system took a finger and left the rest, or
    /// more fingers are down than the gestures use.
    mutating func ruleOutTap() {
        canTap = false
    }

    /// The next stretch of a coasting scroll, if one is running.
    mutating func coast(at time: TimeInterval) -> [PointerOp] {
        guard coastVelocity != nil else { return [] }
        let elapsed = max(time - coastStartTime, 0)
        let reached = glide.travelled(after: elapsed)
        let step = CGVector(dx: reached.dx - coasted.dx, dy: reached.dy - coasted.dy)
        var ops: [PointerOp] = []
        if step != .zero {
            ops.append(.scroll(dx: step.dx, dy: step.dy, phase: coastHasBegun ? .coasting : .coastBegan))
            coasted = reached
            coastHasBegun = true
        }
        // Less than a pixel can show is left.
        let left = CGVector(dx: glide.distance.dx - reached.dx, dy: glide.distance.dy - reached.dy)
        if abs(left.dx) < 0.5, abs(left.dy) < 0.5 {
            coastVelocity = nil
            coastHasBegun = false
            ops.append(.scroll(dx: 0, dy: 0, phase: .coastEnded))
        } else {
            coastVelocity = glide.velocity(after: elapsed)
        }
        return ops
    }

    private mutating func begin(_ touches: [CGPoint], at centroid: CGPoint, time: TimeInterval) -> [PointerOp] {
        let count = touches.count
        // Begun or not: the Mac's own views start gliding as the fingers lift.
        let caught: [PointerOp] = coastVelocity != nil ? [.scroll(dx: 0, dy: 0, phase: .coastEnded)] : []
        touchCount = count
        maxTouches = count
        mode = .undecided
        startTime = time
        startCentroid = centroid
        startPoints = touches
        lastCentroid = centroid
        lastMoveTime = time
        lastCountChange = time
        travel = 0
        smoothedSpeed = 0
        recentMoves = []
        canTap = coastVelocity.map { hypot($0.dx, $0.dy) < tuning.coastCatchSpeed } ?? true
        coastVelocity = nil
        coastHasBegun = false
        resumesPointing = false
        sinceTap = count == 1 ? lastTapTime.map { time - $0 }.flatMap { $0 <= 1 ? $0 : nil } : nil
        dragArmed = count == 1
            && lastTapTime.map { time - $0 <= tuning.dragWindow } == true
            && hypot(centroid.x - lastTapLocation.x, centroid.y - lastTapLocation.y) <= tuning.dragDistance
        return caught
    }

    private mutating func move(_ touches: [CGPoint], to centroid: CGPoint, at time: TimeInterval) -> [PointerOp] {
        let delta = CGVector(dx: centroid.x - lastCentroid.x, dy: centroid.y - lastCentroid.y)
        let elapsed = max(time - lastMoveTime, 1.0 / 240)
        lastCentroid = centroid
        lastMoveTime = time
        travel = max(travel, hypot(centroid.x - startCentroid.x, centroid.y - startCentroid.y))
        let speed = hypot(delta.dx, delta.dy) / elapsed
        smoothedSpeed = speed + (smoothedSpeed - speed) * exp(-elapsed / tuning.pointerSpeedSmoothing)
        recentMoves.removeAll { time - $0.time >= tuning.velocityWindow }
        recentMoves.append((time, elapsed, delta))

        switch mode {
        case .ignoring, .scrollEnding:
            return []
        case .scrolling:
            return [scroll(delta, phase: .changed)]
        case .pointing:
            return [pointerMove(delta)]
        case .pinching:
            let spacing = Self.spacing(of: touches, atLeast: tuning.minimumPinchSpacing)
            defer { lastSpacing = spacing }
            return spacing == lastSpacing ? [] : [.magnify(spacing / lastSpacing - 1, phase: .changed)]
        case .rotating:
            let angle = Self.angle(of: touches)
            defer { lastAngle = angle }
            let turned = Self.degrees(from: lastAngle, to: angle)
            return turned == 0 ? [] : [.rotate(turned, phase: .changed)]
        case .swiping:
            return swipe(to: centroid)
        case .undecided:
            if time - startTime < tuning.dragHold, travel > tuning.dragHoldSlop { dragArmed = false }
            let slop = time - startTime > tuning.tapMaxDuration ? tuning.restingSlop : tuning.tapSlop
            // Everything since touch-down at once, so nothing is lost to the slop.
            let sinceStart = CGVector(dx: centroid.x - startCentroid.x, dy: centroid.y - startCentroid.y)

            if touchCount == 2, maxTouches == 2, startPoints.count == 2 {
                return decideTwoFingers(touches, slop: slop, sinceStart: sinceStart)
            }
            guard travel > slop else { return [] }
            if touchCount >= 3 {
                guard time - lastCountChange >= tuning.multiFingerSettle else { return [] }
                if touchCount == 3, threeFingerDrags {
                    mode = .pointing
                    isDragging = true
                    return [.press, pointerMove(sinceStart)]
                }
                mode = .swiping
                return swipe(to: centroid)
            }
            if maxTouches >= 2 {
                mode = .ignoring
                return []
            }
            mode = .pointing
            let drags = dragArmed && time - startTime >= tuning.dragHold
            if let sinceTap, canTap {
                tapFollowUp = TapFollowUp(sinceTap: sinceTap, heldFor: time - startTime, dragged: drags)
            }
            if drags {
                isDragging = true
                return [.press, pointerMove(sinceStart)]
            }
            return [pointerMove(sinceStart)]
        }
    }

    /// Scroll, zoom or rotate: whichever the two fingers have done most of,
    /// each measured as how far a finger went doing it. The pair moving as
    /// one scrolls; moving along the line between them zooms; moving across
    /// it in opposite directions rotates.
    private mutating func decideTwoFingers(_ touches: [CGPoint], slop: CGFloat, sinceStart: CGVector) -> [PointerOp] {
        let axis = CGVector(dx: startPoints[1].x - startPoints[0].x, dy: startPoints[1].y - startPoints[0].y)
        let length = hypot(axis.dx, axis.dy)
        var apart: CGFloat = 0
        var around: CGFloat = 0
        if length >= tuning.minimumPinchSpacing {
            let relative = CGVector(
                dx: (touches[1].x - startPoints[1].x) - (touches[0].x - startPoints[0].x),
                dy: (touches[1].y - startPoints[1].y) - (touches[0].y - startPoints[0].y)
            )
            apart = abs(relative.dx * axis.dx + relative.dy * axis.dy) / length / 2
            around = abs(relative.dx * axis.dy - relative.dy * axis.dx) / length / 2
        }
        let together = hypot(sinceStart.dx, sinceStart.dy)

        if apart > tuning.tapSlop, apart > together * tuning.pinchOverScroll, apart >= around {
            mode = .pinching
            let start = Self.spacing(of: startPoints, atLeast: tuning.minimumPinchSpacing)
            lastSpacing = Self.spacing(of: touches, atLeast: tuning.minimumPinchSpacing)
            return [.magnify(lastSpacing / start - 1, phase: .began)]
        }
        if around > tuning.tapSlop, around > together * tuning.rotateOverScroll, around > apart {
            mode = .rotating
            lastAngle = Self.angle(of: touches)
            return [.rotate(Self.degrees(from: Self.angle(of: startPoints), to: lastAngle), phase: .began)]
        }
        // Until the pair has clearly gone somewhere as one, a zoom or a
        // turn that's still slow may be what this is.
        let rival = max(apart / tuning.pinchOverScroll, around / tuning.rotateOverScroll)
        guard travel > slop, together > rival || travel > tuning.tapSlop * 2 else { return [] }
        mode = .scrolling
        return [scroll(sinceStart, phase: .began)]
    }

    private mutating func swipe(to centroid: CGPoint) -> [PointerOp] {
        let dx = centroid.x - startCentroid.x
        let up = startCentroid.y - centroid.y
        guard up >= tuning.swipeDistance, up > abs(dx) * 1.5 else { return [] }
        mode = .ignoring
        return [.missionControl]
    }

    private mutating func end(at time: TimeInterval) -> [PointerOp] {
        defer { dragArmed = false }
        if isDragging {
            isDragging = false
            lastTapTime = nil
            return [.release]
        }

        switch mode {
        case .scrolling, .scrollEnding:
            lastTapTime = nil
            let velocity: CGVector
            if mode == .scrolling {
                velocity = releaseVelocity(at: time)
            } else {
                velocity = time - scrollLiftTime <= tuning.liftStagger ? scrollLiftVelocity : .zero
            }
            let speed = hypot(velocity.dx, velocity.dy)
            if speed >= tuning.minimumCoastSpeed {
                let gain = scrollGain(atSpeed: speed)
                glide = ScrollGlide(velocity: CGVector(dx: velocity.dx * gain, dy: velocity.dy * gain))
                coastVelocity = glide.velocity
                coastHasBegun = false
                coastStartTime = time
                coasted = .zero
                return [.scroll(dx: 0, dy: 0, phase: .ended)]
            }
            // AppKit's scroll views glide by themselves once the fingers
            // lift, at the speed of the last steps, however long ago those
            // were. The end of a coast is what tells them not to.
            return [.scroll(dx: 0, dy: 0, phase: .ended), .scroll(dx: 0, dy: 0, phase: .coastEnded)]
        case .pinching:
            lastTapTime = nil
            return [.magnify(0, phase: .ended)]
        case .rotating:
            lastTapTime = nil
            return [.rotate(0, phase: .ended)]
        case .pointing, .ignoring, .swiping:
            lastTapTime = nil
            return []
        case .undecided:
            guard canTap, time - startTime <= tuning.tapMaxDuration else {
                lastTapTime = nil
                return []
            }
            if maxTouches == 1 {
                let repeats = lastTapTime.map { time - $0 <= tuning.multiClickInterval } == true
                    && hypot(startCentroid.x - lastTapLocation.x, startCentroid.y - lastTapLocation.y) <= tuning.multiClickDistance
                clickCount = repeats ? min(clickCount + 1, 3) : 1
                lastTapTime = time
                lastTapLocation = startCentroid
                return [.click(.left, count: clickCount)]
            }
            lastTapTime = nil
            return maxTouches == 2 ? [.click(.right, count: 1)] : []
        }
    }

    private func pointerMove(_ delta: CGVector) -> PointerOp {
        let gain = min(
            max(tuning.minimumPointerGain + smoothedSpeed * tuning.pointerAcceleration, tuning.minimumPointerGain),
            tuning.maximumPointerGain
        )
        return .move(dx: delta.dx * gain, dy: delta.dy * gain)
    }

    private func scroll(_ delta: CGVector, phase: ScrollPhase) -> PointerOp {
        let velocity = recentVelocity
        let gain = scrollGain(atSpeed: hypot(velocity.dx, velocity.dy))
        return .scroll(dx: delta.dx * gain, dy: delta.dy * gain, phase: phase)
    }

    private func scrollGain(atSpeed speed: Double) -> Double {
        let beyond = max(speed - tuning.scrollAccelerationSpeed, 0)
        return min(tuning.scrollGain + beyond * tuning.scrollAcceleration, tuning.maximumScrollGain)
    }

    private var recentVelocity: CGVector {
        let elapsed = recentMoves.reduce(0) { $0 + $1.elapsed }
        guard elapsed > 0 else { return .zero }
        return CGVector(
            dx: recentMoves.reduce(0) { $0 + $1.delta.dx } / elapsed,
            dy: recentMoves.reduce(0) { $0 + $1.delta.dy } / elapsed
        )
    }

    /// Zero if the fingers had already stopped.
    private func releaseVelocity(at time: TimeInterval) -> CGVector {
        time - lastMoveTime <= tuning.coastStaleness ? recentVelocity : .zero
    }

    private static func centroid(of points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    private static func spacing(of pair: [CGPoint], atLeast minimum: CGFloat) -> CGFloat {
        max(hypot(pair[1].x - pair[0].x, pair[1].y - pair[0].y), minimum)
    }

    /// The direction from the first finger to the second, counter-clockwise
    /// as the Mac counts a rotation; the screen's y runs down.
    private static func angle(of pair: [CGPoint]) -> CGFloat {
        atan2(pair[0].y - pair[1].y, pair[1].x - pair[0].x)
    }

    private static func degrees(from start: CGFloat, to end: CGFloat) -> Double {
        var turned = end - start
        if turned > .pi { turned -= 2 * .pi }
        if turned < -.pi { turned += 2 * .pi }
        return Double(turned) * 180 / .pi
    }
}

/// How a scroll glides to a stop after a flick: the curve macOS gives its
/// own scroll views. Read out of AppKit's momentum calculator on macOS 27.3,
/// which this matched to one part in a billion from 10 to 17,000 points per
/// second. Each direction runs by itself, so a diagonal glide bends towards
/// the faster one, as the Mac's does.
struct ScrollGlide: Equatable {
    /// At the lift, in Mac pixels per second.
    let velocity: CGVector

    var distance: CGVector { travelled(after: .infinity) }

    func travelled(after elapsed: TimeInterval) -> CGVector {
        CGVector(dx: Self.travelled(at: velocity.dx, after: elapsed), dy: Self.travelled(at: velocity.dy, after: elapsed))
    }

    func velocity(after elapsed: TimeInterval) -> CGVector {
        CGVector(
            dx: velocity.dx * pow(Self.remaining(at: velocity.dx, after: elapsed), 3),
            dy: velocity.dy * pow(Self.remaining(at: velocity.dy, after: elapsed), 3)
        )
    }

    /// 4,000 pixels per second takes a second to stop.
    private static func duration(at speed: Double) -> TimeInterval { cbrt(abs(speed) / 4000) }

    /// The share of the glide's time still to run.
    private static func remaining(at speed: Double, after elapsed: TimeInterval) -> Double {
        let duration = duration(at: speed)
        return duration > 0 ? max(1 - elapsed / duration, 0) : 0
    }

    private static func travelled(at speed: Double, after elapsed: TimeInterval) -> Double {
        speed * duration(at: speed) / 4 * (1 - pow(remaining(at: speed, after: elapsed), 4))
    }
}
