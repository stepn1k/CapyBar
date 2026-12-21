import os

/// CapyBar's unified log: `log show --predicate 'subsystem == "app.capybar.CapyBar"'`.
package enum Log {
    package static let subsystem = "app.capybar.CapyBar"

    package static func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }
}

/// Markers that `scripts/check-reliability.sh` reads from the log on a real Mac. The
/// sentence around each marker is for people and may change; the marker may not, or the
/// script stops seeing what happened. A test checks that every marker the script looks
/// for is one of these.
package enum LogEvent: String, CaseIterable, Sendable {
    /// MenuBarAgent has a new pid.
    case agentRestarted = "agent.restarted"
    /// A reconcile wrote the list (`off=`, `on=`).
    case switchesApplied = "switches.applied"
    /// Every switch CapyBar turned off is back on (`n=`, `complete=`).
    case switchesRestored = "switches.restored"
    /// Entries CapyBar switched back on were seen applied (`n=`).
    case switchesShown = "switches.shown"
    /// MenuBarAgent re-created entries CapyBar had switched off, allowed by default (`n=`).
    case switchesRelisted = "switches.relisted"
    /// MenuBarAgent wrote its stale "off" over entries CapyBar had switched back on (`n=`).
    case switchesStale = "switches.stale"
    /// The user switched apps back on in System Settings; CapyBar shows them (`n=`).
    case switchesLetGo = "switches.let-go"
    /// Hidden apps MenuBarAgent hasn't listed yet, so their icons still show (`n=`).
    case switchesUnlisted = "switches.unlisted"
    /// Reading or writing the list failed (`reason=`).
    case switchesFailed = "switches.failed"
    /// A recheck of the list is waiting (`trigger=`).
    case reconcileScheduled = "reconcile.scheduled"
    /// Nothing to recheck: paused, not ready or nothing hidden (`trigger=`).
    case reconcileSkipped = "reconcile.skipped"
    /// The list was checked again (`trigger=`).
    case reconcileDone = "reconcile.done"
    /// Switched-off items stayed in the menu bar: MenuBarAgent stopped applying changes.
    case menuBarStalled = "menubar.stalled"
    /// Items switched back on didn't come back: MenuBarAgent stopped applying changes (`n=`).
    case menuBarNotShown = "menubar.not-shown"
    /// The user restarted the menu bar from the panel (`ok=`).
    case menuBarRestart = "menubar.restart"
    /// A click opened, or failed to open, an icon folded behind the overflow arrow
    /// (`route=slot|expand|none ok=`).
    case openFolded = "open.folded"

    /// `[event=reconcile.done trigger=woke]`: the marker and its details.
    package func tag(_ details: String = "") -> String {
        details.isEmpty ? "[event=\(rawValue)]" : "[event=\(rawValue) \(details)]"
    }
}
