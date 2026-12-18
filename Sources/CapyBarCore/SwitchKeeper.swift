import Foundation
import os

private let logger = Log.logger("reconcile")

/// Decides when to check the "Allow in the Menu Bar" list again.
///
/// The switches live in a file and survive MenuBarAgent restarts, sleep and restarts, so
/// nothing has to be resent. What changes underneath is the list: MenuBarAgent adds an
/// entry once a new app's item appears, lists entries again as it starts, and the user can
/// flip a switch in System Settings. Each event schedules one-shot rechecks; the caller's
/// `reconcile` reads the list and writes only what differs. No repeating timer.
@MainActor
public final class SwitchKeeper {

    public enum Trigger: String, Sendable, CaseIterable {
        /// CapyBar started (run at once with `reconcileNow`).
        case launch
        /// The list file changed: another writer, System Settings or MenuBarAgent.
        case listChanged
        /// A hidden app started and MenuBarAgent has no entry for it yet.
        case appLaunched
        /// MenuBarAgent has a new pid and lists its entries again.
        case agentRestarted
        case woke
        /// This user's session became active again (fast user switching, screen unlock).
        case sessionActivated
    }

    public struct Policy: Sendable {
        /// One-shot rechecks after each trigger, counted from the trigger.
        public var delays: [Trigger: [Duration]]

        public init(delays: [Trigger: [Duration]]) {
            self.delays = delays
        }

        public static let standard = Policy(delays: [
            .listChanged: [.milliseconds(300)],
            .appLaunched: [.seconds(1), .seconds(3), .seconds(10)],
            .agentRestarted: [.seconds(1), .seconds(3)],
            .woke: [.seconds(2)],
            .sessionActivated: [.seconds(1)],
        ])
    }

    /// Checks the list. `isLast` is true on a trigger's last recheck: an app still unlisted
    /// then is reported to the user.
    public typealias Reconcile = @MainActor (_ trigger: Trigger, _ isLast: Bool) -> Void

    private let policy: Policy
    private let scheduler: any OneShotScheduler
    /// False while paused, not ready, or with nothing hidden: then nothing is rechecked.
    private let isWanted: @MainActor () -> Bool
    /// Whether a hidden, running app is still waiting for an entry; `appLaunched` rechecks
    /// stop once none is.
    private let hasUnlisted: @MainActor () -> Bool
    private let reconcile: Reconcile
    /// Rechecks still waiting, per trigger, by their index in the policy's delays.
    private var waiting: [Trigger: [Int: ScheduledAction]] = [:]

    public convenience init(
        isWanted: @escaping @MainActor () -> Bool,
        hasUnlisted: @escaping @MainActor () -> Bool,
        reconcile: @escaping Reconcile
    ) {
        self.init(
            policy: .standard, scheduler: TaskScheduler(), isWanted: isWanted, hasUnlisted: hasUnlisted,
            reconcile: reconcile)
    }

    package init(
        policy: Policy,
        scheduler: any OneShotScheduler,
        isWanted: @escaping @MainActor () -> Bool,
        hasUnlisted: @escaping @MainActor () -> Bool,
        reconcile: @escaping Reconcile
    ) {
        self.policy = policy
        self.scheduler = scheduler
        self.isWanted = isWanted
        self.hasUnlisted = hasUnlisted
        self.reconcile = reconcile
    }

    /// Schedules the trigger's rechecks, replacing those still waiting for the same
    /// trigger. Other triggers' rechecks stay.
    public func trigger(_ trigger: Trigger) {
        cancel(trigger)
        guard isWanted() else { return skipped(trigger) }
        let delays = policy.delays[trigger] ?? []
        guard !delays.isEmpty else { return reconcileNow(trigger) }
        logger.info(
            "\(trigger.rawValue, privacy: .public): recheck scheduled \(LogEvent.reconcileScheduled.tag("trigger=\(trigger.rawValue)"), privacy: .public)"
        )
        var actions: [Int: ScheduledAction] = [:]
        for (index, delay) in delays.enumerated() {
            actions[index] = scheduler.schedule(after: delay) { [weak self] in
                self?.fire(trigger, index: index, isLast: index == delays.count - 1)
            }
        }
        waiting[trigger] = actions
    }

    /// Checks the list now (launch, panel opening), whether or not hiding is wanted: the
    /// caller's reconcile then switches back on what is no longer wanted.
    public func reconcileNow(_ trigger: Trigger) {
        run(trigger, isLast: true)
    }

    /// Drops every waiting recheck, for example when hiding is paused or CapyBar quits.
    public func cancel() {
        for trigger in Array(waiting.keys) { cancel(trigger) }
    }

    package var waitingCount: Int { waiting.values.reduce(0) { $0 + $1.count } }

    private func cancel(_ trigger: Trigger) {
        waiting[trigger]?.values.forEach { $0.cancel() }
        waiting[trigger] = nil
    }

    private func fire(_ trigger: Trigger, index: Int, isLast: Bool) {
        waiting[trigger]?[index] = nil
        if waiting[trigger]?.isEmpty == true { waiting[trigger] = nil }
        guard isWanted() else {
            cancel(trigger)
            return skipped(trigger)
        }
        run(trigger, isLast: isLast)
        // Once every hidden app has an entry, later rechecks would find nothing new.
        if trigger == .appLaunched, !isLast, !hasUnlisted() { cancel(trigger) }
    }

    private func run(_ trigger: Trigger, isLast: Bool) {
        reconcile(trigger, isLast)
        logger.info(
            "\(trigger.rawValue, privacy: .public): checked \(LogEvent.reconcileDone.tag("trigger=\(trigger.rawValue)"), privacy: .public)"
        )
    }

    private func skipped(_ trigger: Trigger) {
        logger.info(
            "\(trigger.rawValue, privacy: .public): nothing to check \(LogEvent.reconcileSkipped.tag("trigger=\(trigger.rawValue)"), privacy: .public)"
        )
    }
}
