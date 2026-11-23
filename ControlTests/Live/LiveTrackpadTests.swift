import Testing
import Foundation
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
}
