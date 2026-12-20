import CapyBarCore
import Foundation

@MainActor
func menuBarSwitchesTests() {
    let own = "app.capybar.CapyBar"
    func standardList() -> [Any] {
        rawList([
            (bundleKey("com.one"), listEntry(true)),
            (bundleKey("com.two"), listEntry(true)),
            (bundleKey("com.outer"), listEntry(true, items: ["com.helper"])),
            (bundleKey("com.users"), listEntry(false)),
            (bundleKey(own), listEntry(true)),
            (bundleKey("com.apple.Terminal"), listEntry(true)),
        ])
    }
    func make(_ store: FakeAllowListStore, _ prefs: Preferences) -> MenuBarSwitches {
        MenuBarSwitches(store: store, prefs: prefs, ownBundleID: own)
    }

    section("MenuBarSwitches: status")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        check(switches.refreshStatus() == .ready, "a readable list: ready")
        store.access = .needsGrant
        check(switches.refreshStatus() == .needsAccess, "protected file not picked: needs access")
        store.access = .noFile
        check(switches.refreshStatus() == .noList, "no file yet: no list")
        store.access = .granted
        store.value = nil
        check(switches.refreshStatus() == .noList, "no trackedApplications key yet: no list")
        store.value = "text"
        if case .unsupported = switches.refreshStatus() {
            check(true, "an unknown format: unsupported")
        } else {
            check(false, "an unknown format: unsupported")
        }
        store.value = listData(standardList())
        check(switches.refreshStatus() == .ready, "the list is back: ready again")
    }

    section("MenuBarSwitches: one write per apply, recorded first")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        var ledgerAtWrite: SwitchLedger?
        store.onWrite = { _ in ledgerAtWrite = prefs.switchLedger }
        let outcome = switches.apply(hide: ["com.one", "com.helper"], intent: ["com.one", "com.helper"])
        check(store.writes == 1, "one write for two apps")
        check(
            ledgerAtWrite == SwitchLedger(["com.one": .turningOff, "com.outer": .turningOff]),
            "the record says turning off before the list changes")
        check(outcome.switchedOff == ["com.one", "com.outer"] && !outcome.failed, "both confirmed by the read-back")
        check(store.isAllowed("com.one") == false && store.isAllowed("com.outer") == false, "the list has them off")
        check(store.isAllowed("com.two") == true, "others untouched")
        check(prefs.switchLedger == SwitchLedger(["com.one": .off, "com.outer": .off]), "finalized as off")
        check(switches.switchedOffKeys == ["com.one", "com.outer"], "switched-off keys for a stall check")
        let again = switches.apply(hide: ["com.one", "com.helper"], intent: ["com.one", "com.helper"])
        check(
            store.writes == 1 && again.switchedOff.isEmpty && again.switchedOn.isEmpty && !again.failed,
            "nothing changed: no write")
        check(again.covered == ["com.one", "com.outer", "com.helper"], "what the wanted switches cover")
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(store.writes == 2 && store.isAllowed("com.outer") == true, "showing the helper switches its entry on")
        check(
            prefs.switchLedger == SwitchLedger(["com.one": .off, "com.outer": .released]),
            "and watches it until it is seen drawn")
    }

    section("MenuBarSwitches: questions about the list")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        check(
            switches.group("com.helper") == ["com.helper", "com.outer"], "a helper shares its switch with the outer app"
        )
        check(
            switches.rows(of: ["com.helper", "com.outer"]) == ["com.helper": "com.outer", "com.outer": "com.outer"],
            "the helper's row is the outer app's")
        check(switches.itemBundleIDs(ofKeys: ["com.outer"]) == ["com.outer", "com.helper"], "processes of an entry")
        check(switches.isAllowed("com.one") == true, "on")
        check(switches.isAllowed("com.users") == false, "off")
        check(switches.isAllowed("com.nobody") == nil, "unlisted: nil")
        check(switches.isAllowed("com.apple.Terminal") == nil, "protected: nil")
    }

    section("MenuBarSwitches: confirm only the switches that have their own slot")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one", "com.outer"], intent: ["com.one", "com.outer"])
        switches.restoreAll()
        let count = store.reads
        let running = switches.runningProcesses(
            ofKeys: switches.releasedKeys,
            byID: [
                "com.one": [1], "com.outer": [2], "com.helper": [3], "com.users": [4],
            ])
        check(
            store.reads == count + 1 && running == ["com.one": [1], "com.outer": [2, 3]],
            "one read for every key and its helpers")
        let verdict = MenuBarStall.evaluateShown(expected: running, slots: [3], publishes: { _ in false })
        if case .checked(let shown, _) = verdict { switches.confirmShown(shown) }
        check(switches.releasedKeys == ["com.one"], "another app's return cannot confirm an unchecked app")
        store.add("com.helper")
        check(
            switches.runningProcesses(ofKeys: ["com.outer"], byID: ["com.helper": [3]]).isEmpty,
            "a helper that got its own entry no longer confirms its former owner")
    }

    section("MenuBarSwitches: failures keep the record true")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.failWrites = true
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed && outcome.switchedOff.isEmpty, "a refused write: failed")
        check(prefs.switchLedger.isEmpty, "the read-back shows it still on, so nothing is recorded")
        check(store.isAllowed("com.one") == true, "the list is unchanged")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        prefs.synchronize = { false }
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed && store.writes == 0, "the record couldn't be saved: the list is not written")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        // Reads 1 and 2 (the plan's, and the one right before writing) work; the read-back fails.
        store.readOverride = (after: 2, read: .syncFailed)
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed && store.writes == 1, "written but the read-back failed: not confirmed")
        check(prefs.switchLedger == SwitchLedger(["com.one": .turningOff]), "the record keeps its pending state")
        store.readOverride = nil
        let next = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]) && !next.failed, "the next reconcile settles it")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.readOverride = (after: 2, read: .value(Data("bplist00 not really".utf8)))
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed, "a read-back that doesn't decode: not confirmed")
        check(prefs.switchLedger == SwitchLedger(["com.one": .turningOff]), "the record stays pending")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.failSync = true
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed && store.writes == 0 && prefs.switchLedger.isEmpty, "can't synchronize: nothing done")
    }

    section("MenuBarSwitches: an unknown format turns hiding off")
    withTestDefaults { _, prefs in
        let bad = rawList([(bundleKey("com.one"), listEntry(true, extra: ["isAllowed": 1]))])
        let store = FakeAllowListStore(bad)
        let switches = make(store, prefs)
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed && store.writes == 0, "nothing is written")
        if case .unsupported = switches.status {
            check(true, "status: unsupported")
        } else {
            check(false, "unsupported")
        }
        check(switches.group("com.one") == ["com.one"] && switches.isAllowed("com.one") == nil, "no answers from it")
        check(switches.rows(of: ["com.one"]) == ["com.one": "com.one"], "without the list every app is its own row")
    }

    section("MenuBarSwitches: an odd entry still lets CapyBar restore")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one", "com.two"], intent: ["com.one", "com.two"])
        let odd = listEntry(true, extra: ["isAllowed": 1])
        let added = rawList([(bundleKey("com.odd"), odd), (["location": "x"], listEntry(true))])
        store.value = listData(store.raw + added)
        let outcome = switches.apply(hide: ["com.one", "com.two"], intent: ["com.one", "com.two"])
        check(outcome.failed && outcome.switchedOn == ["com.one", "com.two"], "hiding stops, CapyBar's switches go on")
        check(holdsNothingOff(prefs) && !switches.hasSwitchesOff, "the record holds nothing off")
        if case .unsupported = switches.status {
            check(true, "status: unsupported")
        } else {
            check(false, "status: unsupported")
        }
        let raw = store.raw
        check(
            raw.count == 16 && ((raw[13] as? [String: Any])?["isAllowed"] as? Int) == 1,
            "the odd entry is written back as read")
        check(switches.restoreAll().complete, "Quit: complete")
        check(switches.group("com.helper") == ["com.helper"], "no answers from a list CapyBar doesn't know")
    }
    withTestDefaults { _, prefs in
        // CapyBar's own record is the odd entry: it can't be switched back on, and says so.
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        var list = store.raw
        list[1] = listEntry(false, extra: ["isAllowed": 0])
        store.value = listData(list)
        check(!switches.restoreAll().complete, "a record whose entry CapyBar can't read: incomplete")
        check(switches.hasSwitchesOff, "the panel can say some icons may still be off")
    }

    section("MenuBarSwitches: duplicates of a recorded key")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        store.add("com.one")  // a second copy of the app, allowed by default
        let restored = switches.restoreAll()
        check(restored.complete, "Quit switches both duplicates on")
        check(store.entries.filter { $0.bundleID == "com.one" }.allSatisfy(\.isAllowed), "none left off")
        check(holdsNothingOff(prefs), "the record holds nothing off")
    }

    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        prefs.switchLedger = SwitchLedger(["com.one": .released])
        store.add("com.one", allowed: false)
        check(
            switches.restoreAll().complete
                && store.entries.allSatisfy {
                    $0.bundleID != "com.one" || $0.isAllowed
                }, "conflicting duplicates are still present and must both come back on")
    }

    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        prefs.switchLedger = SwitchLedger(["com.one": .released])
        store.set("com.one", allowed: false)
        prefs.synchronize = { false }
        check(!switches.restoreAll().complete, "a failed ledger flush cannot confirm a stale switch was restored")
        prefs.synchronize = { true }
        check(switches.restoreAll().complete && store.isAllowed("com.one") == true, "the release is retried")
    }

    section("MenuBarSwitches: an entry listed again")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        store.remove("com.one")
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(prefs.switchLedger == SwitchLedger(["com.one": .gone]), "entry gone: recorded as gone")
        store.add("com.one")  // MenuBarAgent lists it again, allowed by default
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.letGo.isEmpty, "not taken as the user switching it on")
        check(outcome.switchedOff == ["com.one"] && prefs.switchLedger == SwitchLedger(["com.one": .off]), "off again")
    }

    section("MenuBarSwitches: the record is flushed before every write")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        var flushes = 0
        prefs.synchronize = {
            flushes += 1
            return false
        }
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        let retry = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(retry.failed && store.writes == 0, "a failed flush is tried again; the list still isn't written")
        check(flushes == 2 && prefs.switchLedger.isEmpty, "the record in memory matches the disk")
        prefs.synchronize = { true }
        let works = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(!works.failed && store.writes == 1, "then it works")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        prefs.hidden = ["com.one", "com.two"]
        switches.apply(hide: ["com.one"], intent: prefs.hidden)
        store.set("com.one", allowed: true)
        var hiddenAtFlush: Set<String>?
        prefs.synchronize = {
            hiddenAtFlush = prefs.hidden
            return true
        }
        switches.apply(hide: ["com.one"], intent: prefs.hidden, settingsActive: true)
        check(hiddenAtFlush == ["com.two"], "a let-go leaves the hidden set in the same flush as the record")
    }

    section("MenuBarSwitches: a reveal lends the user's own switch")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: [], intent: ["com.users"], lend: ["com.users"])
        check(switches.lentKeys == ["com.users"] && store.isAllowed("com.users") == true, "on, and reported as lent")
        switches.apply(hide: ["com.users"], intent: ["com.users"])
        check(store.isAllowed("com.users") == false && switches.lentKeys.isEmpty, "back off when the reveal ends")
        check(prefs.switchLedger.isEmpty, "never recorded")
        store.failWrites = true
        switches.apply(hide: [], intent: [], lend: ["com.users"])
        check(switches.lentKeys.isEmpty, "a lend the read-back shows didn't land isn't reported")
        store.failWrites = false
        store.readOverride = (after: store.reads + 2, read: .syncFailed)
        switches.apply(hide: [], intent: [], lend: ["com.users"])
        check(switches.lentKeys == ["com.users"], "without a read-back it counts as lent, so it is switched back off")
    }

    section("MenuBarSwitches: a switch flipped right before the write is kept")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        var reads = 0
        store.beforeRead = { store in
            reads += 1
            // The user switches com.two off between the plan's read and the write.
            if reads == 2 { store.set("com.two", allowed: false) }
        }
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(store.isAllowed("com.one") == false && store.isAllowed("com.two") == false, "both changes are kept")
    }

    section("MenuBarSwitches: the plan changes before the write")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.beforeRead = { store in
            if store.reads == 1 { store.set("com.one", allowed: false) }
        }
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(!outcome.failed && outcome.switchedOff.isEmpty, "the user switched off the same entry first")
        check(store.writes == 0 && prefs.switchLedger.isEmpty, "no write and no claim on the user's switch")
        check(switches.restoreAll().complete && store.isAllowed("com.one") == false, "Quit leaves it off")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.beforeRead = { store in
            if store.reads == 1 { store.add("com.helper") }
        }
        var saved: SwitchLedger?
        store.onWrite = { _ in saved = prefs.switchLedger }
        let outcome = switches.apply(hide: ["com.helper"], intent: ["com.helper"])
        check(saved == SwitchLedger(["com.helper": .turningOff]), "only the new owner is recorded before writing")
        check(store.writes == 1 && outcome.switchedOff == ["com.helper"], "one write after the helper gets a key")
        check(store.isAllowed("com.outer") == true && outcome.covered == ["com.helper"], "the old owner stays on")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.beforeRead = { store in
            if store.reads == 1 { store.add("com.helper") }
            if store.reads == 2 { store.remove("com.helper") }
        }
        let outcome = switches.apply(hide: ["com.helper"], intent: ["com.helper"])
        check(outcome.failed && store.writes == 0 && store.reads == 3, "a second conflict stops the retry")
        check(prefs.switchLedger.isEmpty && outcome.covered.isEmpty, "a cancelled plan leaves no ownership or group")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        prefs.hidden = ["com.one", "com.two"]
        prefs.switchLedger = SwitchLedger(["com.one": .off])
        store.readOverride = (after: 1, read: .syncFailed)
        let outcome = switches.apply(hide: prefs.hidden, intent: prefs.hidden)
        check(outcome.failed && outcome.letGo.isEmpty && store.writes == 0, "pre-write read failed, plan cancelled")
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]), "the original ledger is restored")
        check(prefs.hidden == ["com.one", "com.two"], "the hidden set rolls back with it")
        store.readOverride = nil
        store.set("com.two", allowed: false)
        check(switches.restoreAll().complete && store.isAllowed("com.two") == false, "no phantom turn-off on Quit")
    }

    section("MenuBarSwitches: every switch-off must fit in the saved ledger")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        let long = String(repeating: "x", count: 256)
        store.add(long, items: ["com.long"])
        store.add("", items: ["com.empty"])
        let wanted: Set<String> = ["com.long", "com.empty", "com.one"]
        let outcome = switches.apply(hide: wanted, intent: wanted)
        check(outcome.unswitchable == ["com.long", "com.empty"], "helpers with unrecordable owners are reported")
        check(store.isAllowed(long) == true && store.isAllowed("") == true, "unrecordable keys stay on")
        check(outcome.switchedOff == ["com.one"] && switches.restoreAll().complete, "valid keys still work")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        prefs.synchronize = { [weak prefs] in
            prefs?.switchLedger = SwitchLedger()
            return true
        }
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.failed && store.writes == 0, "a successful flush with a missing record cannot authorize a write")
    }

    section("MenuBarSwitches: only restore our own switches on an unsupported list")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        store.set("com.two", allowed: false)
        switches.apply(hide: ["com.one"], intent: ["com.one"], lend: ["com.two"])
        store.add("com.other", allowed: false)
        store.value = listData(store.raw + [bundleKey("com.odd"), ["isAllowed": 1]])
        let outcome = switches.apply(
            hide: ["com.one"], intent: ["com.one"], forceOn: ["com.users"], lend: ["com.other"])
        check(outcome.failed && outcome.switchedOn == ["com.one"], "only CapyBar's recorded entry comes back on")
        check(store.isAllowed("com.users") == false && store.isAllowed("com.other") == false, "no force or loan")
        check(store.isAllowed("com.two") == true && switches.lentKeys == ["com.two"], "relock waits for a valid list")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        let initialReads = store.reads
        store.beforeRead = { store in
            if store.reads == initialReads + 1 {
                store.value = listData(store.raw + [bundleKey("com.odd"), ["isAllowed": 1]])
            }
        }
        let wanted: Set<String> = ["com.one", "com.two"]
        let outcome = switches.apply(hide: wanted, intent: wanted)
        check(outcome.failed && outcome.switchedOn == ["com.one"], "a fresh format issue triggers restoration")
        check(
            store.isAllowed("com.two") == true && holdsNothingOff(prefs) && prefs.switchLedger.states["com.two"] == nil,
            "the pending turn-off was discarded")
        check(switches.status == .unsupported("entry 13 has no Boolean isAllowed"), "the panel sees the format issue")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.readOverride = (after: 1, read: .value("unexpected"))
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(
            outcome.failed && store.writes == 0 && prefs.switchLedger.isEmpty,
            "an unreadable new list cancels the write")
        check(switches.status == .unsupported(TrackedApplications.FormatError.notData.description), "status is current")
    }

    section("MenuBarSwitches: MenuBarAgent re-creates an entry")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        store.remove("com.one")
        store.add("com.one")  // re-created between two reads, allowed by default
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.letGo.isEmpty && outcome.switchedOff == ["com.one"], "switched off again, not let go")
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]), "and recorded as ours")
        let restored = switches.restoreAll(intent: ["com.one"])
        check(restored.complete && restored.letGo.isEmpty, "Quit: restored, the app stays in the cubby")
    }

    section("MenuBarSwitches: MenuBarAgent writes a stale off back")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one", "com.two"], intent: ["com.one", "com.two"])
        let restored = switches.restoreAll(intent: ["com.one", "com.two"])
        check(restored.complete, "Quit or Show All: complete")
        check(
            switches.releasedKeys == ["com.one", "com.two"] && !switches.hasSwitchesOff, "both watched, none held off")
        // MenuBarAgent never applied it and writes its own copy back as it tracks a new app.
        store.set("com.one", allowed: false)
        store.add("com.new")
        let outcome = switches.apply(hide: [], intent: [])
        check(outcome.switchedOn == ["com.one"] && outcome.letGo.isEmpty, "the stale off is switched on again")
        check(outcome.released == ["com.one"] && switches.releasedKeys == ["com.one", "com.two"], "still watched")
        switches.confirmShown(["com.one", "com.two", "com.users"])
        check(prefs.switchLedger.isEmpty, "seen drawn: the records end")
        store.set("com.one", allowed: false)
        let users = switches.apply(hide: [], intent: [])
        check(
            !users.failed && users.switchedOn.isEmpty && store.isAllowed("com.one") == false,
            "then an off is the user's")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        switches.apply(hide: [], intent: ["com.one"])
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]), "hidden again: off, recorded as before")
        switches.confirmShown(["com.one"])
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]), "confirming never drops an off record")
        let forced = switches.apply(hide: [], intent: [], forceOn: ["com.users"])
        check(
            forced.switchedOn.contains("com.users") && !forced.released.contains("com.users"),
            "the user's own switch is never watched")
    }

    section("MenuBarSwitches: restoring")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one", "com.users"], intent: ["com.one", "com.users"])
        let restored = switches.restoreAll(intent: ["com.one", "com.users"])
        check(restored.complete && restored.letGo.isEmpty, "quit: everything CapyBar switched off is back on")
        check(
            store.isAllowed("com.one") == true && prefs.switchLedger == SwitchLedger(["com.one": .released]),
            "the list and the record agree")
        check(store.isAllowed("com.users") == false, "the user's own switch stays off")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        store.access = .needsGrant
        check(!switches.restoreAll().complete, "lost access: the restore can't finish")
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]), "the record is kept for the next launch")
        store.access = .granted
        check(switches.restoreAll().complete, "with access back it finishes")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.access = .needsGrant
        check(switches.restoreAll().complete, "nothing recorded: complete even without access")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one", "com.two"], intent: ["com.one", "com.two"])
        store.remove("com.two")
        let restored = switches.restoreAll()
        check(restored.complete, "a record whose entry is gone doesn't make the restore fail")
        check(prefs.switchLedger == SwitchLedger(["com.one": .released, "com.two": .gone]), "it stays, dormant")
    }

    section("MenuBarSwitches: crashes and relaunches")
    withTestDefaults { defaults, prefs in
        // Crashed between the write-ahead and the write: the record says turning off, the
        // list still has the app on.
        let store = FakeAllowListStore(standardList())
        prefs.switchLedger = SwitchLedger(["com.one": .turningOff])
        let relaunched = make(store, Preferences(defaults: defaults))
        let outcome = relaunched.apply(hide: ["com.one"], intent: ["com.one"])
        check(
            outcome.letGo.isEmpty && outcome.switchedOff == ["com.one"], "switched off again, not taken as the user's")
    }
    withTestDefaults { defaults, prefs in
        // Crashed with the app off; the user switched it on in System Settings meanwhile.
        let store = FakeAllowListStore(standardList())
        prefs.switchLedger = SwitchLedger(["com.outer": .off])
        let relaunched = make(store, Preferences(defaults: defaults))
        let outcome = relaunched.apply(hide: ["com.helper"], intent: ["com.helper"])
        check(outcome.letGo == ["com.outer", "com.helper"], "the hidden helper and what shares it are shown")
        check(store.writes == 0 && store.isAllowed("com.outer") == true, "and it is not switched off again")
        check(prefs.switchLedger.isEmpty, "nor recorded")
    }
    withTestDefaults { defaults, prefs in
        // Crashed while switching back on: the record says turning on, the list has it off.
        let store = FakeAllowListStore(standardList())
        store.set("com.two", allowed: false)
        prefs.switchLedger = SwitchLedger(["com.two": .turningOn])
        let relaunched = make(store, Preferences(defaults: defaults))
        check(relaunched.restoreAll().complete && store.isAllowed("com.two") == true, "still ours: restored")
    }
    withTestDefaults { defaults, prefs in
        // Option-held launch after a crash: nothing wanted, everything recorded comes back.
        let store = FakeAllowListStore(standardList())
        let first = make(store, prefs)
        first.apply(hide: ["com.one", "com.two"], intent: ["com.one", "com.two"])
        let optionLaunch = make(store, Preferences(defaults: defaults))
        let outcome = optionLaunch.apply(hide: [], intent: ["com.one", "com.two"])
        check(outcome.switchedOn == ["com.one", "com.two"], "Option launch: every recorded switch back on")
        check(holdsNothingOff(prefs), "the record holds nothing off")
    }
    withTestDefaults { defaults, prefs in
        // Crash, then the user switches an app on in System Settings, then an Option launch:
        // the app must leave the hidden set, or resuming would hide it again.
        let store = FakeAllowListStore(standardList())
        make(store, prefs).apply(hide: ["com.one"], intent: ["com.one"])
        store.set("com.one", allowed: true)
        let optionLaunch = make(store, Preferences(defaults: defaults))
        let outcome = optionLaunch.apply(hide: [], intent: ["com.one"])
        check(outcome.letGo == ["com.one"], "the let-go is reported while nothing is wanted")
        let atQuit = make(store, Preferences(defaults: defaults))
        atQuit.apply(hide: ["com.one"], intent: ["com.one"])
        store.set("com.one", allowed: true)
        check(
            atQuit.restoreAll(intent: ["com.one"], settingsActive: true).letGo == ["com.one"],
            "and by the restore at quit")
    }

    section("MenuBarSwitches: the list changes underneath")
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        let first = switches.apply(hide: ["com.one", "com.new"], intent: ["com.one", "com.new"])
        check(first.unlisted == ["com.new"], "a hidden app MenuBarAgent hasn't listed: unlisted")
        store.add("com.new")
        let second = switches.apply(hide: ["com.one", "com.new"], intent: ["com.one", "com.new"])
        check(second.switchedOff == ["com.new"] && second.unlisted.isEmpty, "once listed it is switched off")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        var added = false
        store.beforeRead = { store in
            // MenuBarAgent lists a new app between two reconciles.
            guard !added else { return }
            added = true
            store.add("com.late")
            store.add("com.other")
        }
        let outcome = switches.apply(hide: ["com.one", "com.late"], intent: ["com.one", "com.late"])
        check(outcome.switchedOff == ["com.late"], "the next apply switches the newly listed app")
        check(store.isAllowed("com.other") == true, "and keeps the other new entry in the written list")
        check(store.entries.count == 8, "nothing dropped from the list")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        switches.apply(hide: ["com.one"], intent: ["com.one"])
        store.set("com.one", allowed: true)
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"], settingsActive: true)
        check(outcome.letGo == ["com.one"] && store.writes == 1, "switched on while running: let go, not fought")
    }
    withTestDefaults { _, prefs in
        // Another writer between the plan's read and the write: CFPreferences has no
        // compare-and-swap, so the plan's copy wins (MenuBarAgent lists a dropped entry again).
        // The read-back still makes the record match the list.
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        store.beforeWrite = { store in store.add("com.racer") }
        let outcome = switches.apply(hide: ["com.one"], intent: ["com.one"])
        check(outcome.switchedOff == ["com.one"] && !outcome.failed, "the write lands")
        check(prefs.switchLedger == SwitchLedger(["com.one": .off]), "the record matches the list read back")
    }
    withTestDefaults { _, prefs in
        let store = FakeAllowListStore(standardList())
        let switches = make(store, prefs)
        let outcome = switches.apply(hide: [], intent: [], forceOn: ["com.users"])
        check(outcome.switchedOn == ["com.users"], "showing an app in CapyBar switches its entry on")
        check(prefs.switchLedger.isEmpty, "without making it CapyBar's")
    }
}
