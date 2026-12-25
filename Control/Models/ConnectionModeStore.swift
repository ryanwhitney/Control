import Foundation

/// `streaming` is a persistent `osascript -i` over a PTY; `compatibility` is
/// one `osascript` per command, for Macs where streaming doesn't answer.
enum ConnectionMethod {
    case streaming
    case compatibility

    var displayName: String {
        switch self {
        case .streaming: return "Fast"
        case .compatibility: return "Compatibility"
        }
    }
}

/// Which Macs Control talks to in Compatibility mode, by hostname. A Mac with
/// nothing recorded uses Fast.
///
/// Kept apart from `SavedConnections` for the reason `HostKeyStore` is: the
/// connection manager reads it on every connect, and writes it when it finds
/// Fast doesn't work with a Mac, whichever screen is showing.
///
/// Stored data that can't be read means every Mac uses Fast, which is where
/// each would start anyway: one that needs Compatibility is moved again.
final class ConnectionModeStore: @unchecked Sendable {
    static let shared = ConnectionModeStore()

    struct Record: Codable, Equatable {
        var usesCompatibility: Bool
        /// Set when Control turned Compatibility on itself, nil when the user
        /// did. Only a Mac Control moved is ever tried on Fast again.
        var automatic: Automatic?
        /// A later test found Fast working and moved this Mac back. Should
        /// Fast then go unanswered again, it isn't tested any more: that
        /// would only take the Mac back and forth.
        var returnedToFast = false
    }

    /// The versions Fast was last judged under. It is tried again when either
    /// changes, as an update to the app or to macOS is what could fix it.
    struct Automatic: Codable, Equatable {
        var appVersion: String
        /// Nil until it's known: a Mac that doesn't answer on Fast can't say.
        var macOSVersion: String?
    }

    private let defaults: UserDefaults
    private let defaultsKey = "ConnectionModes"
    private let lock = NSLock()
    private var records: [String: Record]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: defaultsKey).flatMap {
            try? JSONDecoder().decode([String: Record].self, from: $0)
        }
        records = stored ?? [:]
    }

    func record(for host: String) -> Record? {
        lock.lock()
        defer { lock.unlock() }
        return records[HostKeyStore.normalize(host)]
    }

    func usesCompatibility(for host: String) -> Bool {
        record(for: host)?.usesCompatibility ?? false
    }

    func method(for host: String) -> ConnectionMethod {
        usesCompatibility(for: host) ? .compatibility : .streaming
    }

    /// The user's own choice for a Mac, which no test overrides.
    func setUsesCompatibility(_ usesCompatibility: Bool, byUserFor host: String) {
        mutate(host) { record in
            let returnedToFast = record?.returnedToFast ?? false
            if usesCompatibility || returnedToFast {
                record = Record(usesCompatibility: usesCompatibility, automatic: nil, returnedToFast: returnedToFast)
            } else {
                record = nil
            }
        }
    }

    /// Fast went unanswered on this Mac while a command run Compatibility's
    /// way was answered.
    func recordFastUnanswered(for host: String, appVersion: String, macOSVersion: String?) {
        mutate(host) { record in
            record = Record(
                usesCompatibility: true,
                automatic: Automatic(appVersion: appVersion, macOSVersion: macOSVersion),
                returnedToFast: record?.returnedToFast ?? false
            )
        }
    }

    /// Whether Fast should be tried again on a Mac Control moved to
    /// Compatibility: once for each new version of the app or of macOS.
    func isFastTestDue(for host: String, appVersion: String, macOSVersion: String) -> Bool {
        guard let record = record(for: host), record.usesCompatibility, !record.returnedToFast,
              let judged = record.automatic else { return false }
        if judged.appVersion != appVersion { return true }
        // Unknown when the Mac was moved: nothing to compare with yet.
        guard let known = judged.macOSVersion else { return false }
        return known != macOSVersion
    }

    /// Fills in the macOS version of a Mac that couldn't give it when it was
    /// moved, so a later update to it is noticed.
    func noteMacOSVersion(_ macOSVersion: String, for host: String) {
        mutate(host) { record in
            guard record?.automatic != nil, record?.automatic?.macOSVersion == nil else { return }
            record?.automatic?.macOSVersion = macOSVersion
        }
    }

    /// The outcome of trying Fast again on a Mac Control had moved. Passing
    /// moves it back; failing waits for the next new version.
    func recordFastTest(passed: Bool, for host: String, appVersion: String, macOSVersion: String) {
        mutate(host) { record in
            guard record?.usesCompatibility == true, record?.automatic != nil else { return }
            if passed {
                record = Record(usesCompatibility: false, automatic: nil, returnedToFast: true)
            } else {
                record?.automatic = Automatic(appVersion: appVersion, macOSVersion: macOSVersion)
            }
        }
    }

    func forget(host: String) {
        mutate(host) { $0 = nil }
    }

    private func mutate(_ host: String, _ change: (inout Record?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let name = HostKeyStore.normalize(host)
        var record = records[name]
        change(&record)
        guard record != records[name] else { return }
        records[name] = record
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
