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
    /// Keyboard's.
    private let everyApp = AssistiveAccessNeed.allApps(device: "keyboard", sends: "key presses")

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
        for need in [everyApp, .ownApp, .none] {
            #expect(PermissionGuidance.resolve(kind: .accessibility, need: need, macOSVersion: before) == .steps(.accessibility))
        }
    }

    /// The version read can fail or still be on its way.
    @Test func anUnknownVersionKeepsTheEarlierSteps() {
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: everyApp, macOSVersion: nil) == .steps(.accessibility))
    }

    @Test func automationIsTheSameOnEveryVersion() {
        #expect(PermissionGuidance.resolve(kind: .automation, need: everyApp, macOSVersion: after) == .steps(.automation))
    }

    @Test func newerMacsSplitByHowFarTheKeysReach() {
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: everyApp, macOSVersion: after) == .fullControl)
        #expect(PermissionGuidance.resolve(kind: .accessibilityLimited, need: everyApp, macOSVersion: after) == .fullControl)
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: .ownApp, macOSVersion: after) == .ownApp)
    }

    /// The registry is what the screens read, so the declarations are pinned
    /// against what was measured: Keyboard and Trackpad everywhere,
    /// TV/IINA/mpv their own app, and nothing else sends a key.
    @Test func platformsDeclareTheirReach() {
        let needs = Dictionary(uniqueKeysWithValues: PlatformRegistry.allPlatforms.map { ($0.id, $0.assistiveAccessNeed) })
        #expect(needs.filter { $0.value != AssistiveAccessNeed.none } == [
            "keyboard": everyApp,
            "trackpad": .allApps(device: "trackpad", sends: "trackpad gestures"),
            "tv": .ownApp,
            "iina": .ownApp,
            "mpv": .ownApp,
        ])
        #expect(PlatformRegistry.allPlatforms.needingFullControl.map(\.id) == ["trackpad", "keyboard"])
    }

    /// Keyboard and Trackpad start on only where granting them is the old
    /// switch. A version not read yet counts as the newer kind, so nothing
    /// that needs the warning is chosen before the Mac says it doesn't.
    @Test func appsNeedingFullControlStartOffWhereThatMeansTheOverride() {
        let platforms = PlatformRegistry.allPlatforms
        let rest: Set = ["quicktime", "tv", "music"]
        #expect(platforms.defaultSelection(on: before) == rest.union(["keyboard", "trackpad"]))
        #expect(platforms.defaultSelection(on: after) == rest)
        #expect(platforms.defaultSelection(on: nil) == rest)
    }

    /// A refused pointer event is silent, so Trackpad's status read is the
    /// only place a grant removed mid-session can show.
    @Test func trackpadChecksThePermissionOnEveryRead() {
        let trackpad = TrackpadApp()
        #expect(trackpad.combinedStatusScript(assumingAssistiveAccess: true).contains("UI elements enabled"))
        #expect(!KeyboardApp().combinedStatusScript(assumingAssistiveAccess: true).contains("UI elements enabled"))
    }

    @Test func trackpadGetsTheFullControlGuidance() {
        #expect(PermissionGuidance.resolve(kind: .accessibility, need: TrackpadApp().assistiveAccessNeed, macOSVersion: after) == .fullControl)
        #expect(PermissionGuidance.resolve(kind: .accessibilityLimited, need: TrackpadApp().assistiveAccessNeed, macOSVersion: after) == .fullControl)
    }

    // MARK: - Wording that depends on the apps

    @Test func oneAppIsNamedInTheSingular() {
        let copy = FullControlCopy(platforms: [KeyboardApp()])
        #expect(copy.reason == "Enabling keyboard controls lets Control work like an external keyboard.")
        #expect(copy.declineTitle == "Don’t Use Keyboard")
        #expect(copy.declineFootnote == "You can turn on Keyboard later in Manage Apps.")
        #expect(copy.setUpTitle == "Set Up Keyboard")
    }

    @Test func trackpadAloneIsNamedInTheSingular() {
        let copy = FullControlCopy(platforms: [TrackpadApp()])
        #expect(copy.reason == "Enabling trackpad controls lets Control work like an external trackpad.")
        #expect(copy.declineTitle == "Don’t Use Trackpad")
        #expect(copy.setUpTitle == "Set Up Trackpad")
    }

    @Test func twoAppsAreNamedTogether() {
        let copy = FullControlCopy(platforms: [KeyboardApp(), TrackpadApp()])
        #expect(copy.reason == "Enabling keyboard and trackpad controls lets Control work like an external keyboard and trackpad.")
        #expect(copy.declineTitle == "Don’t Use Keyboard and Trackpad")
        #expect(copy.declineFootnote == "You can turn on Keyboard and Trackpad later in Manage Apps.")
        #expect(copy.setUpTitle == "Set Up Keyboard and Trackpad")
    }

    /// The sentence says what Control does with the permission, so it may
    /// only list what the apps in play actually send.
    @Test func theAssuranceClaimsOnlyWhatIsSent() {
        #expect(FullControlCopy(platforms: [KeyboardApp()]).facts(mentioningRest: false)
            .contains { $0.headline == "Control uses it for your key presses" })
        #expect(FullControlCopy(platforms: [KeyboardApp(), TrackpadApp()]).facts(mentioningRest: false)
            .contains { $0.headline == "Control uses it for your key presses and trackpad gestures" })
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
