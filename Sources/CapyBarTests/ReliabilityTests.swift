import CapyBarCore
import Foundation

// What brings hidden icons back after the events that change the "Allow in the Menu Bar"
// list underneath CapyBar: MenuBarAgent restarts, sleep, a user switch, the user flipping a
// switch in System Settings, a new app waiting for its entry. `SwitchKeeper` decides when
// to check the list again; the time is a `ManualClock`. `scripts/check-reliability.sh`
// checks the same on a real Mac.
@MainActor
func reliabilityTests() {
    final class Box {
        var wanted = true
        var unlisted = false
        var runs: [(SwitchKeeper.Trigger, Bool)] = []
    }
    func make(_ box: Box, _ clock: ManualClock) -> SwitchKeeper {
        SwitchKeeper(
            policy: .standard, scheduler: clock, isWanted: { box.wanted }, hasUnlisted: { box.unlisted },
            reconcile: { trigger, isLast in box.runs.append((trigger, isLast)) })
    }

    section("SwitchKeeper: rechecks per trigger")
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        keeper.trigger(.agentRestarted)
        clock.advance(by: .milliseconds(999))
        check(box.runs.isEmpty, "MenuBarAgent restarted: nothing before 1 s")
        clock.advance(by: .milliseconds(1))
        check(box.runs.count == 1 && box.runs[0].1 == false, "first recheck at 1 s")
        clock.advance(by: .seconds(2))
        check(box.runs.count == 2 && box.runs[1].1 == true, "second, last recheck at 3 s")
        check(keeper.waitingCount == 0, "nothing left waiting")
    }
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        keeper.trigger(.listChanged)
        clock.advance(by: .milliseconds(300))
        check(box.runs.map(\.0) == [.listChanged], "list changed: one recheck after 300 ms")
        keeper.trigger(.woke)
        keeper.trigger(.sessionActivated)
        clock.advance(by: .seconds(2))
        check(box.runs.map(\.0) == [.listChanged, .sessionActivated, .woke], "wake at 2 s, session at 1 s")
    }

    section("SwitchKeeper: coalescing and cancelling")
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        keeper.trigger(.listChanged)
        clock.advance(by: .milliseconds(200))
        keeper.trigger(.listChanged)
        clock.advance(by: .milliseconds(200))
        check(box.runs.isEmpty, "a burst of file events: the wait starts over")
        clock.advance(by: .milliseconds(100))
        check(box.runs.count == 1, "and one recheck covers the burst")
    }
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        keeper.trigger(.agentRestarted)
        keeper.trigger(.listChanged)
        check(keeper.waitingCount == 3, "different triggers keep their own rechecks")
        keeper.cancel()
        clock.advance(by: .seconds(30))
        check(box.runs.isEmpty && keeper.waitingCount == 0, "cancel (pause, quit) drops them all")
    }
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        box.wanted = false
        keeper.trigger(.woke)
        check(keeper.waitingCount == 0, "nothing wanted (paused, nothing hidden): nothing scheduled")
        box.wanted = true
        keeper.trigger(.agentRestarted)
        box.wanted = false
        clock.advance(by: .seconds(5))
        check(box.runs.isEmpty, "paused meanwhile: the rechecks are skipped")
    }

    section("SwitchKeeper: waiting for MenuBarAgent to list a new app")
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        box.unlisted = true
        keeper.trigger(.appLaunched)
        clock.advance(by: .seconds(3))
        check(box.runs.count == 2, "rechecks at 1 s and 3 s")
        clock.advance(by: .seconds(7))
        check(box.runs.count == 3 && box.runs[2].1, "the last at 10 s is marked last (report the app then)")
    }
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        box.unlisted = true
        keeper.trigger(.appLaunched)
        clock.advance(by: .seconds(1))
        box.unlisted = false
        clock.advance(by: .seconds(2))
        check(box.runs.count == 2, "listed by the 3 s recheck")
        clock.advance(by: .seconds(10))
        check(box.runs.count == 2 && keeper.waitingCount == 0, "later rechecks are dropped")
    }

    section("SwitchKeeper: launch")
    do {
        let box = Box()
        let clock = ManualClock()
        let keeper = make(box, clock)
        box.wanted = false
        keeper.reconcileNow(.launch)
        check(
            box.runs.count == 1 && box.runs[0].0 == .launch && box.runs[0].1,
            "launch reconciles at once even when nothing is wanted (Option launch restores)")
        check(keeper.waitingCount == 0, "the launch check leaves no delayed rechecks")
    }
    check(
        LogEvent.reconcileDone.tag("trigger=\(SwitchKeeper.Trigger.launch.rawValue)")
            == "[event=reconcile.done trigger=launch]",
        "the launch marker the real-Mac script looks for")

    section("Reliability: the real-Mac check reads markers the app writes")
    do {
        let text = repoFile("scripts/check-reliability.sh")
        // The script escapes dots for grep: `event=reconcile\.done`.
        let used = Set(
            text.replacingOccurrences(of: "\\.", with: ".").matches(of: /event=([a-z]+\.[a-z-]+)/).map {
                String($0.1)
            })
        let known = Set(LogEvent.allCases.map(\.rawValue))
        check(!used.isEmpty, "the script looks for [event=…] markers")
        check(
            used.isSubset(of: known),
            "every marker the script looks for is logged (unknown: \(used.subtracting(known).sorted()))")
        check(
            LogEvent.switchesRestored.tag("n=2 complete=true") == "[event=switches.restored n=2 complete=true]",
            "a marker with details")
        check(LogEvent.agentRestarted.tag() == "[event=agent.restarted]", "a marker without details")
    }

    section("Reliability: after a restart (login)")
    do {
        // Apps that open at login after CapyBar create their icons while already hidden;
        // the cubby still lists them so they can be opened.
        check(
            Allowlist.needsUnscannedEntry(
                bundleID: "dropbox", scanned: [], hidden: ["dropbox"], iconless: [], ownBundleID: "capybar"),
            "a hidden app with no scanned icon still gets a place in the cubby")
    }
}
