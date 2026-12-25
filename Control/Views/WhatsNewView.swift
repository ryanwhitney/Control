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
            description: Text("Two screens, one Control")
        ),
        WhatsNewFeature(
            icon: "info.circle.text.page.fill",
            title: "macOS 27.3+ Permissions",
            description: Text("Some controls now require more permissions on your Mac. Control will help you make an informed choice.")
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
                            WhatsNewHand()
                                .padding(.top, 20)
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
                                HStack{
                                    Image(systemName: "heart.fill")
                                    Image(systemName: "bolt.fill")
                                    Image(systemName: "play.fill")
                                }
                                .foregroundStyle(Gradient(colors: [.secondary.opacity(0.5), .secondary.opacity(0.4)]))
                                Text("Powered by your feedback. Thanks to all who provided ideas and testing.")
                                Text("VERSION 2.3.0")
                                    .font(.footnote)
                                    .tracking(1)
                                    .foregroundStyle(.secondary.opacity(0.8))
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 8)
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

/// The hand at the top: its rays light one after another as the sheet opens,
/// and its glow spreads over the screen and then breathes.
private struct WhatsNewHand: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasLit = false
    @State private var isBreathing = false

    private var isLit: Bool { hasLit || reduceMotion }

    var body: some View {
        ZStack {
            symbol
                .foregroundStyle(.secondary, .clear)
            symbol
                .foregroundStyle(.clear, .tint)
                .mask { RaySweep(progress: isLit ? 1 : 0) }
                .animation(.easeOut(duration: 0.5), value: isLit)
        }
        .multiblur([(30, 0.85), (100, 0.55), (200, 0.6)])
        .background { glow }
        .task {
            guard !reduceMotion else { return }
            // Lets the sheet get most of the way up first.
            try? await Task.sleep(for: .seconds(0.4))
            hasLit = true
            isBreathing = true
        }
    }

    private var symbol: some View {
        Image(systemName: "hand.rays.fill")
            .font(.system(size: 36))
            .symbolRenderingMode(.palette)
    }

    private var glow: some View {
        EllipticalGradient(colors: [.accentColor.opacity(0.32), .accentColor.opacity(0.1), .clear], center: .center)
            .frame(width: 620, height: 460)
            .opacity(isBreathing ? 1 : 0.6)
            .animation(.easeInOut(duration: 4).repeatForever(autoreverses: true).delay(1), value: isBreathing)
            .scaleEffect(isLit ? 1 : 0.2)
            .opacity(isLit ? 1 : 0)
            .animation(.easeOut(duration: 1.1), value: isLit)
            .allowsHitTesting(false)
    }
}

/// Uncovers the rays clockwise from the left one, turning about the fingertip.
private struct RaySweep: Shape {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let fingertip = CGPoint(x: rect.width * 0.38, y: rect.height * 0.36)
        var path = Path()
        path.move(to: fingertip)
        path.addArc(
            center: fingertip,
            radius: rect.width + rect.height,
            startAngle: .degrees(160),
            endAngle: .degrees(160 + 200 * progress),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

struct FeatureCard: View {
    let feature: WhatsNewFeature

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle()
                    .fill(Gradient(colors: [.accentColor.opacity(0.15), .accentColor.opacity(0.1)]))
                    .frame(width: 44, height: 44)

                Image(systemName: feature.icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Gradient(colors: [.accentColor, .accentColor.opacity(0.8)]))
                    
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


