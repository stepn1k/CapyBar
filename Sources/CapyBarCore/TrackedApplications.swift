import CoreFoundation
import Foundation

/// The format of macOS's "Allow in the Menu Bar" list (System Settings › Menu Bar).
///
/// macOS 27 keeps it in Control Center's group container under `trackedApplications`: a
/// `Data` holding a property list array that alternates keys and entries.
///
///     [ {bundle: {_0: "com.example.app"}},
///       {isAllowed: true, location: {…}, menuItemLocations: [{bundle: {_0: …}}, …], …},
///       … ]
///
/// MenuBarAgent creates every entry itself and ignores (and replaces) one written from
/// scratch, so CapyBar only ever flips `isAllowed` of an existing entry and writes every
/// other field back exactly as read, in the format it was read in.
///
/// An entry is keyed by the app System Settings shows, which need not be the process that
/// draws the item: a helper in `Contents/Library/LoginItems` is listed only under the outer
/// app's `menuItemLocations`. So an app goes by the entry keyed by it, or, having none, by
/// the entries listing it as an item location. One entry can switch several processes.
///
/// Everything here is pure; reading and writing the list is `AllowListStore`'s.
public enum TrackedApplications {
    public static let key = "trackedApplications"

    /// An entry keyed by a bundle ID. Entries with other key shapes (location-based ones)
    /// are valid but never switched, so they are not listed.
    public struct Entry: Equatable, Sendable {
        /// The app the entry is keyed by, the one System Settings shows.
        public let bundleID: String
        public let isAllowed: Bool
        /// Bundle IDs among `menuItemLocations`: the processes whose items the entry
        /// switches. Locations given as a binary path are left out.
        public let itemBundleIDs: [String]

        public init(bundleID: String, isAllowed: Bool, itemBundleIDs: [String] = []) {
            self.bundleID = bundleID
            self.isAllowed = isAllowed
            self.itemBundleIDs = itemBundleIDs
        }
    }

    /// A decoded list plus what is needed to write it back unchanged. Holds property list
    /// objects, so it stays on the actor that read it.
    package struct List {
        /// Alternating keys and entry dictionaries, as decoded.
        package var raw: [Any]
        /// The format the list was read in; `encode` writes the same one.
        package let format: PropertyListSerialization.PropertyListFormat
        /// The first entry CapyBar doesn't understand (not a dictionary, or no Boolean
        /// `isAllowed`), nil if there is none. Such a list turns hiding off, but CapyBar still
        /// switches its own records back on: those entries are written back as read.
        package let issue: FormatError?

        package init(
            raw: [Any], format: PropertyListSerialization.PropertyListFormat, issue: FormatError? = nil
        ) {
            self.raw = raw
            self.format = format
            self.issue = issue
        }

        /// Every key shaped like a bundle key, including those of entries CapyBar doesn't
        /// understand: whether the list still has an entry for a record at all.
        package var keyedBundleIDs: Set<String> {
            Set(stride(from: 0, to: raw.count - 1, by: 2).compactMap { TrackedApplications.bundleID(ofKey: raw[$0]) })
        }

        /// The bundle-keyed entries, in list order.
        package var entries: [Entry] {
            stride(from: 0, to: raw.count - 1, by: 2).compactMap { index in
                guard let bundleID = TrackedApplications.bundleID(ofKey: raw[index]),
                    let entry = raw[index + 1] as? NSDictionary,
                    let isAllowed = TrackedApplications.isAllowed(entry)
                else { return nil }
                return Entry(
                    bundleID: bundleID, isAllowed: isAllowed,
                    itemBundleIDs: TrackedApplications.itemBundleIDs(of: entry))
            }
        }
    }

    /// Why a value is not a list CapyBar understands. Any of these turns hiding off.
    public enum FormatError: Error, Equatable, Sendable, CustomStringConvertible {
        /// The key is absent although the domain could be read.
        case missingKey
        case notData
        /// The data does not decode as a property list.
        case unreadable
        case notAnArray
        /// Keys and entries do not pair up.
        case oddCount(Int)
        case notADictionary(index: Int)
        /// An entry without a Boolean `isAllowed` (missing, or a number instead).
        case noIsAllowed(index: Int)

        public var description: String {
            switch self {
            case .missingKey: "no \(TrackedApplications.key) key"
            case .notData: "\(TrackedApplications.key) is not data"
            case .unreadable: "\(TrackedApplications.key) is not a property list"
            case .notAnArray: "\(TrackedApplications.key) is not an array"
            case .oddCount(let count): "\(TrackedApplications.key) has an odd count (\(count))"
            case .notADictionary(let index): "entry \(index) is not a dictionary"
            case .noIsAllowed(let index): "entry \(index) has no Boolean isAllowed"
            }
        }
    }

    // MARK: - Decoding and encoding

    /// Decodes the `trackedApplications` value. A value that isn't an array of key and entry
    /// pairs fails. An entry (odd index) that isn't a dictionary with a Boolean `isAllowed`
    /// doesn't fail it: the list carries it as `issue`, which turns hiding off, while CapyBar
    /// can still switch back on the well-formed entries it switched off (fail open). Keys
    /// (even index) may have any shape.
    package static func decode(_ value: Any?) -> Result<List, FormatError> {
        guard let value else { return .failure(.missingKey) }
        guard let data = value as? Data else { return .failure(.notData) }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let decoded = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        else { return .failure(.unreadable) }
        guard let raw = decoded as? [Any] else { return .failure(.notAnArray) }
        guard raw.count % 2 == 0 else { return .failure(.oddCount(raw.count)) }
        var issue: FormatError?
        for index in stride(from: 1, to: raw.count, by: 2) where issue == nil {
            if let entry = raw[index] as? NSDictionary {
                if isAllowed(entry) == nil { issue = .noIsAllowed(index: index) }
            } else {
                issue = .notADictionary(index: index)
            }
        }
        return .success(List(raw: raw, format: format, issue: issue))
    }

    /// The list as property list data, in the format it was read in. Nil if it cannot be
    /// written in that format (an OpenStep list, say): then nothing is written.
    package static func encode(_ list: List) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: list.raw, format: list.format, options: 0)
    }

    // MARK: - Which entry switches what

    /// Leave Apple's entries, CapyBar's own and keys the ledger cannot store untouched.
    public static func isProtected(_ key: String, ownBundleID own: String) -> Bool {
        !Preferences.isValidBundleID(key) || key == own || Allowlist.isAppleProcess(key)
    }

    /// Keys listed more than once whose entries disagree on `isAllowed`. Such a key is never
    /// switched: which entry MenuBarAgent goes by is unknown, so its icon stays as it is.
    public static func ambiguousKeys(in entries: [Entry]) -> Set<String> {
        var seen: [String: Bool] = [:]
        var ambiguous: Set<String> = []
        for entry in entries {
            if let earlier = seen[entry.bundleID], earlier != entry.isAllowed { ambiguous.insert(entry.bundleID) }
            seen[entry.bundleID] = entry.isAllowed
        }
        return ambiguous
    }

    /// The keys of the entries that switch the items of `bundleID`: its own, or, with none,
    /// those of the apps listing it as an item location (the app it is a helper of). Protected
    /// and ambiguous keys are left out; empty means CapyBar can't switch the app.
    public static func switching(_ bundleID: String, in entries: [Entry], ownBundleID own: String) -> Set<String> {
        let keyed = entries.filter { $0.bundleID == bundleID }
        let matching = keyed.isEmpty ? entries.filter { $0.itemBundleIDs.contains(bundleID) } : keyed
        let ambiguous = ambiguousKeys(in: entries)
        return Set(
            matching.map(\.bundleID).filter { !isProtected($0, ownBundleID: own) && !ambiguous.contains($0) })
    }

    /// The other apps and helpers whose items go with those of `bundleID`: switching it
    /// switches them too. An app listed there that has an entry of its own goes by that one,
    /// so it does not share.
    public static func sharing(_ bundleID: String, in entries: [Entry], ownBundleID own: String) -> Set<String> {
        var shared = itemBundleIDs(ofKeys: switching(bundleID, in: entries, ownBundleID: own), in: entries)
        shared.remove(bundleID)
        return shared
    }

    /// The app whose row stands for `bundleID` in the app list: one switch, one row, as in
    /// System Settings › Menu Bar. A helper that only one entry switches goes under that
    /// entry's app (Docker Desktop under Docker); every other app is its own row.
    public static func row(of bundleID: String, in entries: [Entry], ownBundleID own: String) -> String {
        let keys = switching(bundleID, in: entries, ownBundleID: own)
        guard keys.count == 1, let key = keys.first else { return bundleID }
        return key
    }

    /// The bundle IDs whose items the entries with `keys` switch: the keys themselves plus the
    /// item locations that have no entry of their own.
    public static func itemBundleIDs(ofKeys keys: Set<String>, in entries: [Entry]) -> Set<String> {
        let listed = Set(entries.map(\.bundleID))
        var ids = keys
        for entry in entries where keys.contains(entry.bundleID) {
            ids.formUnion(entry.itemBundleIDs.filter { !listed.contains($0) })
        }
        return ids
    }

    /// Whether the entries with `key` are allowed: nil if there is none, or they disagree.
    public static func state(of key: String, in entries: [Entry]) -> Bool? {
        let values = Set(entries.filter { $0.bundleID == key }.map(\.isAllowed))
        return values.count == 1 ? values.first : nil
    }

    // MARK: - Editing

    /// `list` with `isAllowed` set on every entry whose key is in `keys` (duplicates
    /// together). Only `isAllowed` changes, in a copy of the entry; every other field is kept.
    /// An entry without a Boolean `isAllowed` is never touched.
    /// - Returns: the new list and the keys whose value actually changed.
    package static func setting(_ allowed: Bool, keys: Set<String>, in list: List) -> (list: List, changed: Set<String>)
    {
        var list = list
        var changed: Set<String> = []
        guard !keys.isEmpty else { return (list, changed) }
        for index in stride(from: 0, to: list.raw.count - 1, by: 2) {
            guard let key = bundleID(ofKey: list.raw[index]), keys.contains(key),
                let entry = list.raw[index + 1] as? NSDictionary, let current = isAllowed(entry), current != allowed
            else { continue }
            let copy = NSMutableDictionary(dictionary: entry)
            copy["isAllowed"] = allowed ? kCFBooleanTrue : kCFBooleanFalse
            list.raw[index + 1] = copy
            changed.insert(key)
        }
        return (list, changed)
    }

    // MARK: - Fields

    /// The bundle ID of a key shaped `{bundle: {_0: "<id>"}}`; nil for any other shape,
    /// including a `_0` that is not a string.
    static func bundleID(ofKey key: Any) -> String? {
        ((key as? NSDictionary)?["bundle"] as? NSDictionary)?["_0"] as? String
    }

    /// The bundle IDs among an entry's `menuItemLocations`, which have the same shape as a key.
    static func itemBundleIDs(of entry: NSDictionary) -> [String] {
        (entry["menuItemLocations"] as? [Any] ?? []).compactMap(bundleID(ofKey:))
    }

    /// The entry's `isAllowed` if it is a real Boolean. A number 0 or 1 is not accepted:
    /// that is not the format MenuBarAgent writes.
    static func isAllowed(_ entry: NSDictionary) -> Bool? {
        guard let value = entry["isAllowed"], CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else {
            return nil
        }
        return (value as? NSNumber)?.boolValue
    }
}
