import Foundation
import Security

class SavedConnections: ObservableObject {
    @Published private(set) var items: [SavedConnection] = []
    /// The one Mac Control opens straight to on launch, if any. One hostname
    /// rather than a flag per connection, so two can never both claim it.
    @Published private(set) var launchHost: String?
    private let saveKey = "SavedConnections"
    private let launchHostKey = "LaunchConnectionHost"
    private let hostKeyStore: HostKeyStore
    private let modeStore: ConnectionModeStore
    private let defaults: UserDefaults
    
    struct SavedConnection: Codable, Identifiable {
        let id: UUID
        let hostname: String
        var name: String?
        var username: String?
        let lastUsed: Date
        var hasConnectedBefore: Bool
        var enabledPlatforms: Set<String>
        var lastViewedPlatform: String?
        var saveCredentialsPreference: Bool?  // nil = legacy
        
        init(hostname: String, name: String? = nil, username: String? = nil) {
            self.id = UUID()
            self.hostname = hostname
            self.name = name
            self.username = username
            self.lastUsed = Date()
            self.hasConnectedBefore = false
            self.enabledPlatforms = []
            self.lastViewedPlatform = nil
            self.saveCredentialsPreference = nil
        }
    }
    
    init(hostKeyStore: HostKeyStore = .shared, modeStore: ConnectionModeStore = .shared, defaults: UserDefaults = .standard) {
        self.hostKeyStore = hostKeyStore
        self.modeStore = modeStore
        self.defaults = defaults
        load()
        launchHost = defaults.string(forKey: launchHostKey)
    }
    
    func add(hostname: String, name: String? = nil, username: String? = nil, password: String? = nil, saveCredentials: Bool) {

        // Update existing connection if it exists, else create new
        if let index = items.firstIndex(where: { $0.hostname == hostname }) {
            items[index].username = username
            if let name = name {
                items[index].name = name
            }
            items[index].saveCredentialsPreference = saveCredentials
            save()
        } else {
            var connection = SavedConnection(hostname: hostname, name: name, username: username)
            connection.saveCredentialsPreference = saveCredentials
            items.append(connection)
            save()
        }
        
        // Save or remove password based on preference
        if saveCredentials, let password = password {
            savePassword(password, for: hostname)
        } else if !saveCredentials {
            // Remove password if user chose not to save credentials
            removePassword(for: hostname)
            setOpensOnLaunch(false, for: hostname)
        }
    }
    
    func updateLastUsername(for hostname: String, name: String? = nil, username: String, password: String? = nil, saveCredentials: Bool) {

        if let index = items.firstIndex(where: { $0.hostname == hostname }) {
            items[index].username = username
            if let name = name {
                items[index].name = name
            }
            items[index].saveCredentialsPreference = saveCredentials
            save()
            
            // Save or remove password based on preference
            if saveCredentials, let password = password {
                savePassword(password, for: hostname)
            } else if !saveCredentials {
                removePassword(for: hostname)
                setOpensOnLaunch(false, for: hostname)
            } else {
                debugLog("⏭️ saveCredentials=true but no password provided - skipping keychain operation", category: "SavedConnections")
            }
        } else {
            add(hostname: hostname, name: name, username: username, password: password, saveCredentials: saveCredentials)
        }
    }
    
    func lastUsername(for hostname: String) -> String? {
        return items.first(where: { $0.hostname == hostname })?.username
    }
    
    func password(for hostname: String) -> String? {

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "VolumeControl",
            kSecAttrAccount as String: hostname,
            kSecReturnData as String: true
        ]
        
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        
        guard status == errSecSuccess,
              let passwordData = result as? Data,
              let password = String(data: passwordData, encoding: .utf8) else {
            return nil
        }
        
        return password
    }
    
    private func savePassword(_ password: String, for hostname: String) {

        guard let passwordData = password.data(using: .utf8) else {
            return
        }
        
        // First try to update existing password
        let updateQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "VolumeControl",
            kSecAttrAccount as String: hostname
        ]
        
        let updateAttributes: [String: Any] = [
            kSecValueData as String: passwordData
        ]
        
        let updateStatus = SecItemUpdate(updateQuery as CFDictionary, updateAttributes as CFDictionary)

        if updateStatus == errSecSuccess {
            debugLog("💾 Password successfully updated in keychain", category: "SavedConnections")
        } else if updateStatus == errSecItemNotFound {
            debugLog("💾 No existing password found, creating new entry", category: "SavedConnections")
            
            // Create new entry since none exists
            let addQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "VolumeControl",
                kSecAttrAccount as String: hostname,
                kSecValueData as String: passwordData,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
            ]
            
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)

            if addStatus != errSecSuccess {
                debugLog("💾 Failed to add new password to keychain.", category: "SavedConnections")
            } else {
                debugLog("💾 Password successfully added to keychain", category: "SavedConnections")
            }
        } else {
            debugLog("💾 Failed to update password in keychain: \(updateStatus)", category: "SavedConnections")
        }
    }
    
    /// Drops the saved password for this host under every spelling it's
    /// saved as, and nothing else: the next connect asks for it, and the rows
    /// and their save preferences stay as they are.
    ///
    /// Rows match by exact spelling while the host key record ignores case and
    /// a trailing dot, so one Mac can have two rows sharing one record. A
    /// password left under the other spelling would be sent without being
    /// typed.
    func forgetPasswords(forEverySpellingOf hostname: String) {
        let name = HostKeyStore.normalize(hostname)
        let spellings = Set(items.map(\.hostname).filter { HostKeyStore.normalize($0) == name }).union([hostname])
        spellings.forEach(removePassword(for:))
    }

    private func removePassword(for hostname: String) {
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "VolumeControl",
            kSecAttrAccount as String: hostname
        ]
        _ = SecItemDelete(deleteQuery as CFDictionary)
    }
    
    func getSaveCredentialsPreference(for hostname: String) -> Bool {

        // Return the user's preference, with smart defaults for legacy connections
        if let connection = items.first(where: { $0.hostname == hostname }) {

            if let preference = connection.saveCredentialsPreference {
                // User has explicitly set a preference
                return preference
            } else {
                // Legacy connection - check if password actually exists
                let passwordExists = password(for: hostname) != nil
                return passwordExists  // Default to true if password exists, false if not
            }
        } else {
            return true  // New connections default to true
        }
    }
    
    private func load() {
        guard let data = defaults.data(forKey: saveKey),
              let decoded = try? JSONDecoder().decode([SavedConnection].self, from: data) else {
            return
        }
        items = decoded
    }
    
    private func save() {
        guard let encoded = try? JSONEncoder().encode(items) else { return }
        defaults.set(encoded, forKey: saveKey)
    }
    
    func remove(hostname: String) {
        // Remove from saved items
        items.removeAll { $0.hostname == hostname }
        save()

        // Remove password from keychain
        removePassword(for: hostname)
        setOpensOnLaunch(false, for: hostname)
        // Spellings of one hostname share a host key record, so it goes only
        // with the last of them. Forgetting it sooner would leave the other
        // row's saved password free to go to whatever answers next. They
        // share a mode the same way.
        let name = HostKeyStore.normalize(hostname)
        if !items.contains(where: { HostKeyStore.normalize($0.hostname) == name }) {
            hostKeyStore.forget(host: hostname)
            modeStore.forget(host: hostname)
        }
    }

    func setOpensOnLaunch(_ opensOnLaunch: Bool, for hostname: String) {
        if opensOnLaunch {
            launchHost = hostname
        } else if launchHost == hostname {
            launchHost = nil
        } else {
            return
        }
        defaults.set(launchHost, forKey: launchHostKey)
    }

    /// Set up and with a saved login: can skip the list and the login prompt.
    func canOpenDirectly(_ hostname: String) -> Bool {
        guard let connection = items.first(where: { $0.hostname == hostname }),
              connection.hasConnectedBefore,
              !(connection.username ?? "").isEmpty else { return false }
        return !(password(for: hostname) ?? "").isEmpty
    }
    
    func markAsConnected(_ hostname: String) {
        if let index = items.firstIndex(where: { $0.hostname == hostname }) {
            items[index].hasConnectedBefore = true
            save()
        }
    }
    
    func updateEnabledPlatforms(_ hostname: String, platforms: Set<String>) {
        if let index = items.firstIndex(where: { $0.hostname == hostname }) {
            items[index].enabledPlatforms = platforms
            save()
        }
    }
    
    func hasConnectedBefore(_ hostname: String) -> Bool {
        return items.first(where: { $0.hostname == hostname })?.hasConnectedBefore ?? false
    }
    
    func enabledPlatforms(_ hostname: String) -> Set<String> {
        return items.first(where: { $0.hostname == hostname })?.enabledPlatforms ?? []
    }
    
    func updateLastViewedPlatform(_ hostname: String, platform: String) {
        if let index = items.firstIndex(where: { $0.hostname == hostname }) {
            items[index].lastViewedPlatform = platform
            save()
        }
    }
    
    func lastViewedPlatform(_ hostname: String) -> String? {
        return items.first(where: { $0.hostname == hostname })?.lastViewedPlatform
    }
}
