import SwiftUI
import MultiBlur

struct ChooseAppsView: View, SSHConnectedView {
    let host: String
    let displayName: String
    let username: String
    let password: String
    let initialSelection: Set<String>?
    let onComplete: (Set<String>) -> Void
    
    private var isReconfiguration: Bool {
        initialSelection != nil
    }

    @StateObject internal var connectionManager = SSHConnectionManager.shared
    @StateObject private var platformRegistry = PlatformRegistry()
    @StateObject private var preferences = UserPreferences.shared
    @State private var headerHeight: CGFloat = 0
    @State private var bottomPanelHeight: CGFloat = 0
    @State private var showAppList: Bool = false
    @State private var showingFullControlInfo = false

    /// The apps to mark, which is none on a Mac that still grants key presses
    /// with a switch: the marker would warn about a permission it doesn't have.
    private var fullControlPlatforms: [any AppPlatform] {
        guard connectionManager.macOSVersion?.usesProtectionOverride == true else { return [] }
        return availablePlatforms.needingFullControl
    }

    private var availablePlatforms: [any AppPlatform] {
        // Registry order, which the pager shows too, so this list previews it.
        let nonExperimental = platformRegistry.nonExperimentalPlatforms
        let enabledExperimental = platformRegistry.experimentalPlatforms.filter {
            platformRegistry.enabledExperimentalPlatforms.contains($0.id)
        }
        return nonExperimental + enabledExperimental
    }

    @State private var selectedPlatforms: Set<String> = []
    @State private var switchedByHand: Set<String> = []
    @State private var _showingConnectionLostAlert = false
    @State private var _showingError = false
    @State private var _connectionError: (title: String, message: String)?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    
    // MARK: - SSHConnectedView Protocol Properties
    var showingConnectionLostAlert: Binding<Bool> { $_showingConnectionLostAlert }
    var connectionError: Binding<(title: String, message: String)?> { $_connectionError }
    var showingError: Binding<Bool> { $_showingError }
    
    // MARK: - SSH Connection Callbacks
    func onSSHConnected() {
    }
    
    func onSSHConnectionFailed(_ error: Error) {
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                HStack{EmptyView()}.frame(height: headerHeight)
                VStack(spacing: 8) {
                    ForEach(availablePlatforms, id: \.id) { platform in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { selectedPlatforms.contains(platform.id) },
                                set: { select(platform.id, $0) }
                            )) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: platform.id == "keyboard" ? 4 : 10) {
                                        Text(platform.name)
                                        if fullControlPlatforms.contains(where: { $0.id == platform.id }) {
                                            FullControlMarker()
                                                .padding(.leading, 2)
                                        }
                                        if platform.experimental {
                                            Image(systemName: "flask.fill")
                                                .foregroundStyle(.tint)
                                                .font(.caption)
                                                .accessibilityLabel("Experimental")
                                        }
                                        // Last step of the Keyboard discovery
                                        // hint; clears in onDisappear.
                                        if platform.id == "keyboard"
                                            && isReconfiguration
                                            && !selectedPlatforms.contains(platform.id)
                                            && !preferences.hasSeenKeyboardHintChooseApps {
                                            Text("•")
                                                .foregroundStyle(.tint)
                                                .baselineOffset(8)
 
                                                .fontWeight(.black)
                                                .accessibilityLabel("New")
                                        }
                                    }
                                    if let listDescription = platform.listDescription {
                                        Text(listDescription)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding()
                            }
                            .padding(.trailing)
                            .foregroundStyle(.primary)
                        }
                        .background(.ultraThinMaterial.opacity(0.5))
                        .cornerRadius(14)
                        .onTapGesture {
                            select(platform.id, !selectedPlatforms.contains(platform.id))
                        }
                        .animation(.spring(), value: selectedPlatforms)
                    }
                }
                .padding()
                .padding(.bottom, bottomPanelHeight + 12)
            }
            .mask(
                LinearGradient(colors:[.clear, .black, .black, .black, .black, .black], startPoint: .top, endPoint: .bottom)
            )
            .background(Color(.systemBackground))
            .cornerRadius(12)
            .opacity(connectionManager.connectionState == .connected ? 1 : 0.3)
            .animation(.spring(), value: connectionManager.connectionState)

            VStack(spacing: 8) {
                Image(systemName: "macbook.and.iphone")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 50, height: 40)
                    .padding(0)
                    .foregroundStyle(.tint, .quaternary)
                    .padding(.bottom, -20)
                    .multiblur([(10, 0.85), (25, 0.5), (50, 0.5)])
                    .accessibilityHidden(true)
                Text("Choose apps to control")
                    .font(.title2)
                    .bold()
                    .padding(.horizontal)
                    .padding(.top)
                Text("You can change these later, too.")
                    .foregroundColor(.secondary)
                    .padding(.horizontal)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            // It sits after the list in the ZStack; read it first. Counting only
            // visible platforms avoids "8 of 7 apps selected" when a saved
            // selection holds ids no longer listed.
            .accessibilitySortPriority(1)
            .accessibilityValue("\(visibleSelectionCount) of \(availablePlatforms.count) apps selected")
            .frame(maxWidth:.infinity)
            .multilineTextAlignment(.center)
            .background(GeometryReader {
                // Holds dark behind the title, so rows scrolling under it
                // stay out of its way.
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.3),
                        .init(color: .black.opacity(0.85), location: 0.52),
                        .init(color: .black.opacity(0.6), location: 0.72),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .padding(.bottom, -35)
                .preference(key: HeaderSizePreferenceKey.self, value: $0.size.height)
            })
            .onPreferenceChange(HeaderSizePreferenceKey.self) { value in
                self.headerHeight = value
            }
            
            VStack{
                Spacer()
                BottomButtonPanel(height: $bottomPanelHeight){
                    VStack(spacing: 10) {
                        Button(action: {
                            viewLog("Selected platforms: \(selectedPlatforms)", view: "ChooseAppsView")
                            onComplete(selectedPlatforms)
                        }) {
                            Text(isReconfiguration ? "Update" : "Continue")
                                .padding(.vertical, 11)
                                .frame(maxWidth: .infinity)
                                .glassPillLabel(tint: .accentColor)
                                .fontWeight(.bold)
                                .multiblur([(10,0.25), (20,0.85), (50,0.85),  (100,0.85)])
                        }
                        .glassPillButtonStyle()
                        .frame(maxWidth: .infinity)
                        .disabled(selectedPlatforms.isEmpty || connectionManager.connectionState != .connected)
                        .opacity(connectionManager.connectionState == .connected ? 1 : 0.5)

                        if !fullControlPlatforms.isEmpty {
                            fullControlFootnote
                                .padding(.top, 8)
                        }
                    }
                    .padding()
                    .animation(.spring(), value: fullControlPlatforms.isEmpty)
                }
            }
        }
        .toolbarBackground(.black, for: .navigationBar)
        .navigationTitle("")
        .navigationBarBackButtonHidden(false)
        .onAppear {
            viewLog("ChooseAppsView: View appeared", view: "ChooseAppsView")
            updateSelectedPlatforms()
            setupSSHConnection()
        }
        .onChange(of: initialSelection) { _, newValue in
            updateSelectedPlatforms()
        }
        .onChange(of: connectionManager.macOSVersion) {
            followDefaultsForVersion()
        }
        .onChange(of: scenePhase, handleScenePhaseChange)
        .onDisappear {
            viewLog("ChooseAppsView: View disappeared", view: "ChooseAppsView")
            // End of the discovery walk: this screen shows the Keyboard row, dot
            // or no dot, so seeing it at all retires the hint.
            preferences.markKeyboardHintChooseAppsSeen()
        }
        .alert("Connection Lost", isPresented: showingConnectionLostAlert) {
            Button("OK") { dismiss() }
        } message: {
            Text(SSHError.timeout.formatError(displayName: displayName).message)
        }
        .alert(isPresented: showingError) { connectionErrorAlert() }
        .sheet(isPresented: $showingFullControlInfo) {
            FullControlInfoSheet(platforms: fullControlPlatforms)
        }
    }

    /// The marker's legend. One button, so "Learn more" isn't a sliver of a
    /// tap target.
    private var fullControlFootnote: some View {
        Button {
            showingFullControlInfo = true
        } label: {
            (Text(Image(systemName: "exclamationmark.circle.fill"))
                .foregroundStyle(.orange)
                + Text(" \(ProtectionOverrideCopy.markerMeaning). ")
                .foregroundStyle(.secondary)
                + Text(ProtectionOverrideCopy.markerLearnMore)
                .foregroundStyle(.tint))
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(ProtectionOverrideCopy.markerMeaning). \(ProtectionOverrideCopy.markerLearnMore)")
        .accessibilityHint("Explains the permission the marked apps need")
    }

    /// Selected platforms that are actually in the visible list.
    private var visibleSelectionCount: Int {
        availablePlatforms.filter { selectedPlatforms.contains($0.id) }.count
    }

    private func updateSelectedPlatforms() {
        if let initialSelection = initialSelection {
            selectedPlatforms = initialSelection
        } else {
            selectedPlatforms = availablePlatforms.defaultSelection(on: connectionManager.macOSVersion)
            switchedByHand = []
        }
    }

    private func select(_ id: String, _ isSelected: Bool) {
        switchedByHand.insert(id)
        if isSelected {
            selectedPlatforms.insert(id)
        } else {
            selectedPlatforms.remove(id)
        }
    }

    /// The Mac's version can arrive after the list. On a new setup, the
    /// defaults it decides go to the apps nobody has switched by hand.
    private func followDefaultsForVersion() {
        guard !isReconfiguration else { return }
        let defaults = availablePlatforms.defaultSelection(on: connectionManager.macOSVersion)
        for platform in availablePlatforms.needingFullControl where !switchedByHand.contains(platform.id) {
            if defaults.contains(platform.id) {
                selectedPlatforms.insert(platform.id)
            } else {
                selectedPlatforms.remove(platform.id)
            }
        }
    }
}

#Preview {
    return NavigationStack {
        ChooseAppsView(
            host: ProcessInfo.processInfo.environment["ENV_HOST"] ?? "",
            displayName: ProcessInfo.processInfo.environment["ENV_NAME"] ?? "",
            username: ProcessInfo.processInfo.environment["ENV_USER"] ?? "",
            password: ProcessInfo.processInfo.environment["ENV_PASS"] ?? "",
            initialSelection: nil,
            onComplete: { _ in }
        )
    }
}
