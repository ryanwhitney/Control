import SwiftUI

/// Marks an app that needs the full-control permission on macOS 27.3 and later.
struct FullControlMarker: View {
    var body: some View {
        Image(systemName: "exclamationmark.circle.fill")
            .foregroundStyle(.orange)
            .font(.footnote)
            .accessibilityLabel(ProtectionOverrideCopy.markerMeaning)
    }
}

/// What "How to fix this" opens: the instructions that fit the missing
/// permission, the platform, and the Mac's macOS version.
struct PermissionGuidanceSheet: View {
    let platform: any AppPlatform
    let kind: PermissionKind
    let macOSVersion: MacOSVersion?
    /// Every platform in play that shares the full-control permission. They
    /// are explained, set up, and turned off together.
    let fullControlPlatforms: [any AppPlatform]
    /// Nil where turning them off would leave nothing to control.
    let onDecline: (() -> Void)?
    /// Reads the Mac again. `filingRequest` also asks macOS for the permission,
    /// which is what lists Control under Recently Requested there.
    let refresh: @MainActor (_ filingRequest: Bool) async -> Void

    var body: some View {
        switch PermissionGuidance.resolve(kind: kind, need: platform.assistiveAccessNeed, macOSVersion: macOSVersion) {
        case .steps(let kind):
            PermissionsHelpSheet(kind: kind)
        case .ownApp:
            OwnAppPermissionSheet(platform: platform)
                // Step 2 depends on the request having been filed.
                .task { await refresh(true) }
        case .fullControl:
            FullControlPermissionSheet(
                platforms: fullControlPlatforms,
                isLimited: kind == .accessibilityLimited,
                onDecline: onDecline,
                refresh: refresh
            )
        }
    }
}

/// Why the marked apps need the override, for someone still choosing apps.
struct FullControlInfoSheet: View {
    let platforms: [any AppPlatform]

    var body: some View {
        let copy = FullControlCopy(platforms: platforms)
        HelpSheet(
            title: FullControlCopy.title,
            subtitle: Text(copy.reason),
            mail: nil,
            detents: [.large]
        ) {
            FullControlWarningSections(copy: copy, mentionsRest: true)
        }
    }
}

/// The decision, then the steps, for turning on the override. The steps stay up
/// until the Mac reports the permission, which closes the sheet from outside.
struct FullControlPermissionSheet: View {
    let platforms: [any AppPlatform]
    /// The Mac allows some apps but not all, which needs different steps.
    let isLimited: Bool
    let onDecline: (() -> Void)?
    let refresh: @MainActor (_ filingRequest: Bool) async -> Void

    @State private var hasContinued = false
    /// Latches `isLimited`, which goes false partway down its own steps: they
    /// begin by removing Control from the Mac's list. Without this the steps
    /// would change under the person following them.
    @State private var hasShownLimitedSteps = false
    @Environment(\.dismiss) private var dismiss

    private var copy: FullControlCopy { FullControlCopy(platforms: platforms) }

    private var showsLimitedSteps: Bool { isLimited || hasShownLimitedSteps }

    private var declineAction: HelpSheetAction? {
        guard let onDecline else { return nil }
        return HelpSheetAction(title: copy.declineTitle) {
            dismiss()
            onDecline()
        }
    }

    var body: some View {
        Group {
            if hasContinued {
                HelpSheet(
                    title: showsLimitedSteps ? FullControlCopy.limitedTitle : FullControlCopy.stepsTitle,
                    subtitle: showsLimitedSteps ? copy.limitedSubtitle : copy.stepsSubtitle,
                    mail: ProtectionOverrideCopy.mail,
                    detents: [.large],
                    secondaryAction: declineAction,
                    footnote: FullControlCopy.waiting,
                    footnoteShowsActivity: true
                ) {
                    HelpSheetSteps(steps: showsLimitedSteps ? copy.limitedSteps : copy.steps)
                }
                .onChange(of: isLimited, initial: true) { _, isLimited in
                    if isLimited {
                        hasShownLimitedSteps = true
                    }
                }
            } else {
                HelpSheet(
                    title: FullControlCopy.title,
                    subtitle: Text(copy.reason),
                    mail: nil,
                    detents: [.large],
                    ctaText: FullControlCopy.continueTitle,
                    ctaAction: { hasContinued = true },
                    secondaryAction: declineAction,
                    footnote: declineAction == nil ? nil : copy.declineFootnote
                ) {
                    FullControlWarningSections(copy: copy, mentionsRest: false)
                }
            }
        }
        .task(id: hasContinued) {
            guard hasContinued else {
                // A stale readout wouldn't know yet whether the Mac allows
                // certain apps, which changes the steps.
                await refresh(false)
                return
            }
            while !Task.isCancelled {
                await refresh(true)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// macOS's warning, quoted so it's recognised when it appears, then what the
/// permission means in Control's own words.
private struct FullControlWarningSections: View {
    let copy: FullControlCopy
    let mentionsRest: Bool

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(FullControlCopy.warningLead)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(FullControlCopy.warningQuote)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        .listRowBackground(Color.orange.opacity(0.14))

        Section {
            ForEach(copy.facts(mentioningRest: mentionsRest), id: \.self) { fact in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: fact.symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fact.headline)
                            .fontWeight(.semibold)
                        if !fact.detail.isEmpty {
                            Text(fact.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Adding one app to Control's list, for a platform whose keys go only there.
struct OwnAppPermissionSheet: View {
    let platform: any AppPlatform

    var body: some View {
        let copy = OwnAppPermissionCopy(platform: platform)
        HelpSheet(
            title: copy.title,
            subtitle: copy.subtitle,
            mail: ProtectionOverrideCopy.mail,
            detents: [.large]
        ) {
            HelpSheetSteps(steps: copy.steps)
        }
    }
}

#Preview("Why full control") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FullControlInfoSheet(platforms: [KeyboardApp()])
    }
}

#Preview("Decide, then steps") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FullControlPermissionSheet(platforms: [KeyboardApp()], isLimited: false, onDecline: {}, refresh: { _ in })
    }
}

#Preview("Keyboard and Trackpad") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FullControlPermissionSheet(platforms: [KeyboardApp(), TrackpadApp()], isLimited: false, onDecline: {}, refresh: { _ in })
    }
}

#Preview("Certain apps only") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FullControlPermissionSheet(platforms: [KeyboardApp()], isLimited: true, onDecline: {}, refresh: { _ in })
    }
}

#Preview("TV skipping") {
    Color.clear.sheet(isPresented: .constant(true)) {
        OwnAppPermissionSheet(platform: TVApp())
    }
}
