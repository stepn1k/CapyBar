import CapyBarCore
import Foundation

@MainActor
func trackedApplicationsTests() {
    let own = "app.capybar.CapyBar"
    let locationKey: [String: Any] = ["location": ["path": "/Library/Thing"]]

    section("TrackedApplications: decoding")
    do {
        let raw = rawList([
            (bundleKey("com.example.one"), listEntry(true)),
            (locationKey, listEntry(false)),
            (bundleKey("com.airbuddy.app"), listEntry(false, items: ["com.airbuddy.helper"])),
            (bundleKey("com.example.two"), listEntry(true, items: ["com.example.two"])),
        ])
        let list = decoded(listData(raw))
        check(list != nil, "a list MenuBarAgent wrote decodes")
        check(
            list?.entries
                == [
                    .init(bundleID: "com.example.one", isAllowed: true),
                    .init(bundleID: "com.airbuddy.app", isAllowed: false, itemBundleIDs: ["com.airbuddy.helper"]),
                    .init(bundleID: "com.example.two", isAllowed: true, itemBundleIDs: ["com.example.two"]),
                ],
            "bundle-keyed entries in order; location keys and binary item locations left out")
        check(list?.format == .binary, "the format read is kept")
        check(decoded(listData([])).map { $0.entries.isEmpty } == true, "an empty list is valid")
    }

    section("TrackedApplications: an unknown format turns hiding off")
    do {
        func error(_ value: Any?) -> TrackedApplications.FormatError? {
            switch TrackedApplications.decode(value) {
            case .failure(let error): return error
            case .success(let list): return list.issue
            }
        }
        let good = listEntry(true)
        check(error(nil) == .missingKey, "no value: missing key")
        check(error("text") == .notData, "a string instead of data")
        check(error(Data("bplist00 not really".utf8)) == .unreadable, "data that is no property list")
        let dictionary = (try? PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0))
        check(error(dictionary) == .notAnArray, "a dictionary instead of an array")
        check(error(listData([bundleKey("a"), good, bundleKey("b")])) == .oddCount(3), "keys and entries don't pair")
        check(
            error(listData([bundleKey("a"), "entry"])) == .notADictionary(index: 1), "an entry that isn't a dictionary")
        var noFlag = good
        noFlag["isAllowed"] = nil
        check(error(listData([bundleKey("a"), noFlag])) == .noIsAllowed(index: 1), "an entry without isAllowed")
        var number = good
        number["isAllowed"] = 1
        check(
            error(listData([bundleKey("a"), good, bundleKey("b"), number])) == .noIsAllowed(index: 3),
            "isAllowed as the number 1 is not a Boolean")
        check(!TrackedApplications.FormatError.oddCount(3).description.isEmpty, "errors describe themselves")
        let mixed = decoded(listData([bundleKey("a"), good, bundleKey("b"), number, bundleKey("c"), "entry"]))
        check(
            mixed?.issue == .noIsAllowed(index: 3) && mixed?.entries.map(\.bundleID) == ["a"],
            "one odd entry still decodes: the list carries the issue, the good entries stay readable")
        check(mixed?.keyedBundleIDs == ["a", "b", "c"], "and every keyed entry still counts as listed")
        if let mixed {
            let edited = TrackedApplications.setting(true, keys: ["a", "b"], in: mixed)
            check(edited.changed.isEmpty, "a is already on, and b, without a Boolean isAllowed, is never touched")
            let off = TrackedApplications.setting(false, keys: ["a", "b"], in: mixed)
            check(off.changed == ["a"], "only the well-formed entry is switched")
            let number = (off.list.raw[3] as? NSDictionary)?["isAllowed"] as? Int
            check(number == 1 && off.list.raw[5] as? String == "entry", "the odd entries are written back as read")
        }
        let odd: [String: Any] = ["bundle": ["_0": 42]]
        check(
            decoded(listData([odd, good])).map { $0.entries.isEmpty } == true,
            "a bundle key whose _0 isn't a string is valid but never switched")
    }

    section("TrackedApplications: which entry switches an app")
    do {
        let entries: [TrackedApplications.Entry] = [
            .init(bundleID: "com.airbuddy.app", isAllowed: true, itemBundleIDs: ["com.airbuddy.helper"]),
            .init(bundleID: "com.suite.app", isAllowed: true, itemBundleIDs: ["com.suite.helper", "com.tool"]),
            .init(bundleID: "com.tool", isAllowed: true),
            .init(bundleID: "com.apple.Terminal", isAllowed: true, itemBundleIDs: ["com.cli.thing"]),
            .init(bundleID: own, isAllowed: true, itemBundleIDs: ["com.capy.guest"]),
            .init(bundleID: "com.shared", isAllowed: true, itemBundleIDs: ["com.helper.both"]),
            .init(bundleID: "com.shared.too", isAllowed: true, itemBundleIDs: ["com.helper.both"]),
            .init(bundleID: "com.mixed", isAllowed: true),
            .init(bundleID: "com.mixed", isAllowed: false),
            .init(bundleID: "com.twice", isAllowed: false),
            .init(bundleID: "com.twice", isAllowed: false),
        ]
        func switching(_ id: String) -> Set<String> {
            TrackedApplications.switching(id, in: entries, ownBundleID: own)
        }
        check(switching("com.airbuddy.app") == ["com.airbuddy.app"], "an app goes by its own entry")
        check(switching("com.airbuddy.helper") == ["com.airbuddy.app"], "a helper goes by the outer app's entry")
        check(switching("com.tool") == ["com.tool"], "an app with its own entry is never switched through another")
        check(switching("com.helper.both") == ["com.shared", "com.shared.too"], "a helper listed twice: both")
        check(switching("com.unknown").isEmpty, "no entry: nothing to switch")
        check(switching("com.cli.thing").isEmpty, "reachable only through Apple's entry: not switchable")
        check(switching("com.capy.guest").isEmpty, "reachable only through CapyBar's entry: not switchable")
        check(switching("com.apple.Terminal").isEmpty && switching(own).isEmpty, "Apple's and CapyBar's: never")
        check(switching("com.mixed").isEmpty, "duplicates that disagree: not switched")
        check(switching("com.twice") == ["com.twice"], "identical duplicates switch together")
        check(TrackedApplications.ambiguousKeys(in: entries) == ["com.mixed"], "the ambiguous key is found")
        check(TrackedApplications.state(of: "com.mixed", in: entries) == nil, "its state is unknown")
        check(TrackedApplications.state(of: "com.twice", in: entries) == false, "identical duplicates: their state")
        check(TrackedApplications.state(of: "com.none", in: entries) == nil, "no entry: no state")

        check(
            TrackedApplications.sharing("com.airbuddy.app", in: entries, ownBundleID: own) == ["com.airbuddy.helper"],
            "an app shares its switch with its helper")
        check(
            TrackedApplications.sharing("com.airbuddy.helper", in: entries, ownBundleID: own) == ["com.airbuddy.app"],
            "and the helper with the app")
        check(
            TrackedApplications.sharing("com.suite.app", in: entries, ownBundleID: own) == ["com.suite.helper"],
            "an app listed under it with an entry of its own does not share")
        check(
            TrackedApplications.itemBundleIDs(ofKeys: ["com.suite.app"], in: entries)
                == ["com.suite.app", "com.suite.helper"],
            "the processes an entry switches: itself and its helpers")

        func row(_ id: String) -> String { TrackedApplications.row(of: id, in: entries, ownBundleID: own) }
        check(row("com.airbuddy.helper") == "com.airbuddy.app", "a helper's row is its app's (one switch, one row)")
        check(row("com.airbuddy.app") == "com.airbuddy.app", "an app with its own entry is its own row")
        check(row("com.tool") == "com.tool", "listed under another app but with an entry of its own: own row")
        check(row("com.helper.both") == "com.helper.both", "a helper two entries switch keeps its own row")
        check(row("com.cli.thing") == "com.cli.thing", "reachable only through Apple's entry: own row")
        check(row("com.capy.guest") == "com.capy.guest", "never folded under CapyBar")
        check(row("com.unknown") == "com.unknown", "not listed: own row")
    }

    section("TrackedApplications: editing flips only isAllowed")
    do {
        let extra: [String: Any] = ["blob": Data([0, 255, 7]), "big": Int64(1) << 40, "flag": false]
        let raw = rawList([
            (bundleKey("a"), listEntry(true, items: ["a.helper"], extra: extra)),
            (locationKey, listEntry(true)),
            (bundleKey("b"), listEntry(false)),
            (bundleKey("dup"), listEntry(true)),
            (bundleKey("dup"), listEntry(true, extra: ["second": "yes"])),
        ])
        guard let list = decoded(listData(raw)) else { return check(false, "fixture decodes") }
        let result = TrackedApplications.setting(false, keys: ["a", "b", "dup", "missing"], in: list)
        check(result.changed == ["a", "dup"], "changed: entries that were on; b was already off")
        guard let data = TrackedApplications.encode(result.list), let after = decoded(data) else {
            return check(false, "the edited list encodes and decodes")
        }
        check(
            after.entries.map(\.isAllowed) == [false, false, false, false], "a, b and both dup entries are off")
        let before = list.raw as NSArray
        let changed = after.raw as NSArray
        check(before.count == changed.count, "nothing added or removed")
        var othersEqual = true
        for index in 0..<before.count {
            guard let old = before[index] as? NSDictionary, let new = changed[index] as? NSDictionary else {
                othersEqual = othersEqual && (before[index] as AnyObject).isEqual(changed[index])
                continue
            }
            let oldRest = NSMutableDictionary(dictionary: old)
            let newRest = NSMutableDictionary(dictionary: new)
            oldRest["isAllowed"] = nil
            newRest["isAllowed"] = nil
            othersEqual = othersEqual && oldRest.isEqual(newRest)
        }
        check(othersEqual, "every other field (dates, data, numbers, nested arrays, location keys) is kept")
        let flags = (0..<changed.count).compactMap { (changed[$0] as? NSDictionary)?["isAllowed"] }
        check(
            flags.allSatisfy { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() },
            "isAllowed is written as a real Boolean")
        let entry = changed[1] as? NSDictionary
        check((entry?["big"] as? NSNumber)?.int64Value == Int64(1) << 40, "a 64-bit number survives")
        check((entry?["ratio"] as? NSNumber)?.doubleValue == 0.25, "a real number survives")

        let none = TrackedApplications.setting(true, keys: ["dup"], in: after)
        check(none.changed == ["dup"], "switching back on changes it again")
        let same = TrackedApplications.setting(false, keys: ["b"], in: list)
        check(same.changed.isEmpty, "an unchanged value: nothing changed")
        check(TrackedApplications.setting(false, keys: [], in: list).changed.isEmpty, "no keys: nothing changed")
    }

    section("TrackedApplications: encoding keeps the format")
    do {
        let raw = rawList([(bundleKey("a"), listEntry(true)), (bundleKey("b"), listEntry(false))])
        if let binary = decoded(listData(raw)), let data = TrackedApplications.encode(binary) {
            var format = PropertyListSerialization.PropertyListFormat.xml
            _ = try? PropertyListSerialization.propertyList(from: data, format: &format)
            check(format == .binary, "binary in, binary out")
            check((decoded(data)?.raw as NSArray?)?.isEqual(binary.raw) == true, "an unchanged list round-trips")
        } else {
            check(false, "binary fixture round-trips")
        }
        if let xml = decoded(listData(raw, format: .xml)), let data = TrackedApplications.encode(xml) {
            var format = PropertyListSerialization.PropertyListFormat.binary
            _ = try? PropertyListSerialization.propertyList(from: data, format: &format)
            check(xml.format == .xml && format == .xml, "XML in, XML out")
        } else {
            check(false, "XML fixture round-trips")
        }
    }
}

@MainActor
func listAccessTests() {
    section("ListAccess")
    check(
        ListAccess.classify(openErrno: ENOENT, domainIsEmpty: true) == .noFile,
        "no file: MenuBarAgent hasn't written it")
    check(ListAccess.classify(openErrno: EPERM, domainIsEmpty: true) == .needsGrant, "EPERM: needs the grant")
    check(ListAccess.classify(openErrno: EACCES, domainIsEmpty: true) == .needsGrant, "EACCES: needs the grant")
    check(
        ListAccess.classify(openErrno: nil, domainIsEmpty: true) == .needsGrant,
        "opens but reads as an empty domain: the protected container, needs the grant")
    check(ListAccess.classify(openErrno: nil, domainIsEmpty: false) == .granted, "opens and has keys: granted")

    section("ListFileAccess.isListFile")
    let file = URL(fileURLWithPath: "/Users/someone/Library/Group Containers/g/Library/Preferences/g.plist")
    check(ListFileAccess.isListFile(file, listFile: file), "the file itself")
    check(
        ListFileAccess.isListFile(
            URL(
                fileURLWithPath:
                    "/Users/someone/Library/Group Containers/g/Library/./Preferences/../Preferences/g.plist"),
            listFile: file),
        "the same path written another way")
    check(
        !ListFileAccess.isListFile(
            file.deletingLastPathComponent().appendingPathComponent("other.plist"), listFile: file),
        "another file in the folder")
    check(!ListFileAccess.isListFile(URL(string: "https://example.com/g.plist")!, listFile: file), "not a file URL")

    section("Tests never build the real list store")
    do {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let real = "ControlCenter" + "ListStore("
        let offenders = files.filter { file in
            file.pathExtension == "swift" && ((try? String(contentsOf: file, encoding: .utf8)) ?? "").contains(real)
        }
        check(
            !files.isEmpty && offenders.isEmpty,
            "no test file creates the real store (\(offenders.map(\.lastPathComponent)))")
    }
}
