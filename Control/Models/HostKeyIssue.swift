import Foundation

/// A connection that stopped because the Mac's host key wasn't the recorded
/// one.
struct HostKeyIssue: Identifiable, Equatable {
    let id = UUID()
    let computer: Connection
    let mismatch: HostKeyMismatch

    static func == (lhs: HostKeyIssue, rhs: HostKeyIssue) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: Alert copy

    var alertTitle: String {
        "Couldn’t Verify \(computer.name)"
    }

    var alertMessage: String {
        "Control doesn’t recognize the Mac that answered, so it didn’t sign in."
    }
}
