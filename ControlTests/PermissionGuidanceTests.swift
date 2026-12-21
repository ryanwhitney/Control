import Testing
import Foundation
@testable import Control

/// The macOS 27.3 permission guidance is chosen from three facts: which grant
/// is missing, how far the platform's key presses reach, and the Mac's version.
/// A wrong pick shows someone settings their Mac doesn't have, so the picking
/// is pinned here.
@MainActor
struct PermissionGuidanceTests {
    private let before = MacOSVersion(major: 27, minor: 2)
    private let after = MacOSVersion(major: 27, minor: 3)

    // MARK: - macOS version

    @Test(arguments: [
        ("27.3", MacOSVersion(major: 27, minor: 3)),
        ("27.3\n", MacOSVersion(major: 27, minor: 3)),
        ("\"27.3\"", MacOSVersion(major: 27, minor: 3)),
        ("26.1.2", MacOSVersion(major: 26, minor: 1, patch: 2)),
        ("28", MacOSVersion(major: 28)),
    ])
    func versionIsReadFromTheReply(_ output: String, _ expected: MacOSVersion) {
        #expect(MacOSVersion(scriptOutput: output) == expected)
    }

    /// An error reply carries numbers too. Reading one as a version would turn
    /// the new screens on for a Mac that never said what it runs.
    @Test(arguments: [
        "",
        "execution error: Can’t get system info. (-1728)",
        "27.3 beta",
        "27..3",
        "27.3.1.4",
        "-1",
    ])
    func anythingElseIsNotAVersion(_ output: String) {
        #expect(MacOSVersion(scriptOutput: output) == nil)
    }

    @Test func protectionOverrideStartsAt27Point3() {
        #expect(!MacOSVersion(major: 26, minor: 5).usesProtectionOverride)
        #expect(!MacOSVersion(major: 27, minor: 2, patch: 9).usesProtectionOverride)
        #expect(MacOSVersion(major: 27, minor: 3).usesProtectionOverride)
        #expect(MacOSVersion(major: 27, minor: 10).usesProtectionOverride)
        #expect(MacOSVersion(major: 28).usesProtectionOverride)
    }

    // MARK: - Which instructions

    @Test func earlierMacsKeepTheEarlierSteps() {
        for need in [AssistiveAccessNeed.allApps(device: "keyboard", sends: "key presses"), .ownApp, .none] {
            #expect(PermissionGuidance.resolve(kind: .accessibility, need: need, macOSVersion: before) == .steps(.accessibility))
        }
    }

    /// The version read can fail or still be on its way.
    @Test func anUnknownVersionKeepsTheEarlierSteps() {
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: .allApps(device: "keyboard", sends: "key presses"), macOSVersion: nil) == .steps(.accessibility))
    }

    @Test func automationIsTheSameOnEveryVersion() {
        #expect(PermissionGuidance.resolve(kind: .automation, need: .allApps(device: "keyboard", sends: "key presses"), macOSVersion: after) == .steps(.automation))
    }

    @Test func newerMacsSplitByHowFarTheKeysReach() {
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: .allApps(device: "keyboard", sends: "key presses"), macOSVersion: after) == .fullControl)
        #expect(PermissionGuidance.resolve(kind: .accessibilityLimited, need: .allApps(device: "keyboard", sends: "key presses"), macOSVersion: after) == .fullControl)
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: .ownApp, macOSVersion: after) == .ownApp)
    }

    /// The registry is what the screens read, so the declarations are pinned
    /// against what was measured: Keyboard everywhere, TV/IINA/mpv their own
    /// app, and nothing else sends a key.
    @Test func platformsDeclareTheirReach() {
        let needs = Dictionary(uniqueKeysWithValues: PlatformRegistry.allPlatforms.map { ($0.id, $0.assistiveAccessNeed) })
        #expect(needs["keyboard"] == .allApps(device: "keyboard", sends: "key presses"))
        #expect(needs["tv"] == .ownApp)
        #expect(needs["iina"] == .ownApp)
        #expect(needs["mpv"] == .ownApp)
        for id in ["music", "spotify", "quicktime", "vlc", "safari"] {
            #expect(needs[id] == AssistiveAccessNeed.none, "\(id)")
        }
        #expect(PlatformRegistry.allPlatforms.needingFullControl.map(\.id) == ["keyboard"])
    }

    // MARK: - Wording that depends on the apps

    /// Stands in for Trackpad, which lives on another branch.
    private struct PointerApp: AppPlatform {
        let id = "pointer"
        let name = "Trackpad"
        let defaultEnabled = false
        let assistiveAccessNeed: AssistiveAccessNeed = .allApps(device: "trackpad", sends: "pointer movement")
        var supportedActions: [ActionConfig] { [] }
        func fetchState() -> String { "" }
        func executeAction(_ action: AppAction) -> String { "" }
        func actionWithStatus(_ action: AppAction) -> String { "" }
    }

    @Test func oneAppIsNamedInTheSingular() {
        let copy = FullControlCopy(platforms: [KeyboardApp()])
        #expect(copy.reason == "Enabling keyboard controls lets Control work like an external keyboard.")
        #expect(copy.declineTitle == "Don’t Use Keyboard")
        #expect(copy.declineFootnote == "You can turn on Keyboard later in Manage Apps.")
        #expect(copy.setUpTitle == "Set Up Keyboard")
    }

    @Test func twoAppsAreNamedTogether() {
        let copy = FullControlCopy(platforms: [KeyboardApp(), PointerApp()])
        #expect(copy.reason == "Enabling keyboard and trackpad controls lets Control work like an external keyboard and trackpad.")
        #expect(copy.declineTitle == "Don’t Use Keyboard and Trackpad")
        #expect(copy.declineFootnote == "You can turn on Keyboard and Trackpad later in Manage Apps.")
        #expect(copy.setUpTitle == "Set Up Keyboard and Trackpad")
    }

    /// The sentence says what Control does with the permission, so it may
    /// only list what the apps in play actually send.
    @Test func theAssuranceClaimsOnlyWhatIsSent() {
        #expect(FullControlCopy(platforms: [KeyboardApp()]).facts(mentioningRest: false)
            .contains { $0.hasPrefix("Control uses it only for your key presses. ") })
        #expect(FullControlCopy(platforms: [KeyboardApp(), PointerApp()]).facts(mentioningRest: false)
            .contains { $0.hasPrefix("Control uses it only for your key presses and pointer movement. ") })
    }

    @Test func ownAppStepsNameTheApp() {
        #expect(OwnAppPermissionCopy(platform: TVApp()).title == "Allow skipping in TV")
        #expect(OwnAppPermissionCopy(platform: TVApp()).steps.last?.screenshot != nil)
        #expect(OwnAppPermissionCopy(platform: IINAApp()).title == "Enable permissions for IINA")
        // The picture shows TV's row.
        #expect(OwnAppPermissionCopy(platform: IINAApp()).steps.last?.screenshot == nil)
    }

    // MARK: - Reading a permission check

    @Test func checkOutputIsSortedIntoStates() {
        #expect(PlatformPermissionState(statusOutput: "Safari\(ScriptTokens.fieldSeparator)\(ScriptTokens.fieldSeparator)false") == .granted)
        #expect(PlatformPermissionState(statusOutput: " \(ScriptTokens.accessibilityRequired)\n") == .failed(.accessibility))
        #expect(PlatformPermissionState(statusOutput: ScriptTokens.accessibilityLimited) == .failed(.accessibilityLimited))
        #expect(PlatformPermissionState(statusOutput: "System Events got an error: osascript is not allowed assistive access. (-1719)") == .failed(.accessibility))
        #expect(PlatformPermissionState(statusOutput: "Not authorized to send Apple events to Music. (-1743)") == .failed(.automation))
    }
}
