import SwiftUI
import MultiBlur

struct SupportPreferenceView: View {
    @State private var showMailComposer = false
    @State private var showingDebugLogs = false
    @StateObject private var debugLogger = DebugLogger.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing:16){
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8){
                    Text("Found an issue?")
                        .font(.headline)
                    Text("This app includes zero analytics or tracking. If you run into any  issues, please let me know and I’ll do my best to fix it.")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8){
                    Text("App or feature requests")
                        .font(.headline)
                    Text("Control comes with support for a few popular Mac apps, but more can be added. Feel free to request additional apps or features.")
                        .foregroundStyle(.secondary)
                }
                Button {
                    showMailComposer = true
                } label: {
                    HStack {
                        Image(systemName: "envelope")
                            .accessibilityHidden(true)
                        Text("Contact Support")
                            .multiblur([(10,0.25), (50,0.35)])
                    }
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel()
                    .fontWeight(.bold)
                }
                .glassPillButtonStyle(tint: .green)
                .frame(maxWidth: .infinity)
                .disabled(showMailComposer)
            }
            .padding()
            .background(Color.black.opacity(0.25))
            .cornerRadius(10)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8){
                    Text("Developers!")
                        .font(.headline)
                    Text("Bugs and feature requests can also be filed as GitHub Issues.")
                        .foregroundStyle(.secondary)
                }
                Button {
                    if let url = URL(string: "http://github.com/ryanwhitney/Control") {
                        openURL(url)
                    }
                } label: {
                    HStack {
                        Text("View Control On GitHub")
                        Image(systemName: "arrow.up.right")
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel()
                    .fontWeight(.bold)
                    .multiblur([(10,0.25), (50,0.35)])
                }
                .glassPillButtonStyle(tint: .indigo)
                .frame(maxWidth: .infinity)
                .disabled(showMailComposer)
                .accessibilityHint("Opens in your browser")
            }
            .padding()
            .background(Color.black.opacity(0.25))
            .cornerRadius(10)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8){
                    HStack(alignment: .firstTextBaseline) {
                        Text("Debug Logs")
                            .font(.headline)
                        Spacer()
                        Text(debugLogger.isLoggingEnabled ? "Enabled" : "Disabled")
                            .font(.caption)
                            .foregroundStyle(debugLogger.isLoggingEnabled ? .green : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(debugLogger.isLoggingEnabled ? .green.opacity(0.1) : .secondary.opacity(0.1))
                            .clipShape(Capsule())
                    }

                    Text("Enable logging to help diagnose connection or app issues.")
                        .foregroundStyle(.secondary)
                }
                Button {
                    showingDebugLogs = true
                } label: {
                    HStack {
                        Text("Open Debug Logs")
                        Image(systemName: "chevron.right")
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel()
                    .fontWeight(.bold)
                    .multiblur([(10,0.25), (50,0.35)])
                }
                .glassPillButtonStyle(tint: .red)
                .frame(maxWidth: .infinity)
            }
            .padding()
            .background(Color.black.opacity(0.25))
            .cornerRadius(10)
            
            HStack{
                Spacer()
                VStack(spacing: 0) {
                    VersionView()
                    NavigationLink {
                        LicensesView()
                    } label: {
                        Text("Licenses")
                            .font(.footnote)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                }
                Spacer()
            }
            Spacer()
            }
            .padding()
        }
        .sheet(isPresented: $showMailComposer) {
            MailComposer(
                isPresented: $showMailComposer,
                subject: "📱 Support Request: Control",
                recipient: "ryan.whitney@me.com",
                body: "\n\n---------\nAbove, please describe the issue you’re having or any other feedback you’d like to share. Thanks!"
            )
        }
        .sheet(isPresented: $showingDebugLogs) {
            DebugLogsView()
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarTitle("Support")

    }
}

private struct VersionView: View {
    var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
    }

    var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
    }

    var body: some View {
        Text("Version \(appVersion) (\(buildNumber))")
            .font(.footnote)
            .foregroundStyle(.tertiary)
    }
}

#Preview {
    SupportPreferenceView()
}
