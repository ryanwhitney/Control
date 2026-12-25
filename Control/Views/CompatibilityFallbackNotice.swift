import SwiftUI

/// Shown once Control has moved a Mac to Compatibility mode because Fast went
/// unanswered there. The move is already saved for that Mac.
struct CompatibilityFallbackNotice: View {
    let displayName: String
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            // Scrolls, so the largest text sizes still reach everything.
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 40))
                        .foregroundStyle(preferences.tintColorValue)
                        .padding(.top, 28)
                        .accessibilityHidden(true)

                    Text("Switched to Compatibility Mode")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text("Due to connection issues, Control is switching to Compatibility mode. It’s a little slower, but more reliable for communicating with some Macs.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding([.horizontal, .top], 24)
            }
            .scrollBounceBehavior(.basedOnSize)

            Button {
                dismiss()
            } label: {
                HStack {
                    Text("OK")
                        .multiblur([(10,0.25), (50,0.35)])
                }
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .glassPillLabel()
                .fontWeight(.bold)
            }
            .glassPillButtonStyle(tint: .accentColor)
            .frame(maxWidth: .infinity)
            .padding([.horizontal, .bottom], 24)
            .padding(.top, 20)
        }
        .themeTint(preferences.tintColorValue)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.medium, .large] : [.medium])
        .presentationDragIndicator(.visible)
    }
}

#Preview {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            CompatibilityFallbackNotice(displayName: "Ryan’s Mac")
        }
}
