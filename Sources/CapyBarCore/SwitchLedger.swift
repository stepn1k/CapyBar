import Foundation

/// What CapyBar last did to one entry of the list.
public enum SwitchState: String, Sendable, CaseIterable {
    /// Recorded before writing the entry off; the write may not have landed.
    case turningOff
    /// CapyBar switched the entry off and the read-back confirmed it.
    case off
    /// Recorded before writing the entry back on; the write may not have landed.
    case turningOn
    /// CapyBar switched the entry off, and MenuBarAgent no longer lists it (dormant). If it
    /// lists it again off, the record is CapyBar's as before; if it lists it again on (a
    /// re-created entry is allowed by default), that is not the user's choice, so the app is
    /// switched off again when still hidden in CapyBar.
    case gone
    /// CapyBar switched the entry back on and the read-back confirmed it, but MenuBarAgent
    /// hasn't been seen to apply it yet. MenuBarAgent can stop applying the list and later
    /// write its stale "off" back, so until the item is seen drawn (or MenuBarAgent is
    /// proven to apply changes, or restarts) an "off" here is MenuBarAgent's, not the
    /// user's: the entry is switched on again.
    case released
}

/// CapyBar's durable record of the entries it switched off, keyed by entry key (the bundle
/// ID the entry is keyed by). Saved in CapyBar's own preferences before every write to the
/// list (write-ahead) and finalized after reading the list back, so a crash at any point
/// leaves a record that tells the next launch what is CapyBar's to switch back on.
///
/// An entry is recorded only when CapyBar found it on and switched it off, so its previous
/// value is always "on" and the state is all that is kept. An entry the user (or another
/// app) switched off is never recorded and never switched on by CapyBar.
public struct SwitchLedger: Equatable, Sendable {
    public var states: [String: SwitchState]

    public init(_ states: [String: SwitchState] = [:]) {
        self.states = states
    }

    public var isEmpty: Bool { states.isEmpty }
    public var keys: Set<String> { Set(states.keys) }
}

/// What one reconcile does, worked out from the list, the ledger and what CapyBar wants.
/// Pure: `MenuBarSwitches` does the reading and writing.
///
/// | ledger \ list | on | off | no entry |
/// |---|---|---|---|
/// | `turningOff` | the write never landed: forget (switched off again if wanted) | landed: as `off` | `gone` |
/// | `off` | the user switched it on: let go (unless `userCanSwitch` is false: MenuBarAgent re-created it, as `gone`) | ours: kept if wanted, else switched on | `gone` |
/// | `turningOn` | landed: `released` | didn't land: as `off` | `gone` |
/// | `gone` | listed again, on: forget (switched off again if wanted) | as `off` | `gone` |
/// | `released` | kept until the caller confirms it drawn (switched off again if wanted) | MenuBarAgent wrote its stale value back: as `off` | forget |
///
/// A `gone` record stays: MenuBarAgent lists removed entries again, and one that comes
/// back off and is no longer wanted is switched on. A key listed twice with different
/// values is CapyBar's while one of them is off: restoring switches both on.
public struct SwitchPlan: Equatable, Sendable {
    /// Entry keys to switch off now (including `relock`).
    public var turnOff: Set<String> = []
    /// Entry keys to switch on now: CapyBar's own records no longer wanted, plus `forceOn`
    /// and `lend`.
    public var turnOn: Set<String> = []
    /// Ledger keys to drop without a write.
    public var forget: Set<String> = []
    /// Ledger keys the user switched back on (System Settings): no longer CapyBar's.
    public var letGo: Set<String> = []
    /// `off` keys that read on while the user can't have switched them (`userCanSwitch`
    /// false): MenuBarAgent re-created the entry, allowed by default. Handled as `gone`
    /// records listed again: switched off again if still wanted, else forgotten.
    public var relisted: Set<String> = []
    /// `released` keys that read off again: MenuBarAgent wrote its stale value back. They
    /// are CapyBar's again, so they go back on unless wanted off.
    public var stale: Set<String> = []
    /// Wanted bundle IDs that MenuBarAgent hasn't listed yet: no entry is keyed by them or
    /// lists them among its item locations.
    public var unlisted: Set<String> = []
    /// Wanted bundle IDs that are listed, but only under entries CapyBar never switches
    /// (protected, invalid or ambiguous keys).
    public var unswitchable: Set<String> = []
    /// Keys left on because the ledger is full (it is never truncated).
    public var overflow: Set<String> = []
    /// The keys that switch the wanted apps' items (switched off now or already off),
    /// without those left on: what CapyBar's hidden set must cover.
    public var coveredKeys: Set<String> = []
    /// Keys switched on for `lend` that weren't CapyBar's: the user's own switches, to be
    /// switched back off through `relock` when the reveal ends.
    public var lent: Set<String> = []
    /// Keys of `relock` switched back off now, never recorded.
    public var relock: Set<String> = []
    /// Keys of `relock` that `lend` still holds on: still lent.
    public var stillLent: Set<String> = []
    /// The ledger to save before writing the list.
    public var pending = SwitchLedger()

    public init() {}

    /// - Parameters:
    ///   - wantedOff: bundle IDs CapyBar wants hidden now (`Allowlist.switchedOff`).
    ///   - forceOn: bundle IDs the user just showed in CapyBar: their entries are switched
    ///     on even when CapyBar didn't switch them off (an explicit action in CapyBar), but
    ///     never recorded in the ledger.
    ///   - lend: bundle IDs revealed for a click: switched on like `forceOn`, and an entry
    ///     the user had switched off is reported in `lent`, so it goes back off afterwards.
    ///   - relock: entry keys lent earlier: switched back off unless `forceOn` or `lend`
    ///     still holds them on, and never recorded (they are the user's own switches).
    ///   - listedKeys: every bundle key in the list, including entries CapyBar can't read
    ///     (their records stay `off`, not `gone`); by default the keys of `entries`.
    ///   - maxEntries: the ledger never grows past this; extra keys stay on.
    ///   - userCanSwitch: whether an "on" CapyBar didn't write can be the user's (System
    ///     Settings in front, or CapyBar just started). When false, an `off` record that
    ///     reads on is MenuBarAgent re-creating the entry, not the user's choice.
    public static func make(
        entries: [TrackedApplications.Entry],
        listedKeys: Set<String>? = nil,
        ledger: SwitchLedger,
        wantedOff: Set<String>,
        forceOn: Set<String> = [],
        lend: Set<String> = [],
        relock: Set<String> = [],
        ownBundleID own: String,
        maxEntries: Int = Preferences.maxEntries,
        userCanSwitch: Bool = true
    ) -> SwitchPlan {
        var plan = SwitchPlan()
        let state = { (key: String) in TrackedApplications.state(of: key, in: entries) }
        let listed = listedKeys ?? Set(entries.map(\.bundleID))
        // Some entry with the key is off (also when duplicates disagree).
        let hasOff = { (key: String) in entries.contains { $0.bundleID == key && !$0.isAllowed } }

        var ours: Set<String> = []  // CapyBar's and off in the list (or dormant)
        var released: Set<String> = []  // switched back on, not yet seen drawn
        for (key, recorded) in ledger.states {
            switch (recorded, state(key)) {
            case (.turningOff, true), (.gone, true):
                plan.forget.insert(key)
            case (.turningOn, true), (.released, true):
                released.insert(key)
            case (.off, true) where userCanSwitch:
                plan.letGo.insert(key)
            case (.off, true):
                plan.relisted.insert(key)
                plan.forget.insert(key)
            case (.released, nil):
                plan.forget.insert(key)
            case (.released, false):
                plan.stale.insert(key)
                ours.insert(key)
            case (_, false), (_, nil):
                ours.insert(key)
            }
        }

        let desired = wantedKeys(wantedOff, entries: entries, own: own, plan: &plan).subtracting(plan.letGo)
        let relocking = relock.subtracting(ledger.keys)
        let allowed = { (key: String) in state(key) == true }

        // A record whose entry is gone stays until it comes back.
        plan.turnOn = ours.subtracting(desired).filter(hasOff)
        // A helper shared by several apps cannot authorize changing any of the user's
        // switches. Our own records are already covered by turnOn above.
        func explicitKeys(_ ids: Set<String>) -> Set<String> {
            Set(
                ids.compactMap { id in
                    let keys = TrackedApplications.switching(id, in: entries, ownBundleID: own)
                    return keys.count == 1 ? keys.first : nil
                }
            ).subtracting(desired)
        }
        let forced = explicitKeys(forceOn)
        let lending = explicitKeys(lend)
        plan.turnOn.formUnion(forced.union(lending).filter { state($0) == false })
        plan.lent = lending.subtracting(forced).subtracting(ledger.keys).filter { state($0) == false }
        // A lent key the user showed in CapyBar meanwhile stays on and is theirs again.
        let lentNow = relocking.subtracting(forced).filter(allowed)
        plan.stillLent = lentNow.intersection(lending)
        plan.relock = lentNow.subtracting(lending)

        // Write-ahead ledger: CapyBar's off records, then what this plan switches.
        var pending = SwitchLedger()
        for key in ours.subtracting(plan.turnOn) { pending.states[key] = listed.contains(key) ? .off : .gone }
        for key in plan.turnOn where ledger.states[key] != nil { pending.states[key] = .turningOn }
        // Released records stay in the ledger, kept or switched off again: they take room too.
        let room = max(0, maxEntries - pending.states.count - released.count)
        let fresh = desired.filter(allowed).subtracting(plan.relock).subtracting(released)
            .filter { pending.states[$0] == nil }.sorted()
        plan.overflow = Set(fresh.dropFirst(room))
        plan.turnOff = desired.filter(allowed).subtracting(plan.overflow).union(plan.relock)
        for key in plan.turnOff.subtracting(plan.relock) { pending.states[key] = .turningOff }
        // Still on and not wanted: keep watching for MenuBarAgent's stale "off".
        for key in released.subtracting(plan.turnOff) { pending.states[key] = .released }
        plan.forget.subtract(plan.turnOff)
        plan.coveredKeys = desired.subtracting(plan.overflow)
        plan.pending = pending
        return plan
    }

    /// The keys that switch the wanted apps. An app goes by the entry keyed by it; a helper
    /// without one goes by the entries listing it, unless one of those is already wanted for
    /// another app (it shares that switch, so no other app's entry is switched off for it).
    private static func wantedKeys(
        _ wantedOff: Set<String>, entries: [TrackedApplications.Entry], own: String, plan: inout SwitchPlan
    ) -> Set<String> {
        let keyed = Set(entries.map(\.bundleID))
        var desired: Set<String> = []
        var helpers: [String] = []
        for id in wantedOff.sorted() {
            guard keyed.contains(id) else {
                helpers.append(id)
                continue
            }
            let keys = TrackedApplications.switching(id, in: entries, ownBundleID: own)
            if keys.isEmpty { plan.unswitchable.insert(id) }
            desired.formUnion(keys)
        }
        for id in helpers {
            let keys = TrackedApplications.switching(id, in: entries, ownBundleID: own)
            if keys.isEmpty {
                let isListed = entries.contains { $0.itemBundleIDs.contains(id) }
                if isListed { plan.unswitchable.insert(id) } else { plan.unlisted.insert(id) }
            } else if keys.isDisjoint(with: desired) {
                desired.formUnion(keys)
            }
        }
        return desired
    }

    /// Whether the plan writes the list.
    public var writes: Bool { !turnOff.isEmpty || !turnOn.isEmpty }
}
