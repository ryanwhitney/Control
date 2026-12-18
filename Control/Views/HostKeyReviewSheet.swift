import SwiftUI
import UIKit
import MultiBlur

/// What's behind the host key warning's More Options: why Control didn't
/// connect, and the one way through for someone whose Mac really did change.
///
/// Leaving is the prominent action on every page. Accepting the new identity
/// is always there for the person who needs it, and never the highlighted
/// button: only they know whether their Mac changed.
struct HostKeyReviewSheet: View {
    enum Page: Hashable {
        case trust
        case checkOnMac
    }

    let issue: HostKeyIssue
    let onAccept: () -> Void
    let onDecline: () -> Void

    @State private var path: [Page]
    @ObservedObject private var preferences = UserPreferences.shared

    /// `path` opens the sheet partway in, for previews.
    init(issue: HostKeyIssue, path: [Page] = [], onAccept: @escaping () -> Void, onDecline: @escaping () -> Void) {
        self.issue = issue
        self.onAccept = onAccept
        self.onDecline = onDecline
        self._path = State(initialValue: path)
    }

    /// The old identity is accepted from the first page, a new one from the
    /// trust page; the check on the Mac offers whichever led to it.
    private var acceptTitle: String {
        issue.isReturnOfEarlierIdentity ? "Trust Old Identity" : "Trust This Mac"
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let date = issue.earlierIdentityReplacedAt {
                    EarlierIdentityPage(issue: issue, replacedAt: date, acceptTitle: acceptTitle, onAccept: onAccept, onDecline: onDecline)
                } else {
                    DifferentComputerPage(issue: issue, onDecline: onDecline)
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .trust:
                    TrustPage(issue: issue, acceptTitle: acceptTitle, onAccept: onAccept, onDecline: onDecline)
                case .checkOnMac:
                    CheckOnMacPage(issue: issue, acceptTitle: acceptTitle, onAccept: onAccept, onDecline: onDecline)
                }
            }
        }
        .themeTint(preferences.tintColorValue)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Pages

/// The usual case. Most people who get here are away from their Mac or had
/// its address reassigned, so that comes first; the way through is named for
/// the only cause that needs it.
private struct DifferentComputerPage: View {
    let issue: HostKeyIssue
    let onDecline: () -> Void

    var body: some View {
        HostKeyPage(
            isRoot: true,
            title: "A different computer answered",
            subtitle: "Control checks each Mac’s identity before signing in. This one didn’t match \(issue.computer.name), so nothing was sent."
        ) {
            HostKeyPanel {
                PanelEntry(
                    heading: "Away from home?",
                    detail: "Another device may be answering in your Mac’s place. Try again when you’re on the same network as your Mac."
                )
                Divider()
                PanelEntry(
                    heading: "At home?",
                    detail: "Your Mac’s address may have changed. Look for it under On Your Network and connect there."
                )
            }
            NavigationLink(value: HostKeyReviewSheet.Page.trust) {
                PanelRowLabel(title: "I erased or replaced this Mac")
            }
            .buttonStyle(.plain)
        } actions: {
            DeclineButton(action: onDecline)
        }
    }
}

private struct TrustPage: View {
    let issue: HostKeyIssue
    let acceptTitle: String
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        HostKeyPage(
            title: "Trust the new identity?",
            subtitle: "Erasing, reinstalling, or replacing a Mac gives it a new identity. If you did one of those, this is expected."
        ) {
            HostKeyPanel {
                PanelEntry(
                    heading: "If you didn’t, don’t continue.",
                    detail: "Another device could be posing as \(issue.computer.name) to get its password."
                )
            }
            CheckOnMacLink()
            PasswordNote()
        } actions: {
            AcceptButton(title: acceptTitle, action: onAccept)
            DeclineButton(action: onDecline)
        }
    }
}

/// The Mac is presenting a key that an earlier accepted change retired. A
/// device can't present a key it doesn't hold, so this is the Mac Control
/// first knew: either it switched back, or what was accepted in between
/// wasn't it.
private struct EarlierIdentityPage: View {
    let issue: HostKeyIssue
    let replacedAt: Date
    let acceptTitle: String
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        let day = HostKeyIssue.dayText(replacedAt)
        HostKeyPage(
            isRoot: true,
            title: "This Mac has its old identity again",
            subtitle: "On \(day) you trusted a new identity for \(issue.computer.name). It is now answering with the one Control knew before that."
        ) {
            HostKeyPanel {
                PanelEntry(
                    heading: "Switched startup disks or restored this Mac?",
                    detail: "Either one can bring an earlier identity back. This is expected."
                )
                Divider()
                PanelEntry(
                    heading: "Did neither?",
                    detail: "What you trusted on \(day) was not your Mac. Change your Mac’s login password."
                )
            }
            CheckOnMacLink()
            PasswordNote()
        } actions: {
            AcceptButton(title: acceptTitle, action: onAccept)
            DeclineButton(action: onDecline)
        }
    }
}

/// The one check that proves anything: the fingerprint read on the Mac's own
/// screen. Offered, never required.
private struct CheckOnMacPage: View {
    let issue: HostKeyIssue
    let acceptTitle: String
    let onAccept: () -> Void
    let onDecline: () -> Void

    private var key: SSHHostKey { issue.mismatch.presented }

    var body: some View {
        HostKeyPage(
            title: "Ask the Mac itself",
            subtitle: "A connection can be faked. What \(issue.computer.name) shows on its own screen can’t be."
        ) {
            if let path = key.pathOnMac {
                MacStepsCard(displayName: issue.computer.name, command: "ssh-keygen -lf \(path)")
                ExpectedOutputCard(displayName: issue.computer.name, key: key)
            } else {
                // No known file for this key type, so no command to offer.
                HostKeyPanel {
                    PanelCaption(text: "Fingerprint")
                    FingerprintText(fingerprint: key.fingerprint)
                    Text("If \(issue.computer.name) reports this fingerprint for its SSH host key, it’s safe to connect. If it reports a different one, don’t connect.")
                        .font(.callout)
                }
            }
        } actions: {
            AcceptButton(title: acceptTitle, action: onAccept)
            DeclineButton(action: onDecline)
        }
    }
}

// MARK: - Page chrome

/// Title, subtitle and cards scrolling above actions pinned to the bottom,
/// laid out like the app's help sheets.
private struct HostKeyPage<Content: View, Actions: View>: View {
    /// The sheet's first page has no bar: nothing to go back to, and an
    /// empty bar's height differs across iOS versions.
    var isRoot = false
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.title2).bold()
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            // Clear of the drag indicator where there's no bar to do it.
            .padding(.top, isRoot ? 36 : 4)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isRoot ? .hidden : .visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                actions
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .background {
                // A long page fades out under the buttons; without this its
                // text shows through and between them.
                let ground = Color(.systemBackground)
                LinearGradient(
                    colors: [ground.opacity(0), ground, ground, ground],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }
}

private struct HostKeyPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

private struct PanelEntry: View {
    let heading: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading)
                .font(.headline)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // One thought, read in one go.
        .accessibilityElement(children: .combine)
    }
}

private struct PanelCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

/// A card that reads as a row leading somewhere.
private struct PanelRowLabel: View {
    let title: String

    var body: some View {
        HStack {
            Text(title)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 12)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(.rect(cornerRadius: 12))
    }
}

private struct CheckOnMacLink: View {
    var body: some View {
        NavigationLink(value: HostKeyReviewSheet.Page.checkOnMac) {
            PanelRowLabel(title: "Check on the Mac first")
        }
        .buttonStyle(.plain)
    }
}

private struct PasswordNote: View {
    var body: some View {
        Text("Control will ask for this Mac’s password again.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }
}

/// The safe way out, and the only tinted button in the sheet.
private struct DeclineButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Don’t Connect")
                .multiblur([(10, 0.25), (50, 0.35)])
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .glassPillLabel()
                .fontWeight(.bold)
        }
        .glassPillButtonStyle(tint: .accentColor)
    }
}

/// Deliberately plain: available in one tap, without being the button the
/// eye lands on.
private struct AcceptButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .glassPillLabel(tint: .primary)
                .fontWeight(.bold)
        }
        .glassPillButtonStyle()
    }
}

// MARK: - Checking on the Mac

/// The errand as one card: where, the two steps, and what the command is, so
/// running it is informed.
private struct MacStepsCard: View {
    let displayName: String
    let command: String

    var body: some View {
        HostKeyPanel {
            PanelCaption(text: "On \(displayName)")
            NumberedStep(number: 1) {
                Text("Open Terminal. Press Command-Space and type “Terminal”.")
            }
            Divider()
            NumberedStep(number: 2) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Paste this command as one line and press Return.")
                    CopyableCommand(command: command)
                    Text("As a rule, never paste a command you don’t understand. This one reads the fingerprint and changes nothing on the Mac.")
                        .foregroundStyle(.secondary)
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("The command runs ssh-keygen, part of the software every Mac uses for Remote Login.")
                            Text("The “-lf” part asks for the fingerprint of a file, and the file is \(displayName)’s public identity key.")
                            Text("You can look the command up anywhere. It’s the standard way to read an SSH fingerprint.")
                        }
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Text("Learn more about ssh-keygen")
                            .fontWeight(.medium)
                    }
                }
            }
        }
    }
}

private struct NumberedStep<Content: View>: View {
    let number: Int
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number).")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            content
        }
        .font(.callout)
    }
}

/// One scrollable line that never wraps: that it's a single line is itself
/// the instruction for how it goes into Terminal.
private struct CopyableCommand: View {
    let command: String

    var body: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(command)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
            }
            CopyButton(text: command)
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            withAnimation { copied = true }
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                withAnimation { copied = false }
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(copied ? Color.green : Color.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Copied" : "Copy command")
    }
}

/// What the Mac will print. The fingerprint is highlighted; the fields around
/// it vary by Mac and take no part in the comparison, so they're dimmed.
private struct ExpectedOutputCard: View {
    let displayName: String
    let key: SSHHostKey
    @Environment(\.colorScheme) private var colorScheme

    private var keyTypeLabel: String {
        if key.keyType.contains("ed25519") { return "ED25519" }
        if key.keyType.contains("ecdsa") { return "ECDSA" }
        return key.keyType.uppercased()
    }

    private var keyBits: String {
        if key.keyType.hasSuffix("nistp384") { return "384" }
        if key.keyType.hasSuffix("nistp521") { return "521" }
        return "256"
    }

    private var line: NSAttributedString {
        let dim: [NSAttributedString.Key: Any] = [
            .font: FingerprintTypography.font,
            .foregroundColor: UIColor.secondaryLabel,
            .paragraphStyle: FingerprintTypography.paragraph,
        ]
        let code: [NSAttributedString.Key: Any] = [
            .font: FingerprintTypography.font,
            .foregroundColor: UIColor.label,
            .backgroundColor: UIColor.systemYellow.withAlphaComponent(colorScheme == .dark ? 0.5 : 0.35),
            .paragraphStyle: FingerprintTypography.paragraph,
        ]
        let result = NSMutableAttributedString(string: "\(keyBits) ", attributes: dim)
        result.append(NSAttributedString(string: key.fingerprint, attributes: code))
        // The comment is whatever the Mac stamped on the key when it was
        // made, so "…" beats showing a value it won't print.
        result.append(NSAttributedString(string: " … (\(keyTypeLabel))", attributes: dim))
        return result
    }

    /// Only the fingerprint is spelled out, so it can be compared by ear.
    private var lineAccessibility: NSAttributedString {
        let result = NSMutableAttributedString(string: "Fingerprint: ")
        result.append(FingerprintTypography.spelledOut(key.fingerprint))
        return result
    }

    var body: some View {
        HostKeyPanel {
            PanelCaption(text: "The Mac should print")
            CharacterWrappingText(attributedText: line, accessibilityAttributedLabel: lineAccessibility)
            Text("**If it prints the highlighted fingerprint**, this really is \(displayName).")
                .font(.callout)
            Text("**If the fingerprint is different**, whatever answered isn’t your Mac. Don’t connect.")
                .font(.callout)
        }
    }
}

// MARK: - Fingerprint text

private enum FingerprintTypography {
    static var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        style.hyphenationFactor = 0
        return style
    }

    static var font: UIFont {
        UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .medium))
    }

    static func attributed(_ fingerprint: String) -> NSAttributedString {
        NSAttributedString(string: fingerprint, attributes: [
            .font: font,
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph,
        ])
    }

    static func spelledOut(_ fingerprint: String) -> NSAttributedString {
        NSAttributedString(string: fingerprint, attributes: [.accessibilitySpeechSpellOut: true])
    }
}

/// UILabel-backed text. SwiftUI's `Text` hyphenates when it breaks a long
/// run, which would put dashes inside a code being compared character for
/// character; a label wrapping by character breaks cleanly anywhere.
private struct CharacterWrappingText: UIViewRepresentable {
    let attributedText: NSAttributedString
    var accessibilityAttributedLabel: NSAttributedString?

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byCharWrapping
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.attributedText = attributedText
        label.accessibilityAttributedLabel = accessibilityAttributedLabel
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fitted.height)
    }
}

private struct FingerprintText: View {
    let fingerprint: String

    var body: some View {
        CharacterWrappingText(
            attributedText: FingerprintTypography.attributed(fingerprint),
            accessibilityAttributedLabel: FingerprintTypography.spelledOut(fingerprint)
        )
    }
}

// MARK: - Previews

private enum HostKeyReviewPreview {
    static let computer = Connection(
        id: "preview", name: "Ryan’s MacBook Pro", host: "Ryans-MacBook-Pro.local", type: .manual, lastUsername: "ryan"
    )
    static let original = SSHHostKey(fingerprint: "SHA256:0ZhfeRMx5FYwJaKMXuo5um4RQoMu17SCAR2jXU5wFVY", keyType: "ssh-ed25519")
    static let other = SSHHostKey(fingerprint: "SHA256:2Kug8N6AtOj8fzQCKPYKpH6A+7m6U6N5fia5nJY5q7c", keyType: "ssh-ed25519")

    static var changed: HostKeyIssue {
        HostKeyIssue(
            computer: computer,
            mismatch: HostKeyMismatch(expected: original, presented: other),
            record: HostKeyStore.Record(key: original, pinnedAt: .now)
        )
    }

    static var returned: HostKeyIssue {
        let replacedAt = Date.now.addingTimeInterval(-15 * 86_400)
        return HostKeyIssue(
            computer: computer,
            mismatch: HostKeyMismatch(expected: other, presented: original),
            record: HostKeyStore.Record(key: other, pinnedAt: replacedAt, replaced: original, replacedAt: replacedAt)
        )
    }
}

#Preview("A different computer answered") {
    Color.clear.sheet(isPresented: .constant(true)) {
        HostKeyReviewSheet(issue: HostKeyReviewPreview.changed, onAccept: {}, onDecline: {})
    }
    .preferredColorScheme(.dark)
}

#Preview("Trust") {
    Color.clear.sheet(isPresented: .constant(true)) {
        HostKeyReviewSheet(issue: HostKeyReviewPreview.changed, path: [.trust], onAccept: {}, onDecline: {})
    }
    .preferredColorScheme(.dark)
}

#Preview("Check on the Mac") {
    Color.clear.sheet(isPresented: .constant(true)) {
        HostKeyReviewSheet(issue: HostKeyReviewPreview.changed, path: [.trust, .checkOnMac], onAccept: {}, onDecline: {})
    }
    .preferredColorScheme(.dark)
}

#Preview("Old identity again") {
    Color.clear.sheet(isPresented: .constant(true)) {
        HostKeyReviewSheet(issue: HostKeyReviewPreview.returned, onAccept: {}, onDecline: {})
    }
    .preferredColorScheme(.dark)
}
