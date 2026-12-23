import Foundation

/// How far a platform's key presses or pointer events have to reach. macOS 27.3
/// grants each reach separately: a list of apps, or the whole Mac behind a warning.
enum AssistiveAccessNeed: Equatable {
    case none
    /// Keys go only to the platform's own app.
    case ownApp
    /// Events go to whatever is in front. The strings fill in the explanation:
    /// "works like an external `device`", "uses it for your `sends`".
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

    /// Lines for inside a System Events tell, after the trust check, which an
    /// app-only grant also passes. Finder stands in for an app nobody would
    /// have listed, and only its refusal counts: any other failure, a missing
    /// Finder included, says nothing about the grant. The caller's `rethrown`
    /// error is let back out for it to report.
    static func limitedGrantCheck(rethrowing rethrown: Int) -> [String] {
        [
            "try",
            "    count windows of process \"Finder\"",
            "on error errorMessage number errorNumber",
            "    if errorNumber is \(notAllowedErrorNumber) then return \"\(ScriptTokens.accessibilityLimited)\"",
            "    if errorNumber is \(rethrown) then error errorMessage number errorNumber",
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
    var needingFullControl: [any AppPlatform] {
        filter { $0.assistiveAccessNeed.isAllApps }
    }

    /// What a Mac starts with. Apps needing full control wait to be chosen
    /// where that means the override behind a warning, and for as long as
    /// the Mac's version isn't known.
    func defaultSelection(on macOSVersion: MacOSVersion?) -> Set<String> {
        let overrides = macOSVersion?.usesProtectionOverride ?? true
        return Set(filter { $0.defaultEnabled && !(overrides && $0.assistiveAccessNeed.isAllApps) }.map(\.id))
    }
}
