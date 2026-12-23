import Foundation

enum PointerButton: Equatable {
    case left
    case right
}

/// Where a gesture that lasts is in its life. Apps act on the first and last
/// as much as on what comes between: a zoom settles and a page springs back
/// only when told the fingers have gone.
enum GesturePhase: Equatable {
    case began
    case changed
    case ended
}

/// A scroll's life has two parts, as a Mac trackpad's does: fingers moving
/// the content, then the content coasting on after a flick.
enum ScrollPhase: Equatable {
    case began
    case changed
    case ended
    case coastBegan
    case coasting
    case coastEnded

    var closes: Bool { self == .ended || self == .coastEnded }
    var isCoast: Bool { self == .coastBegan || self == .coasting || self == .coastEnded }
}

/// One thing the pointer does on the Mac. Moves and scrolls are in phone
/// points, already scaled; the Mac takes them as its own points and pixels.
enum PointerOp: Equatable {
    case move(dx: Double, dy: Double)
    /// Content follows the finger: positive `dy` moves it down.
    case scroll(dx: Double, dy: Double, phase: ScrollPhase)
    /// A pinch, as the fraction added to the size since the last one.
    case magnify(Double, phase: GesturePhase)
    /// A twist, in degrees counter-clockwise since the last one.
    case rotate(Double, phase: GesturePhase)
    case click(PointerButton, count: Int)
    /// The left button, held for a drag.
    case press
    case release
    case missionControl
}

extension PointerOp {
    /// The two as one, where the Mac would end up in the same place: steps
    /// of one movement, or a gesture's start and its next step.
    func merged(with next: PointerOp) -> PointerOp? {
        switch (self, next) {
        case let (.move(ax, ay), .move(bx, by)):
            return .move(dx: ax + bx, dy: ay + by)
        case let (.scroll(ax, ay, first), .scroll(bx, by, second)):
            switch (first, second) {
            case (.changed, .changed), (.began, .changed), (.coasting, .coasting), (.coastBegan, .coasting):
                return .scroll(dx: ax + bx, dy: ay + by, phase: first)
            default:
                return nil
            }
        case let (.magnify(a, first), .magnify(b, .changed)) where first != .ended:
            return .magnify((1 + a) * (1 + b) - 1, phase: first)
        case let (.rotate(a, first), .rotate(b, .changed)) where first != .ended:
            return .rotate(a + b, phase: first)
        default:
            return nil
        }
    }
}

/// The gestures the Mac has been told are under way. A began that was lost
/// leaves an app deaf to the steps after it, and a lost ending leaves it
/// mid-zoom or mid-bounce, so both senders keep this to put either right.
struct OpenGestures: Equatable {
    enum Kind: CaseIterable {
        case scroll
        case coast
        case magnify
        case rotate
    }

    private(set) var kinds: Set<Kind> = []

    var isEmpty: Bool { kinds.isEmpty }

    func contains(_ kind: Kind) -> Bool { kinds.contains(kind) }

    mutating func open(_ kind: Kind) { kinds.insert(kind) }
    mutating func close(_ kind: Kind) { kinds.remove(kind) }

    /// Follows an op as the gestures made it.
    mutating func note(_ op: PointerOp) {
        switch op {
        case .scroll(_, _, let phase):
            let kind: Kind = phase.isCoast ? .coast : .scroll
            phase.closes ? close(kind) : open(kind)
        case .magnify(_, let phase):
            phase == .ended ? close(.magnify) : open(.magnify)
        case .rotate(_, let phase):
            phase == .ended ? close(.rotate) : open(.rotate)
        case .move, .click, .press, .release, .missionControl:
            break
        }
    }
}

extension PointerOp {
    /// The gesture this is a step of, if it's one that lasts.
    var gestureKind: OpenGestures.Kind? {
        switch self {
        case .scroll(_, _, let phase): return phase.isCoast ? .coast : .scroll
        case .magnify: return .magnify
        case .rotate: return .rotate
        case .move, .click, .press, .release, .missionControl: return nil
        }
    }

    /// What tells the Mac a gesture of this kind is over.
    static func ending(_ kind: OpenGestures.Kind) -> PointerOp {
        switch kind {
        case .scroll: return .scroll(dx: 0, dy: 0, phase: .ended)
        case .coast: return .scroll(dx: 0, dy: 0, phase: .coastEnded)
        case .magnify: return .magnify(0, phase: .ended)
        case .rotate: return .rotate(0, phase: .ended)
        }
    }

    var isButtonChange: Bool { self == .press || self == .release }
}
