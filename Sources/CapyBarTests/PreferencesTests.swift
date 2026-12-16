import CapyBarCore
import Foundation

@MainActor
func preferencesTests() {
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

@MainActor
func menuBarIconTests() {
    section("Preferences: menu bar icon")
    withTestDefaults { defaults, prefs in
        check(prefs.menuBarIcon == .capybara, "the capybara is the default icon")
        for icon in MenuBarIcon.allCases {
            prefs.menuBarIcon = icon
            check(Preferences(defaults: defaults).menuBarIcon == icon, "icon \(icon.rawValue) round-trips")
        }
        defaults.set("flamingo", forKey: Preferences.Key.menuBarIcon)
        check(prefs.menuBarIcon == .capybara, "an unknown stored icon reads as the capybara")
        defaults.set(7, forKey: Preferences.Key.menuBarIcon)
        check(prefs.menuBarIcon == .capybara, "a stored icon of the wrong type reads as the capybara")

        check(prefs.customIconPNG == nil, "no custom icon at first")
        let png = Data([1, 2, 3])
        prefs.customIconPNG = png
        check(Preferences(defaults: defaults).customIconPNG == png, "a custom icon round-trips")
        prefs.customIconPNG = nil
        check(defaults.object(forKey: Preferences.Key.customIconPNG) == nil, "setting nil removes the key")
        let big = Data(count: Preferences.maxCustomIconBytes + 1)
        prefs.customIconPNG = png
        prefs.customIconPNG = big
        check(prefs.customIconPNG == nil, "an oversized icon is refused")
        check(defaults.object(forKey: Preferences.Key.customIconPNG) == nil, "and never stored")
        let limit = Data(count: Preferences.maxCustomIconBytes)
        prefs.customIconPNG = limit
        check(prefs.customIconPNG == limit, "an icon exactly at the limit is kept")
        defaults.set(big, forKey: Preferences.Key.customIconPNG)
        check(prefs.customIconPNG == nil, "an oversized stored icon is ignored on read")
    }
}

@MainActor
func customIconVisibilityTests() {
    section("Custom menu bar icon: visibility")
    func rgba(_ w: Int, _ h: Int, alpha: (Int) -> UInt8) -> [UInt8] {
        (0..<(w * h)).flatMap { [0, 0, 0, alpha($0)] }
    }
    check(
        MenuBarIcon.customProblem(width: 36, height: 36, rgba: rgba(36, 36) { _ in 255 }) == nil,
        "a solid icon is fine")
    check(
        MenuBarIcon.customProblem(width: 36, height: 36, rgba: rgba(36, 36) { _ in 0 }) != nil,
        "a fully transparent icon is refused")
    check(
        MenuBarIcon.customProblem(width: 36, height: 36, rgba: rgba(36, 36) { _ in 100 }) != nil,
        "a faint icon is refused")
    check(
        MenuBarIcon.customProblem(width: 36, height: 36, rgba: rgba(36, 36) { $0 % 36 < 1 ? 255 : 0 }) != nil,
        "an icon with under 3% of its pixels showing is refused")
    check(
        MenuBarIcon.customProblem(width: 144, height: 1, rgba: rgba(144, 1) { _ in 255 }) != nil,
        "a sliver under 8 px is refused")
    check(
        MenuBarIcon.customProblem(width: 36, height: 36, rgba: [0, 0]) != nil,
        "a buffer that doesn't match the size is refused")

    // A shape on a solid background is keyed into a silhouette.
    func picture(background: UInt8, shape: UInt8) -> [UInt8] {
        // 20x20, shape in the middle 8x8 square
        (0..<400).flatMap { i -> [UInt8] in
            let inShape = (6..<14).contains(i % 20) && (6..<14).contains(i / 20)
            let v = inShape ? shape : background
            return [v, v, v, 255]
        }
    }
    for (name, bg, fg) in [("light on dark", UInt8(30), UInt8(230)), ("dark on light", UInt8(255), UInt8(20))] {
        var px = picture(background: bg, shape: fg)
        MenuBarIcon.templateAlpha(width: 20, height: 20, rgba: &px)
        check(px[(10 * 20 + 10) * 4 + 3] == 255, "\(name): the shape is kept")
        check(px[3] == 0, "\(name): the background becomes transparent")
    }
    // A 1 px ring on an opaque dark background, like a thin gear outline: kept, not refused.
    var ring = (0..<(36 * 36)).flatMap { i -> [UInt8] in
        let dx = Double(i % 36) - 17.5
        let dy = Double(i / 36) - 17.5
        let v: UInt8 = abs((dx * dx + dy * dy).squareRoot() - 12) < 0.5 ? 220 : 30
        return [v, v, v, 255]
    }
    MenuBarIcon.templateAlpha(width: 36, height: 36, rgba: &ring)
    check(
        MenuBarIcon.customProblem(width: 36, height: 36, rgba: ring) == nil,
        "a thin outline on a solid background is kept")
    var clear = rgba(20, 20) { $0 % 2 == 0 ? 255 : 0 }
    let before = clear
    MenuBarIcon.templateAlpha(width: 20, height: 20, rgba: &clear)
    check(clear == before, "an icon with real transparency is unchanged")
    var flat = picture(background: 90, shape: 90)
    let flatBefore = flat
    MenuBarIcon.templateAlpha(width: 20, height: 20, rgba: &flat)
    check(flat == flatBefore, "a uniform image is left alone")
}
