import Foundation

/// The host key Control has recorded for each Mac, by hostname.
///
/// Kept apart from `SavedConnections` so the connection manager can consult it
/// on every connect, whichever screen asked: nothing reaches a Mac without
/// passing this check, and no caller has to remember to make it.
///
/// The keys are public, so this needs integrity rather than secrecy;
/// `UserDefaults` inside the app's container gives it.
final class HostKeyStore: @unchecked Sendable {
    static let shared = HostKeyStore()

    struct Record: Codable, Equatable {
        var key: SSHHostKey
        var pinnedAt: Date
        /// The key this one replaced, when the user accepted a change. A later
        /// connection that presents it again means the Mac never changed: what
        /// was accepted in between was something else.
        var replaced: SSHHostKey?
        var replacedAt: Date?
    }

    private let defaults: UserDefaults
    private let defaultsKey = "PinnedHostKeys"
    private let lock = NSLock()
    private var records: [String: Record]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = decoded
        } else {
            records = [:]
        }
    }

    /// DNS and mDNS names ignore case and a trailing root dot, and the app
    /// sees every spelling: Bonjour keeps the Mac's capitalization, typed
    /// hosts are usually lowercase. One Mac must not end up with two entries,
    /// one of them empty.
    static func normalize(_ host: String) -> String {
        var name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }

    func record(for host: String) -> Record? {
        lock.lock()
        defer { lock.unlock() }
        return records[Self.normalize(host)]
    }

    func expectation(for host: String) -> HostKeyExpectation {
        record(for: host).map { .pinned($0.key) } ?? .firstUse
    }

    /// Records the key seen on a first connection. Leaves an existing record
    /// alone: a recorded key only changes through `replace`.
    func pinOnFirstUse(_ key: SSHHostKey, for host: String, at date: Date = Date()) {
        mutate { records in
            let name = Self.normalize(host)
            guard records[name] == nil else { return }
            records[name] = Record(key: key, pinnedAt: date)
        }
    }

    /// The user accepted a changed key. The old one stops being trusted and is
    /// kept only to recognize it if it ever comes back.
    func replace(with key: SSHHostKey, for host: String, at date: Date = Date()) {
        mutate { records in
            let name = Self.normalize(host)
            let previous = records[name]?.key
            guard previous != key else { return }
            records[name] = Record(key: key, pinnedAt: date, replaced: previous, replacedAt: previous == nil ? nil : date)
        }
    }

    func forget(host: String) {
        mutate { $0[Self.normalize(host)] = nil }
    }

    private func mutate(_ change: (inout [String: Record]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&records)
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
