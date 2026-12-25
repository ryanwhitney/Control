import SwiftUI
import MultiBlur

struct AuthenticationView: View {

    let mode: Mode

    // Pass in saved info for edit mode
    let existingHost: String?
    let existingName: String?

    @State private var hostname: String
    @State private var nickname: String
    @State private var isPopoverPresented = false
    @State private var isConnecting = false
    @FocusState private var focusedField: Field?

    @Binding var username: String
    @Binding var password: String
    @Binding var saveCredentials: Bool
    /// Edit mode's "Open on launch" toggle; nil hides it.
    private let opensOnLaunch: Binding<Bool>?
    /// Edit mode's "Compatibility Mode" toggle; nil hides it.
    private let usesCompatibility: Binding<Bool>?
    /// Authenticate mode's reason for asking, when it isn't the usual one.
    private let note: String?

    @State private var showLoginUsernameHelpSheet = false

    let onSuccess: (String, String?) -> Void // (hostname, nickname?)
    let onCancel: () -> Void

    enum Field: Hashable {
        case hostname
        case nickname
        case username
        case password
    }

    enum Mode {
        case add
        case authenticate
        case edit

        var title: String {
            switch self {
            case .add: return "Add Connection"
            case .authenticate: return "Connect"
            case .edit: return "Edit Connection"
            }
        }

        var showsNetworkMessage: Bool {
            switch self {
            case .add: return true
            case .edit, .authenticate: return false
            }
        }

        var showsHostField: Bool {
            switch self {
            case .add: return true
            case .authenticate, .edit: return false
            }
        }

        var saveButtonTitle: String {
            switch self {
            case .add: return "Add"
            case .authenticate: return "Connect"
            case .edit: return "Save"
            }
        }
    }

    init(mode: Mode,
         existingHost: String? = nil,
         existingName: String? = nil,
         username: Binding<String>,
         password: Binding<String>,
         saveCredentials: Binding<Bool>,
         opensOnLaunch: Binding<Bool>? = nil,
         usesCompatibility: Binding<Bool>? = nil,
         note: String? = nil,
         onSuccess: @escaping (String, String?) -> Void,
         onCancel: @escaping () -> Void)
    {
        self.mode = mode
        self.existingHost = existingHost
        self.existingName = existingName
        self._hostname = State(initialValue: existingHost ?? "")
        self._nickname = State(initialValue: existingName ?? "")
        self._username = username
        self._password = password
        self._saveCredentials = saveCredentials
        self.opensOnLaunch = opensOnLaunch
        self.usesCompatibility = usesCompatibility
        self.note = note
        self.onSuccess = onSuccess
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationView {
            Form {
                if mode.showsNetworkMessage {
                    Section {
                        // A real Button (not a tap gesture on text) so VoiceOver
                        // and Voice Control can reach it; underline marks the
                        // link without relying on color alone.
                       
                        Button {
                            isPopoverPresented = true
                        } label: {
                            HStack {
                                Image(systemName: "network")
                                    .padding(.trailing, 4)
                                    .accessibilityHidden(true)

                                Text("Must be on the same Wi-Fi network with Remote Login enabled. ")
                                    + Text("Learn more…")
                                    .underline()
                                    .foregroundStyle(.tint)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $isPopoverPresented) {
                            NavigationView {
                                RemoteLoginInstructions()
                            }
                        }
                        .presentationDragIndicator(.visible)
                    }
                }
                if mode != .authenticate {
                    Section("Connection") {
                        if mode.showsHostField {
                            TextField("Hostname or IP", text: $hostname)
                                .focused($focusedField, equals: .hostname)
                                .onSubmit {
                                    focusedField = .nickname
                                }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            Text(existingHost ?? "")
                                .foregroundStyle(.secondary)
                        }

                        TextField("Nickname (optional)", text: $nickname)
                            .focused($focusedField, equals: .nickname)
                            .onSubmit {
                                focusedField = .username
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } else {
                    Section {
                        VStack(spacing: 20) {
                            Text("Enter the username and password you use to log in to \(hostname.isEmpty ? "this Mac" : hostname).")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal)
                            if let note {
                                Text(note)
                                    .font(.subheadline)
                                    .multilineTextAlignment(.center)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal)
                            }
                            HStack {
                                Spacer()
                                usernameHelpButton
                                Spacer()
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .padding(.top, 40)
                    .padding(.bottom, 40)
                    .listSectionSpacing(0)
                    .listRowInsets(.init(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                Section{
                    TextField("Username" + (mode == .add ? " (Optional)" : ""), text: $username)
                        .focused($focusedField, equals: .username)
                        .onSubmit {
                            focusedField = .password
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    // No textContentType: marking this .password opts into iOS
                    // Password AutoFill, whose save/prefill model is one login
                    // per app — credentials here are per-Mac and managed in the
                    // app's own keychain entries.
                    SecureField("Password" + (mode == .add ? " (Optional)" : ""), text: $password)
                        .focused($focusedField, equals: .password)
                        .onSubmit {
                            handleSubmit()
                        }
                        .submitLabel(.done)

                    Toggle("Save for one-tap connect", isOn: $saveCredentials)
                }
                .onChange(of: saveCredentials) { _, saved in
                    if !saved { opensOnLaunch?.wrappedValue = false }
                }
                // Opening at launch needs the saved login to skip the prompt.
                if let opensOnLaunch, saveCredentials {
                    Section {
                        Toggle("Open on launch", isOn: opensOnLaunch)
                    } footer: {
                        Text("Control will go straight to this Mac when it opens.")
                    }
                }
                if let usesCompatibility {
                    Section {
                        Toggle("Compatibility Mode", isOn: usesCompatibility)
                    } footer: {
                        Text("Slower, but more reliable with some Macs.")
                    }
                }
                
                Button {
                    handleSubmit()
                } label: {
                    HStack {
                        if isConnecting {
                            ProgressView()
                                .controlSize(.regular)
                        } else {
                            Text(mode.saveButtonTitle)
                                .multiblur([(10,0.25), (20,0.85), (50,0.85),  (100,0.85)])
                        }
                    }
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity)
                    .glassPillLabel(tint: .accentColor)
                    .fontWeight(.bold)
                }
                .glassPillButtonStyle()
                .frame(maxWidth: .infinity)
                .disabled(!canSubmit || isConnecting)
                .listRowBackground(Color.clear)
                .listRowInsets(.init(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
            .contentMargins(.top, mode.showsNetworkMessage ? 10 : 0)
            .onAppear {
                if mode == .authenticate {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        focusedField = .username
                    }
                }
            }
            .sheet(isPresented: $showLoginUsernameHelpSheet) {
                LoginUsernameHelpSheet()
            }
            .navigationTitle(mode != .authenticate ? mode.title : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode.saveButtonTitle) {
                        handleSubmit()
                    }
                    .disabled(!canSubmit)
                }

            }
            .navigationBarHidden(mode == .authenticate)
        }
    }

    private var usernameHelpButton: some View {
        Button {
            showLoginUsernameHelpSheet = true
        } label: {
            Label("What’s my username?", systemImage: "info.circle.fill")
                .font(.footnote)
                .fontWeight(.bold)
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
                .glassPillLabel(tint: .accentColor)
                .multiblur([(10, 0.35), (50, 0.45)])
        }
        .glassPillButtonStyle()
        .labelIconSpacingIfAvailable(4)
    }

    private var canSubmit: Bool {
        switch mode {
        case .add:
            return !hostname.isEmpty
        case .authenticate:
            return !username.isEmpty && !password.isEmpty
        case .edit:
            return true
        }
    }

    private func handleSubmit() {
        guard canSubmit else { return }
        isConnecting = true
        onSuccess(
            mode == .add ? hostname : (existingHost ?? ""),
            !nickname.isEmpty ? nickname : nil
        )
    }
}

#Preview(".authenticate") {
    AuthenticationView(
        mode: .authenticate,
        username: .constant(""),
        password: .constant(""),
        saveCredentials: .constant(true),
        onSuccess: { _, _ in },
        onCancel: {}
    )
}

#Preview(".add") {
    AuthenticationView(
        mode: .add,
        username: .constant("User"),
        password: .constant("••••"),
        saveCredentials: .constant(true),
        onSuccess: { _, _ in },
        onCancel: {}
    )
}

#Preview(".edit") {
    AuthenticationView(
        mode: .edit,
        username: .constant("User"),
        password: .constant("••••"),
        saveCredentials: .constant(true),
        opensOnLaunch: .constant(false),
        usesCompatibility: .constant(false),
        onSuccess: { _, _ in },
        onCancel: {}
    )
}
