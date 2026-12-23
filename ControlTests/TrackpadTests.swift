import CoreGraphics
import Foundation
import JavaScriptCore
import Testing
@testable import Control

/// The trackpad's gestures, the JavaScript they become, and the sender's
/// setup-and-retry handling. Hermetic; the live suite posts for real.
struct TrackpadGestureTests {
    private let a = CGPoint(x: 100, y: 100)
    private let b = CGPoint(x: 160, y: 100)

    @Test func tapClicks() {
        var gestures = TrackpadGestures()
        #expect(gestures.update(touches: [a], at: 0).isEmpty)
        #expect(gestures.update(touches: [], at: 0.1) == [.click(.left, count: 1)])
    }

    @Test func tapsInQuickSuccessionCountUp() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        #expect(gestures.update(touches: [], at: 0.28) == [.click(.left, count: 2)])
        _ = gestures.update(touches: [a], at: 0.4)
        #expect(gestures.update(touches: [], at: 0.48) == [.click(.left, count: 3)])
    }

    @Test func slowTapsAreSingleClicks() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 1)
        #expect(gestures.update(touches: [], at: 1.08) == [.click(.left, count: 1)])
    }

    @Test func aLongPressIsNotATap() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        #expect(gestures.update(touches: [], at: 0.6).isEmpty)
    }

    @Test func jitterUnderTheSlopStillClicks() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        #expect(gestures.update(touches: [CGPoint(x: 104, y: 103)], at: 0.05).isEmpty)
        #expect(gestures.update(touches: [], at: 0.1) == [.click(.left, count: 1)])
    }

    @Test func movingSendsEverythingSinceTouchDown() throws {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        let ops = gestures.update(touches: [CGPoint(x: 120, y: 100)], at: 0.05)
        let move = try #require(ops.first)
        guard case .move(let dx, let dy) = move else {
            Issue.record("expected a move, got \(move)")
            return
        }
        #expect(dx >= 20, "the slop's 20pt arrive whole, accelerated")
        #expect(dy == 0)
        #expect(gestures.update(touches: [], at: 0.1).isEmpty, "a move isn't a tap")
    }

    @Test func fasterMovementTravelsFurther() {
        func distance(movingBy step: CGFloat, every interval: TimeInterval) -> Double {
            var gestures = TrackpadGestures()
            var total = 0.0
            var x = a.x
            _ = gestures.update(touches: [a], at: 0)
            for i in 1...10 {
                x += step
                for case .move(let dx, _) in gestures.update(touches: [CGPoint(x: x, y: a.y)], at: Double(i) * interval) {
                    total += dx
                }
            }
            return total
        }
        // The same 100pt of finger travel, slowly and quickly.
        #expect(distance(movingBy: 10, every: 0.1) < distance(movingBy: 10, every: 0.008))
    }

    @Test func aRestingFingerNudgesWithLittleMovement() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        #expect(gestures.update(touches: [a], at: 0.3).isEmpty)
        let ops = gestures.update(touches: [CGPoint(x: 103, y: 100)], at: 0.35)
        #expect(ops.count == 1)
        if case .move = ops.first {} else { Issue.record("expected a move, got \(ops)") }
    }

    @Test func tapThenTouchAndMoveDrags() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        #expect(gestures.update(touches: [], at: 0.08) == [.click(.left, count: 1)])
        _ = gestures.update(touches: [a], at: 0.2)
        let started = gestures.update(touches: [CGPoint(x: 130, y: 100)], at: 0.35)
        #expect(started.first == .press)
        #expect(started.count == 2)
        #expect(gestures.isDragging)
        let moved = gestures.update(touches: [CGPoint(x: 150, y: 100)], at: 0.4)
        if case .move = moved.first {} else { Issue.record("expected a drag move, got \(moved)") }
        #expect(gestures.update(touches: [], at: 0.5) == [.release])
        #expect(!gestures.isDragging)
    }

    /// Click, then straight off to somewhere else: the finger lands already
    /// moving. It mustn't pick up whatever is under the pointer.
    @Test func aFingerThatLandsMovingAfterATapOnlyPoints() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        let ops = gestures.update(touches: [a.offset(dx: 30)], at: 0.25)
        #expect(!ops.contains(.press))
        if case .move = ops.first {} else { Issue.record("expected a move, got \(ops)") }
        #expect(!gestures.isDragging)
        #expect(gestures.update(touches: [], at: 0.5).isEmpty)
    }

    @Test func aTouchElsewhereAfterATapDoesNotDrag() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        let far = a.offset(dx: 120)
        _ = gestures.update(touches: [far], at: 0.2)
        let ops = gestures.update(touches: [far.offset(dx: 30)], at: 0.4)
        #expect(!ops.contains(.press))
    }

    /// Click, look at what it did, touch again to move on: a longer pause
    /// than a double tap's, however still the finger then sits.
    @Test func aTouchAfterAPauseDoesNotDragEvenIfItRests() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.38)
        let ops = gestures.update(touches: [a.offset(dx: 30)], at: 0.7)
        #expect(!ops.contains(.press))
        let note = gestures.takeTapFollowUp()
        #expect(note?.dragged == false)
        #expect(abs((note?.sinceTap ?? 0) - 0.3) < 1e-9)
        #expect(abs((note?.heldFor ?? 0) - 0.32) < 1e-9)
        let again = gestures.takeTapFollowUp()
        #expect(again == nil)
    }

    @Test func aDragIsNotedWithItsTimings() throws {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        _ = gestures.update(touches: [a.offset(dx: 30)], at: 0.4)
        let taken = gestures.takeTapFollowUp()
        let note = try #require(taken)
        #expect(note.dragged)
        #expect(abs(note.sinceTap - 0.12) < 1e-9)
        #expect(abs(note.heldFor - 0.2) < 1e-9)
    }

    @Test func twoFingersLiftedWithATapRuledOutDoNotRightClick() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        gestures.ruleOutTap()
        #expect(gestures.update(touches: [], at: 0.1).isEmpty)
        _ = gestures.update(touches: [a, b], at: 1)
        #expect(gestures.update(touches: [], at: 1.1) == [.click(.right, count: 1)], "the next touch is its own")
    }

    @Test func aDragDoesNotStartAfterTheWindow() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.8)
        let ops = gestures.update(touches: [CGPoint(x: 130, y: 100)], at: 0.85)
        #expect(!ops.contains(.press))
    }

    @Test func cancellingADragReleasesTheButton() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        _ = gestures.update(touches: [CGPoint(x: 130, y: 100)], at: 0.35)
        #expect(gestures.cancel() == [.release])
        #expect(gestures.cancel().isEmpty)
    }

    @Test func twoFingerTapRightClicks() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        #expect(gestures.update(touches: [], at: 0.1) == [.click(.right, count: 1)])
    }

    @Test func twoFingersLiftingApartStillRightClick() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [a, b], at: 0.02)
        _ = gestures.update(touches: [b], at: 0.1)
        #expect(gestures.update(touches: [], at: 0.13) == [.click(.right, count: 1)])
    }

    @Test func aSecondFingerLandingIsNotMovement() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        // The centroid jumps 30pt; nothing should scroll or move.
        #expect(gestures.update(touches: [a, b], at: 0.02).isEmpty)
        #expect(gestures.update(touches: [a, b], at: 0.04).isEmpty)
    }

    @Test func twoFingersScrollWithTheContent() throws {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        let ops = gestures.update(touches: [a.offset(dy: 30), b.offset(dy: 30)], at: 0.05)
        let scroll = try #require(ops.first)
        guard case .scroll(let dx, let dy, let phase) = scroll else {
            Issue.record("expected a scroll, got \(scroll)")
            return
        }
        #expect(dx == 0)
        #expect(dy > 30, "fingers moving down move the content down, scaled")
        #expect(phase == .began)
        #expect(
            gestures.update(touches: [], at: 0.3) == [.scroll(dx: 0, dy: 0, phase: .ended), .scroll(dx: 0, dy: 0, phase: .coastEnded)],
            "no coast follows, and the Mac is told so"
        )
    }

    @Test func theFingerLeftAfterAScrollDoesNotPoint() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 30), b.offset(dy: 30)], at: 0.05)
        _ = gestures.update(touches: [a.offset(dy: 30)], at: 0.1)
        #expect(gestures.update(touches: [a.offset(dy: 90)], at: 0.15).isEmpty)
    }

    /// A thumb's tap often lasts 150 to 300 ms and rolls a few points on
    /// the glass as it lands and lifts.
    @Test func aSlowTapThatRollsStillClicks() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        #expect(gestures.update(touches: [a.offset(dx: 3)], at: 0.04).isEmpty)
        #expect(gestures.update(touches: [a.offset(dx: 4)], at: 0.17).isEmpty)
        #expect(gestures.update(touches: [], at: 0.18) == [.click(.left, count: 1)])
    }

    /// The first finger of a scroll is often already moving when the second
    /// lands. The pair scrolls from there; it mustn't go on moving the pointer.
    @Test func aSecondFingerJoiningAMovingOneScrolls() throws {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 6)], at: 0.016)
        let pointed = gestures.update(touches: [a.offset(dy: 12)], at: 0.033)
        if case .move = pointed.first {} else { Issue.record("expected the first finger to point, got \(pointed)") }

        #expect(gestures.update(touches: [a.offset(dy: 18), b.offset(dy: 18)], at: 0.04).isEmpty)
        var ops: [PointerOp] = []
        for step in 1...4 {
            let dy = 18 + CGFloat(step) * 8
            ops += gestures.update(touches: [a.offset(dy: dy), b.offset(dy: dy)], at: 0.04 + Double(step) / 60)
        }
        #expect(!ops.isEmpty)
        var scrolled = 0.0
        for op in ops {
            guard case .scroll(_, let dy, _) = op else {
                Issue.record("expected only scrolls, got \(op)")
                continue
            }
            scrolled += dy
        }
        let gain = TrackpadGestures.Tuning().scrollGain
        #expect(abs(scrolled - 32 * gain) < 0.001, "everything since the second finger landed")
        // Lifting doesn't click, however quick the whole thing was.
        #expect(gestures.update(touches: [], at: 0.12).allSatisfy { !$0.isClickForTest })
    }

    @Test func aSecondFingerThatOnlyBrushesLeavesThePointerPointing() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [a.offset(dx: 20)], at: 0.05)
        _ = gestures.update(touches: [a.offset(dx: 20), b], at: 0.1)
        _ = gestures.update(touches: [a.offset(dx: 20)], at: 0.12)
        let ops = gestures.update(touches: [a.offset(dx: 30)], at: 0.14)
        if case .move = ops.first {} else { Issue.record("expected a move, got \(ops)") }
    }

    @Test func aSecondFingerDuringADragKeepsDragging() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        _ = gestures.update(touches: [a.offset(dx: 30)], at: 0.35)
        #expect(gestures.isDragging)
        _ = gestures.update(touches: [a.offset(dx: 30), b], at: 0.4)
        let ops = gestures.update(touches: [a.offset(dx: 50), b.offset(dx: 20)], at: 0.45)
        if case .move = ops.first {} else { Issue.record("expected a drag move, got \(ops)") }
        #expect(gestures.isDragging)
    }

    /// One finger of a scroll leaves the glass for a moment, or the screen
    /// loses it. The scroll goes on when it's back, without both lifting.
    @Test func aScrollResumesWhenTheLiftedFingerReturns() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 20), b.offset(dy: 20)], at: 0.05)
        _ = gestures.update(touches: [a.offset(dy: 20)], at: 0.07)
        #expect(gestures.update(touches: [a.offset(dy: 25), b.offset(dy: 25)], at: 0.09).isEmpty)
        let ops = gestures.update(touches: [a.offset(dy: 35), b.offset(dy: 35)], at: 0.11)
        #expect(ops == [.scroll(dx: 0, dy: 10 * TrackpadGestures.Tuning().scrollGain, phase: .changed)])
    }

    // MARK: Phases, pinch, rotate, three and four fingers

    @Test func aScrollBeginsGoesOnAndEnds() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var phases: [ScrollPhase] = []
        for step in 1...4 {
            let dy = CGFloat(step) * 10
            for case .scroll(_, _, let phase) in gestures.update(touches: [a.offset(dy: dy), b.offset(dy: dy)], at: Double(step) * 0.02) {
                phases.append(phase)
            }
        }
        for case .scroll(_, _, let phase) in gestures.update(touches: [], at: 0.5) { phases.append(phase) }
        #expect(phases == [.began, .changed, .changed, .changed, .ended, .coastEnded])
    }

    @Test func aCoastBeginsRunsAndEnds() {
        var gestures = TrackpadGestures()
        var time = flick(&gestures)
        time += 0.008
        #expect(gestures.update(touches: [], at: time) == [.scroll(dx: 0, dy: 0, phase: .ended)])
        var phases: [ScrollPhase] = []
        var frames = 0
        while gestures.coastVelocity != nil, frames < 2000 {
            time += 1.0 / 120
            for case .scroll(_, _, let phase) in gestures.coast(at: time) { phases.append(phase) }
            frames += 1
        }
        #expect(phases.first == .coastBegan)
        #expect(phases.last == .coastEnded)
        #expect(phases.dropFirst().dropLast().allSatisfy { $0 == .coasting })
        #expect(phases.count > 10)
    }

    @Test func aTouchThatCatchesACoastEndsIt() {
        var gestures = TrackpadGestures()
        var time = flick(&gestures)
        time += 0.008
        _ = gestures.update(touches: [], at: time)
        _ = gestures.coast(at: time + 0.01)
        #expect(gestures.update(touches: [a], at: time + 0.05) == [.scroll(dx: 0, dy: 0, phase: .coastEnded)])
        #expect(gestures.coastVelocity == nil)
    }

    /// The Mac's own views are gliding from the moment the fingers lift.
    @Test func aTouchBeforeTheCoastsFirstStepStillEndsIt() {
        var gestures = TrackpadGestures()
        var time = flick(&gestures)
        time += 0.008
        _ = gestures.update(touches: [], at: time)
        #expect(gestures.update(touches: [a], at: time + 0.004) == [.scroll(dx: 0, dy: 0, phase: .coastEnded)])
    }

    @Test func cancellingMidScrollEndsIt() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 20), b.offset(dy: 20)], at: 0.05)
        #expect(gestures.cancel() == [.scroll(dx: 0, dy: 0, phase: .ended), .scroll(dx: 0, dy: 0, phase: .coastEnded)])
        #expect(gestures.cancel().isEmpty)
    }

    /// Everything the pinch sent, compounded as the Mac compounds it.
    private func zoom(_ ops: [PointerOp]) -> Double {
        var scale = 1.0
        for case .magnify(let amount, _) in ops { scale *= 1 + amount }
        return scale
    }

    @Test func fingersMovingApartZoomIn() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var ops: [PointerOp] = []
        for step in 1...6 {
            let out = CGFloat(step) * 5
            ops += gestures.update(touches: [a.offset(dx: -out), b.offset(dx: out)], at: Double(step) * 0.016)
        }
        #expect(ops.first.map { if case .magnify(_, .began) = $0 { return true } else { return false } } == true)
        #expect(!ops.contains { if case .scroll = $0 { return true } else { return false } })
        // 60pt apart to 120pt apart.
        #expect(abs(zoom(ops) - 2) < 0.001)
        #expect(gestures.update(touches: [], at: 0.3) == [.magnify(0, phase: .ended)])
    }

    @Test func fingersMovingTogetherZoomOut() {
        var gestures = TrackpadGestures()
        let far = a.offset(dx: 160)
        _ = gestures.update(touches: [a, far], at: 0)
        var ops: [PointerOp] = []
        for step in 1...8 {
            let inward = CGFloat(step) * 5
            ops += gestures.update(touches: [a.offset(dx: inward), far.offset(dx: -inward)], at: Double(step) * 0.016)
        }
        #expect(abs(zoom(ops) - 0.5) < 0.001)
    }

    /// A thumb held still and a finger drawn away from it.
    @Test func aPinchWithOneFingerStillZooms() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var ops: [PointerOp] = []
        for step in 1...8 {
            ops += gestures.update(touches: [a, b.offset(dx: CGFloat(step) * 5)], at: Double(step) * 0.016)
        }
        #expect(abs(zoom(ops) - 100.0 / 60) < 0.001)
        #expect(!ops.contains { if case .scroll = $0 { return true } else { return false } })
    }

    @Test func aPinchIsTheSameWhicheverFingerIsListedFirst() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [b, a], at: 0)
        var ops: [PointerOp] = []
        for step in 1...6 {
            let out = CGFloat(step) * 5
            ops += gestures.update(touches: [b.offset(dx: out), a.offset(dx: -out)], at: Double(step) * 0.016)
        }
        #expect(abs(zoom(ops) - 2) < 0.001)
    }

    /// Fingers side by side, both going down, one a little behind the other:
    /// what a scroll really looks like.
    @Test func aScrollWithUnevenFingersStillScrolls() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var ops: [PointerOp] = []
        for step in 1...6 {
            let dy = CGFloat(step) * 6
            ops += gestures.update(touches: [a.offset(dy: dy), b.offset(dx: 1, dy: dy - 4)], at: Double(step) * 0.016)
        }
        #expect(ops.allSatisfy { if case .scroll = $0 { return true } else { return false } })
        #expect(!ops.isEmpty)
    }

    /// Sideways along the line between the fingers, the direction a pinch
    /// also moves in.
    @Test func aSidewaysScrollIsNotAPinch() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var ops: [PointerOp] = []
        for step in 1...6 {
            let dx = CGFloat(step) * 6
            ops += gestures.update(touches: [a.offset(dx: dx), b.offset(dx: dx + 3)], at: Double(step) * 0.016)
        }
        #expect(ops.allSatisfy { if case .scroll = $0 { return true } else { return false } })
        #expect(!ops.isEmpty)
    }

    @Test func fingersTurningAboutEachOtherRotate() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var turned = 0.0
        var ops: [PointerOp] = []
        // The right finger goes up the screen and the left one down:
        // counter-clockwise, which the Mac counts as positive.
        for step in 1...10 {
            let angle = Double(step) * 3 * .pi / 180
            let centre = CGPoint(x: 130, y: 100)
            let right = CGPoint(x: centre.x + 30 * cos(angle), y: centre.y - 30 * sin(angle))
            let left = CGPoint(x: centre.x - 30 * cos(angle), y: centre.y + 30 * sin(angle))
            ops += gestures.update(touches: [left, right], at: Double(step) * 0.016)
        }
        for case .rotate(let degrees, _) in ops { turned += degrees }
        #expect(abs(turned - 30) < 0.01)
        #expect(ops.first.map { if case .rotate(_, .began) = $0 { return true } else { return false } } == true)
        #expect(!ops.contains { if case .scroll = $0 { return true } else { return false } })
        #expect(gestures.update(touches: [], at: 0.3) == [.rotate(0, phase: .ended)])
    }

    @Test func liftingOneFingerEndsAPinchAndTheOtherDoesNotPoint() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        for step in 1...6 {
            let out = CGFloat(step) * 5
            _ = gestures.update(touches: [a.offset(dx: -out), b.offset(dx: out)], at: Double(step) * 0.016)
        }
        #expect(gestures.update(touches: [a.offset(dx: -30)], at: 0.2) == [.magnify(0, phase: .ended)])
        #expect(gestures.update(touches: [a.offset(dx: 40)], at: 0.3).isEmpty)
        #expect(gestures.update(touches: [], at: 0.4).isEmpty)
    }

    @Test func aGestureThatHasSettledTakesNoMoreFingers() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        #expect(!gestures.isCommitted)
        _ = gestures.update(touches: [a.offset(dy: 20), b.offset(dy: 20)], at: 0.05)
        #expect(gestures.isCommitted)
        _ = gestures.update(touches: [], at: 0.2)
        #expect(!gestures.isCommitted)
    }

    private var c: CGPoint { CGPoint(x: 220, y: 100) }
    private var d: CGPoint { CGPoint(x: 280, y: 100) }

    @Test func threeFingersDragWhereTheMacsTrackpadDoes() {
        var gestures = TrackpadGestures()
        gestures.threeFingerDrags = true
        _ = gestures.update(touches: [a, b, c], at: 0)
        let started = gestures.update(touches: [a.offset(dx: 20), b.offset(dx: 20), c.offset(dx: 20)], at: 0.1)
        #expect(started.first == .press)
        #expect(gestures.isDragging)
        let moved = gestures.update(touches: [a.offset(dx: 40), b.offset(dx: 40), c.offset(dx: 40)], at: 0.12)
        if case .move(let dx, _)? = moved.first { #expect(dx > 0) } else { Issue.record("expected a move, got \(moved)") }
        // Fingers leave one by one; the button lifts with the last.
        #expect(gestures.update(touches: [a.offset(dx: 40), b.offset(dx: 40)], at: 0.2).isEmpty)
        #expect(gestures.update(touches: [a.offset(dx: 40)], at: 0.22).isEmpty)
        #expect(gestures.update(touches: [], at: 0.25) == [.release])
    }

    @Test func fourFingersDoNothingEvenWhereThreeDrag() {
        var gestures = TrackpadGestures()
        gestures.threeFingerDrags = true
        _ = gestures.update(touches: [a, b, c, d], at: 0)
        var ops: [PointerOp] = []
        for step in 1...10 {
            let up = -CGFloat(step) * 10
            ops += gestures.update(touches: [a, b, c, d].map { $0.offset(dy: up) }, at: 0.06 + Double(step) * 0.016)
        }
        ops += gestures.update(touches: [], at: 0.5)
        #expect(ops.isEmpty)
    }

    @Test func threeFingersThatDoNotDragDoNothing() {
        for (dx, dy) in [(80.0, 0.0), (-80.0, 0.0), (0.0, 80.0), (0.0, -100.0)] {
            var gestures = TrackpadGestures()
            _ = gestures.update(touches: [a, b, c], at: 0)
            var ops: [PointerOp] = []
            for step in 1...8 {
                let f = CGFloat(step) / 8
                ops += gestures.update(touches: [a, b, c].map { $0.offset(dx: dx * f, dy: dy * f) }, at: 0.06 + Double(step) * 0.016)
            }
            ops += gestures.update(touches: [], at: 0.5)
            #expect(ops.isEmpty, "moved \(dx), \(dy): \(ops)")
        }
    }

    @Test func aThreeFingerTapDoesNothing() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b, c], at: 0)
        #expect(gestures.update(touches: [], at: 0.1).isEmpty)
    }

    /// The third finger of a hand can be a frame behind the other two.
    @Test func threeFingersLandingOneAfterAnotherStillDrag() {
        var gestures = TrackpadGestures()
        gestures.threeFingerDrags = true
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [a, b], at: 0.016)
        _ = gestures.update(touches: [a, b, c], at: 0.032)
        var ops: [PointerOp] = []
        for step in 1...8 {
            let dx = CGFloat(step) * 5
            ops += gestures.update(touches: [a, b, c].map { $0.offset(dx: dx) }, at: 0.032 + Double(step) * 0.016)
        }
        #expect(ops.first == .press)
        #expect(!ops.contains { if case .scroll = $0 { return true } else { return false } })
    }

    private func flick(_ gestures: inout TrackpadGestures) -> Double {
        _ = gestures.update(touches: [a, b], at: 0)
        var time = 0.0
        for step in 1...6 {
            time += 0.016
            let dy = CGFloat(step) * 20
            _ = gestures.update(touches: [a.offset(dy: dy), b.offset(dy: dy)], at: time)
        }
        return time
    }

    /// Two fingers almost never lift in the same touch frame.
    @Test func aFlickCoastsWhenTheFingersLiftApart() {
        var gestures = TrackpadGestures()
        let time = flick(&gestures)
        #expect(gestures.update(touches: [a.offset(dy: 120)], at: time + 0.008).isEmpty)
        #expect(gestures.update(touches: [], at: time + 0.03) == [.scroll(dx: 0, dy: 0, phase: .ended)])
        #expect(gestures.coastVelocity != nil)
    }

    @Test func aFingerLeftRestingAfterAScrollDoesNotCoast() {
        var gestures = TrackpadGestures()
        let time = flick(&gestures)
        _ = gestures.update(touches: [a.offset(dy: 120)], at: time + 0.008)
        _ = gestures.update(touches: [], at: time + 0.4)
        #expect(gestures.coastVelocity == nil)
    }

    @Test func aFlickCoastsAndSlowsToAStop() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var time = 0.0
        for step in 1...6 {
            time += 0.016
            let dy = CGFloat(step) * 20
            _ = gestures.update(touches: [a.offset(dy: dy), b.offset(dy: dy)], at: time)
        }
        _ = gestures.update(touches: [], at: time + 0.01)
        #expect(gestures.coastVelocity != nil)

        time += 0.01
        var coasted = 0.0
        var frames = 0
        while gestures.coastVelocity != nil, frames < 1000 {
            time += 1.0 / 60
            for case .scroll(_, let dy, _) in gestures.coast(at: time) { coasted += dy }
            frames += 1
        }
        #expect(coasted > 0)
        #expect(frames < 1000, "the coast must end")
    }

    private func run(_ glide: inout ScrollGlide, every interval: Double) -> (distance: Double, duration: Double) {
        var distance = 0.0, time = 0.0
        while !glide.isOver, time < 10 {
            time += interval
            distance += glide.advance(to: time).dy
        }
        return (distance, time)
    }

    /// Flicks recorded from a Mac's trackpad on macOS 27.3: the fingers'
    /// speed at the lift, then how far and how long the glide ran.
    @Test(arguments: [(933.0, 477.0, 0.58), (3508.0, 2212.0, 0.92), (5746.0, 3205.0, 1.02)])
    func aGlideGoesAboutAsFarAsARealTrackpads(lift: Double, distance: Double, duration: Double) {
        var glide = ScrollGlide(liftVelocity: CGVector(dx: 0, dy: lift))
        let ran = run(&glide, every: 1.0 / 120)
        #expect(abs(ran.distance - distance) < distance * 0.2)
        #expect(abs(ran.duration - duration) < 0.12)
    }

    /// A share of its speed each second: about 2.0 when fast, 4.9 when slow.
    @Test func aGlideSlowsFasterOnceItIsSlow() {
        func slowing(from lift: Double, at elapsed: Double) -> Double {
            var glide = ScrollGlide(liftVelocity: CGVector(dx: 0, dy: lift))
            _ = glide.advance(to: elapsed)
            let before = glide.velocity.dy
            _ = glide.advance(to: elapsed + 0.05)
            return log(before / glide.velocity.dy) / 0.05
        }
        #expect(abs(slowing(from: 30000, at: 0.2) - 2.0) < 0.1)
        #expect(abs(slowing(from: 800, at: 0.2) - 4.9) < 0.1)
    }

    /// A gentle flick's content leaves faster than the fingers were going.
    @Test func aGentleFlickTakesOff() {
        var glide = ScrollGlide(liftVelocity: CGVector(dx: 0, dy: 900))
        #expect(glide.velocity.dy > 900 * 1.3)
        _ = glide.advance(to: 10.0 / 120)
        #expect(glide.velocity.dy > 900 * 1.6)
    }

    @Test func aGlideKeepsItsDirection() {
        var glide = ScrollGlide(liftVelocity: CGVector(dx: -300, dy: 400))
        let step = glide.advance(to: 0.2)
        #expect(abs(step.dx / step.dy + 0.75) < 0.0001)
        #expect(step.dy > 0)
    }

    @Test func aGlideGoesTheSameWayAtAnyFrameRate() {
        var smooth = ScrollGlide(liftVelocity: CGVector(dx: 0, dy: 3000))
        var coarse = ScrollGlide(liftVelocity: CGVector(dx: 0, dy: 3000))
        let fine = run(&smooth, every: 1.0 / 120)
        let rough = run(&coarse, every: 1.0 / 30)
        #expect(abs(fine.distance - rough.distance) < 1)
    }

    @Test func aCoastCoversTheGlidesWholeDistance() throws {
        var gestures = TrackpadGestures()
        var time = flick(&gestures) + 0.008
        _ = gestures.update(touches: [], at: time)
        let lift = time
        var coasted = 0.0
        var steps: [Double] = []
        while gestures.coastVelocity != nil, time < 10 {
            time += 1.0 / 120
            for case .scroll(_, let dy, _) in gestures.coast(at: time) where dy != 0 {
                coasted += dy
                steps.append(dy)
            }
        }
        #expect(coasted > 100)
        #expect(time - lift > 0.3)
        // Stops short, as the trackpad's does, not by creeping to nothing.
        #expect(try #require(steps.last) > 1)
    }

    /// A frame that comes late makes up the ground.
    @Test func aCoastKeepsToItsCurveAcrossAStall() throws {
        func coasted(at times: [Double]) -> Double {
            var gestures = TrackpadGestures()
            let lift = flick(&gestures) + 0.008
            _ = gestures.update(touches: [], at: lift)
            var total = 0.0
            for elapsed in times {
                for case .scroll(_, let dy, _) in gestures.coast(at: lift + elapsed) { total += dy }
            }
            return total
        }
        let steady = coasted(at: stride(from: 0.01, through: 0.3, by: 0.01).map { $0 })
        #expect(abs(coasted(at: [0.01, 0.02, 0.3]) - steady) < 0.5)
    }

    @Test func aStoppedScrollDoesNotCoast() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 40), b.offset(dy: 40)], at: 0.05)
        _ = gestures.update(touches: [], at: 0.5)
        #expect(gestures.coastVelocity == nil)
    }

    @Test func touchingAgainStopsACoast() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 40), b.offset(dy: 40)], at: 0.016)
        _ = gestures.update(touches: [], at: 0.02)
        #expect(gestures.coastVelocity != nil)
        _ = gestures.update(touches: [a], at: 0.1)
        #expect(gestures.coastVelocity == nil)
    }

    /// Tap, then touch again to move the pointer, a beat later than a double tap.
    @Test func aTouchABeatAfterATapOnlyPoints() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.33)
        let ops = gestures.update(touches: [a.offset(dx: 30)], at: 0.6)
        #expect(!ops.contains(.press))
        if case .move = ops.first {} else { Issue.record("expected a move, got \(ops)") }
    }

    /// Under the tap slop for longer than the hold, but never at rest.
    @Test func aFingerSettingOffSlowlyAfterATapOnlyPoints() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        var ops: [PointerOp] = []
        for frame in 1...15 {
            let elapsed = Double(frame) / 60
            ops += gestures.update(touches: [a.offset(dx: 55 * elapsed)], at: 0.2 + elapsed)
        }
        #expect(!ops.isEmpty)
        #expect(!ops.contains(.press))
    }

    @Test func aHeldFingerThatRollsALittleStillDrags() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        _ = gestures.update(touches: [], at: 0.08)
        _ = gestures.update(touches: [a], at: 0.2)
        _ = gestures.update(touches: [a.offset(dx: 3)], at: 0.24)
        #expect(gestures.update(touches: [a.offset(dx: 20)], at: 0.4).first == .press)
    }

    @Test func aSwipesGainDoesNotOutlastAPause() throws {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a], at: 0)
        for step in 1...6 { _ = gestures.update(touches: [a.offset(dx: CGFloat(step) * 25)], at: Double(step) / 60) }
        let ops = gestures.update(touches: [a.offset(dx: 152)], at: 0.6)
        guard case .move(let dx, _) = try #require(ops.first) else { return }
        #expect(dx < 2 * 1.2, "a 2pt correction, at the slow gain")
    }

    @Test func theSameSwipeTravelsAsFarAtEitherTouchRate() {
        func distance(rate: Int) -> Double {
            var gestures = TrackpadGestures()
            _ = gestures.update(touches: [a], at: 0)
            var total = 0.0
            for frame in 1...(rate / 5) {
                let time = Double(frame) / Double(rate)
                // Speeding up all the way, to 1200 pt/s.
                for case .move(let dx, _) in gestures.update(touches: [a.offset(dx: 3000 * time * time)], at: time) {
                    total += dx
                }
            }
            return total
        }
        #expect(abs(distance(rate: 60) / distance(rate: 120) - 1) < 0.05)
    }

    @Test func fastScrollsTravelFurtherThanSlowOnes() {
        func gain(speed: CGFloat) -> Double {
            var gestures = TrackpadGestures()
            _ = gestures.update(touches: [a, b], at: 0)
            var total = 0.0
            for frame in 1...12 {
                let dy = speed * CGFloat(frame) / 60
                for case .scroll(_, let sent, _) in gestures.update(touches: [a.offset(dy: dy), b.offset(dy: dy)], at: Double(frame) / 60) {
                    total += sent
                }
            }
            return total / (speed * 12 / 60)
        }
        let tuning = TrackpadGestures.Tuning()
        #expect(abs(gain(speed: 150) - tuning.scrollGain) < 0.001)
        #expect(abs(gain(speed: 500) - tuning.scrollGain) < 0.001)
        #expect(gain(speed: 1500) > tuning.scrollGain * 1.5)
        #expect(gain(speed: 9000) <= tuning.maximumScrollGain + 0.001)
    }

    /// As a trackpad's does: faster than the last of the scroll was sent at.
    @Test func aCoastTakesOffFromTheScrollsSpeed() throws {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        var last = 0.0
        for frame in 1...8 {
            let dy = CGFloat(frame) * 25
            for case .scroll(_, let sent, _) in gestures.update(touches: [a.offset(dy: dy), b.offset(dy: dy)], at: Double(frame) / 60) { last = sent }
        }
        _ = gestures.update(touches: [], at: 8.0 / 60 + 0.008)
        let coast = try #require(gestures.coastVelocity)
        let scrolling = last * 60
        #expect(coast.dy > scrolling * 1.2)
        #expect(coast.dy < scrolling * 1.7)
    }

    /// The second finger stays on the glass, still, after the first has gone.
    @Test func aFlickCoastsWhenTheLastFingerStopsBeforeLifting() {
        var gestures = TrackpadGestures()
        let time = flick(&gestures)
        _ = gestures.update(touches: [a.offset(dy: 120)], at: time + 0.008)
        _ = gestures.update(touches: [a.offset(dy: 121)], at: time + 0.024)
        _ = gestures.update(touches: [], at: time + 0.095)
        #expect(gestures.coastVelocity != nil)
    }

    @Test func fingersThatStopBeforeLiftingApartDoNotCoast() {
        var gestures = TrackpadGestures()
        let time = flick(&gestures)
        _ = gestures.update(touches: [a.offset(dy: 120)], at: time + 0.2)
        _ = gestures.update(touches: [], at: time + 0.21)
        #expect(gestures.coastVelocity == nil)
    }

    @Test func aTapThatCatchesACoastDoesNotClick() {
        var gestures = TrackpadGestures()
        let time = flick(&gestures)
        _ = gestures.update(touches: [], at: time + 0.01)
        _ = gestures.update(touches: [a], at: time + 0.1)
        #expect(gestures.coastVelocity == nil)
        #expect(gestures.update(touches: [], at: time + 0.18).isEmpty)
        _ = gestures.update(touches: [a], at: time + 0.4)
        #expect(gestures.update(touches: [], at: time + 0.48) == [.click(.left, count: 1)])
    }

    @Test func aTapOnANearlyStoppedCoastClicks() throws {
        var gestures = TrackpadGestures()
        var time = flick(&gestures) + 0.01
        _ = gestures.update(touches: [], at: time)
        while let velocity = gestures.coastVelocity, hypot(velocity.dx, velocity.dy) >= 250 {
            time += 1.0 / 60
            _ = gestures.coast(at: time)
        }
        try #require(gestures.coastVelocity != nil)
        _ = gestures.update(touches: [a], at: time)
        #expect(gestures.update(touches: [], at: time + 0.08) == [.click(.left, count: 1)])
    }

    @Test func losingOneFingerToTheSystemIsNotATap() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        gestures.ruleOutTap()
        _ = gestures.update(touches: [a], at: 0.05)
        #expect(gestures.update(touches: [], at: 0.1).isEmpty)
    }
}

/// Fingers off the surface: the second of a scroll counts, one on its own
/// is left to whatever it touched.
struct TrackpadTouchAdmissionTests {
    @Test func aFingerOnTheSurfaceIsActedOn() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface)], at: 0)
        #expect(admission.active == [1])
    }

    @Test(arguments: [TrackpadTouchAdmission<Int>.Place.beside, .away])
    func aFingerAloneOffTheSurfaceIsLeftAlone(_ place: TrackpadTouchAdmission<Int>.Place) {
        var admission = TrackpadTouchAdmission<Int>()
        #expect(!admission.claims(onSurface: false))
        admission.began([(1, place)], at: 0)
        #expect(admission.active.isEmpty)
        let wasActedOn = admission.cancelled([1])
        #expect(!wasActedOn, "the pager taking it changes nothing here")
    }

    @Test func aFingerBesideTheSurfaceJoinsOneAlreadyOnItWhenever() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface)], at: 0)
        #expect(admission.claims(onSurface: false))
        admission.began([(2, .beside)], at: 3)
        #expect(admission.active == [1, 2])
    }

    @Test func aFingerElsewhereJoinsOnlyIfTheyLandedTogether() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface)], at: 0)
        admission.began([(2, .away)], at: 0.08)
        #expect(admission.active == [1, 2])

        admission.reset()
        admission.began([(1, .surface)], at: 0)
        admission.began([(2, .away)], at: 0.6)
        #expect(admission.active == [1], "a finger resting on the trackpad doesn't take a tap somewhere else")
    }

    @Test(arguments: [TrackpadTouchAdmission<Int>.Place.beside, .away])
    func theOneOffTheSurfaceCanLandFirst(_ place: TrackpadTouchAdmission<Int>.Place) {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, place)], at: 0)
        admission.began([(2, .surface)], at: 0.05)
        #expect(admission.active == [1, 2])
    }

    @Test func bothCanLandInTheSameMoment() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .beside), (2, .surface)], at: 0)
        #expect(admission.active == [1, 2])
    }

    /// The hand holding the phone, not the first finger of a scroll.
    @Test func aFingerLongOffTheSurfaceDoesNotJoin() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .beside)], at: 0)
        admission.began([(2, .surface)], at: 2)
        #expect(admission.active == [2])
        admission.ended([2])
        admission.began([(3, .surface)], at: 2.1)
        #expect(admission.active == [3], "nor on a later touch")
    }

    @Test func aFingerAlreadySwipingPagesIsNotTaken() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .away)], at: 0)
        admission.began([(2, .surface)], at: 0.05, adoptsWaiting: false)
        #expect(admission.active == [2])
    }

    @Test func aLateThirdFingerIsLeftOutForAsLongAsItIsDown() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface)], at: 0)
        admission.began([(2, .surface)], at: 0.03)
        admission.began([(3, .surface)], at: 0.5)
        #expect(admission.active == [1, 2])
        #expect(admission.extra == [3])
        #expect(admission.claims(onSurface: false))

        admission.ended([1])
        #expect(admission.active == [2], "it doesn't step in for one that lifts")
        admission.ended([2])
        #expect(admission.claims(onSurface: false), "nor is it handed to the pager")
        admission.began([(4, .surface)], at: 1)
        #expect(admission.active == [4], "a finger can still point while it rests")
        admission.ended([3, 4])
        #expect(admission.extra.isEmpty)
    }

    @Test func aThirdFingerElsewhereIsNotTaken() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface)], at: 0)
        admission.began([(2, .surface)], at: 0.03)
        admission.began([(3, .away)], at: 0.06)
        #expect(admission.active == [1, 2])
        #expect(admission.extra.isEmpty)
    }

    /// The fingers of one hand, for a three- or four-finger gesture.
    @Test func threeOrFourLandingTogetherAllCount() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface), (2, .surface)], at: 0)
        admission.began([(3, .surface)], at: 0.04)
        admission.began([(4, .beside)], at: 0.09)
        #expect(admission.active == [1, 2, 3, 4])
        admission.began([(5, .surface)], at: 0.1)
        #expect(admission.extra == [5])
    }

    /// Two fingers already scrolling: a third isn't part of that, however
    /// soon it lands.
    @Test func aThirdFingerIsLeftOutOnceTheGestureHasSettled() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface), (2, .surface)], at: 0)
        admission.began([(3, .surface)], at: 0.05, most: 2)
        #expect(admission.active == [1, 2])
        #expect(admission.extra == [3])
    }

    @Test func liftingAndCancelling() {
        var admission = TrackpadTouchAdmission<Int>()
        admission.began([(1, .surface), (2, .beside)], at: 0)
        admission.ended([2])
        admission.began([(3, .surface)], at: 0.1)
        #expect(admission.active == [1, 3])
        let wasActedOn = admission.cancelled([1])
        #expect(wasActedOn)
        #expect(admission.active == [3], "the fingers still down carry on")
    }
}

/// The surface shares the key pad's footprint, which gives up cap size on a
/// short page rather than running under the volume row.
@MainActor
struct TrackpadSurfaceSizeTests {
    @Test func aRoomyPageGetsTheFullSize() {
        #expect(TrackpadControl.stackedSize(in: CGSize(width: 390, height: 600), scale: 1) == CGSize(width: 284, height: 384))
        #expect(TrackpadControl.stackedSize(in: CGSize(width: 800, height: 900), scale: 1.4)
            == CGSize(width: 3 * 84 * 1.4 + 32, height: 4 * 84 * 1.4 + 48))
    }

    @Test func aShortPageShrinksItInProportion() {
        // (320 - 48) / 4 = 68pt caps.
        #expect(TrackpadControl.stackedSize(in: CGSize(width: 390, height: 320), scale: 1) == CGSize(width: 3 * 68 + 32, height: 320))
    }

    @Test func itNeverGoesBelowTheKeyPadsSmallestCap() {
        #expect(TrackpadControl.stackedSize(in: CGSize(width: 390, height: 100), scale: 1) == CGSize(width: 3 * 44 + 32, height: 4 * 44 + 48))
    }
}

struct PointerScriptTests {
    @Test func setupStaysWithinTheTransportsLimits() {
        for statement in PointerScript.setupStatements {
            #expect(statement.utf8.count < 900, "the PTY truncates lines near 1024 bytes")
            #expect(!statement.contains("\n"))
            let isASCII = statement.unicodeScalars.allSatisfy { $0.isASCII }
            #expect(isASCII)
        }
    }

    @Test func opsBecomeOneLineOfCalls() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        let line = PointerScript.line(
            for: [.move(dx: 1.5, dy: -2), .click(.left, count: 2), .click(.right, count: 1)],
            held: &held,
            scrollRemainder: &remainder,
            open: &open
        )
        #expect(line == "TP.m(1.50,-2.00,0);TP.c(0,2);TP.c(1,1)")
    }

    @Test func movesDuringADragPostAsDrags() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        let first = PointerScript.line(for: [.press, .move(dx: 3, dy: 0)], held: &held, scrollRemainder: &remainder, open: &open)
        #expect(first == "TP.b(1);TP.m(3.00,0.00,1)")
        #expect(held)
        let second = PointerScript.line(for: [.move(dx: 1, dy: 1), .release, .move(dx: 1, dy: 0)], held: &held, scrollRemainder: &remainder, open: &open)
        #expect(second == "TP.m(1.00,1.00,1);TP.b(0);TP.m(1.00,0.00,0)")
        #expect(!held)
    }

    @Test func scrollFractionsCarryOver() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        #expect(PointerScript.line(for: [.scroll(dx: 0, dy: 0.6, phase: .began)], held: &held, scrollRemainder: &remainder, open: &open) == nil)
        #expect(
            PointerScript.line(for: [.scroll(dx: 0, dy: 0.6, phase: .changed)], held: &held, scrollRemainder: &remainder, open: &open) == "TP.s(0,1,1,0)",
            "the first whole pixel is what begins the scroll"
        )
        #expect(abs(remainder.dy - 0.2) < 0.0001)
        #expect(PointerScript.line(for: [.scroll(dx: -2.5, dy: 0, phase: .changed)], held: &held, scrollRemainder: &remainder, open: &open) == "TP.s(-2,0,2,0)")
    }

    @Test func aScrollSaysWhereItIsInItsLife() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        let ops: [PointerOp] = [
            .scroll(dx: 0, dy: 12, phase: .began), .scroll(dx: 3, dy: 4, phase: .changed), .scroll(dx: 0, dy: 0, phase: .ended),
            .scroll(dx: 0, dy: 9, phase: .coastBegan), .scroll(dx: 0, dy: 5, phase: .coasting), .scroll(dx: 0, dy: 0, phase: .coastEnded),
        ]
        let line = PointerScript.line(for: ops, held: &held, scrollRemainder: &remainder, open: &open)
        #expect(line == "TP.s(0,12,1,0);TP.s(3,4,2,0);TP.s(0,0,4,0);TP.s(0,9,0,1);TP.s(0,5,0,2);TP.s(0,0,0,3)")
        #expect(open.isEmpty)
    }

    /// The Mac never heard it begin, so the first step it hears has to.
    @Test func aStepWithNoBeginningBeginsTheGesture() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        #expect(PointerScript.line(for: [.scroll(dx: 0, dy: 5, phase: .changed)], held: &held, scrollRemainder: &remainder, open: &open) == "TP.s(0,5,1,0)")
        #expect(PointerScript.line(for: [.magnify(0.02, phase: .changed)], held: &held, scrollRemainder: &remainder, open: &open) == "TP.g(8,0,1);TP.g(8,0.02000,2)")
        #expect(PointerScript.line(for: [.rotate(0, phase: .ended)], held: &held, scrollRemainder: &remainder, open: &open) == nil, "nothing to end")
        #expect(PointerScript.line(for: [.scroll(dx: 0, dy: 0, phase: .ended)], held: &held, scrollRemainder: &remainder, open: &open) == "TP.s(0,0,4,0)")
        #expect(
            PointerScript.line(for: [.scroll(dx: 0, dy: 0, phase: .coastEnded)], held: &held, scrollRemainder: &remainder, open: &open) == "TP.s(0,0,0,3)",
            "a coast's end goes even with none begun: it stops a scroll view's own glide"
        )
    }

    @Test func pinchAndRotateBecomeCalls() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        let line = PointerScript.line(
            for: [.magnify(0.1, phase: .began), .magnify(-0.004, phase: .changed), .magnify(0, phase: .ended),
                  .rotate(2.5, phase: .began), .rotate(0, phase: .ended)],
            held: &held,
            scrollRemainder: &remainder,
            open: &open
        )
        #expect(line == "TP.g(8,0,1);TP.g(8,0.10000,2);TP.g(8,-0.00400,2);TP.g(8,0,4);TP.g(5,0,1);TP.g(5,2.50000,2);TP.g(5,0,4)")
    }

    @Test func stepsOfOneGestureMerge() {
        let began = PointerOp.scroll(dx: 1, dy: 2, phase: .began)
        #expect(began.merged(with: .scroll(dx: 1, dy: 1, phase: .changed)) == .scroll(dx: 2, dy: 3, phase: .began))
        #expect(began.merged(with: .scroll(dx: 0, dy: 0, phase: .ended)) == nil, "an ending is never folded away")
        #expect(PointerOp.scroll(dx: 0, dy: 0, phase: .ended).merged(with: .scroll(dx: 1, dy: 1, phase: .coastBegan)) == nil)
        #expect(PointerOp.scroll(dx: 1, dy: 0, phase: .changed).merged(with: .scroll(dx: 1, dy: 0, phase: .coasting)) == nil)
        let zoom = PointerOp.magnify(0.1, phase: .changed).merged(with: .magnify(0.1, phase: .changed))
        guard case .magnify(let amount, .changed)? = zoom else {
            Issue.record("expected a merged zoom, got \(String(describing: zoom))")
            return
        }
        #expect(abs(amount - 0.21) < 1e-9, "two steps of a tenth compound")
        #expect(PointerOp.rotate(2, phase: .began).merged(with: .rotate(3, phase: .changed)) == .rotate(5, phase: .began))
        #expect(PointerOp.magnify(0, phase: .ended).merged(with: .magnify(0.1, phase: .changed)) == nil)
    }

    @Test func numbersUseAPeriodWhateverTheLocale() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        var open = OpenGestures()
        let line = PointerScript.line(for: [.move(dx: 0.25, dy: 10)], held: &held, scrollRemainder: &remainder, open: &open)
        #expect(line == "TP.m(0.25,10.00,0)")
    }

    @Test func setupRidesAsLinesOrAsOne() {
        let streaming = PointerScript.command("TP.c(0,1)", includingSetup: true, keepsState: true)
        #expect(streaming.components(separatedBy: "\n").count == PointerScript.setupStatements.count + 1)
        let legacy = PointerScript.command("TP.c(0,1)", includingSetup: true, keepsState: false)
        #expect(!legacy.contains("\n"))
        #expect(legacy.hasSuffix(";TP.c(0,1)"))
        #expect(PointerScript.command("TP.c(0,1)", includingSetup: false, keepsState: true) == "TP.c(0,1)")
    }
}

@MainActor
struct RemotePointerTests {
    /// Records each script as it's handed over, so the order is the order
    /// submitted, and answers it: with the next of `replies`, or success.
    /// With `holdsReplies`, answers wait until `releaseAll()`.
    @MainActor
    final class Recorder {
        var scripts: [String] = []
        var replies: [Result<String, Error>] = []
        var holdsReplies = false
        private var held: [() -> Void] = []

        func run(_ script: String, _ done: @escaping @MainActor (Result<String, Error>) -> Void) {
            scripts.append(script)
            let reply = replies.isEmpty ? .success(PointerScript.successOutput) : replies.removeFirst()
            let answer = { done(reply) }
            if holdsReplies {
                held.append(answer)
            } else {
                Task { @MainActor in answer() }
            }
        }

        func releaseAll() {
            holdsReplies = false
            let waiting = held
            held.removeAll()
            waiting.forEach { $0() }
        }
    }

    /// Time, advanced by hand so frame pacing is deterministic.
    final class Clock {
        var now: CFTimeInterval = 100
        func nextFrame() { now += 1.0 / 60 }
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func makePointer(_ clock: Clock) -> RemotePointer {
        RemotePointer(now: { clock.now }, ticks: false)
    }

    @Test func setupGoesWithTheFirstCommandOnly() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.click(.left, count: 1)], keepsState: true, via: recorder.run)
        clock.nextFrame()
        // Sent before the first reply: it runs behind the setup anyway.
        pointer.send([.click(.left, count: 1)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 2)
        #expect(recorder.scripts[0].hasPrefix(PointerScript.setupStatements[0]))
        #expect(recorder.scripts[1] == "TP.c(0,1)")
    }

    @Test func oneSendPerFrame() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        pointer.send([.move(dx: 2, dy: 0)], keepsState: true, via: recorder.run)
        pointer.send([.move(dx: 3, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 1, "the same frame: the rest waits and merges")
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.count == 2)
        #expect(recorder.scripts[1] == "TP.m(5.00,0.00,0)")
    }

    @Test func thePipelineHoldsFourAndMergesTheRest() async {
        let recorder = Recorder()
        recorder.holdsReplies = true
        let clock = Clock()
        let pointer = makePointer(clock)
        for _ in 0..<8 {
            pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
            clock.nextFrame()
            pointer.pump()
        }
        await settle()
        #expect(recorder.scripts.count == SSHClient.pointerCommandsInFlight)
        recorder.releaseAll()
        await settle()
        #expect(recorder.scripts.count == SSHClient.pointerCommandsInFlight + 1)
        #expect(recorder.scripts.last == "TP.m(4.00,0.00,0)")
    }

    @Test func legacyKeepsOneInFlightAndCarriesSetupEveryTime() async {
        let recorder = Recorder()
        recorder.holdsReplies = true
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.click(.left, count: 1)], keepsState: false, via: recorder.run)
        clock.nextFrame()
        pointer.send([.click(.right, count: 1)], keepsState: false, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 1, "per-call interpreters could finish out of order")
        recorder.releaseAll()
        await settle()
        #expect(recorder.scripts.count == 2)
        #expect(recorder.scripts.allSatisfy { $0.hasPrefix(PointerScript.setupStatements[0]) })
        #expect(recorder.scripts[1].hasSuffix("TP.c(1,1)"))
    }

    @Test func aScriptErrorBringsTheSetupBack() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.click(.left, count: 1)], keepsState: true, via: recorder.run)
        await settle()
        recorder.replies = [.success("Error: ReferenceError: Can't find variable: TP")]
        clock.nextFrame()
        pointer.send([.move(dx: 2, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 3)
        #expect(recorder.scripts[1] == "TP.m(2.00,0.00,0)")
        #expect(recorder.scripts[2].hasPrefix(PointerScript.setupStatements[0]))
        #expect(recorder.scripts[2].hasSuffix("TP.m(1.00,0.00,0)"))
    }

    @Test func aLostReleaseIsRestatedAndStaleMovesDropped() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.press, .move(dx: 5, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        recorder.replies = [.failure(SSHError.channelError("Connection closed"))]
        clock.nextFrame()
        pointer.send([.move(dx: 5, dy: 0), .release], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 2)
        clock.nextFrame()
        pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 3)
        #expect(recorder.scripts[2].hasPrefix(PointerScript.setupStatements[0]), "a fresh interpreter may follow")
        #expect(recorder.scripts[2].hasSuffix("TP.b(0);TP.m(1.00,0.00,0)"))
    }

    @Test func aDeadConnectionDoesNotSpin() async {
        let recorder = Recorder()
        recorder.replies = Array(repeating: .failure(SSHError.channelError("Controller not active")), count: 50)
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.press, .move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        clock.nextFrame()
        pointer.send([.move(dx: 1, dy: 0), .release, .move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        for _ in 0..<5 {
            clock.nextFrame()
            pointer.pump()
            await settle()
        }
        // Both batches went out before either failed. The release is then
        // tried on its own a few times and no more.
        #expect(recorder.scripts.count == 5)
        #expect(recorder.scripts[2...].allSatisfy { $0.hasSuffix("TP.b(0)") })
    }

    /// The press's command is lost and the finger lifts. Restating the press
    /// ahead of the release would click where nobody tapped.
    @Test func aLostPressFollowedByItsReleaseDoesNotClick() async {
        let recorder = Recorder()
        recorder.replies = [.failure(SSHError.timeout)]
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.press, .move(dx: 5, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.send([.release], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 2)
        #expect(recorder.scripts[1].hasSuffix("\nTP.b(0)"), "got \(recorder.scripts[1].suffix(40))")
    }

    /// The finger has lifted, so no later command would carry the release.
    @Test func aLostReleaseGoesAgainOnItsOwn() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.press], keepsState: true, via: recorder.run)
        await settle()
        recorder.replies = [.failure(SSHError.timeout)]
        clock.nextFrame()
        pointer.send([.release], keepsState: true, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.count == 3)
        #expect(recorder.scripts[2].hasSuffix("TP.b(0)"))
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.count == 3, "it landed, so it isn't sent again")
    }

    /// The Mac may have heard the scroll begin and not end, which would hold
    /// an app mid-bounce.
    @Test func aScrollLostMidwayIsEndedAndBegunAgain() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.scroll(dx: 0, dy: 10, phase: .began)], keepsState: true, via: recorder.run)
        await settle()
        recorder.replies = [.failure(SSHError.timeout)]
        clock.nextFrame()
        pointer.send([.scroll(dx: 0, dy: 5, phase: .changed)], keepsState: true, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.send([.scroll(dx: 0, dy: 7, phase: .changed)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 3)
        #expect(recorder.scripts[2].hasSuffix("TP.s(0,0,4,0);TP.s(0,0,0,3);TP.s(0,7,1,0)"), "got \(recorder.scripts[2].suffix(60))")
    }

    /// Nothing more comes from the fingers, so nothing else would carry it.
    @Test(arguments: [true, false])
    func aLostEndingGoesAgainOnItsOwn(_ keepsState: Bool) async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.magnify(0.1, phase: .began)], keepsState: keepsState, via: recorder.run)
        await settle()
        recorder.replies = [.failure(SSHError.timeout)]
        clock.nextFrame()
        pointer.send([.magnify(0, phase: .ended)], keepsState: keepsState, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.count == 3)
        #expect(recorder.scripts[2].hasSuffix("TP.g(8,0,4)"))
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.count == 3, "it landed, so it isn't sent again")
    }

    @Test func gestureStepsMergeBetweenSendsButEndingsDoNot() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        pointer.send([.scroll(dx: 0, dy: 4, phase: .began), .scroll(dx: 0, dy: 3, phase: .changed)], keepsState: true, via: recorder.run)
        pointer.send([.scroll(dx: 0, dy: 0, phase: .ended), .scroll(dx: 0, dy: 6, phase: .coastBegan), .scroll(dx: 0, dy: 5, phase: .coasting)], keepsState: true, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.last == "TP.s(0,7,1,0);TP.s(0,0,4,0);TP.s(0,11,0,1)")
    }

    /// Compatibility builds a fresh interpreter per command and sends one at
    /// a time; the same recovery has to hold there.
    @Test func aLostReleaseGoesAgainOnCompatibilityToo() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.press], keepsState: false, via: recorder.run)
        await settle()
        recorder.replies = [.failure(SSHError.timeout)]
        clock.nextFrame()
        pointer.send([.release], keepsState: false, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.pump()
        await settle()
        #expect(recorder.scripts.count == 3)
        #expect(recorder.scripts[2].hasPrefix(PointerScript.setupStatements[0]))
        #expect(recorder.scripts[2].hasSuffix(";TP.b(0)"))
    }

    /// A reconnect has a new interpreter, which nothing tells this sender
    /// about unless a command fails first. Without the setup the first tap
    /// after it would be a ReferenceError.
    @Test func aNewConnectionGetsTheSetupAgain() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        pointer.connectionChanged()
        clock.nextFrame()
        pointer.send([.click(.left, count: 1)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.count == 2)
        #expect(recorder.scripts[1].hasPrefix(PointerScript.setupStatements[0]))
        #expect(recorder.scripts[1].hasSuffix("TP.c(0,1)"))
    }

    @Test func aScriptErrorOnAButtonChangeRestatesIt() async {
        let recorder = Recorder()
        let clock = Clock()
        let pointer = makePointer(clock)
        pointer.send([.move(dx: 1, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        recorder.replies = [.success("Error: ReferenceError: Can't find variable: TP")]
        clock.nextFrame()
        pointer.send([.press], keepsState: true, via: recorder.run)
        await settle()
        clock.nextFrame()
        pointer.send([.move(dx: 2, dy: 0)], keepsState: true, via: recorder.run)
        await settle()
        #expect(recorder.scripts.last?.hasSuffix("TP.b(1);TP.m(2.00,0.00,1)") == true)
    }
}

private extension PointerOp {
    var isClickForTest: Bool {
        if case .click = self { return true }
        return false
    }
}

private extension CGPoint {
    func offset(dx: CGFloat = 0, dy: CGFloat = 0) -> CGPoint {
        CGPoint(x: x + dx, y: y + dy)
    }
}

@MainActor
struct StreamingPointerTests {
    final class FakeStream: PointerStreaming {
        var written = ""
        var closed = false
        func write(_ text: String) { written += text }
        func close() { closed = true }
    }

    /// Hands out fake streams and keeps their callbacks, so a test can play
    /// the Mac's side.
    final class Opener {
        var streams: [FakeStream] = []
        var lineHandlers: [@Sendable (String) -> Void] = []
        var closeHandlers: [@Sendable () -> Void] = []
        var available = true

        var open: StreamingPointer.Open {
            { [self] command, onLine, onClose in
                guard available else { return nil }
                #expect(command == PointerStreamScript.launchCommand)
                let stream = FakeStream()
                streams.append(stream)
                lineHandlers.append(onLine)
                closeHandlers.append(onClose)
                return stream
            }
        }
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func withoutAStreamTheCallerSendsAnotherWay() {
        let opener = Opener()
        opener.available = false
        let pointer = StreamingPointer()
        #expect(!pointer.send([.click(.left, count: 1)], at: 1, via: opener.open))
    }

    @Test func opsGoAsTimestampedLinesInOrder() async throws {
        let opener = Opener()
        let pointer = StreamingPointer()
        pointer.prepare(via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        #expect(pointer.send([.move(dx: 1.5, dy: -2), .click(.right, count: 1)], at: 2.5, via: opener.open))
        #expect(pointer.send([.press, .scroll(dx: 0, dy: 3, phase: .changed), .release], at: 2.6, via: opener.open))
        let stream = try #require(opener.streams.first)
        #expect(opener.streams.count == 1)
        #expect(stream.written == "m 2500.0 1.50 -2.00\nc 2500.0 1 1\nd 2600.0\ns 2600.0 0.00 3.00 2\nu 2600.0\n")
    }

    @Test func aStreamReplacedMidDragHearsTheButtonFirst() async throws {
        let opener = Opener()
        let pointer = StreamingPointer(now: { 5 })
        _ = pointer.send([.press], at: 1, via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        opener.closeHandlers[0]()
        await settle()
        _ = pointer.send([.move(dx: 2, dy: 0)], at: 2, via: opener.open)
        opener.lineHandlers[1]("r")
        await settle()
        let replacement = try #require(opener.streams.last)
        #expect(opener.streams.count == 2)
        #expect(replacement.written == "d 5000.0\nm 5000.0 2.00 0.00\n")
    }

    @Test func twoFailedStartsHandOverToCommands() async {
        let opener = Opener()
        let pointer = StreamingPointer()
        for attempt in 0..<2 {
            #expect(pointer.send([.click(.left, count: 1)], at: 1, via: opener.open))
            opener.closeHandlers[attempt]()
            await settle()
        }
        #expect(!pointer.send([.click(.left, count: 1)], at: 1, via: opener.open))
        #expect(opener.streams.count == 2)
    }

    @Test func aStreamThatStartedDoesNotCountAsAFailure() async {
        let opener = Opener()
        let pointer = StreamingPointer()
        for attempt in 0..<3 {
            _ = pointer.send([.click(.left, count: 1)], at: 1, via: opener.open)
            opener.lineHandlers[attempt]("r")
            await settle()
            opener.closeHandlers[attempt]()
            await settle()
        }
        #expect(pointer.send([.click(.left, count: 1)], at: 1, via: opener.open))
    }

    @Test func aLateCloseFromAnOldStreamIsIgnored() async throws {
        let opener = Opener()
        let pointer = StreamingPointer()
        pointer.prepare(via: opener.open)
        pointer.close()
        pointer.prepare(via: opener.open)
        #expect(opener.streams[0].closed)
        opener.closeHandlers[0]()
        await settle()
        opener.lineHandlers[1]("r")
        await settle()
        _ = pointer.send([.click(.left, count: 1)], at: 1, via: opener.open)
        #expect(opener.streams.count == 2, "the open stream is still the second")
        #expect(try #require(opener.streams.last).written == "c 1000.0 0 1\n")
    }

    @Test func gesturesGoAsLinesWithTheirPhase() async throws {
        let opener = Opener()
        let pointer = StreamingPointer()
        pointer.prepare(via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        _ = pointer.send([.scroll(dx: 0, dy: 3, phase: .began), .scroll(dx: 0, dy: 0, phase: .ended)], at: 1, via: opener.open)
        _ = pointer.send([.scroll(dx: 2, dy: 0, phase: .coastBegan), .scroll(dx: 1, dy: 0, phase: .coasting), .scroll(dx: 0, dy: 0, phase: .coastEnded)], at: 1.1, via: opener.open)
        _ = pointer.send([.magnify(0.0125, phase: .began), .magnify(0, phase: .ended)], at: 1.2, via: opener.open)
        _ = pointer.send([.rotate(-1.5, phase: .changed)], at: 1.3, via: opener.open)
        let stream = try #require(opener.streams.first)
        #expect(stream.written == """
            s 1000.0 0.00 3.00 1
            s 1000.0 0.00 0.00 4
            s 1100.0 2.00 0.00 5
            s 1100.0 1.00 0.00 6
            s 1100.0 0.00 0.00 7
            z 1200.0 0.01250 1
            z 1200.0 0.00000 4
            o 1300.0 -1.50000 2

            """)
    }

    @Test func touchesBeforeTheMacIsReadyGoAsOneCatchUp() async throws {
        let opener = Opener()
        let pointer = StreamingPointer(now: { 9 })
        pointer.prepare(via: opener.open)
        _ = pointer.send([.move(dx: 1, dy: 2), .move(dx: 3, dy: -1)], at: 1, via: opener.open)
        _ = pointer.send([.move(dx: 1, dy: 0), .click(.left, count: 1)], at: 1.1, via: opener.open)
        _ = pointer.send([.scroll(dx: 0, dy: 4, phase: .began), .scroll(dx: 0, dy: 1, phase: .changed), .move(dx: 2, dy: 2)], at: 1.2, via: opener.open)
        let stream = try #require(opener.streams.first)
        #expect(stream.written.isEmpty)
        opener.lineHandlers[0]("r")
        await settle()
        // A keep-alive may already have followed: the scroll is still open.
        #expect(stream.written.hasPrefix("m 9000.0 5.00 1.00\nc 9000.0 0 1\ns 9000.0 0.00 5.00 1\nm 9000.0 2.00 2.00\n"))
        _ = pointer.send([.move(dx: 1, dy: 1)], at: 9.5, via: opener.open)
        #expect(stream.written.hasSuffix("m 9500.0 1.00 1.00\n"), "once ready, ops go as they come")
    }

    /// A write counts as use to the connection's heartbeat.
    @Test func onlyAStreamInUseKeepsWriting() async throws {
        final class Clock { var time: CFTimeInterval = 10 }
        let clock = Clock()
        let opener = Opener()
        let pointer = StreamingPointer(now: { clock.time })
        pointer.prepare(via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        let stream = try #require(opener.streams.first)
        for later in [0.3, 5, 60, 600] {
            clock.time = 10 + later
            pointer.keepAliveTick()
        }
        #expect(stream.written.isEmpty, "idle, it says nothing")

        clock.time = 700
        _ = pointer.send([.press], at: 700, via: opener.open)
        clock.time = 700.3
        pointer.keepAliveTick()
        #expect(stream.written.hasPrefix("d 700000.0\nk 700300.0\n"))
        clock.time = 701
        _ = pointer.send([.release], at: 701, via: opener.open)
        stream.written = ""
        clock.time = 760
        pointer.keepAliveTick()
        #expect(stream.written.isEmpty, "nor once the button is up again")
    }

    /// The connection drops mid-drag and the finger lifts with no stream to
    /// hear it. The next stream must not be told the button is down.
    @Test func aReleaseSentAnotherWayIsNotForgotten() async throws {
        let opener = Opener()
        let pointer = StreamingPointer(now: { 5 })
        _ = pointer.send([.press], at: 1, via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        opener.closeHandlers[0]()
        await settle()
        opener.available = false
        #expect(!pointer.send([.release], at: 2, via: opener.open))
        opener.available = true
        _ = pointer.send([.move(dx: 2, dy: 0)], at: 3, via: opener.open)
        opener.lineHandlers[1]("r")
        await settle()
        #expect(try #require(opener.streams.last).written == "m 5000.0 2.00 0.00\n")
    }

    @Test func aRestatedPressIsNotPutAheadOfItsRelease() async throws {
        let opener = Opener()
        let pointer = StreamingPointer(now: { 5 })
        _ = pointer.send([.press], at: 1, via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        opener.closeHandlers[0]()
        await settle()
        _ = pointer.send([.move(dx: 2, dy: 0), .release], at: 2, via: opener.open)
        opener.lineHandlers[1]("r")
        await settle()
        #expect(try #require(opener.streams.last).written == "m 5000.0 2.00 0.00\nu 5000.0\n")
    }

    /// A tap made for a stream that then failed to start must not click
    /// when some later stream does.
    @Test func touchesForAStreamThatNeverStartedAreDropped() async throws {
        let opener = Opener()
        let pointer = StreamingPointer(now: { 9 })
        _ = pointer.send([.click(.left, count: 1)], at: 1, via: opener.open)
        opener.closeHandlers[0]()
        await settle()
        _ = pointer.send([.move(dx: 1, dy: 0)], at: 30, via: opener.open)
        opener.lineHandlers[1]("r")
        await settle()
        #expect(try #require(opener.streams.last).written == "m 9000.0 1.00 0.00\n")
    }

    @Test func touchesTooOldWhenTheMacIsReadyAreDropped() async throws {
        let opener = Opener()
        var time: CFTimeInterval = 10
        let pointer = StreamingPointer(now: { time })
        _ = pointer.send([.click(.left, count: 1)], at: 10, via: opener.open)
        time += StreamingPointer.maxCatchUpAge + 0.5
        opener.lineHandlers[0]("r")
        await settle()
        let stream = try #require(opener.streams.first)
        #expect(stream.written.isEmpty)
        _ = pointer.send([.move(dx: 1, dy: 0)], at: time, via: opener.open)
        #expect(stream.written == "m 11500.0 1.00 0.00\n")
    }

    /// Opened, never ready, never closed: nothing else would end the wait.
    @Test func aStreamThatNeverSaysReadyHandsOverToCommands() {
        let opener = Opener()
        let pointer = StreamingPointer()
        #expect(pointer.send([.move(dx: 1, dy: 0)], at: 1, via: opener.open))
        pointer.readyDeadlinePassed()
        #expect(opener.streams.first?.closed == true)
        #expect(!pointer.send([.click(.left, count: 1)], at: 2, via: opener.open))
        #expect(opener.streams.count == 1)
    }

    @Test func theDeadlineLeavesAReadyStreamAlone() async {
        let opener = Opener()
        let pointer = StreamingPointer()
        pointer.prepare(via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        pointer.readyDeadlinePassed()
        #expect(opener.streams.first?.closed == false)
        #expect(pointer.send([.click(.left, count: 1)], at: 2, via: opener.open))
    }

    /// Two starts can fail in the moment before a dropped connection is
    /// noticed. The stream is tried again with the next connection, or the
    /// next time the page shows.
    @Test func givingUpLastsOnlyUntilThePageOrConnectionIsNew() async {
        let opener = Opener()
        let pointer = StreamingPointer()
        for attempt in 0..<2 {
            _ = pointer.send([.move(dx: 1, dy: 0)], at: 1, via: opener.open)
            opener.closeHandlers[attempt]()
            await settle()
        }
        #expect(!pointer.send([.move(dx: 1, dy: 0)], at: 1, via: opener.open))
        pointer.prepare(via: opener.open)
        #expect(opener.streams.count == 3)
        #expect(pointer.send([.move(dx: 1, dy: 0)], at: 1, via: opener.open))
    }

    /// Hiding the page mid-drag cancels the gesture a moment after the
    /// stream has closed. The Mac's process let go as it exited, so the late
    /// release must not open a stream for a page nobody is looking at.
    @Test func aReleaseAfterThePageHasGoneOpensNothing() async {
        let opener = Opener()
        let pointer = StreamingPointer()
        _ = pointer.send([.press], at: 1, via: opener.open)
        opener.lineHandlers[0]("r")
        await settle()
        pointer.close()
        #expect(pointer.send([.release], at: 2, via: opener.open))
        #expect(opener.streams.count == 1)
    }

    /// Compatibility has no stream, so its button went by command, and the
    /// release must go that way too.
    @Test func aReleaseAfterThePageHasGoneStillGoesByCommandOnCompatibility() {
        let opener = Opener()
        opener.available = false
        let pointer = StreamingPointer()
        pointer.prepare(via: opener.open)
        #expect(!pointer.send([.press], at: 1, via: opener.open))
        pointer.close()
        #expect(!pointer.send([.release], at: 2, via: opener.open))
    }

    @Test func leavingThePageClosesTheStream() {
        let opener = Opener()
        let pointer = StreamingPointer()
        pointer.prepare(via: opener.open)
        pointer.close()
        #expect(opener.streams.first?.closed == true)
    }
}

struct PointerStreamScriptTests {
    @Test func theLaunchCommandCarriesTheProgramIntact() throws {
        let command = PointerStreamScript.launchCommand
        #expect(command.hasPrefix("exec /bin/bash -c '"))
        #expect(command.hasSuffix("'"))
        let inner = command.dropFirst("exec /bin/bash -c '".count).dropLast()
        #expect(!inner.contains("'"), "a quote would end the outer shell's literal")
        let encoded = try #require(inner.split(separator: " ").first { $0.count > 100 })
        let decoded = try #require(Data(base64Encoded: String(encoded)).flatMap { String(data: $0, encoding: .utf8) })
        #expect(decoded == PointerStreamScript.program)
        #expect(decoded.hasSuffix("RP.start()"))
    }

    @Test func linesUseMillisecondsAndPeriods() {
        #expect(PointerStreamScript.line(for: .move(dx: 0.25, dy: -1), at: 12.3456) == "m 12345.6 0.25 -1.00\n")
        #expect(PointerStreamScript.line(for: .click(.left, count: 3), at: 1) == "c 1000.0 0 3\n")
        #expect(PointerStreamScript.keepAlive(at: 1) == "k 1000.0\n")
        #expect(PointerStreamScript.echo(7) == "e 7\n")
    }
}

/// The Mac's JavaScript, run here against stand-ins for the calls that make
/// and post events.
struct PointerJavaScriptTests {
    private static let standIns = """
        var log = [], clock = 0, mouse = {x: 100, y: 100}, ObjC = {import: function () {}, bindFunction: function () {}}
        var $ = {
            NSEvent: {}, NSFileHandle: {},
            NSScreen: {screens: {count: 1, objectAtIndex: function () {
                return {frame: {origin: {x: 0, y: 0}, size: {width: 1000, height: 800}}}
            }}},
            NSThread: {sleepForTimeInterval: function (s) { clock += s * 1000 }},
            CGPointMake: function (x, y) { return {x: x, y: y} },
            CGEventCreateMouseEvent: function (s, t, p, b) { return {t: t, p: p, b: b, f: {}} },
            CGEventCreateScrollWheelEvent2: function (s, u, n, y, x) { return {t: 22, x: x, y: y, f: {}} },
            CGEventCreate: function () { return {t: 0, f: {}} },
            CGEventSetType: function (e, t) { e.t = t },
            CGEventSetIntegerValueField: function (e, f, v) { e.f[f] = v },
            CGEventSetDoubleValueField: function (e, f, v) { e.f[f] = v },
            CGEventPost: function (tap, e) { e.at = clock; log.push(e); if (e.p) mouse = e.p },
            CFRelease: function () {}
        }
        Object.defineProperty($.NSEvent, 'mouseLocation', {get: function () { return {x: mouse.x, y: 800 - mouse.y} }})
        """

    private func makeContext(replaying: Bool = false) throws -> JSContext {
        let context = try #require(JSContext())
        context.exceptionHandler = { _, error in Issue.record("\(error?.toString() ?? "unknown error")") }
        context.evaluateScript(Self.standIns)
        for statement in PointerScript.setupStatements { context.evaluateScript(statement) }
        context.evaluateScript("TP.now = function () { return clock }")
        if replaying {
            context.evaluateScript(PointerStreamScript.replayProgram)
            context.evaluateScript("""
                RP.now = function () { return clock }
                function play(ms) { for (var end = clock + ms; clock < end; clock += 8) RP.tick() }
                """)
        }
        return context
    }

    private func types(_ context: JSContext) -> [Int]? {
        context.evaluateScript("log.map(function (e) { return e.t })").toArray() as? [Int]
    }

    @Test func aClickHoldsTheButtonForAMoment() throws {
        let context = try makeContext()
        #expect(context.evaluateScript("TP.c(0,2)").toInt32() == 1)
        #expect(types(context) == [1, 2])
        #expect(context.evaluateScript("log[1].at - log[0].at").toInt32() == 20)
        #expect(context.evaluateScript("log[0].f[1] == 2 && log[1].f[1] == 2").toBool())
        context.evaluateScript("log = []; TP.c(1,1)")
        #expect(types(context) == [3, 4])
    }

    @Test func slowMovementsDeltasAddUp() throws {
        let context = try makeContext()
        context.evaluateScript("for (var i = 0; i < 100; i++) TP.m(0.3, -0.3, 0)")
        #expect(context.evaluateScript("log.reduce(function (s, e) { return s + (e.f[4] || 0) }, 0)").toInt32() == 30)
        #expect(context.evaluateScript("log.reduce(function (s, e) { return s + (e.f[5] || 0) }, 0)").toInt32() == -30)
    }

    /// Movement during the click would read as a drag.
    @Test func aReplayedClickHoldsTheButtonAndMovementWaits() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('m 0 10 0'); RP.line('c 0 0 1'); RP.line('m 8 10 0'); play(200)")
        let types = try #require(types(context))
        let down = try #require(types.firstIndex(of: 1))
        #expect(types[down + 1] == 2)
        #expect(types.first == 5)
        #expect(types.last == 5)
        #expect(context.evaluateScript("log[\(down + 1)].at - log[\(down)].at").toInt32() >= 16)
        #expect(context.evaluateScript("Math.round(mouse.x)").toInt32() == 120)
    }

    /// Two late taps, already overdue when they arrive together.
    @Test func lateReplayedClicksStayApartAndInOrder() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('k 0'); RP.transits.push([0, 0]); clock = 500; RP.line('c 0 0 1'); RP.line('c 150 0 2'); play(300)")
        #expect(types(context) == [1, 2, 1, 2])
        #expect(context.evaluateScript("log[1].at - log[0].at >= 16 && log[3].at - log[2].at >= 16").toBool())
    }

    /// Two seconds of movement delivered at once, as after a Wi-Fi stall.
    private static let stall = """
        function m(t) { RP.line('m ' + t + ' 1 0') }
        m(0); play(100); clock = 2100
        for (var t = 16; t <= 2000; t += 16) m(t)
        """

    @Test func movementHeldUpByAStallCatchesUpAtOnce() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript(Self.stall + "; log = []; play(16)")
        #expect(context.evaluateScript("Math.round(mouse.x)").toInt32() == 226, "all of it, none lost")
        #expect(context.evaluateScript("log.length").toInt32() == 1)
    }

    @Test func aDragHeldUpByAStallKeepsItsOrder() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript(Self.stall + "; RP.line('d 2000'); m(2008); RP.line('u 2016'); m(2024); log = []; play(100)")
        #expect(types(context) == [5, 1, 6, 2, 5])
        #expect(context.evaluateScript("RP.held").toBool() == false)
    }

    @Test func clicksHeldUpByAStallPlayInOrder() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript(Self.stall + "; RP.line('c 500 0 1'); RP.line('c 1900 1 1'); log = []; play(100)")
        #expect(types(context) == [5, 1, 2, 3, 4])
        #expect(context.evaluateScript("log[2].at - log[1].at >= 20 && log[4].at - log[3].at >= 20").toBool(), "each still held a moment")
    }

    /// The fields of every scroll event posted, as [dy, phase, momentum].
    private func scrolls(_ context: JSContext) -> [[Int]]? {
        context.evaluateScript("log.filter(function (e) { return e.t == 22 }).map(function (e) { return [e.y, e.f[99] || 0, e.f[123] || 0] })")
            .toArray() as? [[Int]]
    }

    @Test func aScrollEventCarriesItsPhase() throws {
        let context = try makeContext()
        context.evaluateScript("TP.s(0,5,1,0);TP.s(0,5,2,0);TP.s(0,0,4,0);TP.s(0,3,0,1);TP.s(0,0,0,3)")
        #expect(scrolls(context) == [[5, 1, 0], [5, 2, 0], [0, 4, 0], [3, 0, 1], [0, 0, 3]])
        #expect(context.evaluateScript("log.every(function (e) { return e.f[88] == 1 })").toBool())
    }

    /// With no time between them they'd reach apps merged and out of order.
    @Test func scrollEventsAreKeptApart() throws {
        let context = try makeContext()
        context.evaluateScript("TP.s(0,5,2,0);TP.s(0,0,4,0);TP.s(0,3,0,1)")
        #expect(context.evaluateScript("log[1].at - log[0].at").toInt32() == 4)
        #expect(context.evaluateScript("log[2].at - log[1].at").toInt32() == 4)
        context.evaluateScript("clock += 50; var before = clock; TP.s(0,5,2,0)")
        #expect(context.evaluateScript("log[3].at - before").toInt32() == 0, "no wait when they're apart already")
    }

    @Test func aPinchIsABlankEventGivenTheGesturesFields() throws {
        let context = try makeContext()
        context.evaluateScript("TP.g(8,0,1);TP.g(8,0.05,2);TP.g(5,3,2);TP.g(8,0,4)")
        #expect(types(context) == [29, 29, 29, 29])
        #expect(context.evaluateScript("log.map(function (e) { return e.f[110] + ':' + e.f[113] + ':' + e.f[132] }).join(' ')").toString() == "8:0:1 8:0.05:2 5:3:2 8:0:4")
    }

    @Test func aReplayedScrollBeginsGoesOnAndEnds() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 1'); RP.line('s 8 0 12 2'); RP.line('s 16 0 12 2'); RP.line('s 24 0 0 4'); play(300)")
        let events = try #require(scrolls(context))
        #expect(events.first?[1] == 1)
        #expect(events.last == [0, 4, 0])
        #expect(events.dropFirst().dropLast().allSatisfy { $0[1] == 2 })
        #expect(events.reduce(0) { $0 + $1[0] } == 36)
        #expect(context.evaluateScript("RP.open()").toBool() == false)
    }

    @Test func aReplayedCoastFollowsTheScrollItCameFrom() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 1'); RP.line('s 8 0 0 4'); RP.line('s 16 0 10 5'); RP.line('s 24 0 8 6'); RP.line('s 32 0 0 7'); play(300)")
        let events = try #require(scrolls(context))
        let ended = try #require(events.firstIndex(of: [0, 4, 0]))
        #expect(events[..<ended].allSatisfy { $0[2] == 0 && $0[1] != 0 })
        #expect(events[ended + 1][2] == 1, "the coast begins after the scroll has ended")
        #expect(events.last == [0, 0, 3])
        #expect(events[(ended + 1)...].reduce(0) { $0 + $1[0] } == 18)
    }

    /// The beginning was among touches dropped before the Mac was ready.
    @Test func aReplayedStepWithNoBeginningBeginsOne() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 2'); RP.line('s 8 0 12 2'); RP.line('z 16 0.05 2'); play(300)")
        let events = try #require(scrolls(context))
        #expect(events.first?[1] == 1)
        #expect(context.evaluateScript("log.filter(function (e) { return e.t == 29 }).map(function (e) { return e.f[132] }).join(',')").toString() == "1,2")
    }

    @Test func aReplayedPinchBeginsStepsAndEnds() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('z 0 0.1 1'); RP.line('z 8 0.02 2'); RP.line('z 16 0 4'); RP.line('o 24 2 1'); RP.line('o 32 0 4'); play(300)")
        #expect(context.evaluateScript("log.map(function (e) { return e.f[110] + ':' + e.f[113] + ':' + e.f[132] }).join(' ')").toString() == "8:0:1 8:0.1:2 8:0.02:2 8:0:4 5:0:1 5:2:2 5:0:4")
    }

    /// The phone went quiet, or away, with a scroll and a pinch under way.
    @Test func losingThePhoneMidGestureEndsIt() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 1'); RP.line('z 8 0.1 1'); play(200)")
        #expect(context.evaluateScript("RP.open()").toBool())
        context.evaluateScript("log = []; play(1600)")
        #expect(scrolls(context) == [[0, 4, 0], [0, 0, 3]])
        #expect(context.evaluateScript("log.filter(function (e) { return e.t == 29 }).map(function (e) { return e.f[132] }).join(',')").toString() == "4")
        #expect(context.evaluateScript("RP.open()").toBool() == false)

        let other = try makeContext(replaying: true)
        other.evaluateScript("RP.line('s 0 0 12 5'); play(200); log = []; RP.letGo()")
        #expect(scrolls(other) == [[0, 0, 3]])
    }

    /// No coast follows, and scroll views would glide on by themselves.
    @Test func aReplayedScrollWithNoCoastSaysSo() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 1'); RP.line('s 8 0 0 4'); RP.line('s 8 0 0 7'); play(300)")
        let events = try #require(scrolls(context))
        #expect(events.suffix(2) == [[0, 4, 0], [0, 0, 3]])
    }

    @Test func aReplayedCoastCaughtBeforeItsFirstStepStillEnds() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 1'); RP.line('s 8 0 0 4'); play(300); log = []; RP.line('s 400 0 0.2 5'); RP.line('s 408 0 0 7'); play(300)")
        #expect(scrolls(context) == [[0, 0, 3]])
    }

    @Test func aKeepAliveHoldsAGestureOpen() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('s 0 0 12 1'); play(200); log = []; for (var i = 0; i < 10; i++) { RP.line('k ' + clock); play(300) }")
        #expect(scrolls(context) == [])
        #expect(context.evaluateScript("RP.open()").toBool())
    }

    @Test func losingThePhoneMidClickLetsGo() throws {
        let context = try makeContext(replaying: true)
        context.evaluateScript("RP.line('c 0 1 1'); while (!log.length) { RP.tick(); clock += 8 } RP.letGo()")
        #expect(types(context) == [3, 4])
    }
}
