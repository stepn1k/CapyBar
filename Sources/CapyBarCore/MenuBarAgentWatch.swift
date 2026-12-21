import AppKit

/// A restarted MenuBarAgent lists its entries again as it starts, so a new MenuBarAgent
/// pid means "check the list again".
package struct MenuBarAgentWatch: Sendable {

    package static let bundleID = "com.apple.MenuBarAgent"
    /// MenuBarAgent applies a list change within about a second; this covers a slow one.
    package static let applyTimeout: TimeInterval = 2.5

    private var lastPID: pid_t?

    package init(currentPID: pid_t?) {
        lastPID = currentPID
    }

    /// True for a MenuBarAgent pid not seen before. Nil (no agent right now) is ignored.
    package mutating func observe(_ pid: pid_t?) -> Bool {
        guard let pid, pid != lastPID else { return false }
        lastPID = pid
        return true
    }

    package static func currentPID() -> pid_t? {
        // A restarted agent's old entry can linger in the list for seconds, terminated.
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { !$0.isTerminated }?.processIdentifier
    }

    /// Quits MenuBarAgent so launchd starts a fresh one. Only from a user's click: the whole
    /// menu bar blinks. The pid is asked again right before the signal, so a pid reused
    /// meanwhile is never signalled. Returns the pid that was signalled, nil if none was.
    package static func restart(
        currentPID: () -> pid_t? = MenuBarAgentWatch.currentPID,
        terminate: (pid_t) -> Bool = { kill($0, SIGTERM) == 0 }
    ) -> pid_t? {
        guard let pid = currentPID(), pid > 0, currentPID() == pid, terminate(pid) else { return nil }
        return pid
    }
}
