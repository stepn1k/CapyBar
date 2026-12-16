import Foundation

/// What the menu bar item looks like. `.capybara` is drawn in code, the others are SF
/// Symbols, and `.custom` is the user's PNG (`Preferences.customIconPNG`).
public enum MenuBarIcon: String, CaseIterable, Sendable {
    case capybara, chevron, arrow, tray, archivebox, line3, ellipsis, custom

    /// SF Symbol name for built-ins; nil for `.capybara` and `.custom`.
    public var symbolName: String? {
        switch self {
        case .chevron: "chevron.down"
        case .arrow: "arrow.down.circle"
        case .tray: "tray"
        case .archivebox: "archivebox"
        case .line3: "line.3.horizontal"
        case .ellipsis: "ellipsis.circle"
        case .capybara, .custom: nil
        }
    }

    public var title: String {
        switch self {
        case .capybara: "Capybara"
        case .chevron: "Chevron"
        case .arrow: "Arrow"
        case .tray: "Tray"
        case .archivebox: "Box"
        case .line3: "Lines"
        case .ellipsis: "Dots"
        case .custom: "Custom"
        }
    }
}

extension MenuBarIcon {
    /// Why a custom icon, as RGBA pixels after downscaling, would be (nearly) invisible in
    /// the menu bar; nil if it is fine. A blank item can't be clicked, so it is refused.
    public static func customProblem(width: Int, height: Int, rgba: [UInt8]) -> String? {
        guard width >= 8, height >= 8 else { return "it is too thin to see" }
        guard rgba.count == width * height * 4 else { return "it couldn't be read" }
        var shown = 0
        for i in stride(from: 3, to: rgba.count, by: 4) where rgba[i] >= 128 { shown += 1 }
        // 3%, not more: an outline glyph (a thin gear) covers well under a tenth at 36 px.
        return shown * 100 >= width * height * 3 ? nil : "it is mostly transparent"
    }

    /// Turns a picture with no real transparency (a shape on a solid background) into a
    /// silhouette, since the menu bar draws only the alpha. The background is the mean colour
    /// of the border; each pixel's alpha becomes its colour distance from it, scaled so the
    /// farthest pixel is 255. `rgba` is 8-bit RGBA, as `CGContext` premultiplies it; only
    /// pixels at alpha >= 250 are read for colour, where premultiplied equals straight, and
    /// only alpha is written. Pictures with real transparency, and uniform ones, are left alone.
    public static func templateAlpha(width: Int, height: Int, rgba: inout [UInt8]) {
        guard width >= 2, height >= 2, rgba.count == width * height * 4 else { return }
        var opaque = 0
        for i in stride(from: 3, to: rgba.count, by: 4) where rgba[i] >= 250 { opaque += 1 }
        guard opaque * 100 >= width * height * 95 else { return }
        var sum = [0, 0, 0]
        var count = 0
        for y in 0..<height {
            for x in 0..<width where y == 0 || y == height - 1 || x == 0 || x == width - 1 {
                for c in 0..<3 { sum[c] += Int(rgba[(y * width + x) * 4 + c]) }
                count += 1
            }
        }
        let bg = sum.map { Double($0) / Double(count) }
        func distance(_ i: Int) -> Double {
            let d = (0..<3).map { Double(rgba[i * 4 + $0]) - bg[$0] }
            return (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]).squareRoot()
        }
        let distances = (0..<(width * height)).map(distance)
        let farthest = distances.max() ?? 0
        guard farthest >= 40 else { return }  // uniform: nothing to key, it stays a solid shape
        for (i, d) in distances.enumerated() {
            rgba[i * 4 + 3] = d < 12 ? 0 : UInt8(min(255, d * 255 / farthest))
        }
    }
}

@MainActor
public final class Preferences {

    package enum Key {
        package static let hidden = "hiddenBundleIDs"
        package static let known = "knownBundleIDs"
        package static let hideNewApps = "hideNewApps"
        package static let preferredMethods = "preferredPressMethods"
        package static let appOrder = "appOrder"
        package static let loginItemOffered = "loginItemOffered"
        package static let showsNotRunningApps = "showsNotRunningApps"
        package static let checksForUpdates = "checksForUpdates"
        package static let lastUpdateCheck = "lastUpdateCheck"
        package static let iconless = "iconlessBundleIDs"
        package static let hotkey = "hotkey"
        package static let showsVPNStatus = "showsVPNStatus"
        package static let menuBarIcon = "menuBarIcon"
        package static let customIconPNG = "customIconPNG"
    }

    /// Upper bounds so a corrupted or hand-edited plist cannot blow up memory or the
    /// allowlist we send to MenuBarAgent.
    static let maxEntries = 5_000
    static let maxIDLength = 255
    /// The stored custom icon is a few KB after downscaling; anything bigger is not ours.
    public static let maxCustomIconBytes = 256 * 1024

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.hideNewApps: true, Key.showsVPNStatus: true,
        ])
    }

    /// A shield on the capybara while a VPN is connected, and the VPN's row in the panel.
    /// On by default: without a VPN set up it shows nothing.
    public var showsVPNStatus: Bool {
        get { defaults.bool(forKey: Key.showsVPNStatus) }
        set { defaults.set(newValue, forKey: Key.showsVPNStatus) }
    }

    /// What the menu bar shows for CapyBar. An unknown stored value reads as the capybara.
    public var menuBarIcon: MenuBarIcon {
        get { defaults.string(forKey: Key.menuBarIcon).flatMap(MenuBarIcon.init(rawValue:)) ?? .capybara }
        set { defaults.set(newValue.rawValue, forKey: Key.menuBarIcon) }
    }

    /// The user's own icon, already downscaled PNG data kept here rather than as a path, so
    /// it survives the file moving and goes with the settings on uninstall. Data over
    /// `maxCustomIconBytes` is never stored and, if found stored, ignored.
    public var customIconPNG: Data? {
        get { (defaults.data(forKey: Key.customIconPNG)).flatMap { $0.count <= Self.maxCustomIconBytes ? $0 : nil } }
        set {
            if let newValue, newValue.count <= Self.maxCustomIconBytes {
                defaults.set(newValue, forKey: Key.customIconPNG)
            } else {
                defaults.removeObject(forKey: Key.customIconPNG)
            }
        }
    }

    public var hidden: Set<String> {
        get { readSet(Key.hidden) }
        set { writeSet(newValue, Key.hidden) }
    }

    /// Every app CapyBar has seen, so "new app" can be told apart from "known app".
    public var known: Set<String> {
        get { readSet(Key.known) }
        set { writeSet(newValue, Key.known) }
    }

    /// Hidden apps that showed no menu bar icon even while revealed. They are left out
    /// of the cubby until a scan finds an icon for them.
    public var iconless: Set<String> {
        get { readSet(Key.iconless) }
        set { writeSet(newValue, Key.iconless) }
    }

    public var hideNewApps: Bool {
        get { defaults.bool(forKey: Key.hideNewApps) }
        set { defaults.set(newValue, forKey: Key.hideNewApps) }
    }

    /// Hidden apps that are not running also appear in the cubby, greyed out. Off by default.
    public var showsNotRunningApps: Bool {
        get { defaults.bool(forKey: Key.showsNotRunningApps) }
        set { defaults.set(newValue, forKey: Key.showsNotRunningApps) }
    }

    /// Look for a new version on GitHub once a day. Off by default: CapyBar makes no
    /// network requests unless the user turns this on or checks by hand.
    public var checksForUpdates: Bool {
        get { defaults.bool(forKey: Key.checksForUpdates) }
        set { defaults.set(newValue, forKey: Key.checksForUpdates) }
    }

    /// When the last successful update check finished.
    public var lastUpdateCheck: Date? {
        get { defaults.object(forKey: Key.lastUpdateCheck) as? Date }
        set { defaults.set(newValue, forKey: Key.lastUpdateCheck) }
    }

    /// The global shortcut that opens the panel. None until the user records one: a
    /// global shortcut wins over every app's own, so a default would silently take a
    /// combination (like ⇧⌘C, Inspect Element in browsers) away from apps people use.
    public var hotkey: KeyCombo? {
        get { (defaults.object(forKey: Key.hotkey) as? [String: Any]).flatMap(KeyCombo.init(plist:)) }
        set {
            if let newValue {
                defaults.set(newValue.plist, forKey: Key.hotkey)
            } else {
                defaults.removeObject(forKey: Key.hotkey)
            }
        }
    }

    /// "Open at Login" is turned on by CapyBar itself only once; after that the switch
    /// is the user's, so turning it off sticks.
    public var loginItemOffered: Bool {
        get { defaults.bool(forKey: Key.loginItemOffered) }
        set { defaults.set(newValue, forKey: Key.loginItemOffered) }
    }

    /// The user's order of apps in settings and in the cubby. Apps not in it go last.
    public var appOrder: [String] {
        get { Self.uniqueValidIDs((defaults.array(forKey: Key.appOrder) ?? []).compactMap { $0 as? String }) }
        set { defaults.set(Self.uniqueValidIDs(newValue), forKey: Key.appOrder) }
    }

    public func preferredMethod(for bundleID: String) -> PressMethod {
        (defaults.dictionary(forKey: Key.preferredMethods)?[bundleID] as? String)
            .flatMap(PressMethod.init(rawValue:)) ?? .accessibility
    }

    public func setPreferredMethod(_ method: PressMethod, for bundleID: String) {
        guard Self.isValidBundleID(bundleID) else { return }
        var map = (defaults.dictionary(forKey: Key.preferredMethods) as? [String: String] ?? [:])
            .filter { Self.isValidBundleID($0.key) && PressMethod(rawValue: $0.value) != nil }
        guard map[bundleID] != method.rawValue else { return }
        map[bundleID] = method.rawValue
        if map.count > Self.maxEntries { map = [bundleID: method.rawValue] }
        defaults.set(map, forKey: Key.preferredMethods)
    }

    // MARK: - Storage

    public static func isValidBundleID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= maxIDLength
    }

    private static func uniqueValidIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for id in ids where isValidBundleID(id) && seen.insert(id).inserted {
            result.append(id)
            if result.count == maxEntries { break }
        }
        return result
    }

    private func readSet(_ key: String) -> Set<String> {
        // Keep the valid strings of a damaged list rather than dropping all of it.
        let raw = (defaults.array(forKey: key) ?? []).compactMap { $0 as? String }
        return Set(raw.lazy.filter(Self.isValidBundleID).prefix(Self.maxEntries))
    }

    private func writeSet(_ value: Set<String>, _ key: String) {
        defaults.set(Array(value.filter(Self.isValidBundleID).sorted().prefix(Self.maxEntries)), forKey: key)
    }
}
