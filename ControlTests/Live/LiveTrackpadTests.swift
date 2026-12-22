import Testing
import Foundation
import QuartzCore
@testable import Control

/// The trackpad's JavaScript over the real transports: the pointer must
/// actually move. Posting needs the Accessibility grant the key pad needs, and
/// a refused post fails silently, so a pointer that stays put is checked
/// against the grant before it counts as a failure.
///
/// Moves this Mac's pointer 40pt and back.
extension LiveIntegrationTests {
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func trackpadMovesThePointer(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)

        func run(_ line: String) async throws -> String {
            let command = PointerScript.command(line, includingSetup: true, keepsState: env.client.keepsJavaScriptState)
            let raw: String = try await withCheckedThrowingContinuation { continuation in
                env.client.executeJavaScript(command, description: "live-test") { continuation.resume(with: $0) }
            }
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func pointerX() async throws -> Double {
            let output = try await run("TP.here().x")
            return try #require(Double(output), "pointer read returned \(output)")
        }

        let start = try await pointerX()
        // Away from whichever edge is nearer, so the clamp can't shorten it.
        let step = start > 200 ? -40.0 : 40.0
        #expect(try await run("TP.m(\(step),0,0)") == PointerScript.successOutput)
        try await Task.sleep(nanoseconds: 150_000_000)
        let moved = try await pointerX()
        _ = try await run("TP.m(\(-step),0,0)")

        if abs(moved - start) < 1,
           try await run("ObjC.import('ApplicationServices');$.AXIsProcessTrusted()") == "false" {
            liveSkip("Trackpad (\(transport))", "SSH sessions on this Mac lack the Accessibility grant")
            return
        }
        #expect(abs(moved - (start + step)) < 1, "pointer went from \(start) to \(moved), expected \(start + step)")
    }

    /// Whether the Mac's own trackpad drags with three fingers, read the way
    /// the page reads it. Either answer is fine; no answer isn't.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func trackpadReadsTheMacsThreeFingerDragSetting(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let raw: String = try await withCheckedThrowingContinuation { continuation in
            env.client.executeJavaScript(PointerScript.settingsCommand, description: "live-test") { continuation.resume(with: $0) }
        }
        let answer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect([PointerScript.threeFingerDragOutput, "drag0"].contains(answer), "got \(answer)")
    }

    /// The pointer channel takes several commands before the first reply; each
    /// reply must still reach its own caller, on both transports.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    func pointerRepliesStayMatchedWhenPipelined(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let replies = await withTaskGroup(of: (Int, String).self) { group in
            for index in 0..<12 {
                group.addTask {
                    let result: Result<String, Error> = await withCheckedContinuation { continuation in
                        env.client.executeJavaScript("\(index)*3", description: "live-test") { continuation.resume(returning: $0) }
                    }
                    let output = (try? result.get())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "failed"
                    return (index, output)
                }
            }
            var collected: [Int: String] = [:]
            for await (index, output) in group { collected[index] = output }
            return collected
        }
        for index in 0..<12 {
            #expect(replies[index] == String(index * 3), "command \(index) got \(replies[index] ?? "nothing")")
        }
    }

    /// Submitted back to back without waiting, pointer commands must run on
    /// the Mac in the order made: a click overtaking the move before it would
    /// land in the wrong place. Only the in-order transport promises this.
    @Test func pointerCommandsRunInTheOrderSubmitted() async throws {
        let env = try await LivePool.shared.env(.streaming)
        try #require(env.client.keepsJavaScriptState)
        let order: String = await withCheckedContinuation { continuation in
            env.client.executeJavaScript("var ORDER=[]", description: "live-test") { _ in }
            for index in 0..<20 {
                env.client.executeJavaScript("ORDER.push(\(index))", description: "live-test") { _ in }
            }
            env.client.executeJavaScript("ORDER.join('-')", description: "live-test") { result in
                continuation.resume(returning: (try? result.get()) ?? "failed")
            }
        }
        #expect(order.trimmingCharacters(in: .whitespacesAndNewlines) == (0..<20).map(String.init).joined(separator: "-"))
    }
}

extension LiveIntegrationTests {
    /// The replay process over the real streaming transport: it starts, says
    /// so, answers an echo, and moves the pointer by what it's sent.
    @Test func trackpadStreamMovesThePointer() async throws {
        let env = try await LivePool.shared.env(.streaming)
        let lines = LineCollector()
        let stream = try #require(env.client.openPointerStream(
            command: PointerStreamScript.launchCommand,
            onLine: { lines.append($0) },
            onClose: {}
        ))
        defer { stream.close() }
        try await lines.wait(for: "r")

        func pointerX() async throws -> Double {
            let command = PointerScript.command("TP.here().x", includingSetup: true, keepsState: true)
            let raw: String = try await withCheckedThrowingContinuation { continuation in
                env.client.executeJavaScript(command, description: "live-test") { continuation.resume(with: $0) }
            }
            return try #require(Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        }

        let start = try await pointerX()
        let step = start > 200 ? -8.0 : 8.0
        let now = CACurrentMediaTime()
        // 40pt as five 60 Hz samples, the way a swipe arrives.
        var text = ""
        for i in 0..<5 {
            text += PointerStreamScript.line(for: .move(dx: step, dy: 0), at: now + Double(i) / 60)
        }
        stream.write(text)
        stream.write(PointerStreamScript.echo(1))
        try await lines.wait(forPrefix: "e 1 ")
        try await Task.sleep(nanoseconds: 300_000_000)
        let moved = try await pointerX()
        #expect(abs(moved - (start + 5 * step)) < 1, "pointer went from \(start) to \(moved), expected \(start + 5 * step)")

        stream.write(PointerStreamScript.line(for: .move(dx: -5 * step, dy: 0), at: CACurrentMediaTime()))
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    /// Until the Mac's process is up, the trackpad can't move the pointer,
    /// and it starts each time the page appears.
    @Test func trackpadStreamStartsPromptly() async throws {
        let env = try await LivePool.shared.env(.streaming)
        var times: [Double] = []
        for _ in 0..<3 {
            let lines = LineCollector()
            let opened = CACurrentMediaTime()
            let ready = LockedTime()
            let stream = try #require(env.client.openPointerStream(
                command: PointerStreamScript.launchCommand,
                onLine: { line in
                    if line == "r" { ready.set(CACurrentMediaTime()) }
                    lines.append(line)
                },
                onClose: {}
            ))
            try await lines.wait(for: "r")
            stream.close()
            times.append((try #require(ready.value) - opened) * 1000)
        }
        print("🖱️ Pointer stream ready after \(times.map { "\(Int($0)) ms" })")
        #expect(times.allSatisfy { $0 < 1000 }, "ready after \(times) ms")
    }
}

extension LiveIntegrationTests {
    /// The page's own senders, chosen the way the page chooses them: the
    /// stream where the transport has one (Fast), commands where it doesn't
    /// (Compatibility). A swipe has to arrive whole on both.
    ///
    /// Moves this Mac's pointer 40pt and back. Nothing is clicked.
    @Test(arguments: LiveEnvironment.Transport.allCases)
    @MainActor
    func trackpadSendersMoveThePointer(_ transport: LiveEnvironment.Transport) async throws {
        let env = try await LivePool.shared.env(transport)
        let stream = StreamingPointer()
        let pointer = RemotePointer()
        let client = env.client
        let open: StreamingPointer.Open = { command, onLine, onClose in
            client.openPointerStream(command: command, onLine: onLine, onClose: onClose)
        }
        var usedCommands = false
        func send(_ ops: [PointerOp]) {
            if !stream.send(ops, at: CACurrentMediaTime(), via: open) {
                usedCommands = true
                pointer.send(ops, keepsState: client.keepsJavaScriptState) { script, done in
                    client.executeJavaScript(script, description: "live-test") { result in
                        Task { @MainActor in done(result) }
                    }
                }
            }
        }
        func pointerX() async throws -> Double {
            let command = PointerScript.command("TP.here().x", includingSetup: true, keepsState: client.keepsJavaScriptState)
            let raw: String = try await withCheckedThrowingContinuation { continuation in
                client.executeJavaScript(command, description: "live-test") { continuation.resume(with: $0) }
            }
            return try #require(Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), "pointer read returned \(raw)")
        }

        stream.prepare(via: open)
        defer { stream.close() }
        // Past the Mac's start-up, so the swipe is streamed, not caught up.
        try await Task.sleep(nanoseconds: 1_200_000_000)

        let start = try await pointerX()
        let step = start > 200 ? -8.0 : 8.0
        for _ in 0..<5 {
            send([.move(dx: step, dy: 0)])
            try await Task.sleep(nanoseconds: 16_000_000)
        }
        // A command each round trip on Compatibility, and a busy Mac can take
        // a second over one.
        var moved = start
        for _ in 0..<20 where abs(moved - (start + 5 * step)) >= 1 {
            try await Task.sleep(nanoseconds: 350_000_000)
            moved = try await pointerX()
        }
        send([.move(dx: -5 * step, dy: 0)])
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 350_000_000)
            if abs(try await pointerX() - start) < 1 { break }
        }

        #expect(usedCommands == (transport == .compatibility), "Fast streams, Compatibility sends commands")
        #expect(abs(moved - (start + 5 * step)) < 1, "pointer went from \(start) to \(moved), expected \(start + 5 * step)")
    }
}

private final class LockedTime: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Double?

    var value: Double? { lock.lock(); defer { lock.unlock() }; return time }

    func set(_ time: Double) { lock.lock(); self.time = time; lock.unlock() }
}

/// Lines from a stream's process, waited on by content.
final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock(); lines.append(line); lock.unlock()
    }

    func wait(for line: String, timeout: TimeInterval = 10) async throws {
        try await wait(timeout: timeout) { $0 == line }
    }

    func wait(forPrefix prefix: String, timeout: TimeInterval = 10) async throws {
        try await wait(timeout: timeout) { $0.hasPrefix(prefix) }
    }

    private func wait(timeout: TimeInterval, matching: (String) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock(); let found = lines.contains(where: matching); lock.unlock()
            if found { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        lock.lock(); let seen = lines; lock.unlock()
        Issue.record("timed out waiting; the process said \(seen)")
        throw CancellationError()
    }
}
