import Foundation

/// Tells whether MenuBarAgent stopped applying the list. It happens rarely: the file has
/// the new value, the items stay until MenuBarAgent restarts.
///
/// A switched-off item has no slot left in MenuBarAgent's windows (a folded one does), so
/// about 1.5 s after a switch-off CapyBar asks MenuBarAgent through Accessibility which
/// processes still have one. CapyBar never restarts MenuBarAgent itself (the whole menu bar
/// blinks); it offers the user a button.
package enum MenuBarStall {
    package static let checkDelay: Duration = .milliseconds(1500)

    package enum Verdict: Equatable, Sendable {
        case fine
        /// Bundle IDs switched off that still have a slot in MenuBarAgent's bar.
        case stalled(Set<String>)
        /// Hidden, running and drawn, but MenuBarAgent has no entry to switch.
        case unlisted(Set<String>)
        /// MenuBarAgent didn't answer: no claim either way.
        case unknown
    }

    /// - Parameters:
    ///   - expectedGone: running processes of entries just switched off (not lent).
    ///   - unlistedRunning: running hidden apps without an entry.
    ///   - slots: `MenuBarScanner.agentSlotPIDs()`, nil when MenuBarAgent didn't answer.
    /// A stall wins over unlisted apps: restarting the menu bar is the answer to both.
    package static func evaluate(
        expectedGone: [pid_t: String], unlistedRunning: [pid_t: String], slots: Set<pid_t>?
    ) -> Verdict {
        guard !expectedGone.isEmpty || !unlistedRunning.isEmpty else { return .fine }
        guard let slots else { return .unknown }
        let stalled = Set(expectedGone.filter { slots.contains($0.key) }.values)
        if !stalled.isEmpty { return .stalled(stalled) }
        let unlisted = Set(unlistedRunning.filter { slots.contains($0.key) }.values)
        return unlisted.isEmpty ? .fine : .unlisted(unlisted)
    }

    /// What a check after switching entries back on found.
    package enum ShownVerdict: Equatable, Sendable {
        /// MenuBarAgent didn't answer, or nothing could be checked: no claim either way.
        case unknown
        /// Keys with a drawn item (`shown`), and keys none of whose items came back
        /// (`missing`). A key with nothing to check is in neither.
        case checked(shown: Set<String>, missing: Set<String>)
    }

    /// A slot proves a return even for a folded icon with no published AX item.
    /// Without a slot, only an app publishing an item is known to be missing one.
    package static func evaluateShown(
        expected: [String: Set<pid_t>], slots: Set<pid_t>?, publishes: (pid_t) -> Bool = { _ in true }
    ) -> ShownVerdict {
        guard let slots else { return .unknown }
        var shown: Set<String> = []
        var missing: Set<String> = []
        for (key, pids) in expected {
            if !pids.isDisjoint(with: slots) {
                shown.insert(key)
            } else if pids.contains(where: publishes) {
                missing.insert(key)
            }
        }
        guard !shown.isEmpty || !missing.isEmpty else { return .unknown }
        return .checked(shown: shown, missing: missing)
    }
}

/// One pending stall check at a time. A newer switch-off adds its keys to the waiting
/// check and starts its delay over; each run gets a generation, and a result that comes
/// back after a newer check was scheduled (or after `cancel`) is stale.
@MainActor
package final class StallCheckSchedule {
    /// Runs the check for these entry keys; the result is current only while
    /// `isCurrent(generation)`.
    package typealias Check = @MainActor (_ keys: Set<String>, _ generation: Int) -> Void

    private let scheduler: any OneShotScheduler
    private let delay: Duration
    private let check: Check
    private var waiting: ScheduledAction?
    private var keys: Set<String> = []
    package private(set) var generation = 0

    package convenience init(check: @escaping Check) {
        self.init(scheduler: TaskScheduler(), delay: MenuBarStall.checkDelay, check: check)
    }

    package init(scheduler: any OneShotScheduler, delay: Duration, check: @escaping Check) {
        self.scheduler = scheduler
        self.delay = delay
        self.check = check
    }

    package var isWaiting: Bool { waiting != nil }

    /// Checks `keys` (with any still waiting) after the delay.
    package func schedule(_ keys: Set<String>) {
        waiting?.cancel()
        self.keys.formUnion(keys)
        generation += 1
        let generation = generation
        waiting = scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.generation == generation else { return }
            let keys = self.keys
            self.keys = []
            waiting = nil
            check(keys, generation)
        }
    }

    package func cancel() {
        waiting?.cancel()
        waiting = nil
        keys = []
        generation += 1
    }

    package func isCurrent(_ generation: Int) -> Bool { generation == self.generation && waiting == nil }
}
