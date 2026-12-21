import AppKit
import ApplicationServices

/// Whether CapyBar may read and press other apps' menu bar icons.
///
/// macOS 27.3 split the old Accessibility grant in two: "System & App Protection Override"
/// for every app, and a grant for chosen apps only. CapyBar reads and presses the icons of
/// every app in the menu bar, including hidden ones it opens from the panel, so only the
/// full one counts: with a grant for some apps, hidden icons of the others couldn't be
/// reached, so every icon stays visible.
/// `AXIsProcessTrusted()` alone is no longer enough: it is also true after the user
/// allowed a single app. 27.3 also stopped showing the system's own request; asking only
/// lists CapyBar under "Recently Requested" in the + menu of that list.
package enum AccessibilityTrust {
    /// The 27.3 option and its "every app" value, looked up at runtime: CapyBar builds
    /// with an older SDK, and on older macOS they are missing, which means the old rules.
    static let allApps: (key: String, value: String)? = {
        guard #available(macOS 27.3, *),
            let key = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
            let value = constant("kAXTrustedCheckTargetAllApplications")
        else { return nil }
        return (key, value)
    }()

    /// True on macOS 27.3 and later, where the user adds CapyBar to the list by hand.
    package static var isAddedByHand: Bool { allApps != nil }

    package enum Grant: Sendable, Equatable {
        case none
        /// 27.3's "Choose Apps": allowed for some apps only, which leaves icons unfound.
        case someApps
        case allApps
    }

    package static var isTrusted: Bool { grant == .allApps }

    package static var grant: Grant {
        guard let allApps else { return AXIsProcessTrusted() ? .allApps : .none }
        if AXIsProcessTrustedWithOptions(options(prompt: false, allApps: allApps) as CFDictionary) {
            return .allApps
        }
        // From 27.3 this is also true when the user allowed only some apps.
        return AXIsProcessTrusted() ? .someApps : .none
    }

    /// Before 27.3 this shows the system's request. From 27.3 it shows nothing and only
    /// puts CapyBar at the top of the list's + menu, which saves the user a search.
    package static func request() {
        _ = AXIsProcessTrustedWithOptions(options(prompt: true, allApps: allApps) as CFDictionary)
    }

    /// Device Control and Data Access and its 27.3 successor, System & App Protection
    /// Override, both use the original Accessibility link.
    @MainActor
    package static func openSettings(using open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return false }
        return open(url)
    }

    package static func options(prompt: Bool, allApps: (key: String, value: String)?) -> [String: Any] {
        // A literal instead of `kAXTrustedCheckOptionPrompt`: that global is a mutable
        // `var` in the SDK, which Swift 6 rejects as shared mutable state.
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
        if let allApps { options[allApps.key] = allApps.value }
        return options
    }

    private static func constant(_ name: String) -> String? {
        // RTLD_DEFAULT: search every image already loaded, ApplicationServices included.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return symbol.load(as: CFString?.self) as String?
    }
}
