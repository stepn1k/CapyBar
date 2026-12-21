import CapyBarCore
import Foundation

@MainActor
func menuBarAgentWatchTests() {
    section("MenuBarAgentWatch")
    do {
        var watch = MenuBarAgentWatch(currentPID: 100)
        check(!watch.observe(100), "same MenuBarAgent: nothing to check")
        check(!watch.observe(nil), "MenuBarAgent gone for a moment: wait for the next one")
        check(watch.observe(200), "new MenuBarAgent: check the list again")
        check(!watch.observe(200), "only once per new MenuBarAgent")
        var late = MenuBarAgentWatch(currentPID: nil)
        check(late.observe(300), "first MenuBarAgent after none at launch: check")
        check(!late.observe(300), "and only once")
    }
    do {
        var signalled: [pid_t] = []
        let terminate: (pid_t) -> Bool = {
            signalled.append($0)
            return true
        }
        check(
            MenuBarAgentWatch.restart(currentPID: { 100 }, terminate: terminate) == 100 && signalled == [100],
            "restart: the running MenuBarAgent is signalled")
        signalled = []
        check(
            MenuBarAgentWatch.restart(currentPID: { nil }, terminate: terminate) == nil && signalled.isEmpty,
            "restart: no MenuBarAgent, nothing signalled")
        check(
            MenuBarAgentWatch.restart(currentPID: { 0 }, terminate: terminate) == nil && signalled.isEmpty,
            "restart: pid 0 is never signalled")
        var answers: [pid_t?] = [100, 200]
        check(
            MenuBarAgentWatch.restart(currentPID: { answers.removeFirst() }, terminate: terminate) == nil
                && signalled.isEmpty,
            "restart: a pid that changed right before the signal isn't signalled")
        check(
            MenuBarAgentWatch.restart(currentPID: { 100 }, terminate: { _ in false }) == nil,
            "restart: a failed signal reports nothing restarted")
    }
}
