import SwiftUI
import MultiBlur

/// Why the trackpad is less smooth in Compatibility mode, from the info
/// button its page shows there, with a button to turn it off.
struct TrackpadCompatibilityInfo: View {
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var connectionManager = SSHConnectionManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            // Scrolls, so the largest text sizes still reach everything.
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 40))
                        .foregroundStyle(preferences.tintColorValue)
                        .padding(.top, 28)
                        .accessibilityHidden(true)

                    Text("Compatibility Mode")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text("The pointer can move in small jumps while Compatibility mode is on.")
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
                connectionManager.useFastOnConnectedMac()
                dismiss()
            } label: {
                Text("Turn Off Compatibility Mode")
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel(tint: .accentColor)
                    .fontWeight(.bold)
            }
            .glassPillButtonStyle()
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 20)

            Button {
                dismiss()
            } label: {
                Text("OK")
                    .multiblur([(10, 0.25), (50, 0.35)])
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel()
                    .fontWeight(.bold)
            }
            .glassPillButtonStyle(tint: .accentColor)
            .frame(maxWidth: .infinity)
            .padding([.horizontal, .bottom], 24)
            .padding(.top, 10)
        }
        .themeTint(preferences.tintColorValue)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.medium, .large] : [.medium])
        .presentationDragIndicator(.visible)
    }
}

#Preview {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            TrackpadCompatibilityInfo()
        }
}
