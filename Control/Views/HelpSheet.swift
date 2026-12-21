import SwiftUI
import MultiBlur

/// Chrome for the app's help sheets: title and subtitle, the caller's
/// instruction sections, an optional explainer above the mail link, and the
/// dismissing OK pill.
struct HelpSheet<Content: View, Explainer: View>: View {
    private let title: String
    private let subtitle: Text
    /// Nil leaves the mail link out, for a sheet that explains rather than
    /// instructs.
    private let mail: HelpSheetMail?
    private let detents: Set<PresentationDetent>
    private let ctaText: String
    /// Nil dismisses.
    private let ctaAction: (() -> Void)?
    /// A plain button above the pill, for the way out of a decision.
    private let secondaryAction: HelpSheetAction?
    private let footnote: String?
    /// Puts a spinner beside the footnote, for a sheet that closes by itself.
    private let footnoteShowsActivity: Bool
    private let content: Content
    private let explainer: Explainer

    @State private var showMailComposer = false
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        subtitle: Text,
        mail: HelpSheetMail?,
        detents: Set<PresentationDetent> = [.medium, .large],
        ctaText: String = "OK",
        ctaAction: (() -> Void)? = nil,
        secondaryAction: HelpSheetAction? = nil,
        footnote: String? = nil,
        footnoteShowsActivity: Bool = false,
        @ViewBuilder content: () -> Content,
        @ViewBuilder explainer: () -> Explainer
    ) {
        self.title = title
        self.subtitle = subtitle
        self.mail = mail
        self.detents = detents
        self.ctaText = ctaText
        self.ctaAction = ctaAction
        self.secondaryAction = secondaryAction
        self.footnote = footnote
        self.footnoteShowsActivity = footnoteShowsActivity
        self.content = content()
        self.explainer = explainer()
    }

    init(
        title: String,
        subtitle: String,
        mailSubject: String,
        mailBody: String,
        detents: Set<PresentationDetent> = [.medium, .large],
        ctaText: String = "OK",
        @ViewBuilder content: () -> Content,
        @ViewBuilder explainer: () -> Explainer
    ) {
        self.init(
            title: title,
            subtitle: Text(subtitle),
            mail: HelpSheetMail(subject: mailSubject, body: mailBody),
            detents: detents,
            ctaText: ctaText,
            content: content,
            explainer: explainer
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title)
                            .font(.title2).bold()
                            .accessibilityAddTraits(.isHeader)
                        subtitle
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(Color.clear)

                content

                if mail != nil || Explainer.self != EmptyView.self {
                    Section {
                        VStack(alignment: .leading, spacing: 16) {
                            explainer
                            if mail != nil {
                                Button {
                                    showMailComposer = true
                                } label: {
                                    (Text("Have any questions, or need a hand? ")
                                        .foregroundStyle(.secondary)
                                        + Text("Email me anytime.")
                                        .foregroundStyle(.tint))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
                }
            }
            // No `.listStyle`: the platform default draws the rounded inset
            // card, while `.grouped` would run the steps edge to edge.
            .scrollContentBackground(.hidden)
            .listSectionSpacing(8)

            VStack(spacing: 10) {
                if let secondaryAction {
                    Button(action: secondaryAction.action) {
                        Text(secondaryAction.title)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .foregroundStyle(.secondary)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if let ctaAction {
                        ctaAction()
                    } else {
                        dismiss()
                    }
                } label: {
                    HStack {
                        Text(ctaText)
                            .multiblur([(10, 0.25), (50, 0.35)])
                    }
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel()
                    .fontWeight(.bold)
                }
                .glassPillButtonStyle(tint: .accentColor)
                .frame(maxWidth: .infinity)

                if let footnote {
                    HStack(spacing: 8) {
                        if footnoteShowsActivity {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(footnote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
        }
        .background(.ultraThickMaterial)
        .themeTint(preferences.tintColorValue)
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showMailComposer) {
            if let mail {
                MailComposer(
                    isPresented: $showMailComposer,
                    subject: mail.subject,
                    recipient: "ryan.whitney@me.com",
                    body: "\n\n\n\n--\n" + mail.body
                )
            }
        }
    }
}

struct HelpSheetMail {
    let subject: String
    /// Prose below the reply separator, which the sheet supplies in full.
    let body: String
}

struct HelpSheetAction {
    let title: String
    let action: () -> Void
}

extension HelpSheet where Explainer == EmptyView {
    init(
        title: String,
        subtitle: String,
        mailSubject: String,
        mailBody: String,
        detents: Set<PresentationDetent> = [.medium, .large],
        ctaText: String = "OK",
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            mailSubject: mailSubject,
            mailBody: mailBody,
            detents: detents,
            ctaText: ctaText,
            content: content,
            explainer: { EmptyView() }
        )
    }

    init(
        title: String,
        subtitle: Text,
        mail: HelpSheetMail?,
        detents: Set<PresentationDetent> = [.medium, .large],
        ctaText: String = "OK",
        ctaAction: (() -> Void)? = nil,
        secondaryAction: HelpSheetAction? = nil,
        footnote: String? = nil,
        footnoteShowsActivity: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            mail: mail,
            detents: detents,
            ctaText: ctaText,
            ctaAction: ctaAction,
            secondaryAction: secondaryAction,
            footnote: footnote,
            footnoteShowsActivity: footnoteShowsActivity,
            content: content,
            explainer: { EmptyView() }
        )
    }
}

/// Numbered instructions; each step's emphasis is baked into its `Text`.
struct HelpSheetStep {
    let text: Text
    /// A secondary line under the step, for an aside that shouldn't interrupt it.
    var detail: Text?
    /// A link under the step, for a name the step can't stop to explain.
    var explanation: HelpSheetExplanation?
    /// What the Mac shows at this step.
    var screenshot: HelpSheetScreenshot?
}

/// What a step's link says and the sheet it opens.
struct HelpSheetExplanation {
    let linkTitle: String
    let title: String
    let text: Text
}

struct HelpSheetScreenshot {
    let imageName: String
    /// Says what the picture shows; it's read as part of the step.
    let description: String
    var maxHeight: CGFloat = 150
}

struct HelpSheetSteps: View {
    let steps: [HelpSheetStep]

    init(steps: [HelpSheetStep]) {
        self.steps = steps
    }

    init(steps: [Text]) {
        self.steps = steps.map { HelpSheetStep(text: $0) }
    }

    var body: some View {
        Section {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HelpSheetStepRow(number: index + 1, step: step)
            }
        }
    }
}

private struct HelpSheetStepRow: View {
    let number: Int
    let step: HelpSheetStep

    @State private var isShowingExplanation = false

    var body: some View {
        HStack(alignment: .top) {
            Text("\(number).")
                .frame(minWidth: 16, alignment: .leading)
                .foregroundStyle(.secondary)
                // Read as part of the instruction below.
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                step.text
                    .accessibilityLabel(Text("\(number). ") + step.text)
                if let detail = step.detail {
                    detail
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let explanation = step.explanation {
                    Button(explanation.linkTitle) {
                        isShowingExplanation = true
                    }
                    // Plain, or the list would make the whole row the button.
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                    .sheet(isPresented: $isShowingExplanation) {
                        HelpSheet(title: explanation.title, subtitle: explanation.text, mail: nil, detents: [.medium]) {
                            EmptyView()
                        }
                    }
                }
                if let screenshot = step.screenshot {
                    Image(screenshot.imageName)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: screenshot.maxHeight)
                        .clipShape(.rect(cornerRadius: 8))
                        .padding(.top, 6)
                        .accessibilityLabel(screenshot.description)
                }
            }
        }
        .padding(.vertical, 6)
        // One instruction where it can be. A link has to stay its own
        // element: a button folded into a combined one can't be activated.
        .accessibilityElement(children: step.explanation == nil ? .combine : .contain)
    }
}
