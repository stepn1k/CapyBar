import CapyBarCore
import CoreGraphics
import Foundation

/// MenuBarAgent's bar as a folded icon sees it: the slot press, the arrow and the item that
/// is drawn once the arrow expands.
private final class FoldedBar: FoldedEnvironment {
    var sameApp = true
    var slot: SlotPress = .pressed(CGRect(x: 905, y: 4, width: 66, height: 24))
    /// The menu window the slot press shows; empty when it shows nothing.
    var slotMenu: Set<CGWindowID> = [99]
    var hasArrow = true
    var isExpanded = false
    var expandFails = false
    /// The item drawn once the arrow is expanded; nil when it never shows.
    var drawnItem: MenuBarItem? = MenuBarItem(bundleID: "com.example.folded", pid: 4242, index: 0, label: "Folded")
    var pressOutcome: PressOutcome = .finished(.accessibility)
    /// The bar collapses while the menu is open (an app switch, or the user).
    var collapsesDuringPress = false

    private(set) var slotPresses = 0
    private(set) var arrowPresses: [Bool] = []
    private(set) var itemPresses: [(MenuBarItem, Bool)] = []
    private(set) var closedWaits: [Set<CGWindowID>] = []

    func isSameApp(_ target: FoldedTarget) -> Bool { sameApp }
    func windowSnapshot(_ pid: pid_t) -> Set<CGWindowID> { [1] }

    func pressSlot(_ target: FoldedTarget) -> SlotPress {
        slotPresses += 1
        return slot
    }

    func menuWindows(
        _ pid: pid_t, anchor: CGRect, excluding: Set<CGWindowID>, timeout: TimeInterval
    )
        -> Set<CGWindowID>
    { slotMenu.subtracting(excluding) }

    func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t) { closedWaits.append(windows) }

    func pressOverflow(pid: pid_t, expanded: Bool) -> OverflowPress {
        guard hasArrow else { return .notFound }
        guard isExpanded == expanded else { return .otherState }
        arrowPresses.append(expanded)
        if expandFails, !expanded {
            isExpanded = true  // the error came back, but the bar expanded anyway
            return .failed
        }
        isExpanded.toggle()
        return .pressed
    }

    func waitForExpandedItem(_ target: FoldedTarget, timeout: TimeInterval) -> MenuBarItem? {
        isExpanded ? drawnItem : nil
    }

    func press(_ item: MenuBarItem, secondary: Bool) -> PressOutcome {
        itemPresses.append((item, secondary))
        if collapsesDuringPress { isExpanded = false }
        return pressOutcome
    }
}

@MainActor
func foldedOpenerTests() {
    let target = FoldedTarget(bundleID: "com.example.folded", pid: 4242, item: nil)
    func run(_ bar: FoldedBar, secondary: Bool = false) -> FoldedResult {
        FoldedOpener.run(target, secondary: secondary, env: bar)
    }

    section("FoldedOpener: the arrow expands, the drawn item is pressed")
    do {
        let bar = FoldedBar()
        let result = run(bar)
        check(
            result == FoldedResult(route: .expand, press: .finished(.accessibility), ok: true), "route=expand ok=true")
        check(bar.itemPresses.count == 1 && bar.slotPresses == 0, "the drawn item is pressed, the slot never")
        check(bar.arrowPresses == [false, true], "expanded once, collapsed once after the menu closed")
        check(!bar.isExpanded, "the bar is left as it was")
    }
    do {
        let bar = FoldedBar()
        bar.pressOutcome = .responded
        check(run(bar).ok, "a press the app answered with a window counts as opened")
        check(!bar.isExpanded, "collapsed after it")
    }
    do {
        let bar = FoldedBar()
        bar.collapsesDuringPress = true
        check(run(bar).ok, "the bar collapsed by itself while the menu was open")
        check(bar.arrowPresses == [false] && !bar.isExpanded, "so it is not pressed again, which would expand it")
    }
    do {
        // A toggle icon may have acted without a window: pressing it another way would act twice.
        let bar = FoldedBar()
        bar.pressOutcome = .noResponse
        let result = run(bar)
        check(!result.ok && result.press == .noResponse, "the drawn item didn't answer: ok=false")
        check(bar.slotPresses == 0 && bar.itemPresses.count == 1, "and it is never pressed again through the slot")
        check(!bar.isExpanded, "collapsed after a failed press too")
    }

    section("FoldedOpener: right click")
    do {
        let bar = FoldedBar()
        let result = run(bar, secondary: true)
        check(result.route == .expand && bar.itemPresses.first?.1 == true, "it right-clicks the expanded item")
        check(!bar.isExpanded, "and collapses the arrow")
    }
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        let result = run(bar, secondary: true)
        check(result == FoldedResult(route: .expand, press: .notDrawn, ok: false), "never drawn: ok=false")
        check(bar.slotPresses == 0, "no slot press: AXPress opens the left-click menu")
    }

    section("FoldedOpener: never drawn, the slot press")
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        let result = run(bar)
        check(result == FoldedResult(route: .slot, ok: true), "route=slot ok=true")
        check(bar.arrowPresses == [false, true] && !bar.isExpanded, "the arrow was collapsed first")
        check(bar.closedWaits == [[99]], "the loan lasts until that menu closes")
        check(bar.itemPresses.isEmpty, "no item was pressed")
    }
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        bar.slotMenu = []
        let result = run(bar)
        check(result == FoldedResult(route: .slot, press: .responded, ok: true), "delivered, no menu: done")
        check(bar.slotPresses == 1, "pressed once")
    }
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        bar.slotMenu = [1]
        check(
            run(bar) == FoldedResult(route: .slot, press: .responded, ok: true),
            "a window that was there before the press is not the menu")
    }
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        bar.slot = .refused
        check(run(bar) == FoldedResult(route: .slot, ok: false), "the slot refuses: ok=false, the note follows")
    }
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        bar.slot = .notFound
        check(
            run(bar) == FoldedResult(route: .expand, press: .notDrawn, ok: false),
            "no slot element either: route=expand ok=false")
    }

    section("FoldedOpener: no arrow, or it fails")
    do {
        let bar = FoldedBar()
        bar.hasArrow = false
        let result = run(bar)
        check(result == FoldedResult(route: .slot, ok: true), "no arrow: the slot press opens the menu")
        check(bar.itemPresses.isEmpty, "nothing else is pressed")
    }
    do {
        let bar = FoldedBar()
        bar.hasArrow = false
        bar.slot = .notFound
        check(run(bar) == FoldedResult(route: .none, ok: false), "neither an arrow nor a slot: route=none")
    }
    do {
        let bar = FoldedBar()
        bar.expandFails = true
        let result = run(bar)
        check(!bar.isExpanded && bar.itemPresses.isEmpty, "the bar is collapsed in case it expanded anyway")
        check(result == FoldedResult(route: .slot, ok: true), "then the slot press")
    }
    do {
        let bar = FoldedBar()
        bar.sameApp = false
        let result = run(bar)
        check(result == FoldedResult(route: .none, ok: false), "the pid belongs to another app now")
        check(bar.slotPresses == 0 && bar.arrowPresses.isEmpty, "nothing is pressed")
    }

    section("FoldedOpener: the arrow the user expanded")
    do {
        let bar = FoldedBar()
        bar.isExpanded = true
        let result = run(bar)
        check(result.route == .expand && result.ok, "the drawn item is pressed")
        check(bar.arrowPresses.isEmpty && bar.isExpanded, "the arrow is left expanded: the user's to collapse")
    }
    do {
        let bar = FoldedBar()
        bar.drawnItem = nil
        bar.isExpanded = true
        _ = run(bar)
        check(bar.arrowPresses.isEmpty && bar.isExpanded, "not collapsed after a failure either")
    }
}

@MainActor
func foldDetectionTests() {
    // Measured on macOS 27.3: « at (953.5,1 18×30), folded slots end at its right edge.
    let arrow = CGRect(x: 953.5, y: 1, width: 18, height: 30)
    let folded = [CGRect(x: 876, y: 4, width: 95, height: 24), CGRect(x: 823, y: 0, width: 147, height: 33)]
    let drawn = CGRect(x: 977, y: 4, width: 24, height: 24)

    section("MenuBarScanner.isFolded")
    check(MenuBarScanner.isFolded(slots: folded, arrow: arrow, arrowExpanded: false), "slots ending at « are folded")
    check(!MenuBarScanner.isFolded(slots: [drawn], arrow: arrow, arrowExpanded: false), "a drawn icon is not")
    check(
        !MenuBarScanner.isFolded(slots: [folded[0], drawn], arrow: arrow, arrowExpanded: false),
        "an app with one icon drawn is not folded")
    check(!MenuBarScanner.isFolded(slots: folded, arrow: arrow, arrowExpanded: true), "not while « is expanded")
    check(!MenuBarScanner.isFolded(slots: folded, arrow: nil, arrowExpanded: false), "no « at all: not folded")
    check(!MenuBarScanner.isFolded(slots: [], arrow: arrow, arrowExpanded: false), "no slot: not folded")

    section("FoldWatch")
    var watch = FoldWatch()
    check(!watch.read(true) && !watch.read(true), "two folded reads are not enough")
    check(!watch.read(false), "a drawn read starts over")
    check(!watch.read(true) && !watch.read(true) && watch.read(true), "three in a row: folded")
}

/// An Accessibility element in MenuBarAgent's windows: owner, identifier and children.
private final class BarNode: Equatable {
    let pid: pid_t?
    let id: String?
    let kids: [BarNode]
    init(_ pid: pid_t?, id: String? = nil, _ kids: [BarNode] = []) {
        self.pid = pid
        self.id = id
        self.kids = kids
    }
    static func == (lhs: BarNode, rhs: BarNode) -> Bool { lhs === rhs }
}

@MainActor
func agentBarTests() {
    let agent: pid_t = 1
    let folded: pid_t = 100
    let other: pid_t = 200
    let arrowID = MenuBarScanner.overflowIdentifier

    func read(
        _ windows: [BarNode], target: pid_t = folded, frameless: [BarNode] = []
    ) -> (bar: MenuBarScanner.AgentBar<BarNode>?, opened: [pid_t?]) {
        var opened: [pid_t?] = []
        let bar = MenuBarScanner.agentBar(
            windows: windows, agentPID: agent, target: target,
            children: { node in
                opened.append(node.pid)
                return node.kids
            },
            pid: { $0.pid }, identifier: { $0.id },
            hasFrame: { node in !frameless.contains { $0 === node } })
        return (bar, opened)
    }

    // macOS 27.3: a window per Space or display; only the one with the slot groups is live.
    let foldedButton = BarNode(folded, [BarNode(folded)])
    let otherButton = BarNode(other)
    let liveArrow = BarNode(agent, id: arrowID + "-expanded")
    let staleArrow = BarNode(agent, id: arrowID)
    let stale = BarNode(agent, [BarNode(agent, id: "clock"), staleArrow])
    let live = BarNode(
        agent,
        [
            BarNode(agent, [BarNode(agent, [otherButton])]),
            BarNode(agent, [BarNode(agent, [foldedButton])]),
            liveArrow,
        ])

    section("MenuBarScanner.agentBar")
    do {
        let (bar, opened) = read([stale, live])
        check(bar?.slots == [foldedButton], "finds the app's own element in its slot group")
        check(bar?.overflow?.node === liveArrow, "takes the arrow of the live window, not a stale copy first in line")
        check(bar?.overflow?.isExpanded == true, "reads the state from the identifier")
        check(!opened.contains(folded) && !opened.contains(other), "never opens an app's element")
    }
    do {
        // Seen live on 27.3: every copy lists the slot elements, only the live one with frames.
        let staleButton = BarNode(folded)
        let staleOther = BarNode(other)
        let copy = BarNode(
            agent,
            [BarNode(agent, [BarNode(agent, [staleOther])]), BarNode(agent, [staleButton]), staleArrow])
        let (bar, _) = read([copy, live], frameless: [staleButton, staleOther])
        check(bar?.slots == [foldedButton], "skips a stale copy whose slot elements have no frame")
        check(bar?.overflow?.node === liveArrow, "takes the arrow of the window whose slots have frames")
    }
    do {
        let (bar, _) = read([stale, live], target: 300)
        check(bar?.slots.isEmpty == true, "an app without a slot has no element to press")
        check(bar?.overflow?.node === liveArrow, "the arrow still comes from the window holding slots")
    }
    do {
        let (bar, _) = read([stale])
        check(bar != nil && bar?.overflow == nil, "only stale copies: no arrow to press")
    }
    do {
        let folding = BarNode(agent, [BarNode(agent, [BarNode(agent, [foldedButton])]), staleArrow])
        let (bar, _) = read([folding])
        check(bar?.overflow?.isExpanded == false, "the plain identifier means folded")
    }
    do {
        let nested = BarNode(agent, [BarNode(agent, [BarNode(agent, id: arrowID)]), BarNode(other)])
        let (bar, _) = read([nested])
        check(bar?.overflow == nil, "only a direct child of the window is the arrow")
    }
    do {
        var reads = 0
        let expired = MenuBarScanner.agentBar(
            windows: [stale, live], agentPID: agent, target: folded,
            isExpired: { reads >= 2 },
            children: { node in
                reads += 1
                return node.kids
            },
            pid: { $0.pid }, identifier: { $0.id })
        check(expired == nil, "out of time: nil")
    }
}
