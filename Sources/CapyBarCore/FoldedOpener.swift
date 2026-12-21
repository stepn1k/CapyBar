import AppKit
import ApplicationServices

/// How a folded icon's menu was reached, for `[event=open.folded route=… ok=…]`: the last
/// route tried, or none when neither could be tried.
package enum FoldedRoute: String, Sendable {
    /// The overflow arrow («) expanded, the drawn item pressed, the arrow collapsed again.
    case expand
    /// AXPress on the app's own element in its MenuBarAgent slot, when the item was never
    /// drawn: the menu opens at the folded spot.
    case slot
    case none
}

/// An app lent its switch whose icon macOS folded behind the overflow arrow.
package struct FoldedTarget: Sendable, Equatable {
    package let bundleID: String
    package let pid: pid_t
    /// The scanned item, if any: its label picks which of the app's icons to open. Nil for
    /// an app whose icons were never scanned: its first one opens.
    package let item: MenuBarItem?

    package init(bundleID: String, pid: pid_t, item: MenuBarItem?) {
        self.bundleID = bundleID
        self.pid = pid
        self.item = item
    }
}

package struct FoldedResult: Sendable, Equatable {
    package let route: FoldedRoute
    /// How the press of the expanded item ended; nil on the other routes.
    package let press: PressOutcome?
    package let ok: Bool

    package init(route: FoldedRoute, press: PressOutcome? = nil, ok: Bool) {
        self.route = route
        self.press = press
        self.ok = ok
    }
}

/// A press on the app's element in its slot.
package enum SlotPress: Equatable, Sendable {
    /// No element of the app in MenuBarAgent's live window.
    case notFound
    /// Delivered (a timeout counts: the app is busy tracking its menu); the element's frame.
    case pressed(CGRect)
    /// The element refused the press.
    case refused
}

/// A press on the live overflow arrow.
package enum OverflowPress: Equatable, Sendable {
    case pressed
    /// The arrow was not in the state asked for (the user, or an app switch, changed it).
    case otherState
    case notFound
    /// The press returned an error: the bar may have changed anyway.
    case failed
}

/// The system operations `FoldedOpener.run` needs; tests script them.
package protocol FoldedEnvironment: AnyObject {
    func isSameApp(_ target: FoldedTarget) -> Bool
    func windowSnapshot(_ pid: pid_t) -> Set<CGWindowID>
    func pressSlot(_ target: FoldedTarget) -> SlotPress
    /// New menu or popover windows of `pid`, waiting up to `timeout` for one.
    func menuWindows(
        _ pid: pid_t, anchor: CGRect, excluding: Set<CGWindowID>, timeout: TimeInterval
    )
        -> Set<CGWindowID>
    func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t)
    /// Presses the overflow arrow of MenuBarAgent's live window, only while it is expanded
    /// (`expanded` true) or folded (false).
    func pressOverflow(pid: pid_t, expanded: Bool) -> OverflowPress
    /// Waits up to `timeout` for the app's item to be drawn where a hit test finds it.
    func waitForExpandedItem(_ target: FoldedTarget, timeout: TimeInterval) -> MenuBarItem?
    /// Presses a drawn item like any revealed one (`ItemPresser.run`), until its menu closes.
    func press(_ item: MenuBarItem, secondary: Bool) -> PressOutcome
}

/// Opens the menu of an icon macOS folded behind the overflow arrow (`«`) while its app is
/// lent its switch. Measured on macOS 27.3:
///
/// 1. The arrow is expanded: folded items are drawn left of the notch within about 0.1 s,
///    where the user sees which icon opens, and the item is pressed like any lent one. The
///    bar stays expanded until pressed again (or an app switch), so CapyBar collapses it on
///    every path after it expanded it, and only while it is still expanded. An arrow the
///    user expanded is left as it is.
/// 2. Only when the item is never drawn (or there is no arrow): the app's own element in its
///    MenuBarAgent slot takes AXPress and opens its menu at the folded spot. The call blocks
///    while the menu tracks, so it gets a short timeout, and a timeout counts as delivered.
///    A delivered press is never repeated, menu or not: an icon that acts on a click (a
///    toggle) would act again. A right click has no Accessibility form and skips it.
///
/// An item that was drawn and pressed is never pressed again another way, for the same reason.
/// Runs on the press queue: it blocks while the menu is open.
package enum FoldedOpener {
    /// AX messaging timeout for the slot press. The press itself is delivered at once; the
    /// reply waits for the menu to close (it timed out after 1.5–1.9 s in the probe).
    static let slotPressTimeout: Float = 0.5
    /// How long the menu has to show after the slot press.
    static let slotMenuTimeout: TimeInterval = 0.75
    /// How long the item has to be drawn after the arrow expands (about 0.1 s measured).
    static let expandTimeout: TimeInterval = 1.0
    /// AX messaging timeout for a press on the arrow; it returns in about 0.1 s.
    static let overflowPressTimeout: Float = 0.5

    package static func run(_ target: FoldedTarget, secondary: Bool, env: some FoldedEnvironment) -> FoldedResult {
        guard env.isSameApp(target) else { return FoldedResult(route: .none, ok: false) }
        var expanded = false
        var expandedHere = false
        switch env.pressOverflow(pid: target.pid, expanded: false) {
        case .pressed:
            expanded = true
            expandedHere = true
        case .otherState:
            // Already expanded by the user: theirs to collapse.
            expanded = true
        case .failed:
            // The bar may have expanded anyway: put it back, then try the slot.
            _ = env.pressOverflow(pid: target.pid, expanded: true)
        case .notFound:
            break
        }
        if expanded {
            let item = env.waitForExpandedItem(target, timeout: expandTimeout)
            let outcome = item.map { env.press($0, secondary: secondary) }
            if expandedHere { _ = env.pressOverflow(pid: target.pid, expanded: true) }
            if let outcome {
                let ok: Bool
                switch outcome {
                case .finished, .responded: ok = true
                default: ok = false
                }
                return FoldedResult(route: .expand, press: outcome, ok: ok)
            }
        }
        let missed = FoldedResult(route: expanded ? .expand : .none, press: expanded ? .notDrawn : nil, ok: false)
        guard !secondary else { return missed }
        let before = env.windowSnapshot(target.pid)
        switch env.pressSlot(target) {
        case .pressed(let frame):
            let menu = env.menuWindows(target.pid, anchor: frame, excluding: before, timeout: slotMenuTimeout)
            guard !menu.isEmpty else {
                // Delivered, and no menu: an icon that acts on a click has acted.
                return FoldedResult(route: .slot, press: .responded, ok: true)
            }
            env.waitUntilClosed(menu, pid: target.pid)
            return FoldedResult(route: .slot, ok: true)
        case .refused:
            return FoldedResult(route: .slot, ok: false)
        case .notFound:
            return missed
        }
    }
}

final class SystemFoldedEnvironment: FoldedEnvironment {
    private let preferred: PressMethod

    init(preferred: PressMethod) {
        self.preferred = preferred
    }

    func isSameApp(_ target: FoldedTarget) -> Bool { AppIdentity.isRunning(target.bundleID, pid: target.pid) }

    func windowSnapshot(_ pid: pid_t) -> Set<CGWindowID> { ItemPresser.windowIDs(of: pid) }

    func pressSlot(_ target: FoldedTarget) -> SlotPress {
        let slots = MenuBarScanner.agentBar(pid: target.pid)?.slots ?? []
        // A scanned item is pressed only by its label, so another icon of the same app is
        // never opened in its place; a single slot needs no label.
        let element =
            target.item?.label.flatMap { label in slots.first { MenuBarScanner.label(of: $0) == label } }
            ?? (target.item == nil || slots.count == 1 ? slots.first : nil)
        guard let element, let frame = MenuBarScanner.frame(of: element) else { return .notFound }
        AXUIElementSetMessagingTimeout(element, FoldedOpener.slotPressTimeout)
        switch AXUIElementPerformAction(element, kAXPressAction as CFString) {
        case .success, .cannotComplete: return .pressed(frame)
        default: return .refused
        }
    }

    func menuWindows(
        _ pid: pid_t, anchor: CGRect, excluding: Set<CGWindowID>, timeout: TimeInterval
    )
        -> Set<CGWindowID>
    {
        ItemPresser.waitForMenuWindows(of: pid, anchor: anchor, excluding: excluding, timeout: timeout)
    }

    func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t) { ItemPresser.waitUntilClosed(windows, pid: pid) }

    func pressOverflow(pid: pid_t, expanded: Bool) -> OverflowPress {
        guard let arrow = MenuBarScanner.agentBar(pid: pid)?.overflow else { return .notFound }
        guard arrow.isExpanded == expanded else { return .otherState }
        AXUIElementSetMessagingTimeout(arrow.node, FoldedOpener.overflowPressTimeout)
        return AXUIElementPerformAction(arrow.node, kAXPressAction as CFString) == .success ? .pressed : .failed
    }

    func waitForExpandedItem(_ target: FoldedTarget, timeout: TimeInterval) -> MenuBarItem? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let item = target.item ?? MenuBarScanner.items(pid: target.pid, bundleID: target.bundleID).first
            if let item, let element = ItemPresser.resolve(item), let frame = MenuBarScanner.frame(of: element),
                ItemPresser.isInMenuBar(frame), ItemPresser.hitTest(element, frame: frame) == .item
            {
                return item
            }
            if Date() >= deadline { return nil }
            Thread.sleep(forTimeInterval: ItemPresser.drawPollInterval)
        }
    }

    func press(_ item: MenuBarItem, secondary: Bool) -> PressOutcome {
        ItemPresser.run(
            item, preferred: preferred, secondary: secondary, oneDeliveredPress: true, env: SystemPressEnvironment())
    }
}
