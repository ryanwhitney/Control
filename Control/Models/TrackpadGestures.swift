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
///  * two fingers scroll, content following them, and coast after a flick.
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
        /// can drag.
        var dragWindow: TimeInterval = 0.35
        /// It has to rest this long where it landed first. A finger that
        /// lands already moving is going somewhere else after a click, not
        /// picking something up.
        var dragHold: TimeInterval = 0.12
        var minimumPointerGain = 1.1
        var maximumPointerGain = 4.0
        /// Gain added per point-per-second of finger speed.
        var pointerAcceleration = 0.0022
        var scrollGain = 1.4
        /// Below this release speed (points per second), a scroll just stops.
        var minimumCoastSpeed = 120.0
        /// A release this long after the last movement is a stop, not a flick.
        var coastStaleness: TimeInterval = 0.05
        /// Two fingers rarely leave the glass in the same instant. Lifting
        /// this far apart still ends the scroll as one flick.
        var liftStagger: TimeInterval = 0.1
        /// Coasting speed kept per millisecond.
        var coastDecayPerMillisecond = 0.997
        var coastStopSpeed = 20.0
    }

    private enum Mode {
        case undecided
        case pointing
        case scrolling
        /// One finger of a scroll has lifted. The one still down mustn't jump
        /// the pointer, and the scroll resumes if the other comes back.
        case scrollEnding
        /// A finger left over from a two-finger tap: it mustn't jump the
        /// pointer either.
        case ignoring
    }

    var tuning = Tuning()

    private(set) var isDragging = false
    /// Speed and direction to coast a scroll at, in Mac pixels per second.
    private(set) var coastVelocity: CGVector?

    private var touchCount = 0
    private var maxTouches = 0
    private var mode = Mode.undecided
    private var startTime: TimeInterval = 0
    private var startCentroid = CGPoint.zero
    private var lastCentroid = CGPoint.zero
    private var lastMoveTime: TimeInterval = 0
    private var travel: CGFloat = 0
    private var smoothedSpeed = 0.0
    private var velocity = CGVector.zero
    private var dragArmed = false
    /// False once a second finger has joined a moving one: lifting then isn't a tap.
    private var canTap = true
    /// A second finger joined a pointing one. If it leaves again without
    /// scrolling, the first goes back to pointing.
    private var resumesPointing = false
    private var scrollLiftTime: TimeInterval = 0

    private var lastTapTime: TimeInterval?
    private var lastTapLocation = CGPoint.zero
    private var clickCount = 0
    private var lastCoastTime: TimeInterval = 0

    var isTouching: Bool { touchCount > 0 }

    mutating func update(touches: [CGPoint], at time: TimeInterval) -> [PointerOp] {
        let count = touches.count
        guard count > 0 else {
            guard touchCount > 0 else { return [] }
            touchCount = 0
            return end(at: time)
        }
        let centroid = Self.centroid(of: touches)

        if touchCount == 0 {
            begin(count: count, at: centroid, time: time)
            return []
        }

        if count != touchCount {
            // The centroid jumps when a finger lands or lifts; restart from it,
            // or the jump would read as movement.
            touchCount = count
            maxTouches = max(maxTouches, count)
            lastCentroid = centroid
            switch mode {
            case .undecided:
                if count == 1, resumesPointing {
                    mode = .pointing
                } else {
                    startCentroid = centroid
                    travel = 0
                }
            case .scrolling:
                if count == 1 {
                    mode = .scrollEnding
                    scrollLiftTime = time
                }
            case .scrollEnding:
                if count >= 2 { mode = .scrolling }
            case .pointing, .ignoring:
                // Fingers seldom land together, and the first is often
                // already moving. Two fingers decide again, from here, so
                // they can scroll.
                if count >= 2, !isDragging {
                    resumesPointing = mode == .pointing
                    mode = .undecided
                    canTap = false
                    startTime = time
                    startCentroid = centroid
                    travel = 0
                }
            }
            return []
        }

        return move(to: centroid, at: time)
    }

    /// The system took the touches (a call, a sheet). Lets go of a held
    /// button, and nothing in progress becomes a click.
    mutating func cancel() -> [PointerOp] {
        let wasDragging = isDragging
        touchCount = 0
        isDragging = false
        dragArmed = false
        resumesPointing = false
        mode = .undecided
        lastTapTime = nil
        coastVelocity = nil
        return wasDragging ? [.release] : []
    }

    /// The next stretch of a coasting scroll, if one is running.
    mutating func coast(at time: TimeInterval) -> [PointerOp] {
        guard var velocity = coastVelocity else { return [] }
        let elapsed = min(max(time - lastCoastTime, 0), 1.0 / 30)
        lastCoastTime = time
        let decay = pow(tuning.coastDecayPerMillisecond, elapsed * 1000)
        velocity = CGVector(dx: velocity.dx * decay, dy: velocity.dy * decay)
        guard hypot(velocity.dx, velocity.dy) >= tuning.coastStopSpeed else {
            coastVelocity = nil
            return []
        }
        coastVelocity = velocity
        return [.scroll(dx: velocity.dx * elapsed, dy: velocity.dy * elapsed)]
    }

    private mutating func begin(count: Int, at centroid: CGPoint, time: TimeInterval) {
        touchCount = count
        maxTouches = count
        mode = .undecided
        startTime = time
        startCentroid = centroid
        lastCentroid = centroid
        lastMoveTime = time
        travel = 0
        smoothedSpeed = 0
        velocity = .zero
        coastVelocity = nil
        canTap = true
        resumesPointing = false
        dragArmed = count == 1
            && lastTapTime.map { time - $0 <= tuning.dragWindow } == true
            && hypot(centroid.x - lastTapLocation.x, centroid.y - lastTapLocation.y) <= tuning.multiClickDistance
    }

    private mutating func move(to centroid: CGPoint, at time: TimeInterval) -> [PointerOp] {
        let delta = CGVector(dx: centroid.x - lastCentroid.x, dy: centroid.y - lastCentroid.y)
        let elapsed = max(time - lastMoveTime, 1.0 / 240)
        lastCentroid = centroid
        lastMoveTime = time
        travel = max(travel, hypot(centroid.x - startCentroid.x, centroid.y - startCentroid.y))
        let speed = hypot(delta.dx, delta.dy) / elapsed
        smoothedSpeed = smoothedSpeed * 0.6 + speed * 0.4
        velocity = CGVector(
            dx: velocity.dx * 0.5 + delta.dx / elapsed * 0.5,
            dy: velocity.dy * 0.5 + delta.dy / elapsed * 0.5
        )

        switch mode {
        case .ignoring, .scrollEnding:
            return []
        case .scrolling:
            return [scroll(delta)]
        case .pointing:
            return [pointerMove(delta)]
        case .undecided:
            let slop = time - startTime > tuning.tapMaxDuration ? tuning.restingSlop : tuning.tapSlop
            guard travel > slop else { return [] }
            // Everything since touch-down at once, so nothing is lost to the slop.
            let sinceStart = CGVector(dx: centroid.x - startCentroid.x, dy: centroid.y - startCentroid.y)
            if touchCount >= 2 {
                mode = .scrolling
                return [scroll(sinceStart)]
            }
            if maxTouches >= 2 {
                mode = .ignoring
                return []
            }
            mode = .pointing
            if dragArmed, time - startTime >= tuning.dragHold {
                isDragging = true
                return [.press, pointerMove(sinceStart)]
            }
            return [pointerMove(sinceStart)]
        }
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
            let liftedTogether = mode == .scrolling || time - scrollLiftTime <= tuning.liftStagger
            let speed = hypot(velocity.dx, velocity.dy)
            if liftedTogether, time - lastMoveTime <= tuning.coastStaleness, speed >= tuning.minimumCoastSpeed {
                coastVelocity = CGVector(dx: velocity.dx * tuning.scrollGain, dy: velocity.dy * tuning.scrollGain)
                lastCoastTime = time
            }
            return []
        case .pointing, .ignoring:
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

    private func scroll(_ delta: CGVector) -> PointerOp {
        .scroll(dx: delta.dx * tuning.scrollGain, dy: delta.dy * tuning.scrollGain)
    }

    private static func centroid(of points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }
}
