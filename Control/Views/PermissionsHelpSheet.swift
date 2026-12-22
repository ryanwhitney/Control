import SwiftUI

/// What to do about a "Permissions Required" readout: the steps to follow on the
/// Mac and the name to look for once you're there. Instructions only — these are
/// the Mac's settings, so there's nothing for the phone to link to.
struct PermissionsHelpSheet: View {
    let kind: PermissionKind

    private var title: String {
        switch kind {
        case .automation: return "Automation permission needed"
        case .accessibility, .accessibilityLimited: return "Device Control permission needed"
        }
    }

    private var explanation: String {
        switch kind {
        case .automation:
            return "Your Mac asks permission for each app Control works with. You only have to do this once."
        case .accessibility, .accessibilityLimited:
            return "These controls need permission to control your Mac’s keyboard and pointer. You only have to do this once."
        }
    }
    
    private var mailSubject: String {
        switch kind {
        case .automation: return "📱 Automation permissions help/question"
        case .accessibility, .accessibilityLimited: return "📱 Device Control permissions help/question"
        }
    }

    /// Emphasis baked in, matching the Remote Login steps.
    private var steps: [HelpSheetStep] {
        let openSettings = HelpSheetStep(text: Text("Open ") + Text("System Settings").bold() + Text(" on your Mac."))
        switch kind {
        case .automation:
            return [
                openSettings,
                HelpSheetStep(text: Text("Go to ") + Text("Privacy & Security").bold() + Text(", then ") + Text("Automation").bold() + Text(".")),
                HelpSheetStep(text: Text("Find ") + Text("sshd-keygen-wrapper").bold() + Text(", then turn on the apps you want to control as well as ") + Text("System Events").bold() + Text(".")),
            ]
        case .accessibility, .accessibilityLimited:
            return [
                openSettings,
                HelpSheetStep(
                    text: Text("Go to ") + Text("Privacy & Security").bold() + Text(", then ") + Text("Device Control and Data Access").bold() + Text("."),
                    detail: Text("Prior versions of macOS may show this in ") + Text (" Privacy & Security ").bold() + Text(Image(systemName: "chevron.right")).font(.caption2) + Text(" Accessibility").bold()
                ),
                HelpSheetStep(text: Text("Turn on ") + Text("sshd-keygen-wrapper").bold() + Text(".")),
            ]
        }
    }

    var body: some View {
        HelpSheet(
            title: title,
            subtitle: Text(explanation),
            mail: HelpSheetMail(
                subject: mailSubject,
                body: "Let me know what’s happening above and I’ll get back to you as soon as possible. If you’re able to, please also let me know what app you’re trying to control."
            )
        ) {
            HelpSheetSteps(steps: steps)
        } explainer: {
            LauncherNameExplainer()
        }
    }
}

/// Why the Mac's settings name sshd-keygen-wrapper and not Control.
struct LauncherNameExplainer: View {
    static let text = Text("Control isn’t installed on your Mac, so macOS can't set permissions for it. **sshd-keygen-wrapper** is the built-in macOS process that Remote Login uses for external connections, so that’s what needs permissions enabled.")

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Why **sshd-keygen-wrapper**?")
            Self.text
        }
    }
}

#Preview("Accessibility") {
    Color.clear.sheet(isPresented: .constant(true)) {
        PermissionsHelpSheet(kind: .accessibility)
    }
}

#Preview("Automation") {
    Color.clear.sheet(isPresented: .constant(true)) {
        PermissionsHelpSheet(kind: .automation)
    }
}
