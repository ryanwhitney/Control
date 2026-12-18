import Foundation

/// A connection that stopped because the Mac's host key wasn't the recorded
/// one, with what the warning needs to say about it.
struct HostKeyIssue: Identifiable, Equatable {
    let id = UUID()
    let computer: Connection
    let mismatch: HostKeyMismatch
    /// When the user last accepted a new key for this Mac, if the key
    /// presented now is the one that acceptance retired. The Mac is back to
    /// an identity Control knew before, which puts the acceptance in doubt.
    let earlierIdentityReplacedAt: Date?

    var isReturnOfEarlierIdentity: Bool { earlierIdentityReplacedAt != nil }

    init(computer: Connection, mismatch: HostKeyMismatch, record: HostKeyStore.Record?) {
        self.computer = computer
        self.mismatch = mismatch
        if let record, record.replaced == mismatch.presented {
            // A retired key always has its date; the fallback keeps the
            // warning from being lost if a record ever lacks one.
            self.earlierIdentityReplacedAt = record.replacedAt ?? record.pinnedAt
        } else {
            self.earlierIdentityReplacedAt = nil
        }
    }

    static func == (lhs: HostKeyIssue, rhs: HostKeyIssue) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: Alert copy

    var alertTitle: String {
        isReturnOfEarlierIdentity
            ? "\(computer.name) Has Its Old Identity Again"
            : "Couldn’t Verify \(computer.name)"
    }

    var alertMessage: String {
        guard let date = earlierIdentityReplacedAt else {
            return "Control doesn’t recognize the Mac that answered, so it didn’t sign in."
        }
        return "On \(Self.dayText(date)) you trusted this Mac after its identity changed. Now it matches its old identity. If you didn’t restore it or switch startup disks, what you trusted wasn’t your Mac. You should change your Mac’s password."
    }

    /// "December 3", with the year only when it isn't this one.
    static func dayText(_ date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        var style = Date.FormatStyle.dateTime.month(.wide).day()
        if !sameYear { style = style.year() }
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}
