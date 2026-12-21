import Foundation

/// The connected Mac's macOS version, read over the connection.
struct MacOSVersion: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init(major: Int, minor: Int = 0, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// The whole reply has to be a version, e.g. "27.3" or "26.1.2". An error
    /// message carries numbers too, and reading one as a version would show a
    /// Mac instructions for settings it doesn't have.
    init?(scriptOutput: String) {
        let trimmed = scriptOutput.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["\""]))
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        self.init(
            major: numbers[0],
            minor: numbers.count > 1 ? numbers[1] : 0,
            patch: numbers.count > 2 ? numbers[2] : 0
        )
    }

    static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// The release that moved key presses and pointer control out of an on/off
    /// switch and into System & App Protection Override.
    static let protectionOverride = MacOSVersion(major: 27, minor: 3)

    var usesProtectionOverride: Bool { self >= .protectionOverride }

    /// AppleScript, as every channel runs an AppleScript interpreter. Standard
    /// Additions answers it without any permission.
    static let readScript = "system version of (system info)"
}
