import CapyBarCore
import CoreGraphics
import Foundation

/// Not actor-isolated: the real environment runs on the press queue, so this one
/// matches that shape and is used from one test at a time.
final class ScriptedEnvironment: PressEnvironment {
    var sameApp = true
    var drawn: DrawnItem? = DrawnItem(frame: CGRect(x: 900, y: 4, width: 30, height: 24))
    /// With `drawn` nil: the icon settled but a window lies over it.
    var covered = false
    /// Results of successive AXPress calls: (success, seconds the call blocked).
    var axResults: [(Bool, TimeInterval)] = []
    /// Answers successive menu-window queries; gets (query number, timeout).
    var menuWindowScript: (Int, TimeInterval) -> Set<CGWindowID> = { _, _ in [] }
    var safePoint: CGPoint? = CGPoint(x: 915, y: 16)

    private(set) var axPresses = 0
    private(set) var clicks: [CGPoint] = []
    private(set) var secondaryClicks: [CGPoint] = []
    private(set) var closedWaits: [Set<CGWindowID>] = []
    private var menuQueries = 0

    func isSameApp(_ item: MenuBarItem) -> Bool { sameApp }
    func waitUntilDrawn(_ item: MenuBarItem) -> DrawResult {
        if let drawn { return .drawn(drawn) }
        return covered ? .covered : .missing
    }

    func axPress(_ drawn: DrawnItem) -> (success: Bool, elapsed: TimeInterval) {
        defer { axPresses += 1 }
        return axResults.indices.contains(axPresses) ? axResults[axPresses] : (true, 0.01)
    }

    var windows: Set<CGWindowID> = [1, 2]
    func windowSnapshot(_ pid: pid_t) -> Set<CGWindowID> { windows }

    func menuWindows(
        _ pid: pid_t, anchor: CGRect, excluding: Set<CGWindowID>, timeout: TimeInterval
    )
        -> Set<CGWindowID>
    {
        defer { menuQueries += 1 }
        return menuWindowScript(menuQueries, timeout).subtracting(excluding)
    }

    func safeClickPoint(_ item: MenuBarItem) -> CGPoint? { safePoint }
    func click(at point: CGPoint, secondary: Bool) -> Bool {
        if secondary { secondaryClicks.append(point) } else { clicks.append(point) }
        return true
    }
    func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t) { closedWaits.append(windows) }

    // In place (hidden item, not drawn)
    /// Result of the in-place press: (success, seconds it blocked).
    var inPlaceResult: (Bool, TimeInterval) = (true, 0.01)
    /// Whether the app is in front before the press.
    var frontmost = false
    /// What showed after the in-place press; gets the timeout it was asked with.
    var shownScript: (TimeInterval) -> ShownAfterPress = { _ in .nothing }
    private(set) var inPlacePresses = 0
    private(set) var shownTimeouts: [TimeInterval] = []
    /// The `wasFrontmost` each look was given.
    private(set) var shownFrontmost: [Bool] = []

    func pressInPlace(_ item: MenuBarItem) -> (success: Bool, elapsed: TimeInterval) {
        inPlacePresses += 1
        return inPlaceResult
    }
    func isFrontmost(_ pid: pid_t) -> Bool { frontmost }
    func shownAfterPress(
        _ pid: pid_t, excluding: Set<CGWindowID>, wasFrontmost: Bool, timeout: TimeInterval
    ) -> ShownAfterPress {
        shownTimeouts.append(timeout)
        shownFrontmost.append(wasFrontmost)
        let new = windows.subtracting(excluding)
        if !new.isEmpty { return .windows(new) }
        return shownScript(timeout)
    }
}

@MainActor
func presserTests() {
    let item = MenuBarItem(bundleID: "com.example.app", pid: 4242, index: 0, label: "Example")
    let menu: Set<CGWindowID> = [99]

    section("ItemPresser: basic outcomes")
    do {
        let env = ScriptedEnvironment()
        env.sameApp = false
        check(
            ItemPresser.run(item, preferred: .accessibility, env: env) == .notDrawn && env.axPresses == 0,
            "pid now belongs to another app: nothing is pressed")
    }
    do {
        let env = ScriptedEnvironment()
        env.drawn = nil
        check(
            ItemPresser.run(item, preferred: .accessibility, env: env) == .notDrawn && env.axPresses == 0,
            "item never drawn after reveal: nothing is pressed")
    }
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { query, _ in query == 0 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(outcome == .finished(.accessibility), "AXPress opens a popover: finished via Accessibility")
        check(env.closedWaits == [menu] && env.clicks.isEmpty, "waits for that popover to close, never clicks")
    }

    do {
        let env = ScriptedEnvironment()
        let outcome = ItemPresser.run(item, preferred: .accessibility, oneDeliveredPress: true, env: env)
        check(
            outcome == .responded && env.axPresses == 1 && env.clicks.isEmpty,
            "one delivered press (folded icon): nothing shown counts as responded, no click after")
    }
    do {
        let env = ScriptedEnvironment()
        env.axResults = [(false, 0.01)]
        let outcome = ItemPresser.run(item, preferred: .accessibility, oneDeliveredPress: true, env: env)
        check(
            env.clicks.count == 1 && outcome == .noResponse,
            "one delivered press: a refused AXPress still falls back to a click")
    }

    section("ItemPresser: menus that block AXPress")
    do {
        let env = ScriptedEnvironment()
        env.axResults = [(true, 2.0)]
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(
            outcome == .finished(.accessibility) && env.clicks.isEmpty,
            "NSMenu tracked and closed (AXPress blocked 2 s): finished, no click")
    }
    do {
        let env = ScriptedEnvironment()
        env.axResults = [(false, 60.0)]
        env.menuWindowScript = { _, _ in menu }  // the menu is still open
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(outcome == .finished(.accessibility), "menu open longer than the 60 s timeout: still finished")
        check(env.clicks.isEmpty, "and no click lands on the open menu (it would close it)")
        check(env.closedWaits == [menu], "waits for the user to close it")
    }
    do {
        let env = ScriptedEnvironment()
        env.axResults = [(false, 60.0)]
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(
            outcome == .noResponse && env.clicks.isEmpty,
            "hung app (timeout, nothing on screen): no response, no click"
        )
    }
    do {
        let env = ScriptedEnvironment()
        env.axResults = [(true, 0.5)]
        env.menuWindowScript = { query, timeout in query == 0 && timeout <= 0.1 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(
            outcome == .finished(.accessibility) && env.closedWaits == [menu],
            "slow app opens a popover (AXPress 0.5 s): waits for the popover, not re-hidden early")
    }

    do {
        let env = ScriptedEnvironment()
        env.axResults = [(false, 0.5)]
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(outcome == .noResponse, "slow AXPress failure with nothing on screen is not counted as success")
        check(env.clicks.isEmpty, "and is not followed by a second press")
    }

    section("ItemPresser: click fallback")
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { query, _ in query >= 2 ? menu : [] }  // opens only after the click
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(outcome == .finished(.click), "app ignores AXPress: the click opens it")
        check(env.clicks == [CGPoint(x: 915, y: 16)], "exactly one click, at the safe point")
    }
    do {
        let env = ScriptedEnvironment()
        env.axResults = [(false, 0.01)]
        env.safePoint = nil
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(
            outcome == .noResponse && env.clicks.isEmpty,
            "no safe point (frame outside the bar or someone else's UI under it): never clicks")
    }
    do {
        let env = ScriptedEnvironment()
        // Nothing during AXPress's own wait; the popover shows up just before the click.
        env.menuWindowScript = { query, _ in query == 1 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(
            outcome == .finished(.accessibility) && env.clicks.isEmpty,
            "late popover from AXPress is not toggled shut by a click")
    }
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { query, _ in query == 1 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .click, env: env)
        check(outcome == .finished(.click) && env.axPresses == 0, "remembered method 'click' goes first")
    }
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { _, _ in [7] }  // some unrelated new window, visible from the start
        let outcome = ItemPresser.run(item, preferred: .click, env: env)
        check(env.clicks.count == 1, "remembered click: the first attempt is really made")
        check(outcome == .finished(.click), "the outcome belongs to that click, not to an earlier window")
    }
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { _, _ in [1] }  // only windows that already existed
        let outcome = ItemPresser.run(item, preferred: .accessibility, env: env)
        check(outcome == .noResponse, "windows that were open before the press do not count as its menu")
    }

    section("ItemPresser.isInMenuBar")
    let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let external = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
    check(
        ItemPresser.isInMenuBar(CGRect(x: 900, y: 4, width: 30, height: 24), displays: [laptop]),
        "status item at the top of the display")
    check(
        ItemPresser.isInMenuBar(CGRect(x: 2000, y: -196, width: 30, height: 24), displays: [laptop, external]),
        "status item on a second display placed higher")
    check(
        !ItemPresser.isInMenuBar(CGRect(x: 900, y: 200, width: 30, height: 24), displays: [laptop]),
        "item-sized frame in the middle of the screen is refused")
    check(
        !ItemPresser.isInMenuBar(CGRect(x: 100, y: 0, width: 800, height: 600), displays: [laptop]),
        "window-sized frame is refused")
    check(
        !ItemPresser.isInMenuBar(CGRect(x: 900, y: 4, width: 0, height: 24), displays: [laptop]),
        "zero-size frame is refused")
    check(
        !ItemPresser.isInMenuBar(CGRect(x: 5000, y: 4, width: 30, height: 24), displays: [laptop]),
        "frame off every display is refused")

    section("ItemPresser.isItem")
    do {
        // MenuBarAgent's window (macOS 27.2): two groups wrap each app's button. "agent."
        // names are MenuBarAgent's own elements.
        let kids: [String: [String]] = [
            "agent.window": ["agent.outer", "agent.neighbourOuter"],
            "agent.outer": ["agent.inner"],
            "agent.inner": ["item"],
            "agent.neighbourOuter": ["agent.neighbourInner"],
            "agent.neighbourInner": ["neighbour"],
            "item": ["label"],
            "frontBar": ["item"],  // never true, but proves an app's element is not opened
        ]
        let parents = ["label": "item", "item": "extras"]
        var opened: [String] = []
        func isItem(_ hit: String) -> Bool {
            ItemPresser.isItem(
                hit: hit, item: "item",
                isAgent: { $0.hasPrefix("agent.") },
                parent: { parents[$0] },
                children: { node in
                    opened.append(node)
                    return kids[node] ?? []
                })
        }
        check(isItem("item"), "the item answering for itself")
        check(isItem("label"), "an element inside the item")
        check(isItem("agent.outer"), "MenuBarAgent's outer group wrapping the item")
        check(isItem("agent.inner"), "MenuBarAgent's inner group wrapping the item")
        check(
            !isItem("agent.neighbourOuter"),
            "a neighbour MenuBarAgent draws at a hidden item's old spot, however wide, is not the item")
        check(!isItem("agent.window"), "the whole bar is not the item, though the item is in it")
        opened = []
        check(
            !isItem("frontBar") && opened.isEmpty,
            "the front app's menu bar at a hidden item's spot is not the item, and is not opened")
        opened = []
        _ = isItem("agent.window")
        check(opened.allSatisfy { $0.hasPrefix("agent.") }, "only MenuBarAgent's own elements are opened")
    }

    section("FrameSettle")
    do {
        let a = CGRect(x: 1026, y: 4, width: 24, height: 24)
        let b = CGRect(x: 1000, y: 4, width: 24, height: 24)
        var settle = FrameSettle()
        check(!settle.read(a) && !settle.read(a) && settle.read(a), "three equal drawn reads in a row settle")

        settle = FrameSettle()
        check(!settle.read(b) && !settle.read(a) && !settle.read(a), "a frame still moving starts the count over")
        check(settle.read(a), "…and settles on the third equal read")

        settle = FrameSettle()
        _ = settle.read(a)
        _ = settle.read(a)
        settle.missed()
        check(!settle.read(a) && !settle.read(a), "a read where the item is not drawn starts the count over")
        check(settle.read(a), "…so three new equal reads are needed")
    }

    section("ItemPresser.isWithin")
    do {
        // label → static text → item → menu bar
        let parents = ["label": "text", "text": "item", "item": "bar"]
        let parent = { (name: String) in parents[name] }
        check(ItemPresser.isWithin("item", "item", parent: parent), "the item itself")
        check(ItemPresser.isWithin("text", "item", parent: parent), "a child of the item")
        check(ItemPresser.isWithin("label", "item", parent: parent), "a grandchild of the item")
        check(!ItemPresser.isWithin("label", "bar", parent: parent), "three levels up is too far")
        check(!ItemPresser.isWithin("bar", "item", parent: parent), "the item's parent is not inside it")
        check(!ItemPresser.isWithin("other", "item", parent: parent), "an element with no parents")
    }

    section("ItemPresser: right click")
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { query, _ in query == 0 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, secondary: true, env: env)
        check(outcome == .finished(.click), "a right click that opens a menu: finished")
        check(
            env.secondaryClicks.count == 1 && env.clicks.isEmpty && env.axPresses == 0,
            "only the right click is sent, no left press on top of its menu")
        check(env.closedWaits == [menu], "waits for the right-click menu to close")
    }
    do {
        let env = ScriptedEnvironment()
        // Nothing for the right click (query 0) nor the late look (query 1); AXPress opens it.
        env.menuWindowScript = { query, _ in query == 2 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, secondary: true, env: env)
        check(
            outcome == .finished(.accessibility) && env.secondaryClicks.count == 1 && env.axPresses == 1,
            "an app that ignores right clicks opens its menu the usual way")
    }
    do {
        let env = ScriptedEnvironment()
        env.safePoint = nil
        // Query 0 is the look for a late menu before AXPress, query 1 follows AXPress.
        env.menuWindowScript = { query, _ in query == 1 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, secondary: true, env: env)
        check(
            outcome == .finished(.accessibility) && env.secondaryClicks.isEmpty,
            "no safe point: no right click is posted, Accessibility opens it")
    }
    do {
        let env = ScriptedEnvironment()
        env.menuWindowScript = { query, _ in query == 1 ? menu : [] }
        let outcome = ItemPresser.run(item, preferred: .accessibility, secondary: true, env: env)
        check(
            outcome == .finished(.click) && env.axPresses == 0,
            "right-click menu that opens late is not pressed again on top")
    }

    section("ItemPresser: in place (hidden item, not drawn)")
    do {
        let env = ScriptedEnvironment()
        env.shownScript = { _ in .windows(menu) }
        check(ItemPresser.runInPlace(item, env: env) == .opened, "a popover shows: opened")
        check(env.closedWaits == [menu], "waits for it to close")
        check(env.inPlacePresses == 1 && env.axPresses == 0 && env.clicks.isEmpty, "one in-place press, no click")
    }
    do {
        let env = ScriptedEnvironment()
        env.inPlaceResult = (true, 2.0)
        check(ItemPresser.runInPlace(item, env: env) == .opened, "a press that blocked tracked a menu: opened")
        check(env.shownTimeouts == [0.1], "after a blocked press only a quick look")
        check(env.inPlacePresses == 1, "never pressed twice")
    }
    do {
        let env = ScriptedEnvironment()
        env.inPlaceResult = (false, 60)
        check(ItemPresser.runInPlace(item, env: env) == .noResponse, "blocked and failed: the app hangs")
        check(env.inPlacePresses == 1, "a hung app is not pressed again")
    }
    do {
        let env = ScriptedEnvironment()
        guard case .nothingShown(let snapshot) = ItemPresser.runInPlace(item, env: env) else {
            return check(false, "nothing shows: needs drawing first")
        }
        check(env.shownTimeouts == [1.0] && env.inPlacePresses == 1, "waits the open timeout once, one press")
        check(env.closedWaits.isEmpty, "nothing to wait for")
        env.windows.insert(99)
        let late = ItemPresser.run(item, preferred: .accessibility, after: snapshot, env: env)
        check(
            late == .finished(.accessibility) && env.closedWaits == [menu],
            "a late popover is tracked through the reveal")
        check(env.inPlacePresses == 1 && env.axPresses == 0 && env.clicks.isEmpty, "one press total for a late window")
    }
    do {
        let env = ScriptedEnvironment()
        env.inPlaceResult = (false, 0.01)
        guard case .nothingShown(let snapshot) = ItemPresser.runInPlace(item, env: env) else {
            return check(false, "the press failed at once: nothing shown")
        }
        env.menuWindowScript = { _, _ in menu }
        let retry = ItemPresser.run(item, preferred: .click, after: snapshot, env: env)
        check(retry == .finished(.click) && env.clicks.count == 1, "a genuine miss still gets its revealed click")
        check(env.shownTimeouts == [0, 0], "no waiting after a failed press or for the late check")
    }
    do {
        let env = ScriptedEnvironment()
        guard case .nothingShown(let snapshot) = ItemPresser.runInPlace(item, env: env) else {
            return check(false, "the first press is still pending")
        }
        env.shownScript = { _ in .activated }
        env.drawn = nil
        let result = ItemPresser.run(item, preferred: .click, after: snapshot, env: env)
        check(
            result == .responded && env.clicks.isEmpty && env.axPresses == 0,
            "a late activation counts even if the icon never fits, and teaches no press method")
    }
    do {
        let env = ScriptedEnvironment()
        env.shownScript = { _ in .activated }
        check(ItemPresser.runInPlace(item, env: env) == .opened, "the app came to the front: opened")
    }
    do {
        let env = ScriptedEnvironment()
        env.frontmost = true
        guard case .nothingShown(let snapshot) = ItemPresser.runInPlace(item, env: env) else {
            return check(false, "an app already in front shows nothing yet")
        }
        _ = ItemPresser.run(item, preferred: .accessibility, after: snapshot, env: env)
        check(
            env.shownFrontmost == [true, true],
            "the late check knows the app was already in front, so being in front isn't taken as opened")
    }
    do {
        let env = ScriptedEnvironment()
        env.sameApp = false
        check(ItemPresser.runInPlace(item, env: env) == .gone, "pid now belongs to another app: gone")
        check(env.inPlacePresses == 0, "and nothing is pressed")
    }

    section("ItemPresser: answers away from the menu bar")
    do {
        let env = ScriptedEnvironment()
        env.shownScript = { _ in .responded }
        check(ItemPresser.runInPlace(item, env: env) == .opened, "a launcher opens (Claude's Quick Entry): opened")
        check(env.closedWaits.isEmpty, "it is not waited for: it stays as long as the app wants")
        check(env.inPlacePresses == 1 && env.axPresses == 0 && env.clicks.isEmpty, "one press, no reveal press")
    }
    do {
        let env = ScriptedEnvironment()
        guard case .nothingShown(let snapshot) = ItemPresser.runInPlace(item, env: env) else {
            return check(false, "nothing within the open timeout")
        }
        env.shownScript = { _ in .responded }
        let late = ItemPresser.run(item, preferred: .click, after: snapshot, env: env)
        check(late == .responded, "the launcher shows up late: the reveal ends without a second press")
        check(
            env.axPresses == 0 && env.clicks.isEmpty && env.closedWaits.isEmpty,
            "no AXPress, no click that would close it, nothing waited for")
    }
    do {
        let env = ScriptedEnvironment()
        guard case .nothingShown(let snapshot) = ItemPresser.runInPlace(item, env: env) else {
            return check(false, "nothing within the open timeout")
        }
        env.shownScript = { _ in .responded }
        env.drawn = nil
        env.covered = true
        check(
            ItemPresser.run(item, preferred: .accessibility, after: snapshot, env: env) == .responded,
            "a late launcher that covers the revealed icon still counts as opened")
    }
    do {
        let env = ScriptedEnvironment()
        env.drawn = nil
        env.covered = true
        check(
            ItemPresser.run(item, preferred: .accessibility, env: env) == .covered,
            "a window lies over the revealed icon: covered, not 'not drawn'")
        check(env.axPresses == 0 && env.clicks.isEmpty, "and it is never pressed or clicked")
    }

    section("ItemHit")
    do {
        var asked = false
        let inWindow = { () -> Bool in
            asked = true
            return true
        }
        check(ItemHit(isItem: true, isAgent: false, isInWindow: inWindow) == .item, "the item itself")
        check(!asked, "the item needs no window check")
        check(
            ItemHit(isItem: false, isAgent: false, isInWindow: { true }) == .window,
            "an element of an app's window over the icon (Claude's Quick Entry)")
        check(
            ItemHit(isItem: false, isAgent: false, isInWindow: { false }) == .other,
            "the front app's menu bar at a not yet drawn icon's spot is in no window")
        asked = false
        check(
            ItemHit(isItem: false, isAgent: true, isInWindow: inWindow) == .other && !asked,
            "MenuBarAgent's own window (a neighbour at the old spot) is not a covering window")
    }

    section("DrawWatch")
    do {
        let a = CGRect(x: 1083, y: 4, width: 42, height: 26)
        let b = CGRect(x: 1040, y: 4, width: 42, height: 26)
        var watch = DrawWatch()
        check(!watch.read(.item(a)) && !watch.read(.item(a)) && watch.read(.item(a)), "drawn after three equal reads")

        watch = DrawWatch()
        _ = watch.read(.covered(a))
        _ = watch.read(.covered(a))
        check(!watch.isCovered, "two covered reads are not enough")
        check(!watch.read(.covered(a)) && watch.isCovered, "three covered reads at one place: covered, never drawn")

        _ = watch.read(.item(a))
        check(!watch.isCovered, "the window went away: no longer covered")
        check(!watch.read(.item(a)), "and drawing counts from the first uncovered read")

        watch = DrawWatch()
        _ = watch.read(.covered(a))
        _ = watch.read(.covered(b))
        _ = watch.read(.covered(a))
        check(!watch.isCovered, "an icon still moving under the window is not settled as covered")

        watch = DrawWatch()
        _ = watch.read(.covered(a))
        _ = watch.read(.covered(a))
        _ = watch.read(.covered(a))
        _ = watch.read(.missing)
        check(!watch.isCovered, "a look that finds nothing starts over")
    }

    section("MenuBarGeometry.isPressResponse")
    do {
        let bar = CGRect(x: 0, y: 0, width: 1512, height: 33)
        let external = CGRect(x: 1512, y: -200, width: 2560, height: 24)
        let bars = [bar, external]
        let cursor = 2_147_483_630
        func answers(_ frame: CGRect, layer: Int, alpha: Double = 1, bars: [CGRect] = bars) -> Bool {
            MenuBarGeometry.isPressResponse(frame, layer: layer, alpha: alpha, menuBars: bars, cursorLevel: cursor)
        }
        check(
            answers(CGRect(x: 0, y: 0, width: 1512, height: 982), layer: 1000),
            "Claude's Quick Entry: a level-1000 window covering the display (measured on 27.3)")
        check(
            answers(CGRect(x: 456, y: 300, width: 600, height: 120), layer: 101),
            "a pop-up level panel in the middle of the screen")
        check(
            answers(CGRect(x: 2500, y: 100, width: 600, height: 120), layer: 101),
            "a pop-up level panel on an external display")
        check(
            !answers(CGRect(x: 456, y: 300, width: 600, height: 400), layer: 3),
            "a floating utility panel is not an answer: it comes back whenever the app is activated")
        check(
            !answers(CGRect(x: 456, y: 300, width: 600, height: 400), layer: 0),
            "a normal window is not an answer (the app coming to the front is checked apart)")
        check(
            !answers(CGRect(x: 0, y: 0, width: 1512, height: 982), layer: cursor),
            "nothing at the cursor's level or above")
        check(
            !answers(CGRect(x: 0, y: 0, width: 1512, height: 982), layer: 1000, alpha: 0.01),
            "a nearly transparent overlay shows nothing")
        check(!answers(CGRect(x: 700, y: 300, width: 1, height: 1), layer: 101), "a 1 by 1 point window shows nothing")
        check(
            !answers(CGRect(x: 1083, y: 4, width: 42, height: 26), layer: 101),
            "a window inside the menu bar (an item of its own) is not an answer")
        check(
            answers(CGRect(x: 0, y: 0, width: 1512, height: 982), layer: 3),
            "a floating window covering the bar counts: it appeared with the press")
    }

    section("MenuBarGeometry.isShownWindow")
    do {
        let bar = CGRect(x: 0, y: 0, width: 1512, height: 30)
        let external = CGRect(x: 1512, y: -200, width: 2560, height: 24)
        let bars = [bar, external]
        check(
            MenuBarGeometry.isShownWindow(CGRect(x: 900, y: 31, width: 236, height: 258), alpha: 1, menuBars: bars),
            "a menu 1 pt below the bar")
        check(
            MenuBarGeometry.isShownWindow(CGRect(x: 800, y: 26, width: 300, height: 400), alpha: 1, menuBars: bars),
            "a popover whose arrow reaches 4 pt into a 30 pt bar")
        let notched = [CGRect(x: 0, y: 0, width: 1512, height: 33)]
        check(
            MenuBarGeometry.isShownWindow(CGRect(x: 938, y: 27, width: 270, height: 99), alpha: 1, menuBars: notched),
            "a popover whose arrow reaches 6 pt into the 33 pt bar of a Mac with a notch")
        check(
            MenuBarGeometry.isShownWindow(CGRect(x: 940, y: 28, width: 266, height: 96), alpha: 1, menuBars: notched),
            "the same popover once it settles")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 800, y: 14, width: 300, height: 400), alpha: 1, menuBars: bars),
            "a window starting in the bar's upper half is not something an item opened")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 800, y: 16, width: 300, height: 400), alpha: 1, menuBars: notched),
            "nor in the upper half of a taller bar")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 0, y: 0, width: 1512, height: 982), alpha: 1, menuBars: bars),
            "an overlay covering the bar is not a menu")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 900, y: 31, width: 1, height: 1), alpha: 1, menuBars: bars),
            "a 1 by 1 point window shows nothing")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 900, y: 31, width: 236, height: 258), alpha: 0.01, menuBars: bars),
            "a nearly transparent window shows nothing")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 900, y: 80, width: 236, height: 258), alpha: 1, menuBars: bars),
            "a window far below the bar is not what the item opened")
        check(
            MenuBarGeometry.isShownWindow(CGRect(x: 3000, y: -175, width: 236, height: 258), alpha: 1, menuBars: bars),
            "a menu under an external display's bar")
        check(
            !MenuBarGeometry.isShownWindow(CGRect(x: 3000, y: 31, width: 236, height: 258), alpha: 1, menuBars: [bar]),
            "a window under no bar is not a menu")
    }
    do {
        // External main display (macOS 27.2): the menu is listed off screen,
        // inside an on-screen window 75 points larger on every side whose top is above the screen.
        let bar = CGRect(x: 0, y: 0, width: 2560, height: 24)
        let menu = CGRect(x: 1200, y: 25, width: 236, height: 258)
        let listed = menu.insetBy(dx: -75, dy: -75)
        check(
            !MenuBarGeometry.isShownWindow(listed, alpha: 1, menuBars: [bar]), "the large listed window covers the bar")
        let shown = MenuBarGeometry.shownFrame(listed, offScreen: [CGRect(x: 0, y: 0, width: 2, height: 2), menu])
        check(shown == menu, "it is taken as the off-screen menu centred inside it")
        check(MenuBarGeometry.isShownWindow(shown, alpha: 1, menuBars: [bar]), "which hangs from the bar")
        let lopsided = CGRect(x: menu.minX - 10, y: menu.minY - 75, width: menu.width + 85, height: menu.height + 150)
        check(MenuBarGeometry.shownFrame(lopsided, offScreen: [menu]) == lopsided, "uneven margins: kept as is")
    }
}
