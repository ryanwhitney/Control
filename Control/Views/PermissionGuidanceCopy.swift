import SwiftUI

// The wording for the macOS 27.3 permission screens, kept together so it can
// be read and revised as one piece. The sheets and rows take their text from
// here and hold none of their own.

/// What both sets of instructions share.
enum ProtectionOverrideCopy {
    /// Non-breaking hyphens keep the name whole, as it reads on the Mac.
    static let launcherName = "sshd\u{2011}keygen\u{2011}wrapper"

    static let settingsPathStep = Text("In **System Settings**, go to **Privacy & Security**, then **System & App Protection Override**.")
    static let addLauncherStep = Text("Click **+**, then choose **\(launcherName)**.")
    /// Goes on the first step of a sheet to name the launcher.
    static let launcherExplanation = HelpSheetExplanation(
        linkTitle: "Why \(launcherName)?",
        title: "Why “\(launcherName)”?",
        text: LauncherNameExplainer.text
    )
    static let confirmWarningsStep = Text("Read each warning and click **OK**. Then press **Allow System & App Protection Override**. You’ll need to enter your Mac password.")

    static let addMenuScreenshot = HelpSheetScreenshot(
        imageName: "protection-override-add-menu",
        description: "The menu from the + button lists sshd-keygen-wrapper under Recently Requested.",
        maxHeight: 96
    )
    static let dialogScreenshot = HelpSheetScreenshot(
        imageName: "protection-override-dialog",
        description: "A dialog titled Choose Apps for sshd-keygen-wrapper to Control. Its buttons are Override System Protections, Cancel, and Choose Apps.",
        maxHeight: 190
    )
    static let appListScreenshot = HelpSheetScreenshot(
        imageName: "protection-override-app-list",
        description: "The list of apps for sshd-keygen-wrapper shows TV set to Ask First.",
        maxHeight: 120
    )

    static let mail = HelpSheetMail(
        subject: "📱 Permissions help/question",
        body: "Let me know what’s happening above and I’ll get back to you as soon as possible. If you’re able to, please also let me know what app you’re trying to control."
    )

    /// The marker's meaning, on Choose Apps and for VoiceOver.
    static let markerMeaning = "Needs full control of your Mac"
    static let markerLearnMore = "Learn more"
}

/// For the platforms that act on whatever is in front. Built from them so it
/// names only the ones in play and claims only what they send.
struct FullControlCopy {
    private let names: [String]
    private let devices: [String]
    private let sends: [String]

    init(platforms: [any AppPlatform]) {
        names = platforms.map(\.name)
        var devices: [String] = []
        var sends: [String] = []
        for platform in platforms {
            guard case .allApps(let device, let sent) = platform.assistiveAccessNeed else { continue }
            devices.append(device)
            sends.append(sent)
        }
        self.devices = devices
        self.sends = sends
    }

    private static func list(_ items: [String]) -> String {
        items.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }

    private var nameList: String { Self.list(names) }
    private var deviceList: String { Self.list(devices) }
    private var isPlural: Bool { names.count > 1 }

    // MARK: Why, and the warning

    static let title = "Some controls require additional permissions on your Mac"

    var reason: String {
        "Enabling \(deviceList) controls lets Control work like an external \(deviceList)."
    }

    static let warningLead = "Your Mac will warn you:"
    /// macOS's own words, from the dialog in step 3.
    static let warningQuote = "“Your Mac will not be able to keep your data private and secure if you allow this app to override system protections.”"

    struct Fact: Hashable {
        let symbol: String
        let headline: String
        let detail: String
    }

    /// What to know before deciding: a line to scan, then the sentence behind it.
    func facts(mentioningRest: Bool) -> [Fact] {
        var facts = [
            Fact(
                symbol: "desktopcomputer",
                headline: "The warning is accurate",
                detail: "macOS only allows full \(deviceList) control with a permission that covers your whole Mac."
            ),
            Fact(
                symbol: "hand.rays.fill",
                headline: "Control uses it only for your \(Self.list(sends))",
                detail: "Control is open source, so anyone can review its code. You’re still choosing to trust it with a powerful permission."
            ),
            Fact(
                symbol: "network",
                headline: "Other apps can use it too",
                detail: "Any other app you connect to your Mac through Remote Login gets this permission as well."
            ),
            Fact(
                symbol: "gearshape",
                headline: "You can disable it at any time",
                detail: ""
            ),
        ]
        if mentioningRest {
            facts.append(Fact(
                symbol: "checkmark.circle",
                headline: "It’s optional",
                detail: "Without it, you can still use Control with specific apps and system volume."
            ))
        }
        return facts
    }

    // MARK: The decision

    static let continueTitle = "See Instructions To Enable"

    var declineTitle: String { "Don’t Use \(nameList)" }

    var declineFootnote: String {
        "You can turn on \(nameList) later in Manage Apps."
    }

    // MARK: Steps

    static let stepsTitle = "Enable System & App Protection Override for Control"
    var stepsSubtitle: Text { Text("Required for \(nameList) controls.") }

    /// The dialog's default button is the one that can't work here.
    private var overrideStep: HelpSheetStep {
        HelpSheetStep(
            text: Text("Click **Override System Protections**."),
            detail: Text("**Choose Apps** won’t work for \(nameList)."),
            screenshot: ProtectionOverrideCopy.dialogScreenshot
        )
    }

    var steps: [HelpSheetStep] {
        [
            HelpSheetStep(text: ProtectionOverrideCopy.settingsPathStep),
            HelpSheetStep(text: ProtectionOverrideCopy.addLauncherStep, explanation: ProtectionOverrideCopy.launcherExplanation, screenshot: ProtectionOverrideCopy.addMenuScreenshot),
            overrideStep,
            HelpSheetStep(text: ProtectionOverrideCopy.confirmWarningsStep),
        ]
    }

    static let waiting = "Waiting for your Mac…"

    // MARK: Allowed for certain apps only

    static let limitedTitle = "Additional permissions needed"

    var limitedSubtitle: Text {
        Text("You’ve enabled permissions for certain apps, but \(nameList) \(isPlural ? "need" : "needs") full control instead.")
    }

    var limitedSteps: [HelpSheetStep] {
        [
            HelpSheetStep(text: ProtectionOverrideCopy.settingsPathStep),
            HelpSheetStep(text: Text("Select **\(ProtectionOverrideCopy.launcherName)**, then click **–**."), explanation: ProtectionOverrideCopy.launcherExplanation),
            HelpSheetStep(text: ProtectionOverrideCopy.addLauncherStep),
            overrideStep,
            HelpSheetStep(text: ProtectionOverrideCopy.confirmWarningsStep),
        ]
    }

    // MARK: Permissions screen

    static let rowAction = "Set Up"
    static let rowSpokenStatus = "needs to be set up on your Mac"

    var setUpTitle: String { "Set Up \(nameList)" }
}

/// For a platform that sends keys to its own app only.
struct OwnAppPermissionCopy {
    let title: String
    let subtitle: Text
    let steps: [HelpSheetStep]

    init(platform: any AppPlatform) {
        let name = platform.name
        if platform is TVApp {
            title = "Allow skipping in TV"
            subtitle = Text("Control skips in TV by sending arrow key presses, like an external keyboard. This requires additional permissions.")
        } else {
            title = "Enable permissions for \(name)"
            subtitle = Text("Control works with \(name) by sending key commands, like an external keyboard. This requires additional permissions.")
        }
        steps = [
            HelpSheetStep(text: ProtectionOverrideCopy.settingsPathStep),
            HelpSheetStep(text: ProtectionOverrideCopy.addLauncherStep, explanation: ProtectionOverrideCopy.launcherExplanation),
            HelpSheetStep(text: Text("Click **Choose Apps**, then add **\(name)**.")),
            HelpSheetStep(
                text: Text("Next to \(name), change **Ask First** to **Always**."),
                // The picture shows TV's row; another app's would mislead.
                screenshot: platform is TVApp ? ProtectionOverrideCopy.appListScreenshot : nil
            ),
        ]
    }
}
