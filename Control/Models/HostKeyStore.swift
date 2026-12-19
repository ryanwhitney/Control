import Foundation

/// The host key Control has recorded for each Mac, by hostname.
///
/// Kept apart from `SavedConnections` so the connection manager can consult it
/// on every connect, whichever screen asked: nothing reaches a Mac without
/// passing this check, and no caller has to remember to make it.
///
/// The keys are public, so this needs integrity rather than secrecy;
/// `UserDefaults` inside the app's container gives it.
///
/// Stored data that can't be read is never taken to mean "no record": a Mac
/// whose record is unreadable must be accepted again by the user, as if its
/// key had changed. Treating it as a first use would hand its saved password
/// to whatever answered.
final class HostKeyStore: @unchecked Sendable {
    static let shared = HostKeyStore()

    struct Record: Codable, Equatable {
        var key: SSHHostKey
        var pinnedAt: Date
    }

    /// What is stored for a host: its record, or the fact that one was there
    /// and this version can't read it.
    private enum Entry: Codable {
        case record(Record)
        case unreadable

        private enum CodingKeys: String, CodingKey {
            case unreadable
        }

        init(from decoder: Decoder) {
            self = (try? Record(from: decoder)).map(Entry.record) ?? .unreadable
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .record(let record):
                try record.encode(to: encoder)
            case .unreadable:
                // Not a valid `Record`, so it reads back as unreadable.
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(true, forKey: .unreadable)
            }
        }

        var record: Record? {
            if case .record(let record) = self { return record }
            return nil
        }
    }

    private let defaults: UserDefaults
    private let defaultsKey = "PinnedHostKeys"
    /// Set, and never cleared, once the stored data as a whole couldn't be
    /// read. Which Macs had records is then unknowable, so none may be
    /// treated as a first use again.
    private let lostKey = "PinnedHostKeysLost"
    private let lock = NSLock()
    private var entries: [String: Entry]
    private var recordsWereLost: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recordsWereLost = defaults.bool(forKey: lostKey)
        if let data = defaults.data(forKey: defaultsKey) {
            if let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
                entries = decoded
            } else {
                entries = [:]
                recordsWereLost = true
                defaults.set(true, forKey: lostKey)
            }
        } else {
            entries = [:]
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
        return entries[Self.normalize(host)]?.record
    }

    func expectation(for host: String) -> HostKeyExpectation {
        lock.lock()
        defer { lock.unlock() }
        switch entries[Self.normalize(host)] {
        case .record(let record): return .pinned(record.key)
        case .unreadable: return .unreadableRecord
        case nil: return recordsWereLost ? .unreadableRecord : .firstUse
        }
    }

    /// Records the key seen on a first connection. Leaves anything already
    /// stored alone: a recorded key only changes through `replace`.
    func pinOnFirstUse(_ key: SSHHostKey, for host: String, at date: Date = Date()) {
        mutate { entries in
            let name = Self.normalize(host)
            guard entries[name] == nil, !recordsWereLost else { return }
            entries[name] = .record(Record(key: key, pinnedAt: date))
        }
    }

    /// The user accepted a changed key. Nothing is kept of the old one: if it
    /// answers again it is a stranger's, like any other key.
    func replace(with key: SSHHostKey, for host: String, at date: Date = Date()) {
        mutate { entries in
            let name = Self.normalize(host)
            guard entries[name]?.record?.key != key else { return }
            entries[name] = .record(Record(key: key, pinnedAt: date))
        }
    }

    func forget(host: String) {
        mutate { $0[Self.normalize(host)] = nil }
    }

    private func mutate(_ change: (inout [String: Entry]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&entries)
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
