import CoreFoundation
import Foundation

/// Whether CapyBar can read the list file.
package enum ListAccess: Equatable, Sendable {
    case granted
    /// The file exists but can't be opened, or reads as an empty domain: the container is
    /// protected and the user has not picked the file (nor given Full Disk Access).
    case needsGrant
    /// The file does not exist: MenuBarAgent has not written the list yet.
    case noFile

    /// Pure. `openErrno` nil means `open(O_RDONLY)` succeeded.
    package static func classify(openErrno: Int32?, domainIsEmpty: Bool) -> ListAccess {
        switch openErrno {
        case .some(ENOENT): .noFile
        case .some: .needsGrant
        case .none: domainIsEmpty ? .needsGrant : .granted
        }
    }
}

/// What a read of the list found.
package enum ListRead {
    case value(Any)
    /// The domain has no `trackedApplications` key.
    case absent
    /// CFPreferences could not synchronize, so a read would be a stale copy.
    case syncFailed
}

/// The list's I/O behind a protocol, so tests use a fake and never touch the real list.
@MainActor
package protocol AllowListStore: AnyObject {
    /// Checked fresh on every call.
    var access: ListAccess { get }
    /// Synchronizes, then returns the `trackedApplications` value.
    func read() -> ListRead
    /// Sets the value and synchronizes; false if CFPreferences refused.
    func write(_ data: Data) -> Bool
}

/// The real list: CFPreferences on the file's absolute path, what `defaults write <path>`
/// does. The write still goes through cfprefsd, which tells MenuBarAgent; it applies the
/// change within about a second. `UserDefaults(suiteName: "group.com.apple.controlcenter")`
/// would not do: it needs Apple's app-group entitlement and reads another file.
///
/// Every call uses the same (path, current user, any host) tuple.
@MainActor
package final class ControlCenterListStore: AllowListStore {
    package nonisolated static let fileURL = URL(
        fileURLWithPath: NSHomeDirectory()
            + "/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist"
    )

    /// An absolute path, without `.plist`, makes CFPreferences use that very file.
    nonisolated static var domain: CFString { fileURL.deletingPathExtension().path as CFString }

    package init() {}

    package var access: ListAccess {
        let descriptor = open(Self.fileURL.path, O_RDONLY)
        guard descriptor >= 0 else { return ListAccess.classify(openErrno: errno, domainIsEmpty: true) }
        close(descriptor)
        _ = synchronize()
        let keys = CFPreferencesCopyKeyList(Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [Any]
        return ListAccess.classify(openErrno: nil, domainIsEmpty: keys?.isEmpty ?? true)
    }

    package func read() -> ListRead {
        // CFPreferences keeps what it read, and MenuBarAgent adds entries meanwhile: a list
        // written back from a stale copy would drop them.
        guard synchronize() else { return .syncFailed }
        guard
            let value = CFPreferencesCopyValue(
                TrackedApplications.key as CFString, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        else { return .absent }
        return .value(value)
    }

    package func write(_ data: Data) -> Bool {
        CFPreferencesSetValue(
            TrackedApplications.key as CFString, data as CFData, Self.domain, kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost)
        return synchronize()
    }

    private func synchronize() -> Bool {
        CFPreferencesSynchronize(Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}
