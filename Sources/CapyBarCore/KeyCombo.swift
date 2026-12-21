import Foundation

/// The global shortcut that opens the panel: a virtual key code plus modifiers.
///
/// Kept free of AppKit and Carbon so it can be stored, validated and shown in tests;
/// the app converts `NSEvent` modifier flags into `Modifiers` and registers the
/// combination with `carbonModifiers`.
package struct KeyCombo: Equatable, Sendable {

    package struct Modifiers: OptionSet, Hashable, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }

        package static let control = Modifiers(rawValue: 1 << 0)
        package static let option = Modifiers(rawValue: 1 << 1)
        package static let shift = Modifiers(rawValue: 1 << 2)
        package static let command = Modifiers(rawValue: 1 << 3)
        static let all: Modifiers = [.control, .option, .shift, .command]
    }

    /// Virtual key code (`kVK_*`), layout-independent.
    package let keyCode: UInt16
    package let modifiers: Modifiers
    /// What the key printed when it was recorded ("B", "7"); special keys get their
    /// symbol from `keyCode` instead. Kept so the label matches the user's layout.
    package let key: String

    package init?(keyCode: UInt16, modifiers: Modifiers, key: String) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard Self.isAllowed(keyCode: keyCode, modifiers: modifiers),
            Self.specialKeys[keyCode] != nil || (!key.isEmpty && key.count <= Self.maxKeyLength)
        else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(.all)
        self.key = Self.specialKeys[keyCode] ?? key
    }

    static let maxKeyLength = 4

    /// A shortcut must not swallow ordinary typing: it needs Command, Control or Option
    /// (Shift alone only changes the letter), except for F-keys. Escape is left alone,
    /// it closes things.
    package static func isAllowed(keyCode: UInt16, modifiers: Modifiers) -> Bool {
        guard keyCode < 128, keyCode != KeyCode.escape else { return false }
        if functionKeys.contains(keyCode) { return true }
        return !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    /// "⌃⌥⇧⌘B", the order macOS menus use.
    package var displayString: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + key
    }

    /// Modifier mask for Carbon's `RegisterEventHotKey` (`cmdKey`, `shiftKey`, ...).
    package var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if modifiers.contains(.command) { mask |= 1 << 8 }
        if modifiers.contains(.shift) { mask |= 1 << 9 }
        if modifiers.contains(.option) { mask |= 1 << 11 }
        if modifiers.contains(.control) { mask |= 1 << 12 }
        return mask
    }

    /// What `NSMenuItem.keyEquivalent` needs to show this shortcut beside a menu item,
    /// the way macOS shows every shortcut: letters in lower case, special keys as the
    /// private-use characters AppKit draws as ←, F5 and so on.
    package var menuKeyEquivalent: String {
        if let scalar = Self.menuScalars[keyCode].flatMap(Unicode.Scalar.init) { return String(Character(scalar)) }
        return key.lowercased()
    }

    static let menuScalars: [UInt16: UInt32] = {
        var map: [UInt16: UInt32] = [
            36: 0x0D, 48: 0x09, 49: 0x20, 51: 0x08, 117: 0xF728, 115: 0xF729, 119: 0xF72B, 116: 0xF72C,
            121: 0xF72D, 126: 0xF700, 125: 0xF701, 123: 0xF702, 124: 0xF703,
        ]
        // NSF1FunctionKey is 0xF704.
        for (offset, code) in functionKeyCodes.enumerated() { map[code] = 0xF704 + UInt32(offset) }
        return map
    }()

    // MARK: - Storage

    /// Plist form; read back with `init?(plist:)`, which re-validates everything.
    package var plist: [String: Any] {
        ["keyCode": Int(keyCode), "modifiers": modifiers.rawValue, "key": key]
    }

    package init?(plist: [String: Any]) {
        guard let code = plist["keyCode"] as? Int, (0..<128).contains(code),
            let raw = plist["modifiers"] as? Int, let key = plist["key"] as? String
        else { return nil }
        self.init(keyCode: UInt16(code), modifiers: Modifiers(rawValue: raw), key: key)
    }

    // MARK: - Keys

    package enum KeyCode {
        package static let escape: UInt16 = 53
        package static let delete: UInt16 = 51
        package static let forwardDelete: UInt16 = 117
        package static let returnKey: UInt16 = 36
        package static let keypadEnter: UInt16 = 76
        package static let tab: UInt16 = 48
        package static let leftArrow: UInt16 = 123
        package static let rightArrow: UInt16 = 124
        package static let downArrow: UInt16 = 125
        package static let upArrow: UInt16 = 126
    }

    /// F1–F20, in order.
    static let functionKeyCodes: [UInt16] = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    static let functionKeys = Set(functionKeyCodes)

    /// Keys whose printed character is empty or misleading.
    static let specialKeys: [UInt16: String] = {
        var map: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        for (offset, code) in functionKeyCodes.enumerated() { map[code] = "F\(offset + 1)" }
        return map
    }()
}
