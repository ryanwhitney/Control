import Foundation

/// Which touches the trackpad acts on. The second finger of a scroll often
/// misses the surface, so one that lands off it can still count, but only
/// alongside a finger on the surface. Alone, it belongs to whatever it
/// touched: beside the trackpad that's the pager, so swiping there still
/// switches apps.
struct TrackpadTouchAdmission<Touch: Hashable> {
    enum Place {
        case surface
        /// Just off the surface's sides, where nothing else is. A finger
        /// here joins one on the surface whenever it lands.
        case beside
        /// Anywhere else on screen, over other things. A finger here joins
        /// only if the two landed together.
        case away
    }

    /// Two fingers of one gesture land within this of each other.
    static var together: TimeInterval { 0.2 }
    /// The gestures are for one finger and two. A third is left out for as
    /// long as it's down, rather than shifting the middle of the other two
    /// as it comes and goes or slowing a scroll by resting.
    static var mostFingers: Int { 2 }

    private(set) var active: Set<Touch> = []
    /// On or beside the surface, beyond the two acted on.
    private(set) var extra: Set<Touch> = []
    /// Off the surface, not acted on, and when each landed.
    private var waiting: [Touch: TimeInterval] = [:]
    private var lastSurfaceLanding: TimeInterval?

    /// `adoptsWaiting` is false when something else has already taken the
    /// fingers that were waiting, such as the pager mid-swipe.
    mutating func began(_ touches: [(touch: Touch, place: Place)], at time: TimeInterval, adoptsWaiting: Bool = true) {
        let landedOnSurface = touches.contains { $0.place == .surface }
        if landedOnSurface {
            if adoptsWaiting {
                for (touch, since) in waiting where time - since <= Self.together && active.count < Self.mostFingers - 1 {
                    active.insert(touch)
                }
            }
            // A finger that didn't join the first one down doesn't join a later one.
            waiting.removeAll()
            lastSurfaceLanding = time
        }
        for (touch, place) in touches {
            let joins: Bool
            switch place {
            case .surface: joins = true
            case .beside: joins = landedOnSurface || !active.isEmpty
            case .away:
                joins = active.count < Self.mostFingers && (landedOnSurface
                    || (!active.isEmpty && lastSurfaceLanding.map { time - $0 <= Self.together } == true))
            }
            if joins, active.count < Self.mostFingers {
                active.insert(touch)
            } else if joins {
                extra.insert(touch)
            } else if active.isEmpty {
                waiting[touch] = time
            }
        }
    }

    mutating func ended(_ touches: Set<Touch>) {
        active.subtract(touches)
        extra.subtract(touches)
        for touch in touches { waiting[touch] = nil }
    }

    /// True when a touch being acted on was among them. One only waiting off
    /// the surface changes nothing here.
    mutating func cancelled(_ touches: Set<Touch>) -> Bool {
        for touch in touches { waiting[touch] = nil }
        extra.subtract(touches)
        guard !active.isDisjoint(with: touches) else { return false }
        active.subtract(touches)
        return true
    }

    mutating func reset() {
        active.removeAll()
        extra.removeAll()
        waiting.removeAll()
    }

    /// Whether a touch landing now on or beside the surface is the
    /// trackpad's, so the pager must not take it for a swipe.
    func claims(onSurface: Bool) -> Bool {
        onSurface || !active.isEmpty || !extra.isEmpty
    }
}
