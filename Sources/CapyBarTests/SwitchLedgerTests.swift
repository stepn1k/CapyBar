import CapyBarCore

@MainActor
func switchPlanTests() {
    let own = "app.capybar.CapyBar"
    func entry(_ id: String, _ allowed: Bool, items: [String] = []) -> TrackedApplications.Entry {
        .init(bundleID: id, isAllowed: allowed, itemBundleIDs: items)
    }
    func plan(
        _ entries: [TrackedApplications.Entry], ledger: [String: SwitchState] = [:], wanted: Set<String>,
        forceOn: Set<String> = [], lend: Set<String> = [], relock: Set<String> = [], max: Int = 5_000,
        source: SwitchPlan.ChangeSource = .recovery
    ) -> SwitchPlan {
        SwitchPlan.make(
            entries: entries, ledger: SwitchLedger(ledger), wantedOff: wanted, forceOn: forceOn, lend: lend,
            relock: relock, ownBundleID: own, maxEntries: max, source: source)
    }

    section("SwitchPlan: switching off and on")
    do {
        let p = plan([entry("a", true), entry("b", true)], wanted: ["a"])
        check(p.turnOff == ["a"] && p.turnOn.isEmpty, "a wanted app that is on is switched off")
        check(p.pending == SwitchLedger(["a": .turningOff]), "recorded as turning off before the write")
        check(p.writes, "the plan writes")
        let none = plan([entry("a", false)], ledger: ["a": .off], wanted: ["a"])
        check(!none.writes && none.pending == SwitchLedger(["a": .off]), "already off and ours: nothing to write")
        let revealed = plan([entry("a", false)], ledger: ["a": .off], wanted: [])
        check(revealed.turnOn == ["a"], "no longer wanted (shown or revealed): switched back on")
        check(revealed.pending == SwitchLedger(["a": .turningOn]), "recorded as turning on before the write")
    }

    section("SwitchPlan: reconcile, ledger turningOff")
    do {
        let again = plan([entry("a", true)], ledger: ["a": .turningOff], wanted: ["a"])
        check(
            again.turnOff == ["a"] && again.pending.states["a"] == .turningOff,
            "write never landed, still wanted: switched off again")
        check(again.letGo.isEmpty, "and it is not mistaken for the user's choice")
        let dropped = plan([entry("a", true)], ledger: ["a": .turningOff], wanted: [])
        check(
            !dropped.writes && dropped.pending.isEmpty, "never landed, not wanted: forgotten"
        )
        let landed = plan([entry("a", false)], ledger: ["a": .turningOff], wanted: ["a"])
        check(landed.pending == SwitchLedger(["a": .off]) && !landed.writes, "landed: as off")
        let landedUnwanted = plan([entry("a", false)], ledger: ["a": .turningOff], wanted: [])
        check(landedUnwanted.turnOn == ["a"], "landed and no longer wanted: switched on")
        let gone = plan([], ledger: ["a": .turningOff], wanted: [])
        check(gone.pending == SwitchLedger(["a": .gone]), "entry gone: kept as a dormant record")
    }

    section("SwitchPlan: reconcile, ledger off")
    do {
        let user = plan([entry("a", true)], ledger: ["a": .off], wanted: ["a"])
        check(user.letGo == ["a"], "switched back on in System Settings: let go")
        check(user.turnOff.isEmpty && user.pending.isEmpty, "not switched off again, and forgotten")
        let kept = plan([entry("a", false)], ledger: ["a": .off], wanted: ["a"])
        check(kept.pending == SwitchLedger(["a": .off]) && !kept.writes, "ours and wanted: kept")
        let restore = plan([entry("a", false)], ledger: ["a": .off], wanted: [])
        check(restore.turnOn == ["a"], "ours and not wanted: switched on")
        let dormant = plan([], ledger: ["a": .off], wanted: ["a"])
        check(dormant.pending == SwitchLedger(["a": .gone]), "entry gone: record kept, as gone")
        check(dormant.unlisted == ["a"], "and the app counts as unlisted")
        let dormantUnwanted = plan([], ledger: ["a": .off], wanted: [])
        check(
            dormantUnwanted.pending == SwitchLedger(["a": .gone]) && !dormantUnwanted.writes, "gone, not wanted: kept")
    }

    section("SwitchPlan: reconcile, ledger gone")
    do {
        let recreated = plan([entry("a", true)], ledger: ["a": .gone], wanted: ["a"])
        check(recreated.letGo.isEmpty, "listed again, on: not taken as the user's choice")
        check(
            recreated.turnOff == ["a"] && recreated.pending == SwitchLedger(["a": .turningOff]),
            "still hidden in CapyBar: switched off again")
        let unwanted = plan([entry("a", true)], ledger: ["a": .gone], wanted: [])
        check(unwanted.pending.isEmpty && !unwanted.writes, "listed again, on, no longer wanted: forgotten")
        let backOff = plan([entry("a", false)], ledger: ["a": .gone], wanted: ["a"])
        check(backOff.pending == SwitchLedger(["a": .off]) && !backOff.writes, "listed again, off: ours, as off")
        let back = plan([entry("a", false)], ledger: ["a": .gone], wanted: [])
        check(back.turnOn == ["a"], "listed again, off, no longer wanted: switched on")
        let still = plan([], ledger: ["a": .gone], wanted: [])
        check(still.pending == SwitchLedger(["a": .gone]), "still gone: kept")
    }

    section("SwitchPlan: reconcile, ledger turningOn")
    do {
        let landed = plan([entry("a", true)], ledger: ["a": .turningOn], wanted: [])
        check(
            landed.pending == SwitchLedger(["a": .released]) && landed.letGo.isEmpty
                && !landed.writes,
            "landed: released, watched until seen drawn")
        let failed = plan([entry("a", false)], ledger: ["a": .turningOn], wanted: [])
        check(failed.turnOn == ["a"] && failed.pending == SwitchLedger(["a": .turningOn]), "didn't land: on again")
        let wantedAgain = plan([entry("a", false)], ledger: ["a": .turningOn], wanted: ["a"])
        check(wantedAgain.pending == SwitchLedger(["a": .off]) && !wantedAgain.writes, "didn't land, wanted: as off")
        let gone = plan([], ledger: ["a": .turningOn], wanted: [])
        check(gone.pending == SwitchLedger(["a": .gone]), "entry gone: dormant")
    }

    section("SwitchPlan: an entry MenuBarAgent re-created")
    do {
        let user = plan([entry("a", true)], ledger: ["a": .off], wanted: ["a"], source: .settings)
        check(
            user.letGo == ["a"] && user.relisted.isEmpty && !user.writes, "System Settings in front: the user's, let go"
        )
        let again = plan([entry("a", true)], ledger: ["a": .off], wanted: ["a"], source: .background)
        check(
            again.letGo.isEmpty && again.relisted == ["a"] && again.turnOff == ["a"]
                && again.pending == SwitchLedger(["a": .turningOff]),
            "nobody could have flipped it: MenuBarAgent's new entry, switched off again")
        let restoring = plan([entry("a", true)], ledger: ["a": .off], wanted: [], source: .background)
        check(
            restoring.letGo.isEmpty && restoring.pending.isEmpty && !restoring.writes,
            "not wanted (Quit): nothing to switch, and the app stays hidden in CapyBar")
    }

    section("SwitchPlan: reconcile, ledger released")
    do {
        let kept = plan([entry("a", true)], ledger: ["a": .released], wanted: [])
        check(
            kept.pending == SwitchLedger(["a": .released]) && !kept.writes && kept.letGo.isEmpty && kept.stale.isEmpty,
            "on: kept, watched until seen drawn")
        let stale = plan([entry("a", false)], ledger: ["a": .released], wanted: [])
        check(
            stale.stale == ["a"] && stale.turnOn == ["a"] && stale.pending == SwitchLedger(["a": .turningOn])
                && stale.letGo.isEmpty,
            "off again: MenuBarAgent's stale value, switched on again")
        let manual = plan([entry("a", false)], ledger: ["a": .released], wanted: [], source: .settings)
        check(!manual.writes && manual.pending.isEmpty, "a manual off ends the watch")
        let loan = plan([entry("a", false)], ledger: ["a": .released], wanted: [], lend: ["a"], source: .settings)
        check(loan.lent == ["a"] && loan.pending.isEmpty, "a reveal during a manual off borrows the user's switch")
        let staleWanted = plan([entry("a", false)], ledger: ["a": .released], wanted: ["a"])
        check(
            staleWanted.pending == SwitchLedger(["a": .off]) && !staleWanted.writes,
            "off again while wanted: ours, as off")
        let hideAgain = plan([entry("a", true)], ledger: ["a": .released], wanted: ["a"])
        check(
            hideAgain.turnOff == ["a"] && hideAgain.pending == SwitchLedger(["a": .turningOff]),
            "hidden again: switched off and recorded")
        let gone = plan([], ledger: ["a": .released], wanted: [])
        check(gone.pending.isEmpty, "entry gone: nothing left to show, forgotten")
        let full = plan(
            [entry("a", true), entry("b", true)], ledger: ["a": .released], wanted: ["a", "b"], max: 1)
        check(full.turnOff == ["a"] && full.overflow == ["b"], "a released record keeps its place in a full record")
    }

    section("SwitchPlan: what is not CapyBar's")
    do {
        let users = plan([entry("a", false)], wanted: ["a"])
        check(!users.writes && users.pending.isEmpty, "found off and not recorded: untouched and never recorded")
        let stays = plan([entry("a", false)], wanted: [])
        check(stays.turnOn.isEmpty, "the user's own switch is never turned on")
        let forced = plan([entry("a", false)], wanted: [], forceOn: ["a"])
        check(forced.turnOn == ["a"], "unless the user shows that app in CapyBar")
        check(forced.pending.isEmpty, "and even then it is not recorded as CapyBar's")
        let shared = plan(
            [entry("suite", false, items: ["helper"])], ledger: ["suite": .off], wanted: ["suite"], forceOn: ["helper"])
        check(shared.turnOn.isEmpty, "shown in CapyBar but its entry is still wanted off by another app: stays off")
        let unlisted = plan([entry("a", true)], wanted: ["new"])
        check(unlisted.unlisted == ["new"] && !unlisted.writes, "a wanted app without an entry: unlisted")
    }

    section("SwitchPlan: helpers, duplicates, protected entries")
    do {
        let helper = plan([entry("outer", true, items: ["helper"])], wanted: ["helper"])
        check(helper.turnOff == ["outer"], "a hidden helper switches the outer app's entry")
        let mixed = plan([entry("m", true), entry("m", false)], wanted: ["m"])
        check(
            mixed.unswitchable == ["m"] && mixed.unlisted.isEmpty && !mixed.writes,
            "duplicates that disagree: left alone, listed but not switchable")
        let mixedLedger = plan([entry("m", true), entry("m", false)], ledger: ["m": .off], wanted: [])
        check(
            mixedLedger.turnOn == ["m"] && mixedLedger.pending == SwitchLedger(["m": .turningOn]),
            "a record on one of them, no longer wanted: both switched on (fail open)")
        let mixedWanted = plan([entry("m", true), entry("m", false)], ledger: ["m": .off], wanted: ["m"])
        check(mixedWanted.turnOn == ["m"], "even while wanted: both on, so the next check switches both off together")
        check(mixedWanted.letGo.isEmpty, "without taking it as the user's choice")
        let twice = plan([entry("t", true), entry("t", true)], wanted: ["t"])
        check(twice.turnOff == ["t"], "identical duplicates: switched together")
        let apple = plan([entry("com.apple.Terminal", true, items: ["cli"])], wanted: ["cli", "com.apple.Terminal"])
        check(
            apple.unswitchable == ["cli", "com.apple.Terminal"] && apple.unlisted.isEmpty && !apple.writes,
            "Apple's entry is never switched; what it lists counts as unswitchable, not unlisted")
        let mine = plan([entry(own, true, items: ["guest"])], wanted: ["guest", own])
        check(mine.unswitchable == ["guest", own] && !mine.writes, "CapyBar's own entry is never switched")
        let forcedApple = plan([entry("com.apple.Terminal", false)], wanted: [], forceOn: ["com.apple.Terminal"])
        check(forcedApple.turnOn.isEmpty, "forceOn never touches a protected entry")
        let shared = [entry("a", true, items: ["h"]), entry("b", true, items: ["h"])]
        let viaApp = plan(shared, wanted: ["a", "h"])
        check(viaApp.turnOff == ["a"], "a helper already covered by a wanted app's switch: no other entry for it")
        let alone = plan(shared, wanted: ["h"])
        check(alone.turnOff == ["a", "b"], "a helper hidden alone: every entry listing it")
        check(alone.coveredKeys == ["a", "b"], "and those are what the hidden set must cover")
    }

    section("SwitchPlan: a reveal lends the user's own switch")
    do {
        let lend = plan([entry("u", false)], wanted: [], lend: ["u"])
        check(lend.turnOn == ["u"] && lend.lent == ["u"], "revealing an app the user switched off: on, and lent")
        check(lend.pending.isEmpty, "not recorded")
        let during = plan([entry("u", true)], wanted: [], lend: ["u"], relock: ["u"])
        check(during.stillLent == ["u"] && during.relock.isEmpty && !during.writes, "while revealed: still lent")
        let end = plan([entry("u", true)], wanted: ["u"], relock: ["u"])
        check(end.turnOff == ["u"] && end.relock == ["u"], "the reveal ends: switched back off")
        check(end.pending.isEmpty, "and still not recorded, so a restore never switches it on")
        let shown = plan([entry("u", true)], wanted: [], forceOn: ["u"], relock: ["u"])
        check(shown.relock.isEmpty && shown.stillLent.isEmpty, "shown in CapyBar meanwhile: on, and the user's")
        let ours = plan([entry("o", false)], ledger: ["o": .off], wanted: [], lend: ["o"])
        check(ours.turnOn == ["o"] && ours.lent.isEmpty, "revealing CapyBar's own switch: not lent")
        let offAlready = plan([entry("u", false)], wanted: ["u"], relock: ["u"])
        check(offAlready.relock.isEmpty && offAlready.stillLent.isEmpty && !offAlready.writes, "already off: done")
    }

    section("SwitchPlan: the record is never truncated")
    do {
        let full = plan(
            [entry("a", false), entry("b", true), entry("c", true), entry("d", true)], ledger: ["a": .off],
            wanted: ["a", "b", "c", "d"], max: 2)
        check(full.pending.states.count == 2, "the record stays within its bound")
        check(full.pending.states["a"] == .off, "existing records are kept")
        check(full.turnOff.count == 1 && full.overflow.count == 2, "what doesn't fit stays on (visible)")
        check(full.turnOff.isDisjoint(with: full.overflow), "and is not switched off")
    }
}
