import Foundation

/// The single place that decides which apps CapyBar switches off in macOS's own
/// "Allow in the Menu Bar" list, and which apps go into the cubby.
package enum Allowlist {

    /// Apps whose "Allow in the Menu Bar" switch CapyBar wants off: the hidden ones, except
    /// those lent their switch for a click, CapyBar itself and Apple's own processes. It does not
    /// depend on what runs: a hidden app that is not running stays switched off, so its icon
    /// never flashes when it starts.
    package static func switchedOff(hidden: Set<String>, lent: Set<String>, ownBundleID own: String) -> Set<String> {
        hidden.subtracting(lent).subtracting([own]).filter { !isAppleProcess($0) }
    }

    /// Apps seen for the first time go into the cubby when `hideNewApps` is on —
    /// except Apple's own agents (input sources, Siri and the like), which stay visible.
    package static func shouldAutoHide(
        bundleID: String, known: Set<String>, hideNewApps: Bool, ownBundleID own: String
    ) -> Bool {
        guard hideNewApps, bundleID != own, !known.contains(bundleID) else { return false }
        return !isAppleProcess(bundleID)
    }

    /// Settings rows and their panel icons have the same rank. Before 0.11 the saved
    /// order could name just the helper. Use the first such position until the user
    /// moves the row and saves a position for the outer app itself.
    package static func appRanks(order: [String], rows: [String: String]) -> [String: Int] {
        var ranks = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, id) in order.enumerated() {
            if let row = rows[id], ranks[row] == nil { ranks[row] = index }
        }
        for (id, row) in rows where id != row { ranks[id] = ranks[row] }
        return ranks
    }

    /// A hidden app that runs but whose icons the scan did not find still gets a place in
    /// the cubby: after a restart, apps that open at login after CapyBar create their
    /// status items while already hidden, and those publish no Accessibility element
    /// until they are drawn once. Apps that turned out to have no icon at all
    /// (`iconless`) are left out, and so is an app whose row (`rows`, one per switch) already
    /// has an icon: Docker's icon is drawn by its helper, Docker Desktop, not by Docker.
    package static func needsUnscannedEntry(
        bundleID: String,
        scanned: Set<String>,
        hidden: Set<String>,
        iconless: Set<String>,
        ownBundleID own: String,
        rows: [String: String] = [:]
    ) -> Bool {
        guard hidden.contains(bundleID), !scanned.contains(bundleID), !iconless.contains(bundleID),
            bundleID != own, !isAppleProcess(bundleID)
        else { return false }
        let row = rows[bundleID] ?? bundleID
        return !scanned.contains { (rows[$0] ?? $0) == row }
    }

    /// Why an app lent its switch showed no status item in Accessibility.
    package enum MissingIcon: Equatable, Sendable {
        /// MenuBarAgent has a place for it, but the bar is full and macOS folded it
        /// behind the overflow arrow. The app does have an icon.
        case folded
        /// A Dock app without any place in the bar: most likely it has no icon at all.
        case none
        /// A menu-bar-only app exists for its icon, so it was more likely slow.
        case notFound
    }

    /// Only an unlisted Dock app with a confirmed absence of a slot can be
    /// considered iconless. A listed switch might simply not have taken effect.
    package static func missingIcon(isDockApp: Bool, hasSlot: Bool?, unlisted: Bool) -> MissingIcon {
        guard let hasSlot else { return .notFound }
        if hasSlot { return .folded }
        return isDockApp && unlisted ? .none : .notFound
    }

    /// Apple's own processes (MenuBarAgent, the input menu and the like). Their menu bar
    /// items are managed by macOS itself, so CapyBar never switches them.
    package static func isAppleProcess(_ bundleID: String) -> Bool {
        bundleID.hasPrefix("com.apple.")
    }
}
