import Foundation
import os

private let logger = Log.logger("switches")

/// Hides icons with macOS's own "Allow in the Menu Bar" switches: reads the list, works out
/// a `SwitchPlan` against CapyBar's `SwitchLedger`, records the plan before writing
/// (write-ahead), writes the list once, reads it back and finalizes the record.
///
/// Fail open: an orderly quit, an Option-held launch and Uninstall call `restoreAll`; after
/// a crash the next launch's `apply` reconciles from the record. A list in a format CapyBar
/// doesn't know turns hiding off: one that doesn't decode is never written, and one with an
/// entry CapyBar doesn't understand is written only to switch CapyBar's records back on.
@MainActor
public final class MenuBarSwitches {
    public enum Status: Equatable, Sendable {
        case ready
        /// The file is protected and hasn't been picked (`ListAccess.needsGrant`).
        case needsAccess
        /// MenuBarAgent hasn't written the list yet (no file, or no `trackedApplications`).
        case noList
        /// The list isn't in a format CapyBar knows: hiding is off. CapyBar still switches
        /// back on what it switched off where the entries allow it (see `ledger`).
        case unsupported(String)
    }

    public struct Outcome: Equatable, Sendable {
        /// Entry keys this call switched off (confirmed by the read-back).
        public var switchedOff: Set<String> = []
        /// Entry keys this call switched on (confirmed by the read-back).
        public var switchedOn: Set<String> = []
        /// Keys of `switchedOn` that were CapyBar's records: now `released` until the caller
        /// sees their items drawn (`confirmShown`).
        public var released: Set<String> = []
        /// Ledger keys the user switched back on in System Settings.
        public var letGoKeys: Set<String> = []
        /// Bundle IDs to take out of CapyBar's hidden set because of `letGoKeys`: the hidden
        /// apps those entries switch, and everything that shares them.
        public var letGo: Set<String> = []
        /// Wanted bundle IDs MenuBarAgent hasn't listed yet.
        public var unlisted: Set<String> = []
        /// Wanted bundle IDs listed only under entries CapyBar never switches.
        public var unswitchable: Set<String> = []
        /// Bundle IDs whose items the wanted switches turn off: the hidden apps, plus
        /// everything sharing their switches, which CapyBar's hidden set must include.
        public var covered: Set<String> = []
        /// Entry keys the user had switched off that `lend` switched on (confirmed): to pass
        /// as `relock` once the reveal ends.
        public var lent: Set<String> = []
        /// Keys of `relock` still on after this call: to pass again next time.
        public var stillLent: Set<String> = []
        /// Keys left on because the ledger is full.
        public var overflow: Set<String> = []
        /// The change isn't confirmed: the list couldn't be read, the record couldn't be saved,
        /// or the write or its read-back failed. The ledger still tells the truth.
        public var failed = false

        public init() {}
    }

    private let store: any AllowListStore
    private let prefs: Preferences
    private let ownBundleID: String

    public private(set) var status: Status = .noList

    /// The app passes `ControlCenterListStore()`; tests pass a fake. There is no default on
    /// purpose, so nothing reaches the real list by accident.
    public init(store: any AllowListStore, prefs: Preferences, ownBundleID: String) {
        self.store = store
        self.prefs = prefs
        self.ownBundleID = ownBundleID
    }

    public var ledger: SwitchLedger { prefs.switchLedger }

    /// Ledger keys CapyBar switched off and confirmed, for a stall check over all of them.
    public var switchedOffKeys: Set<String> { Set(ledger.states.filter { $0.value == .off }.keys) }

    @discardableResult
    public func refreshStatus() -> Status {
        _ = load()
        return status
    }

    // MARK: - Reconcile

    /// Reconciles the list with what CapyBar wants, with at most one write.
    /// - Parameters:
    ///   - wanted: bundle IDs to have switched off now (`Allowlist.switchedOff`); empty
    ///     switches back on everything CapyBar switched off.
    ///   - hidden: CapyBar's persistent hidden set, to map entries the user switched back on
    ///     to the apps to show, even while nothing is wanted (paused, Option launch).
    ///   - forceOn: bundle IDs the user just showed in CapyBar (switched on even if CapyBar
    ///     didn't switch them off; never recorded).
    ///   - lend: bundle IDs revealed for a click: switched on like `forceOn`; the user's own
    ///     switches among them come back in `Outcome.lent`.
    ///   - relock: keys lent earlier, switched back off (never recorded) unless held on.
    ///   - userCanSwitch: false while the user can't be flipping switches (System Settings
    ///     not in front): an entry CapyBar switched off that reads on was re-created by
    ///     MenuBarAgent, so it is switched off again rather than let go.
    @discardableResult
    public func apply(
        hide wanted: Set<String>, intent hidden: Set<String>, forceOn: Set<String> = [], lend: Set<String> = [],
        relock: Set<String> = [], userCanSwitch: Bool = true
    ) -> Outcome {
        var failure = Outcome()
        failure.failed = true
        failure.stillLent = relock
        guard var list = load(restoring: true) else { return failure }
        let before = prefs.switchLedger

        // Always plan against the original record. A pending turn-off from this call
        // cannot tell us who switched an entry off between the two reads.
        func prepare(_ list: TrackedApplications.List) -> (SwitchPlan, Outcome) {
            let entries = list.entries
            let restoreOnly = list.issue != nil
            let plan = SwitchPlan.make(
                entries: entries, listedKeys: list.keyedBundleIDs, ledger: before,
                wantedOff: restoreOnly ? [] : wanted, forceOn: restoreOnly ? [] : forceOn,
                lend: restoreOnly ? [] : lend, relock: restoreOnly ? [] : relock, ownBundleID: ownBundleID,
                userCanSwitch: userCanSwitch)
            var outcome = Outcome()
            outcome.failed = restoreOnly && !(wanted.isEmpty && forceOn.isEmpty && lend.isEmpty && relock.isEmpty)
            outcome.unlisted = plan.unlisted
            outcome.unswitchable = plan.unswitchable
            outcome.overflow = plan.overflow
            outcome.covered = TrackedApplications.itemBundleIDs(ofKeys: plan.coveredKeys, in: entries)
            outcome.stillLent = restoreOnly ? relock : plan.stillLent.union(plan.relock)
            outcome.letGoKeys = plan.letGo
            // A helper shared with a second hidden app stays in the panel. Showing the
            // first app in System Settings must never release the second one's switch.
            if !plan.letGo.isEmpty {
                let shared = TrackedApplications.itemBundleIDs(ofKeys: plan.letGo, in: entries)
                outcome.letGo = plan.letGo.union(shared.intersection(hidden).subtracting(outcome.covered))
            }
            return (plan, outcome)
        }

        // Retry one conflicting snapshot. Continuous changes wait for the next event.
        var retried = false
        while true {
            let (plan, outcome) = prepare(list)
            if let issue = list.issue {
                fail("unsupported list, restoring only: \(issue.description)", marker: "format")
            }
            guard plan.pending != before || plan.writes || !outcome.letGo.isEmpty else {
                log(plan)
                return outcome
            }

            // Roll back only before calling store.write. After that even a failed write
            // may have landed, and the next reconcile needs the pending record.
            let hiddenBefore = outcome.letGo.isEmpty ? nil : prefs.hidden
            @discardableResult
            func rollback(flush: Bool = true) -> Bool {
                prefs.switchLedger = before
                if let hiddenBefore { prefs.hidden = hiddenBefore }
                return !flush || prefs.synchronize()
            }
            prefs.switchLedger = plan.pending
            if let hiddenBefore { prefs.hidden = hiddenBefore.subtracting(outcome.letGo) }
            let flushed = prefs.synchronize()
            guard flushed, prefs.switchLedger == plan.pending else {
                rollback(flush: flushed)
                fail("couldn't save the record of switches", marker: "ledger")
                return failure
            }
            guard plan.writes else {
                log(plan)
                return outcome
            }

            guard let fresh = load(restoring: true) else {
                rollback()
                fail("couldn't read the list right before writing", marker: "read")
                return failure
            }
            // Unrelated edits survive in the fresh copy. A change to the format, switch
            // ownership or helper mapping must be reflected in the durable record first.
            guard fresh.issue == list.issue, prepare(fresh) == (plan, outcome) else {
                guard rollback(), !retried else {
                    fail("the list changed during reconciliation", marker: "conflict")
                    return failure
                }
                retried = true
                list = fresh
                continue
            }
            let off = TrackedApplications.setting(false, keys: plan.turnOff, in: fresh)
            let on = TrackedApplications.setting(true, keys: plan.turnOn, in: off.list)
            guard off.changed == plan.turnOff, on.changed == plan.turnOn,
                let data = TrackedApplications.encode(on.list)
            else {
                rollback()
                fail("couldn't prepare the list changes", marker: "write")
                return failure
            }
            log(plan)
            return write(data, plan: plan, outcome: outcome)
        }
    }

    private func write(_ data: Data, plan: SwitchPlan, outcome: Outcome) -> Outcome {
        var outcome = outcome
        // Until the read-back says otherwise, a lend may have landed.
        outcome.lent = plan.lent
        if !store.write(data) {
            outcome.failed = true
            fail("couldn't write the list", marker: "write")
        }

        // Read back and finalize the touched records. Without a readable list they keep
        // their pending state, which the next reconcile resolves.
        guard let after = load(restoring: true) else {
            outcome.failed = true
            fail("couldn't read the list back", marker: "read-back")
            return outcome
        }
        if after.issue != nil, !plan.turnOff.isEmpty { outcome.failed = true }
        let now = after.entries
        var ledger = plan.pending
        for key in plan.turnOff.union(plan.turnOn) {
            let state = TrackedApplications.state(of: key, in: now)
            if state == false {
                if plan.turnOff.contains(key) { outcome.switchedOff.insert(key) }
                if ledger.states[key] != nil { ledger.states[key] = .off }
            } else if state == true {
                if plan.turnOn.contains(key) { outcome.switchedOn.insert(key) }
                // CapyBar's own record: watched until MenuBarAgent is seen to apply it.
                if ledger.states[key] == .turningOn {
                    ledger.states[key] = .released
                    outcome.released.insert(key)
                } else {
                    ledger.states[key] = nil
                }
            }
        }
        if ledger != plan.pending {
            prefs.switchLedger = ledger
            _ = prefs.synchronize()
        }
        outcome.lent = plan.lent.intersection(outcome.switchedOn)
        outcome.stillLent.subtract(outcome.switchedOff)
        if outcome.switchedOff != plan.turnOff || outcome.switchedOn != plan.turnOn { outcome.failed = true }
        logger.info(
            "switched off \(outcome.switchedOff.count, privacy: .public), on \(outcome.switchedOn.count, privacy: .public) \(LogEvent.switchesApplied.tag("off=\(outcome.switchedOff.count) on=\(outcome.switchedOn.count)"), privacy: .public)"
        )
        return outcome
    }

    public typealias Restored = (complete: Bool, letGo: Set<String>)

    /// Switches back on every entry CapyBar switched off: at Quit, Uninstall, an Option-held
    /// launch, a pause. True when nothing visible is left switched off by CapyBar (records of
    /// entries MenuBarAgent no longer lists may stay; there is nothing to show for them).
    /// False without access: the record is kept and the next launch with access finishes it.
    /// `letGo` are apps the user switched back on in System Settings meanwhile: the caller
    /// takes them out of its hidden set, or the next launch would hide them again.
    @discardableResult
    public func restoreAll(
        intent hidden: Set<String> = [], relock: Set<String> = [], userCanSwitch: Bool = true
    ) -> Restored {
        let outcome = apply(hide: [], intent: hidden, relock: relock, userCanSwitch: userCanSwitch)
        let complete = isRestored
        logger.info(
            "restore \(complete ? "complete" : "incomplete", privacy: .public) \(LogEvent.switchesRestored.tag("n=\(outcome.switchedOn.count) complete=\(complete)"), privacy: .public)"
        )
        return (complete, outcome.letGo)
    }

    /// Whether no record names an entry the list still has off (dormant and released
    /// records don't count). Without a readable list that is known only when no such
    /// record is left.
    private var isRestored: Bool {
        let held = Set(prefs.switchLedger.states.filter { $0.value != .released }.keys)
        guard !held.isEmpty else { return true }
        guard let list = load(restoring: true) else { return false }
        return held.isDisjoint(with: list.keyedBundleIDs)
    }

    /// Records of switches CapyBar turned off that the list may still have off: not
    /// counting those whose entry is gone or that CapyBar switched back on.
    public var hasSwitchesOff: Bool { ledger.states.values.contains { $0 != .gone && $0 != .released } }

    // MARK: - Switched back on

    /// Entries CapyBar switched back on that MenuBarAgent hasn't been seen to apply yet.
    public var releasedKeys: Set<String> { Set(ledger.states.filter { $0.value == .released }.keys) }

    /// The items of these released entries were seen drawn, or MenuBarAgent was seen to
    /// apply a later change or restarted: it applied them, so their records end. Keys in
    /// any other state are left alone.
    public func confirmShown(_ keys: Set<String>) {
        var ledger = prefs.switchLedger
        let done = keys.filter { ledger.states[$0] == .released }
        guard !done.isEmpty else { return }
        for key in done { ledger.states[key] = nil }
        prefs.switchLedger = ledger
        _ = prefs.synchronize()
        logger.info(
            "switched back on and applied: \(done.count, privacy: .public) \(LogEvent.switchesShown.tag("n=\(done.count)"), privacy: .public)"
        )
    }

    // MARK: - Questions about the list

    /// Other apps whose items go with `bundleID`'s: one entry switches them all.
    public func sharing(_ bundleID: String) -> Set<String> {
        guard let list = load() else { return [] }
        return TrackedApplications.sharing(bundleID, in: list.entries, ownBundleID: ownBundleID)
    }

    /// The row each of `bundleIDs` goes under in the app list (`TrackedApplications.row`),
    /// from one read of the list; without the list every app is its own row.
    public func rows(of bundleIDs: Set<String>) -> [String: String] {
        guard let list = load() else { return Dictionary(uniqueKeysWithValues: bundleIDs.map { ($0, $0) }) }
        let entries = list.entries
        return Dictionary(
            uniqueKeysWithValues: bundleIDs.map {
                ($0, TrackedApplications.row(of: $0, in: entries, ownBundleID: ownBundleID))
            })
    }

    /// Bundle IDs whose items the entries with `keys` switch (the keys plus their helpers).
    public func itemBundleIDs(ofKeys keys: Set<String>) -> Set<String> {
        guard let list = load() else { return keys }
        return TrackedApplications.itemBundleIDs(ofKeys: keys, in: list.entries)
    }

    /// Whether the entries switching `bundleID` are on: nil when none can be switched.
    public func isAllowed(_ bundleID: String) -> Bool? {
        guard let list = load() else { return nil }
        let entries = list.entries
        let keys = TrackedApplications.switching(bundleID, in: entries, ownBundleID: ownBundleID)
        guard !keys.isEmpty else { return nil }
        return keys.contains { TrackedApplications.state(of: $0, in: entries) == true }
    }

    // MARK: - Private

    /// Reads and decodes the list, updating `status`. Nil when it can't be used now. A list
    /// with an entry CapyBar doesn't understand is `.unsupported`; it is returned only when
    /// `restoring`, for switching CapyBar's own records back on.
    private func load(restoring: Bool = false) -> TrackedApplications.List? {
        switch store.access {
        case .needsGrant:
            status = .needsAccess
            return nil
        case .noFile:
            status = .noList
            return nil
        case .granted:
            break
        }
        switch store.read() {
        case .absent:
            status = .noList
            return nil
        case .syncFailed:
            fail("couldn't synchronize the list", marker: "sync")
            return nil
        case .value(let value):
            switch TrackedApplications.decode(value) {
            case .success(let list):
                if let issue = list.issue {
                    status = .unsupported(issue.description)
                    return restoring ? list : nil
                }
                status = .ready
                return list
            case .failure(let error):
                status = .unsupported(error.description)
                if restoring { fail("unsupported list: \(error.description)", marker: "format") }
                return nil
            }
        }
    }

    private func log(_ plan: SwitchPlan) {
        if !plan.relisted.isEmpty {
            logger.info(
                "MenuBarAgent listed again, allowed: \(plan.relisted.sorted(), privacy: .public) \(LogEvent.switchesRelisted.tag("n=\(plan.relisted.count)"), privacy: .public)"
            )
        }
        if !plan.stale.isEmpty {
            logger.error(
                "MenuBarAgent switched off again what CapyBar switched on: \(plan.stale.sorted(), privacy: .public) \(LogEvent.switchesStale.tag("n=\(plan.stale.count)"), privacy: .public)"
            )
        }
        if !plan.letGo.isEmpty {
            logger.info(
                "switched on in System Settings: \(plan.letGo.sorted(), privacy: .public) \(LogEvent.switchesLetGo.tag("n=\(plan.letGo.count)"), privacy: .public)"
            )
        }
        if !plan.unlisted.isEmpty {
            logger.info(
                "not listed yet: \(plan.unlisted.sorted(), privacy: .public) \(LogEvent.switchesUnlisted.tag("n=\(plan.unlisted.count)"), privacy: .public)"
            )
        }
        if !plan.unswitchable.isEmpty {
            logger.info(
                "listed only under entries CapyBar never switches: \(plan.unswitchable.sorted(), privacy: .public)")
        }
        if !plan.overflow.isEmpty {
            logger.error("record full, \(plan.overflow.count, privacy: .public) apps left visible")
        }
    }

    private func fail(_ message: String, marker: String) {
        logger.error(
            "\(message, privacy: .public) \(LogEvent.switchesFailed.tag("reason=\(marker)"), privacy: .public)")
    }
}
