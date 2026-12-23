import SwiftUI
import MultiBlur

struct WhatsNewView: View {
    @StateObject private var preferences = UserPreferences.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var bottomPanelHeight: CGFloat = 0
    let onDismiss: () -> Void

    /// The sheet only floats as a centered, bordered card in regular-width
    /// presentations (e.g. iPad). On iPhone it's a full-screen sheet, where a
    /// border would look out of place.
    private var isFloatingDialog: Bool {
        horizontalSizeClass == .regular
    }

    private let newFeatures = [
        WhatsNewFeature(
            icon: "rectangle.and.hand.point.up.left.filled",
            title: "Trackpad Controls",
            description: Text("Click. Click. Drag. Scroll. Control your cursor from your phone.")
        ),
        WhatsNewFeature(
            icon: "rectangle.split.2x1.fill",
            title: "iPhone Duo Support",
            description: Text("Better late than never!")
        ),
        WhatsNewFeature(
            icon: "info.circle.text.page.fill",
            title: "macOS 27.3+ Permissions Guidance",
            description: Text("Some controls require advanced permissions on recent versions of macOS. Control will help you make an informed choice.")
        ),
    ]

    var body: some View {
        NavigationView {
            ZStack(alignment: .top) {
                // Scrollable Content
                ScrollView {
                    VStack(spacing: 16) {
                        // Header
                        VStack(spacing: 8) {
                            Image(systemName: "hand.rays.fill")
                                .font(.system(size: 36))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.secondary, .tint)
                                .padding(.top, 20)
                                .multiblur([(30, 0.85),(100, 0.55),(200, 0.6)])
                                .accessibilityHidden(true)
                            VStack(spacing: 6) {
                                Text("What’s New")
                                    .font(.title)
                                    .fontWeight(.bold)
                                    .accessibilityAddTraits(.isHeader)
                                Text("Control, at your fingertips.")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top)
                        .padding(.bottom, 6)

                        // Features
                        VStack(spacing: 16) {
                            ForEach(newFeatures) { feature in
                                FeatureCard(feature: feature)
                            }
                            VStack(spacing: 10){
                                (Text("Thanks to all who provided feedback. ") + Text(Image(systemName: "heart.fill").symbolRenderingMode(.multicolor)))
                                    .accessibilityLabel("Thanks to all who provided feedback.")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 8)
                            Text("VERSION 2.2.0")
                                .font(.footnote)
                                .tracking(1)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal)
                    }
                    // Clearance for the floating Continue panel, measured live
                    // so it stays right when Dynamic Type grows the button.
                    .padding(.bottom, bottomPanelHeight + 12)
                }
                .scrollContentBackground(.hidden)

                // Fixed Button at Bottom
                VStack {
                    Spacer()
                    BottomButtonPanel(height: $bottomPanelHeight) {
                        if #available(iOS 26.0, *) {
                            Button {
                                preferences.markWhatsNewAsSeen()
                                onDismiss()
                            } label: {
                                continueLabel
                            }
                            .glassPillButtonStyle(tint: .accentColor)
                            .padding(.horizontal)
                            .padding(.vertical, 16)
                        } else {
                            Button {
                                preferences.markWhatsNewAsSeen()
                                onDismiss()
                            } label: {
                                continueLabel
                            }
                            .cornerRadius(12)
                            .buttonStyle(.bordered)
                            .tint(.accentColor)
                            .padding(.horizontal)
                            .padding(.vertical, 16)
                        }
                    }
                }
            }
            .background(Color(.black))
            .border(Color(.gray).opacity(isFloatingDialog ? 0.5 : 0), width: 1)
            .navigationBarHidden(true)
        }
        .presentationBackground(.black)
        .themeTint(preferences.tintColorValue)
    }
    

    private var continueLabel: some View {
        HStack {
            Text("Continue")
                .font(.headline)
                .multiblur([(10, 0.25), (50, 0.35)])
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .fontWeight(.bold)
    }
}

struct FeatureCard: View {
    let feature: WhatsNewFeature

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle()
                    .fill(.tint.opacity(0.1))
                    .frame(width: 44, height: 44)

                Image(systemName: feature.icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(feature.title)
                    .font(.headline)
                    .fontWeight(.semibold)

                feature.description
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding()
        .background(.ultraThinMaterial)
        .cornerRadius(20)
        .accessibilityElement(children: .combine)
    }
}

struct WhatsNewFeature: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    let description: Text
}

#Preview {
    WhatsNewView(onDismiss: {})
}


