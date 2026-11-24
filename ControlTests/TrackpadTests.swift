import CoreGraphics
import Foundation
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
        let started = gestures.update(touches: [CGPoint(x: 130, y: 100)], at: 0.25)
        #expect(started.first == .press)
        #expect(started.count == 2)
        #expect(gestures.isDragging)
        let moved = gestures.update(touches: [CGPoint(x: 150, y: 100)], at: 0.3)
        if case .move = moved.first {} else { Issue.record("expected a drag move, got \(moved)") }
        #expect(gestures.update(touches: [], at: 0.4) == [.release])
        #expect(!gestures.isDragging)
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
        _ = gestures.update(touches: [CGPoint(x: 130, y: 100)], at: 0.25)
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
        guard case .scroll(let dx, let dy) = scroll else {
            Issue.record("expected a scroll, got \(scroll)")
            return
        }
        #expect(dx == 0)
        #expect(dy > 30, "fingers moving down move the content down, scaled")
        #expect(gestures.update(touches: [], at: 0.3).isEmpty)
    }

    @Test func theFingerLeftAfterAScrollDoesNotPoint() {
        var gestures = TrackpadGestures()
        _ = gestures.update(touches: [a, b], at: 0)
        _ = gestures.update(touches: [a.offset(dy: 30), b.offset(dy: 30)], at: 0.05)
        _ = gestures.update(touches: [a.offset(dy: 30)], at: 0.1)
        #expect(gestures.update(touches: [a.offset(dy: 90)], at: 0.15).isEmpty)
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
            for case .scroll(_, let dy) in gestures.coast(at: time) { coasted += dy }
            frames += 1
        }
        #expect(coasted > 0)
        #expect(frames < 1000, "the coast must end")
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
}

struct PointerScriptTests {
    @Test func setupStaysWithinTheTransportsLimits() {
        for statement in PointerScript.setupStatements {
            #expect(statement.utf8.count < 900, "the PTY truncates lines near 1024 bytes")
            #expect(!statement.contains("\""), "the run script fallback carries it in an AppleScript literal")
            #expect(!statement.contains("\\"))
            #expect(!statement.contains("\n"))
            let isASCII = statement.unicodeScalars.allSatisfy { $0.isASCII }
            #expect(isASCII)
        }
    }

    @Test func opsBecomeOneLineOfCalls() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        let line = PointerScript.line(
            for: [.move(dx: 1.5, dy: -2), .click(.left, count: 2), .click(.right, count: 1)],
            held: &held,
            scrollRemainder: &remainder
        )
        #expect(line == "TP.m(1.50,-2.00,0);TP.c(0,2);TP.c(1,1)")
    }

    @Test func movesDuringADragPostAsDrags() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        let first = PointerScript.line(for: [.press, .move(dx: 3, dy: 0)], held: &held, scrollRemainder: &remainder)
        #expect(first == "TP.b(1);TP.m(3.00,0.00,1)")
        #expect(held)
        let second = PointerScript.line(for: [.move(dx: 1, dy: 1), .release, .move(dx: 1, dy: 0)], held: &held, scrollRemainder: &remainder)
        #expect(second == "TP.m(1.00,1.00,1);TP.b(0);TP.m(1.00,0.00,0)")
        #expect(!held)
    }

    @Test func scrollFractionsCarryOver() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        #expect(PointerScript.line(for: [.scroll(dx: 0, dy: 0.6)], held: &held, scrollRemainder: &remainder) == nil)
        #expect(PointerScript.line(for: [.scroll(dx: 0, dy: 0.6)], held: &held, scrollRemainder: &remainder) == "TP.s(0,1)")
        #expect(abs(remainder.dy - 0.2) < 0.0001)
        #expect(PointerScript.line(for: [.scroll(dx: -2.5, dy: 0)], held: &held, scrollRemainder: &remainder) == "TP.s(-2,0)")
    }

    @Test func numbersUseAPeriodWhateverTheLocale() {
        var held = false
        var remainder: (dx: Double, dy: Double) = (0, 0)
        let line = PointerScript.line(for: [.move(dx: 0.25, dy: 10)], held: &held, scrollRemainder: &remainder)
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
        // Both batches went out before either failed; nothing goes after.
        #expect(recorder.scripts.count == 2)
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
        #expect(pointer.send([.press, .scroll(dx: 0, dy: 3), .release], at: 2.6, via: opener.open))
        let stream = try #require(opener.streams.first)
        #expect(opener.streams.count == 1)
        #expect(stream.written == "m 2500.0 1.50 -2.00\nc 2500.0 1 1\nd 2600.0\ns 2600.0 0.00 3.00\nu 2600.0\n")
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

    @Test func touchesBeforeTheMacIsReadyGoAsOneCatchUp() async throws {
        let opener = Opener()
        let pointer = StreamingPointer(now: { 9 })
        pointer.prepare(via: opener.open)
        _ = pointer.send([.move(dx: 1, dy: 2), .move(dx: 3, dy: -1)], at: 1, via: opener.open)
        _ = pointer.send([.move(dx: 1, dy: 0), .click(.left, count: 1)], at: 1.1, via: opener.open)
        _ = pointer.send([.scroll(dx: 0, dy: 4), .scroll(dx: 0, dy: 1), .move(dx: 2, dy: 2)], at: 1.2, via: opener.open)
        let stream = try #require(opener.streams.first)
        #expect(stream.written.isEmpty)
        opener.lineHandlers[0]("r")
        await settle()
        #expect(stream.written == "m 9000.0 5.00 1.00\nc 9000.0 0 1\ns 9000.0 0.00 5.00\nm 9000.0 2.00 2.00\n")
        _ = pointer.send([.move(dx: 1, dy: 1)], at: 9.5, via: opener.open)
        #expect(stream.written.hasSuffix("m 9500.0 1.00 1.00\n"), "once ready, ops go as they come")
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
