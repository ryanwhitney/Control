import SwiftUI
import MultiBlur

/// Why the trackpad is less smooth in Compatibility mode, from the info
/// button its page shows there.
struct TrackpadCompatibilityInfo: View {
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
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

            Text("In Compatibility mode, the pointer can move in small jumps. Fast mode moves it smoothly.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("To switch, open Preferences from your list of Macs and set Control Mode to Fast.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()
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
        }
        .padding(24)
        .themeTint(preferences.tintColorValue)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

#Preview {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            TrackpadCompatibilityInfo()
        }
}
