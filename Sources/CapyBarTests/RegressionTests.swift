import CapyBarCore
import Foundation

/// Only the UI and external events are faked. The production switch policy handles
/// explicit shows, shared switches, temporary reveals, access gaps and shutdown.
@MainActor
private final class Session {
    let own = "app.capybar.CapyBar"
    let store: FakeAllowListStore
    let prefs: Preferences
    let switches: MenuBarSwitches
    var hidden: Set<String>
    var revealSession: (target: String, group: Set<String>)?
    var revealed: Set<String> { revealSession?.group ?? [] }
    var lentKeys: Set<String> { switches.lentKeys }
    var isPaused = false
    var isTrusted = true
    var unlisted: Set<String> = []
    var iconless: Set<String> = []
    var report: String?
    var lastOutcome = MenuBarSwitches.Outcome()

    init(_ store: FakeAllowListStore, _ prefs: Preferences, paused: Bool = false) {
        self.store = store
        self.prefs = prefs
        switches = MenuBarSwitches(store: store, prefs: prefs, ownBundleID: own)
        hidden = prefs.hidden
        isPaused = paused
        // `start()`: the launch reconcile.
        apply()
    }

    var wantsHiding: Bool { isTrusted && !isPaused }

    func apply(toggle: (id: String, hide: Bool)? = nil, settingsActive: Bool = false) {
        lastOutcome = switches.reconcile(
            hidden: &hidden, hiding: wantsHiding, reveal: revealSession, toggle: toggle,
            settingsActive: settingsActive)
        unlisted = lastOutcome.unlisted
    }

    func setHidden(_ isHidden: Bool, _ id: String) {
        apply(toggle: (id, isHidden))
    }

    func beginReveal(_ id: String) {
        revealSession = (id, switches.group(id))
        apply()
    }

    func endReveal() {
        revealSession = nil
        apply()
    }

    /// `missedIcon`: the revealed app showed no status item.
    func missed(_ id: String, isDockApp: Bool, hasSlot: Bool) {
        endReveal()
        let missing = Allowlist.missingIcon(isDockApp: isDockApp, hasSlot: hasSlot, unlisted: unlisted.contains(id))
        switch missing {
        case .folded: report = "no room"
        case .none:
            iconless.insert(id)
            report = "no icon"
        case .notFound: report = "not found"
        }
    }

    /// `prepareToQuit`: every switch CapyBar turned off goes back on.
    func quit() -> Bool {
        let (complete, letGo) = switches.restoreAll(intent: hidden)
        hidden.subtract(letGo)
        prefs.hidden = hidden
        return complete
    }

    func isOff(_ id: String) -> Bool { store.isAllowed(id) == false }
}

@MainActor
func regressionTests() {
    let own = "app.capybar.CapyBar"
    let alpha = "com.example.alpha"
    let bravo = "com.example.bravo"
    let charlie = "com.example.charlie"
    let browser = "com.example.browser"
    let outer = "com.example.outer"
    let helper = "com.example.outer.helper"
    let users = "com.example.users"

    func list() -> FakeAllowListStore {
        FakeAllowListStore(
            rawList([
                (bundleKey(alpha), listEntry(true)),
                (bundleKey(bravo), listEntry(true)),
                (bundleKey(charlie), listEntry(true)),
                (bundleKey(outer), listEntry(true, items: [helper])),
                (bundleKey(users), listEntry(false)),
                (bundleKey(own), listEntry(true)),
                (bundleKey("com.apple.TextInputMenuAgent"), listEntry(true)),
            ]))
    }

    section("Regression: a folded icon is found and reported, not made room for")
    withTestDefaults { _, prefs in
        // The bar is full: Bravo sits behind the overflow arrow and publishes no item.
        let apps: [(pid: pid_t, bundleID: String)] = [(10, alpha), (20, bravo), (30, charlie)]
        let swept = [
            MenuBarItem(bundleID: alpha, pid: 10, index: 0, label: nil),
            MenuBarItem(bundleID: charlie, pid: 30, index: 0, label: nil),
        ]
        let folded = MenuBarScanner.foldedOwners(slotPIDs: [10, 20, 30, 999], apps: apps, scanned: swept)
        check(folded == [bravo], "the scan reports Bravo as folded")

        let session = Session(list(), prefs)
        check(session.store.writes == 0, "nothing hidden: the list is untouched")
        session.setHidden(true, bravo)
        check(session.isOff(bravo) && session.store.writes == 1, "hiding Bravo switches off its entry, one write")
        check(!session.isOff(alpha) && !session.isOff(charlie), "only Bravo")
        session.beginReveal(bravo)
        check(!session.isOff(bravo), "a click switches Bravo on for its menu")
        session.missed(bravo, isDockApp: true, hasSlot: true)
        check(session.report == "no room" && session.iconless.isEmpty, "folded: no room, Bravo keeps its place")
        check(session.isOff(bravo) && session.store.writes == 3, "and it is switched off again, no other app touched")
        check(!session.isOff(alpha), "the others never lose their icons to make room")
    }

    section("Regression: an app without an icon")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, browser)
        session.beginReveal(browser)
        session.missed(browser, isDockApp: true, hasSlot: false)
        check(session.iconless == [browser] && session.report == "no icon", "an unlisted Dock app has no icon")
        session.setHidden(true, alpha)
        store.failWrites = true
        session.beginReveal(alpha)
        check(session.lastOutcome.failed, "the attempted reveal failed")
        session.missed(alpha, isDockApp: true, hasSlot: false)
        check(!session.iconless.contains(alpha) && session.report == "not found", "a failed reveal can be retried")
        store.failWrites = false
        session.beginReveal(alpha)
        check(!session.isOff(alpha), "the next reveal works")
        session.endReveal()
        session.setHidden(true, charlie)
        session.beginReveal(charlie)
        session.missed(charlie, isDockApp: false, hasSlot: false)
        check(!session.iconless.contains(charlie) && session.report == "not found", "a slow menu bar app stays")
    }

    section("Regression: quit, relaunch")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, bravo)
        session.setHidden(true, charlie)
        check(session.quit(), "quit restores completely")
        check(!session.isOff(bravo) && !session.isOff(charlie), "every icon is back after Quit")
        check(holdsNothingOff(prefs), "and the record holds nothing off")
        check(store.isAllowed(users) == false, "the user's own switched-off app stays off")
        let again = Session(store, prefs)
        check(again.hidden == [bravo, charlie], "the next launch remembers what is hidden")
        check(again.isOff(bravo) && again.isOff(charlie), "and switches it off again")
    }

    section("Regression: a crash, then the next launch")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, bravo)
        // Crash: the session is dropped without a restore. The switch stays off.
        let writes = store.writes
        let next = Session(store, prefs)
        check(next.lastOutcome.letGo.isEmpty && next.hidden == [bravo], "the launch reconcile lets nothing go")
        check(store.writes == writes && next.isOff(bravo), "nothing to write: Bravo is still off, and still ours")
        check(next.quit() && !next.isOff(bravo), "and the next Quit brings it back")
    }

    section("Regression: Option-held launch after a crash")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, bravo)
        session.setHidden(true, charlie)
        // Crash, then the user switches Charlie on in System Settings, then holds Option.
        store.set(charlie, allowed: true)
        let safe = Session(store, prefs, paused: true)
        check(!safe.isOff(bravo) && !safe.isOff(charlie), "every icon shows")
        check(holdsNothingOff(prefs), "the record holds nothing off")
        check(safe.hidden == [bravo], "Charlie, switched on by the user meanwhile, left the cubby")
        safe.isPaused = false
        safe.apply()
        check(safe.isOff(bravo) && !safe.isOff(charlie), "Hide Again hides Bravo only")
    }

    section("Regression: a failed reveal cannot confirm another app's return")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, alpha)
        session.setHidden(true, bravo)
        session.setHidden(false, bravo)
        session.beginReveal(alpha)
        session.endReveal()
        let absent = MenuBarStall.evaluate(expectedGone: [1: alpha], unlistedRunning: [:], slots: [])
        check(absent == .fine && session.switches.releasedKeys == [bravo], "Alpha gone tells us nothing about Bravo")
        store.set(bravo, allowed: false)
        session.apply()
        check(!session.isOff(bravo) && session.isOff(alpha), "a stale off for Bravo still gets repaired")
    }

    section("Regression: a manual change while the list cannot be read")
    withTestDefaults { _, prefs in
        let store = list()
        let first = Session(store, prefs)
        first.setHidden(true, alpha)
        store.access = .needsGrant
        store.set(alpha, allowed: true)
        let next = Session(store, prefs)
        check(next.lastOutcome.failed, "launch without access cannot establish a baseline")
        store.access = .granted
        next.apply()
        check(!next.isOff(alpha) && next.hidden.isEmpty, "first successful read respects a manual on")
        next.setHidden(true, alpha)
        store.set(alpha, allowed: true)
        next.apply()
        check(next.isOff(alpha), "a new entry in the background is hidden again")
        store.failSync = true
        next.apply()
        store.set(alpha, allowed: true)
        store.failSync = false
        next.apply()
        check(!next.isOff(alpha) && next.hidden.isEmpty, "a read failure mid-session resets the baseline")
    }
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, alpha)
        session.setHidden(false, alpha)
        store.set(alpha, allowed: false)
        let before = store.writes
        session.apply(settingsActive: true)
        check(
            session.isOff(alpha) && store.writes == before && prefs.switchLedger.isEmpty,
            "a manual off while waiting for the icon wins, even with no running process")
        check(session.quit() && session.isOff(alpha), "Quit leaves that switch alone")
    }

    section("Regression: the user switches an app back on in System Settings")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, helper)
        check(session.hidden == [helper, outer], "a helper takes the app whose entry lists it")
        check(session.isOff(outer), "one switch: the outer app's entry")
        store.set(outer, allowed: true)
        session.apply(settingsActive: true)
        check(session.hidden.isEmpty, "let go: both leave the cubby")
        check(!session.isOff(outer) && store.writes == 1, "and CapyBar doesn't switch it off again")
        check(prefs.switchLedger.isEmpty, "nor keeps a record of it")
    }

    section("Regression: an app MenuBarAgent lists later")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, browser)
        check(session.unlisted == [browser], "no entry yet: its icon still shows, CapyBar waits")
        check(store.writes == 0, "nothing written for it, no entry made from scratch")
        store.add(browser)
        session.apply()
        check(session.unlisted.isEmpty && session.isOff(browser), "listed: switched off at the next check")
    }

    section("Regression: a reveal switches on and back off")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, outer)
        session.beginReveal(helper)
        check(session.revealed == [helper, outer], "revealing a helper reveals its outer app's switch")
        check(!session.isOff(outer), "on while the menu is open")
        check(holdsNothingOff(prefs), "a crash now leaves it on: fail open")
        session.endReveal()
        check(session.isOff(outer) && prefs.switchLedger == SwitchLedger([outer: .off]), "off again, recorded")
    }

    section("Regression: pause and resume")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, alpha)
        session.setHidden(true, bravo)
        session.isPaused = true
        session.apply()
        check(!session.isOff(alpha) && !session.isOff(bravo), "Show All Icons switches everything back on")
        check(holdsNothingOff(prefs) && session.hidden == [alpha, bravo], "the cubby is kept")
        session.isPaused = false
        session.apply()
        check(session.isOff(alpha) && session.isOff(bravo), "Hide Again switches them off")
    }

    section("Regression: Accessibility taken away")
    withTestDefaults { _, prefs in
        let session = Session(list(), prefs)
        session.setHidden(true, alpha)
        session.isTrusted = false
        session.apply()
        check(!session.isOff(alpha), "without Accessibility every icon shows again")
    }

    section("Regression: the user's own switched-off app")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, users)
        check(prefs.switchLedger.isEmpty, "already off: CapyBar doesn't make it its own")
        check(session.quit() && store.isAllowed(users) == false, "so Quit leaves it off")
        let again = Session(store, prefs)
        again.setHidden(false, users)
        check(store.isAllowed(users) == true, "showing it in CapyBar is the user's word: switched on")
        check(prefs.switchLedger.isEmpty, "and still not recorded")
    }

    section("Regression: revealing the user's own switched-off app")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, users)
        session.beginReveal(users)
        check(store.isAllowed(users) == true, "on while its menu is open")
        session.apply()
        check(store.isAllowed(users) == true && session.lentKeys == [users], "a recheck meanwhile keeps it lent")
        session.endReveal()
        check(store.isAllowed(users) == false, "off again once the menu closes")
        check(prefs.switchLedger.isEmpty, "and still the user's, not CapyBar's")
        check(session.quit() && store.isAllowed(users) == false, "so Quit leaves it off")
    }
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, users)
        session.beginReveal(users)
        check(session.quit() && store.isAllowed(users) == false, "Quit during the reveal puts it back off")
    }

    section("Regression: an explicit show and a loan survive a refused write")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, users)
        store.failWrites = true
        session.setHidden(false, users)
        check(
            session.isOff(users) && session.hidden.contains(users) && prefs.hidden.contains(users),
            "a rejected show keeps the app available to retry")
        store.failWrites = false
        session.setHidden(false, users)
        check(!session.isOff(users) && session.hidden.isEmpty, "a second show succeeds")
    }
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, users)
        session.beginReveal(users)
        store.failWrites = true
        check(!session.quit() && session.lentKeys == [users], "Quit reports an outstanding loan")
        store.failWrites = false
        check(
            session.quit() && session.isOff(users) && prefs.switchLedger.isEmpty,
            "a second restore retries the loan without recording it")
    }

    section("Regression: two apps share a helper")
    withTestDefaults { _, prefs in
        let store = list()
        store.remove(users)
        store.add(users, allowed: false, items: [helper])
        let session = Session(store, prefs)
        session.setHidden(true, outer)
        check(session.hidden == [outer, helper], "hiding the outer app includes just its helper")
        session.beginReveal(outer)
        check(!session.isOff(outer) && session.isOff(users), "revealing the app leaves the other owner off")
        check(session.lentKeys.isEmpty, "no unrelated switch is borrowed")
        session.endReveal()
        session.beginReveal(helper)
        check(!session.isOff(outer) && session.isOff(users), "a shared helper only reveals our switch")
        session.endReveal()
        session.setHidden(false, outer)
        check(!session.isOff(outer) && session.isOff(users), "showing the app leaves the other owner off")
        check(holdsNothingOff(prefs) && session.hidden.isEmpty, "no switches or hidden apps left")
    }
    withTestDefaults { _, prefs in
        let store = list()
        store.add("com.other", items: [helper])
        let session = Session(store, prefs)
        session.setHidden(true, outer)
        session.setHidden(true, "com.other")
        store.set(outer, allowed: true)
        session.apply(settingsActive: true)
        check(session.hidden == ["com.other", helper], "System Settings releases just the owner it switched on")
        session.apply()
        check(session.isOff("com.other") && !session.isOff(outer), "the second owner stays hidden on the next check")
    }

    section("Regression: a helper hidden by an older version")
    withTestDefaults { _, prefs in
        // 0.10 kept the process that draws the icon; its entry is keyed by the outer app.
        prefs.hidden = [helper]
        let store = list()
        let session = Session(store, prefs)
        check(session.isOff(outer), "the outer app's switch goes off")
        check(session.hidden == [helper, outer], "and the outer app joins the cubby, so its icons stay in reach")
        check(prefs.hidden == [helper, outer], "remembered")
    }

    section("Regression: a list CapyBar doesn't know, with icons switched off")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, alpha)
        // A macOS update adds an entry CapyBar doesn't understand.
        let odd = listEntry(true, extra: ["isAllowed": 1])
        store.value = listData(store.raw + rawList([(bundleKey("com.example.new"), odd)]))
        session.apply()
        check(!session.isOff(alpha), "hiding stops and what CapyBar switched off comes back on")
        check(holdsNothingOff(prefs), "the record holds nothing off")
        if case .unsupported = session.switches.status {
            check(true, "the panel says the list isn't supported")
        } else {
            check(false, "the panel says the list isn't supported")
        }
        check(session.quit(), "Quit has nothing left to restore")
        check(session.hidden == [alpha], "the cubby is kept for an update")
    }

    section("Regression: access to the list lost")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.setHidden(true, alpha)
        store.access = .needsGrant
        let writes = store.writes
        session.setHidden(true, bravo)
        check(session.lastOutcome.failed && store.writes == writes, "nothing is written without access")
        check(session.switches.status == .needsAccess, "the panel asks for the list again")
        check(!session.quit(), "Quit can't bring Alpha back and says so")
        check(prefs.switchLedger == SwitchLedger([alpha: .off]), "the record is kept for the next launch")
        store.access = .granted
        let next = Session(store, prefs, paused: true)
        check(!next.isOff(alpha) && holdsNothingOff(prefs), "with access back, an Option launch restores it")
        check(next.isOff(alpha) == false && next.switches.status == .ready, "and hiding works again")
    }

    section("Regression: CapyBar and Apple's own items are never switched")
    withTestDefaults { _, prefs in
        let store = list()
        let session = Session(store, prefs)
        session.hidden = [own, "com.apple.TextInputMenuAgent", alpha]
        session.apply()
        check(store.isAllowed(own) == true, "CapyBar keeps its icon, so the way back stays")
        check(store.isAllowed("com.apple.TextInputMenuAgent") == true, "Apple's items stay")
        check(session.isOff(alpha), "the rest is hidden")
    }
}
