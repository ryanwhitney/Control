import Foundation

/// How far a platform's key presses or pointer events have to reach. macOS 27.3
/// grants the two separately: a list of apps, or the whole Mac behind a warning.
enum AssistiveAccessNeed: Equatable {
    case none
    /// Keys go only to the platform's own app.
    case ownApp
    /// Events go to whatever is in front. The two strings are for the
    /// explanation: `device` is what Control stands in for ("works like an
    /// external keyboard"), and `sends` completes "Control uses it only for
    /// your …".
    case allApps(device: String, sends: String)

    var isAllApps: Bool {
        if case .allApps = self { return true }
        return false
    }
}

enum AssistiveAccessScript {
    /// Asks macOS for assistive access and returns whether it's already held.
    /// Top level only: inside a System Events tell, System Events would be the
    /// asker. On macOS 27.3 nothing appears on the Mac; the request is what
    /// lists the SSH launcher under Recently Requested in System Settings.
    static let request = "run script \""
        + "ObjC.import('ApplicationServices');"
        + "$.AXIsProcessTrustedWithOptions($({AXTrustedCheckOptionPrompt:true}))"
        + "\" in \"JavaScript\""

    /// `errAEAccessNotAllowed`, here meaning the grant doesn't cover that app.
    private static let notAllowedErrorNumber = -1719

    /// Lines for inside a System Events tell, after the trust check: that check
    /// passes for an app-only grant too. Finder stands in for "an app nobody
    /// would have listed", and only its refusal counts. Any other failure, a
    /// missing Finder included, says nothing about the grant, except the
    /// caller's `rethrowing` error, which is let back out for it to report.
    static func limitedGrantCheck(rethrowing errorNumber: Int) -> [String] {
        [
            "try",
            "    count windows of process \"Finder\"",
            "on error errorMessage number errorNumber",
            "    if errorNumber is \(notAllowedErrorNumber) then return \"\(ScriptTokens.accessibilityLimited)\"",
            "    if errorNumber is \(errorNumber) then error errorMessage number errorNumber",
            "end try",
        ]
    }
}

/// Which instructions fit a missing permission on a given Mac.
enum PermissionGuidance: Equatable {
    /// Automation on every version, and assistive access before macOS 27.3.
    case steps(PermissionKind)
    /// macOS 27.3 and later: add one app to Control's list.
    case ownApp
    /// macOS 27.3 and later: the override, with its warning explained first.
    case fullControl

    /// An unknown version gets the earlier steps: guessing wrong the other way
    /// would warn people about a permission their Mac doesn't have.
    static func resolve(kind: PermissionKind, need: AssistiveAccessNeed, macOSVersion: MacOSVersion?) -> PermissionGuidance {
        guard kind.isAssistiveAccess, macOSVersion?.usesProtectionOverride == true else {
            return .steps(kind)
        }
        return need.isAllApps ? .fullControl : .ownApp
    }
}

extension Collection where Element == any AppPlatform {
    /// The platforms that share the full-control permission, in list order.
    var needingFullControl: [any AppPlatform] {
        filter { $0.assistiveAccessNeed.isAllApps }
    }
}
