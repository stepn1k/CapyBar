import CapyBarCore

@MainActor
func menuBarStallTests() {
    section("MenuBarStall.evaluate")
    check(
        MenuBarStall.evaluate(expectedGone: [10: "com.one"], unlistedRunning: [:], slots: [1, 2]) == .fine,
        "the switched-off app has no slot left: fine")
    check(
        MenuBarStall.evaluate(expectedGone: [10: "com.one", 11: "com.two"], unlistedRunning: [:], slots: [10])
            == .stalled(["com.one"]),
        "it still has a slot: MenuBarAgent stopped applying")
    check(
        MenuBarStall.evaluate(expectedGone: [:], unlistedRunning: [20: "com.new"], slots: [20])
            == .unlisted(["com.new"]),
        "a hidden app drawn without an entry: unlisted")
    check(
        MenuBarStall.evaluate(expectedGone: [:], unlistedRunning: [20: "com.new"], slots: [1]) == .fine,
        "an unlisted app that draws nothing: fine")
    check(
        MenuBarStall.evaluate(expectedGone: [10: "com.one"], unlistedRunning: [20: "com.new"], slots: [10, 20])
            == .stalled(["com.one"]),
        "both: the stall wins")
    check(
        MenuBarStall.evaluate(expectedGone: [10: "com.one"], unlistedRunning: [:], slots: nil) == .unknown,
        "MenuBarAgent didn't answer: no claim")
    check(
        MenuBarStall.evaluate(expectedGone: [:], unlistedRunning: [:], slots: nil) == .fine,
        "nothing to check: fine")

    section("MenuBarStall.evaluateShown")
    do {
        let shown = MenuBarStall.evaluateShown(expected: ["a": [10], "b": [20, 21]], slots: [10, 21, 99])
        check(shown == .checked(shown: ["a", "b"], missing: []), "a slot for one process of each entry: back")
        let helper = MenuBarStall.evaluateShown(expected: ["docker": [1, 2]], slots: [2])
        check(helper == .checked(shown: ["docker"], missing: []), "the helper's slot is enough for its entry")
        let stalled = MenuBarStall.evaluateShown(expected: ["a": [10], "b": [20]], slots: [10])
        check(stalled == .checked(shown: ["a"], missing: ["b"]), "no slot for any process: didn't come back")
        let nothing = MenuBarStall.evaluateShown(expected: ["a": [], "b": []], slots: [10])
        check(nothing == .unknown, "nothing that publishes an item: no claim")
        let folded = MenuBarStall.evaluateShown(
            expected: ["folded": [5], "quiet": [6]], slots: [5], publishes: { _ in false })
        check(folded == .checked(shown: ["folded"], missing: []), "a slot proves a return even without an AX item")
        check(
            MenuBarStall.evaluateShown(expected: ["quiet": [6]], slots: [], publishes: { _ in false }) == .unknown,
            "a quiet process proves nothing")
        let mixed = MenuBarStall.evaluateShown(expected: ["a": [10], "quiet": []], slots: [10])
        check(mixed == .checked(shown: ["a"], missing: []), "an entry with nothing to look at is in neither")
        check(
            MenuBarStall.evaluateShown(expected: ["a": [10]], slots: nil) == .unknown, "MenuBarAgent silent: no claim")
    }

    section("StallCheckSchedule")
    do {
        let clock = ManualClock()
        var runs: [(Set<String>, Int)] = []
        let schedule = StallCheckSchedule(scheduler: clock, delay: MenuBarStall.checkDelay) { keys, generation in
            runs.append((keys, generation))
        }
        schedule.schedule(["a"])
        clock.advance(by: .seconds(1))
        schedule.schedule(["b"])
        check(schedule.isWaiting, "one check waiting")
        clock.advance(by: .milliseconds(1499))
        check(runs.isEmpty, "a newer switch-off starts the delay over")
        clock.advance(by: .milliseconds(1))
        check(runs.count == 1 && runs[0].0 == ["a", "b"], "one check, 1.5 s after the last switch-off, over both")
        check(schedule.isCurrent(runs[0].1), "its result is current")
        schedule.schedule(["c"])
        check(!schedule.isCurrent(runs[0].1), "a result arriving after a newer check was scheduled is stale")
        schedule.cancel()
        clock.advance(by: .seconds(5))
        check(runs.count == 1 && !schedule.isWaiting, "cancel drops the waiting check")
        schedule.schedule(["d"])
        clock.advance(by: .seconds(2))
        check(runs.last?.0 == ["d"], "keys of a cancelled check are not carried over")
    }
}
