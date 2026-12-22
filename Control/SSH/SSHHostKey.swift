import Foundation
import NIOCore
import NIOSSH
import CryptoKit

/// A Mac's SSH host key as Control records it: the identity a connection is
/// checked against.
struct SSHHostKey: Codable, Equatable, Hashable, Sendable {
    /// "SHA256:<base64, unpadded>", exactly as `ssh-keygen -lf` prints it.
    let fingerprint: String
    /// The algorithm id the key was negotiated with, e.g. "ssh-ed25519".
    let keyType: String

    enum ReadError: Error {
        case malformedKey
    }

    /// `String(openSSHPublicKey:)` is "algorithm-id base64blob". The decoded
    /// blob is the wire-format key (RFC 4253 §6.6), which is what `ssh-keygen`
    /// hashes.
    init(_ hostKey: NIOSSHPublicKey) throws {
        let parts = String(openSSHPublicKey: hostKey).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let blob = Data(base64Encoded: String(parts[1])) else {
            throw ReadError.malformedKey
        }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        self.fingerprint = "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        self.keyType = String(parts[0])
    }

    init(fingerprint: String, keyType: String) {
        self.fingerprint = fingerprint
        self.keyType = keyType
    }

    /// The file on the Mac that holds this key, for checking it by hand. Nil
    /// for a type macOS doesn't keep there. RSA is absent: swift-nio-ssh never
    /// negotiates it.
    var pathOnMac: String? {
        switch keyType {
        case "ssh-ed25519":
            return "/etc/ssh/ssh_host_ed25519_key.pub"
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            return "/etc/ssh/ssh_host_ecdsa_key.pub"
        default:
            return nil
        }
    }
}

/// What a connect attempt requires of the key the server presents.
enum HostKeyExpectation: Equatable, Sendable {
    /// Nothing is recorded for this host yet: accept the key and report it.
    case firstUse
    /// Only this key will do.
    case pinned(SSHHostKey)
    /// A record exists for this host but can't be read, so no key can be
    /// checked against it. Nothing is accepted until the user accepts one.
    case unreadableRecord
}

/// A server answered with a key other than the one recorded for the host.
struct HostKeyMismatch: Equatable, Sendable {
    /// Nil when the host's record couldn't be read.
    let expected: SSHHostKey?
    let presented: SSHHostKey
}

/// Checks the server's host key against a `HostKeyExpectation`.
///
/// NIOSSH calls this once the server has proved it holds the key and before
/// it sends its own NEWKEYS, so failing here ends the connection before user
/// authentication starts: a rejected server never sees the password.
final class HostKeyPinningDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let expectation: HostKeyExpectation
    private let lock = NSLock()
    private var _presented: SSHHostKey?

    /// The key the server presented. Locked: written on the event loop, read
    /// from the connect completion.
    var presented: SSHHostKey? {
        lock.lock()
        defer { lock.unlock() }
        return _presented
    }

    /// Runs before the validation promise fails, so the caller can report the
    /// rejection itself instead of whatever error NIOSSH's teardown surfaces.
    var onReject: ((SSHError) -> Void)?

    /// Runs when a key passes, before the promise succeeds: the last moment
    /// before NIOSSH goes on to offer the password to that key's holder.
    var onAccept: ((SSHHostKey) -> Void)?

    init(expectation: HostKeyExpectation) {
        self.expectation = expectation
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard let key = try? SSHHostKey(hostKey) else {
            // NIOSSH has already parsed the key, so this shouldn't happen.
            // Closed all the same: a key that can't be read can't be checked.
            reject(.connectionFailed("Could not read the Mac's identity"), validationCompletePromise)
            return
        }
        lock.lock()
        _presented = key
        lock.unlock()

        switch expectation {
        case .firstUse:
            accept(key, validationCompletePromise)
        case .pinned(let expected):
            if expected.fingerprint == key.fingerprint {
                accept(key, validationCompletePromise)
            } else {
                reject(.hostKeyMismatch(HostKeyMismatch(expected: expected, presented: key)), validationCompletePromise)
            }
        case .unreadableRecord:
            reject(.hostKeyMismatch(HostKeyMismatch(expected: nil, presented: key)), validationCompletePromise)
        }
    }

    private func accept(_ key: SSHHostKey, _ promise: EventLoopPromise<Void>) {
        onAccept?(key)
        promise.succeed(())
    }

    private func reject(_ error: SSHError, _ promise: EventLoopPromise<Void>) {
        onReject?(error)
        promise.fail(error)
    }
}
