import CapyBarCore
import Foundation

@MainActor
func preferencesTests() {
    section("Preferences: the record of switches and the list bookmark")
    withTestDefaults { defaults, prefs in
        check(prefs.switchLedger.isEmpty && prefs.listBookmark == nil, "nothing recorded at first")
        let ledger = SwitchLedger(["a": .off, "b": .turningOff, "c": .turningOn])
        prefs.switchLedger = ledger
        check(Preferences(defaults: defaults).switchLedger == ledger, "the record survives a relaunch")
        check(prefs.synchronize(), "and is flushed to disk")
        defaults.set(
            ["ok": "off", "": "off", "weird": "sideways", "num": 3] as [String: Any],
            forKey: Preferences.Key.switchLedger)
        check(
            prefs.switchLedger == SwitchLedger(["ok": .off, "weird": .off, "num": .off]),
            "damaged: invalid keys dropped, unreadable states count as off (CapyBar's, put back)")
        defaults.set("not a dictionary", forKey: Preferences.Key.switchLedger)
        check(prefs.switchLedger.isEmpty, "a value of the wrong type reads as empty, no crash")
        let big = SwitchLedger(Dictionary(uniqueKeysWithValues: (0..<6_000).map { ("app.\($0)", SwitchState.off) }))
        prefs.switchLedger = big
        check(prefs.switchLedger.states.count == 6_000, "the record is never truncated")
        prefs.switchLedger = SwitchLedger()
        check(defaults.object(forKey: Preferences.Key.switchLedger) == nil, "an empty record is removed")
        prefs.listBookmark = Data([1, 2, 3])
        check(Preferences(defaults: defaults).listBookmark == Data([1, 2, 3]), "the bookmark is remembered")
        prefs.listBookmark = nil
        check(defaults.object(forKey: Preferences.Key.listBookmark) == nil, "and can be removed")
    }

    section("Preferences")
    withTestDefaults { defaults, prefs in
        check(prefs.hideNewApps, "hideNewApps defaults to on")
        prefs.hidden = ["a", "", String(repeating: "x", count: 300)]
        check(prefs.hidden == ["a"], "empty and oversized IDs are dropped")
        defaults.set(["ok", 42, "ok2"] as [Any], forKey: Preferences.Key.hidden)
        check(prefs.hidden == ["ok", "ok2"], "damaged list: the valid entries are kept")
        defaults.set(["a": 7, "b": "click"] as [String: Any], forKey: Preferences.Key.preferredMethods)
        check(
            prefs.preferredMethod(for: "a") == .accessibility, "garbage preferred method falls back to AXPress")
        check(prefs.preferredMethod(for: "b") == .click, "valid entry next to garbage is still read")
        prefs.setPreferredMethod(.click, for: "c")
        check(prefs.preferredMethod(for: "c") == .click, "preferred method is remembered")
        check(prefs.appOrder.isEmpty, "app order starts empty")
        prefs.appOrder = ["b", "a", "b", "", "c"]
        check(
            prefs.appOrder == ["b", "a", "c"], "app order keeps the first of duplicates and drops invalid IDs")
        defaults.set(["x", 3, "y", "x"] as [Any], forKey: Preferences.Key.appOrder)
        check(prefs.appOrder == ["x", "y"], "damaged app order: valid, unique entries are kept in order")
        check(!prefs.loginItemOffered, "Open at Login has not been offered yet")
        prefs.loginItemOffered = true
        check(Preferences(defaults: defaults).loginItemOffered, "Open at Login is offered only once")
        check(!prefs.showsNotRunningApps, "not-running apps are left out of the cubby by default")
        prefs.showsNotRunningApps = true
        check(Preferences(defaults: defaults).showsNotRunningApps, "showing not-running apps is remembered")
        check(prefs.iconless.isEmpty, "no app is marked iconless at first")
        prefs.iconless = ["chrome"]
        check(Preferences(defaults: defaults).iconless == ["chrome"], "iconless apps are remembered")
        prefs.setPreferredMethod(.click, for: "")
        check(
            (defaults.dictionary(forKey: Preferences.Key.preferredMethods)?[""]) == nil,
            "invalid bundle ID is not stored")
    }

    section("Preferences: stored settings survive damage")
    withTestDefaults { defaults, prefs in
        check(prefs.showsVPNStatus, "VPN status is on by default")
        check(prefs.hotkey == nil, "no global shortcut by default")
        check(!prefs.checksForUpdates, "no network by default")
        defaults.set((0..<6_000).map { "app.\($0)" }, forKey: Preferences.Key.hidden)
        check(prefs.hidden.count == 5_000, "a huge hidden list is capped")
        prefs.hidden = Set((0..<6_000).map { "app.\($0)" })
        check(
            (defaults.array(forKey: Preferences.Key.hidden) ?? []).count == 5_000,
            "and never written over the cap")
        defaults.set("not a list", forKey: Preferences.Key.known)
        check(prefs.known.isEmpty, "a list of the wrong type reads as empty, no crash")
        defaults.set(["keyCode": 11], forKey: Preferences.Key.hotkey)
        check(prefs.hotkey == nil, "a damaged shortcut reads as none")
        let combo = KeyCombo(keyCode: 11, modifiers: [.command, .option], key: "B")
        prefs.hotkey = combo
        check(Preferences(defaults: defaults).hotkey == combo, "a recorded shortcut is remembered")
        prefs.hotkey = nil
        check(
            defaults.object(forKey: Preferences.Key.hotkey) == nil, "removing the shortcut removes it from disk"
        )
        prefs.hideNewApps = false
        prefs.showsVPNStatus = false
        let reread = Preferences(defaults: defaults)
        check(!reread.hideNewApps && !reread.showsVPNStatus, "turning defaults off sticks")
    }
}
