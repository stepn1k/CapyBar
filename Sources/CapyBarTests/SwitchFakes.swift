import CapyBarCore
import Foundation

// Fakes for the "Allow in the Menu Bar" list. Nothing here touches the real list file.

/// A list key shaped like MenuBarAgent's: `{bundle: {_0: "<id>"}}`.
func bundleKey(_ id: String) -> [String: Any] {
    ["bundle": ["_0": id]]
}

/// An entry with the extra fields MenuBarAgent writes (a location, a date, numbers, data,
/// nested arrays), so round trips can check that they come back untouched.
func listEntry(_ allowed: Bool, items: [String] = [], extra: [String: Any] = [:]) -> [String: Any] {
    var entry: [String: Any] = [
        "isAllowed": allowed,
        "location": ["bundle": ["_0": "location"], "path": "/Applications/App.app"] as [String: Any],
        "menuItemLocations": items.map(bundleKey) + [["adhocBinary": ["_0": Data([1, 2, 3])]]],
        "lastSeen": Date(timeIntervalSinceReferenceDate: 789_000_000.5),
        "count": 7,
        "ratio": 0.25,
        "nested": [[1, 2], ["a", ["b": true]]] as [Any],
    ]
    entry.merge(extra) { _, new in new }
    return entry
}

/// A raw list from (key, entry) pairs.
func rawList(_ pairs: [(Any, [String: Any])]) -> [Any] {
    pairs.flatMap { [$0.0, $0.1] as [Any] }
}

/// The list as MenuBarAgent stores it: binary property list data.
func listData(_ raw: [Any], format: PropertyListSerialization.PropertyListFormat = .binary) -> Data {
    (try? PropertyListSerialization.data(fromPropertyList: raw, format: format, options: 0)) ?? Data()
}

/// The decoded list, or nil when it doesn't decode.
@MainActor
func decoded(_ data: Data) -> TrackedApplications.List? {
    if case .success(let list) = TrackedApplications.decode(data) { return list }
    return nil
}

/// An `AllowListStore` holding the list in memory.
@MainActor
final class FakeAllowListStore: AllowListStore {
    /// The stored `trackedApplications` value; nil means the key is absent.
    var value: Any?
    var access: ListAccess = .granted
    var failWrites = false
    var failSync = false
    /// Reads after this many return this answer instead (a failing read-back, say).
    var readOverride: (after: Int, read: ListRead)?
    /// Runs before each read: MenuBarAgent adding entries, the user flipping a switch.
    var beforeRead: ((FakeAllowListStore) -> Void)?
    /// Runs before each write: another writer between the plan and the write.
    var beforeWrite: ((FakeAllowListStore) -> Void)?
    /// Sees each write's data, before it is stored.
    var onWrite: ((Data) -> Void)?

    private(set) var reads = 0
    private(set) var writes = 0

    init(_ raw: [Any]) {
        value = listData(raw)
    }

    func read() -> ListRead {
        beforeRead?(self)
        reads += 1
        if let readOverride, reads > readOverride.after { return readOverride.read }
        if failSync { return .syncFailed }
        guard let value else { return .absent }
        return .value(value)
    }

    func write(_ data: Data) -> Bool {
        beforeWrite?(self)
        onWrite?(data)
        writes += 1
        guard !failWrites, !failSync else { return false }
        value = data
        return true
    }

    // MARK: Helpers

    var raw: [Any] {
        guard let data = value as? Data,
            let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
        else { return [] }
        return list
    }

    var entries: [TrackedApplications.Entry] {
        guard let data = value as? Data, let list = decoded(data) else { return [] }
        return list.entries
    }

    /// The `isAllowed` of the (first) entry keyed by `key`, nil if there is none.
    func isAllowed(_ key: String) -> Bool? {
        entries.first { $0.bundleID == key }?.isAllowed
    }

    /// Sets `isAllowed` of every entry keyed by `key`, as System Settings would.
    func set(_ key: String, allowed: Bool) {
        var list = raw
        for index in stride(from: 0, to: list.count - 1, by: 2) {
            guard bundleID(of: list[index]) == key,
                var entry = list[index + 1] as? [String: Any]
            else { continue }
            entry["isAllowed"] = allowed
            list[index + 1] = entry
        }
        value = listData(list)
    }

    /// Appends an entry, as MenuBarAgent does when a new app shows its item.
    func add(_ key: String, allowed: Bool = true, items: [String] = []) {
        value = listData(raw + rawList([(bundleKey(key), listEntry(allowed, items: items))]))
    }

    /// Removes every entry keyed by `key` (System Settings drops apps in temporary folders).
    func remove(_ key: String) {
        var list = raw
        var index = 0
        while index + 1 < list.count {
            if bundleID(of: list[index]) == key {
                list.removeSubrange(index...index + 1)
            } else {
                index += 2
            }
        }
        value = listData(list)
    }
}

/// No record holds a switch off: the ledger is empty or has only entries CapyBar switched
/// back on and still watches (`released`).
@MainActor
func holdsNothingOff(_ prefs: Preferences) -> Bool {
    prefs.switchLedger.states.values.allSatisfy { $0 == .released }
}

/// The bundle ID of one raw list key, `{"bundle": {"_0": id}}`, nil for any other key.
private func bundleID(of key: Any) -> String? {
    ((key as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String
}
