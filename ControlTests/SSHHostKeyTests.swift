import Testing
import Foundation
import CryptoKit
import NIOCore
import NIOPosix
import NIOSSH
@testable import Control

/// The fingerprint and the accept/reject decision: the two things the whole
/// feature rests on.
struct SSHHostKeyTests {
    // Throwaway keys, with the fingerprints `ssh-keygen -lf` printed for them.
    private static let ed25519Line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIF5YNzqRhC1P0Izab+Ah31533fwZeQ4IW9D2spO6n7wk"
    private static let ed25519Fingerprint = "SHA256:nUOaYZIZPfD2SpiwTRX7j/yUTOd8/jkz8SHFpBXXH90"
    private static let ecdsaLine = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBCYc2nu6JpNGnONBcrUM7iFCXteIwZE/ZJaBD0+1WJXaqLw13cEyyk/KR8dWmPGBf13sJhFhFQF2swoRdz7nzxE="
    private static let ecdsaFingerprint = "SHA256:Fhlbf/c2YroHTQ3TRAtxmSkb+hAKuNqxCtwSu5sKcRU"

    private static func publicKey(_ line: String) throws -> NIOSSHPublicKey {
        try NIOSSHPublicKey(openSSHPublicKey: line)
    }

    /// A user comparing by eye against Terminal only works if the two strings
    /// are identical, character for character.
    @Test func fingerprintMatchesSSHKeygen() throws {
        let ed = try SSHHostKey(Self.publicKey(Self.ed25519Line))
        #expect(ed.fingerprint == Self.ed25519Fingerprint)
        #expect(ed.keyType == "ssh-ed25519")
        #expect(ed.pathOnMac == "/etc/ssh/ssh_host_ed25519_key.pub")

        let ec = try SSHHostKey(Self.publicKey(Self.ecdsaLine))
        #expect(ec.fingerprint == Self.ecdsaFingerprint)
        #expect(ec.keyType == "ecdsa-sha2-nistp256")
        #expect(ec.pathOnMac == "/etc/ssh/ssh_host_ecdsa_key.pub")
    }

    private struct Verdict {
        let result: Result<Void, Error>
        let presented: SSHHostKey?
        /// What `onReject` was handed, and whether the promise was still
        /// pending when it ran.
        let rejection: (error: SSHError, beforePromiseFailed: Bool)?
        /// What `onAccept` was handed, and whether the promise was still
        /// pending when it ran.
        let acceptance: (key: SSHHostKey, beforePromiseSucceeded: Bool)?
    }

    private func judge(_ line: String, expecting expectation: HostKeyExpectation) async throws -> Verdict {
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let key = try Self.publicKey(line)

        // Everything on the loop, as NIOSSH calls the delegate.
        let outcome: (Result<Void, Error>, (SSHError, Bool)?, SSHHostKey?, (SSHHostKey, Bool)?) = try await loop.submit {
            let delegate = HostKeyPinningDelegate(expectation: expectation)
            let promise = loop.makePromise(of: Void.self)
            var settled = false
            var rejection: (SSHError, Bool)?
            var acceptance: (SSHHostKey, Bool)?
            var result: Result<Void, Error> = .success(())
            promise.futureResult.whenComplete {
                settled = true
                result = $0
            }
            delegate.onReject = { rejection = ($0, !settled) }
            delegate.onAccept = { acceptance = ($0, !settled) }
            delegate.validateHostKey(hostKey: key, validationCompletePromise: promise)
            return (result, rejection, delegate.presented, acceptance)
        }.get()

        return Verdict(
            result: outcome.0,
            presented: outcome.2,
            rejection: outcome.1.map { (error: $0.0, beforePromiseFailed: $0.1) },
            acceptance: outcome.3.map { (key: $0.0, beforePromiseSucceeded: $0.1) }
        )
    }

    @Test func firstUseAcceptsAndReportsTheKey() async throws {
        let verdict = try await judge(Self.ed25519Line, expecting: .firstUse)
        #expect(throws: Never.self) { try verdict.result.get() }
        #expect(verdict.presented?.fingerprint == Self.ed25519Fingerprint)
        #expect(verdict.rejection == nil)
    }

    /// `onAccept` is where an accepted change is recorded, so it has to run
    /// while NIOSSH is still waiting: once the promise succeeds, the password
    /// is on its way.
    @Test func pinnedKeyIsAccepted() async throws {
        let pinned = SSHHostKey(fingerprint: Self.ed25519Fingerprint, keyType: "ssh-ed25519")
        let verdict = try await judge(Self.ed25519Line, expecting: .pinned(pinned))
        #expect(throws: Never.self) { try verdict.result.get() }
        #expect(verdict.rejection == nil)
        let acceptance = try #require(verdict.acceptance)
        #expect(acceptance.key == pinned)
        #expect(acceptance.beforePromiseSucceeded)
    }

    /// With a record that can't be read there is nothing to compare against,
    /// so no key passes, including the right one.
    @Test func unreadableRecordRejectsEveryKey() async throws {
        let verdict = try await judge(Self.ed25519Line, expecting: .unreadableRecord)
        guard case .failure(let error) = verdict.result,
              case SSHError.hostKeyMismatch(let mismatch) = error else {
            Issue.record("expected hostKeyMismatch, got \(verdict.result)")
            return
        }
        #expect(mismatch.expected == nil)
        #expect(mismatch.presented.fingerprint == Self.ed25519Fingerprint)
        #expect(verdict.acceptance == nil)
    }

    /// The rejection has to reach the caller as a mismatch carrying both keys,
    /// and before the promise fails: after that, NIOSSH's teardown races it
    /// with a generic error.
    @Test func otherKeyIsRejectedAsMismatch() async throws {
        let pinned = SSHHostKey(fingerprint: Self.ed25519Fingerprint, keyType: "ssh-ed25519")
        let verdict = try await judge(Self.ecdsaLine, expecting: .pinned(pinned))

        guard case .failure(let error) = verdict.result,
              case SSHError.hostKeyMismatch(let mismatch) = error else {
            Issue.record("expected hostKeyMismatch, got \(verdict.result)")
            return
        }
        #expect(mismatch.expected == pinned)
        #expect(mismatch.presented.fingerprint == Self.ecdsaFingerprint)

        #expect(verdict.acceptance == nil, "a rejected key must never be reported as accepted")
        let rejection = try #require(verdict.rejection)
        #expect(rejection.beforePromiseFailed)
        guard case .hostKeyMismatch(let reported) = rejection.error else {
            Issue.record("onReject got \(rejection.error)")
            return
        }
        #expect(reported == mismatch)
    }

    /// Same type, different key: the type alone must never be enough.
    @Test func sameTypeDifferentKeyIsRejected() async throws {
        let other = NIOSSHPrivateKey(ed25519Key: .init()).publicKey
        let pinned = try SSHHostKey(other)
        let verdict = try await judge(Self.ed25519Line, expecting: .pinned(pinned))
        guard case .failure(let error) = verdict.result, case SSHError.hostKeyMismatch = error else {
            Issue.record("expected hostKeyMismatch, got \(verdict.result)")
            return
        }
    }
}
