import AppKit
import ApplicationServices

public enum PressMethod: String, Sendable {
    case accessibility
    case click
}

public enum PressOutcome: Sendable, Equatable {
    /// The item's menu or popover opened and has been closed again by the user.
    case finished(PressMethod)
    /// The item's app is gone or the item never showed up after being revealed.
    case notDrawn
    /// Nothing opened, and a click was not safe or did not help.
    case noResponse
}

/// Baseline for one click, including the time spent revealing the icon.
public struct PressSnapshot: Sendable, Equatable {
    let windows: Set<CGWindowID>
    let wasFrontmost: Bool
}

/// How a press on a hidden item, where it is, ended (`ItemPresser.pressInPlace`).
public enum InPlaceOutcome: Sendable, Equatable {
    /// Its menu, popover or window showed (and has been closed again), or an NSMenu was
    /// tracked while the press blocked.
    case opened
    /// Nothing showed: the item needs to be drawn first (a popover never drawn since its app
    /// started, a SwiftUI window-style item that ignores AXPress).
    case nothingShown(PressSnapshot)
    /// The pid no longer belongs to the item's app.
    case gone
    /// The press blocked and failed: the app hangs. Not pressed again.
    case noResponse
}

/// What showed after a press on a hidden item.
package enum ShownAfterPress: Equatable, Sendable {
    /// New windows of the app that hang from a menu bar.
    case windows(Set<CGWindowID>)
    /// The app came to the front (it opened a window of its own).
    case activated
    case nothing
}

/// A revealed item as found in the menu bar: where it is, plus the system handle needed
/// to press it (nil in tests).
package struct DrawnItem {
    package let frame: CGRect
    let element: AXUIElement?

    package init(frame: CGRect) {
        self.init(frame: frame, element: nil)
    }

    init(frame: CGRect, element: AXUIElement?) {
        self.frame = frame
        self.element = element
    }
}

/// The system operations a press needs. `SystemPressEnvironment` does the real work;
/// tests script the answers to exercise every branch of `ItemPresser.run`.
package protocol PressEnvironment: AnyObject {
    /// The pid still belongs to the app the item was scanned from.
    func isSameApp(_ item: MenuBarItem) -> Bool
    func waitUntilDrawn(_ item: MenuBarItem) -> DrawnItem?
    func axPress(_ drawn: DrawnItem) -> (success: Bool, elapsed: TimeInterval)
    func windowSnapshot(_ pid: pid_t) -> Set<CGWindowID>
    /// New menu/popover windows of `pid`, waiting up to `timeout` for one to appear.
    func menuWindows(
        _ pid: pid_t, anchor: CGRect, excluding: Set<CGWindowID>, timeout: TimeInterval
    )
        -> Set<CGWindowID>
    func safeClickPoint(_ item: MenuBarItem) -> CGPoint?
    /// `secondary` is a right click.
    func click(at point: CGPoint, secondary: Bool) -> Bool
    func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t)
    /// AXPress on the item's element without requiring it to be drawn (a switched-off item
    /// keeps its element in the app's own `AXExtrasMenuBar`).
    func pressInPlace(_ item: MenuBarItem) -> (success: Bool, elapsed: TimeInterval)
    func isFrontmost(_ pid: pid_t) -> Bool
    /// Waits up to `timeout` for new windows of `pid` that hang from a menu bar
    /// (`MenuBarGeometry.isShownWindow`), or for the app to come to the front.
    func shownAfterPress(
        _ pid: pid_t, excluding: Set<CGWindowID>, wasFrontmost: Bool, timeout: TimeInterval
    ) -> ShownAfterPress
}

/// Counts reads of a revealing item's frame. It has settled once the same drawn frame
/// comes `equalRepeatsNeeded` more times in a row; a read where it is not drawn starts over.
package struct FrameSettle {
    private var last: CGRect?
    private var equalRepeats = 0

    package init() {}

    /// The item is drawn at `frame` on this read. Returns true once it has settled.
    package mutating func read(_ frame: CGRect) -> Bool {
        equalRepeats = (frame == last) ? equalRepeats + 1 : 0
        last = frame
        return equalRepeats >= ItemPresser.equalRepeatsNeeded
    }

    /// The item was not found or not drawn on this read.
    package mutating func missed() {
        last = nil
        equalRepeats = 0
    }
}

/// Opens another app's status item and waits until its menu closes.
///
/// Runs on its own serial queue: AXPress on an NSMenu-based item blocks until the menu
/// closes, which can take minutes, so it must never run on the main thread or on Swift's
/// cooperative pool. Polling happens only during an active press and stops by itself.
///
/// Safety: the synthetic click is the one place CapyBar uses its Accessibility grant to
/// act on the screen, and the coordinates come from the target app itself. Before
/// clicking we therefore re-read the frame, require it to sit inside the menu bar, and
/// hit-test that the element under the point is the item itself.
public final class ItemPresser: Sendable {

    /// Covers MenuBarAgent applying a list change (about 1 s) before the item is drawn.
    static let drawTimeout: TimeInterval = 2.5
    /// Reads that must repeat the previous frame: two repeats, so three equal reads in
    /// a row, mean the reveal animation has settled.
    static let equalRepeatsNeeded = 2
    static let openTimeout: TimeInterval = 1.0
    /// Second look for a popover after a slow (blocking) press.
    static let quickLook: TimeInterval = 0.1
    /// A press that blocked at least this long tracked a menu (NSMenu blocks AXPress).
    static let menuTrackingThreshold: TimeInterval = 0.3
    /// Upper bound for keeping an item revealed while its menu stays open.
    static let closeTimeout: TimeInterval = 120
    static let pressMessagingTimeout: Float = 60
    /// A status item is at most this tall/wide; anything bigger is not a menu bar item.
    static let maxItemSize = CGSize(width: 400, height: 48)
    /// How far below a display's top edge a status item may start.
    static let menuBarTopTolerance: CGFloat = 8
    /// A popover window hangs at most this far under its item…
    static let popoverVerticalSlack: CGFloat = 24
    /// …and its item lies at most this far beyond the popover's sides.
    static let popoverHorizontalSlack: CGFloat = 200
    static let drawPollInterval: TimeInterval = 0.05
    static let closePollInterval: TimeInterval = 0.3
    /// Lets the window server take the mouse-up before the cursor is moved back.
    static let clickSettleDelay: TimeInterval = 0.05

    private let queue = DispatchQueue(label: "app.capybar.press", qos: .userInitiated)

    public init() {}

    /// Call right after the item's app has been revealed. `secondary` asks for the item's
    /// right-click menu.
    @MainActor
    public func press(
        _ item: MenuBarItem,
        preferred: PressMethod,
        secondary: Bool = false,
        after previous: PressSnapshot? = nil,
        completion: @escaping @MainActor @Sendable (PressOutcome) -> Void
    ) {
        let bars = previous == nil ? [] : MenuBarGeometry.menuBarFrames()
        queue.async {
            let outcome = Self.run(
                item, preferred: preferred, secondary: secondary, after: previous,
                env: SystemPressEnvironment(menuBars: bars))
            Task { @MainActor in completion(outcome) }
        }
    }

    /// Presses a hidden item where it is, without drawing it: a switched-off app still
    /// exposes its item, and AXPress opens its real menu or popover where it was last drawn.
    /// The menu bars are read on the main thread, the press runs on the press queue.
    @MainActor
    public func pressInPlace(
        _ item: MenuBarItem, completion: @escaping @MainActor @Sendable (InPlaceOutcome) -> Void
    ) {
        let menuBars = MenuBarGeometry.menuBarFrames()
        queue.async {
            let outcome = Self.runInPlace(item, env: SystemPressEnvironment(menuBars: menuBars))
            Task { @MainActor in completion(outcome) }
        }
    }

    // MARK: - Decision logic (on `queue`)

    /// One press, never two: a second press would close what the first opened.
    package static func runInPlace(_ item: MenuBarItem, env: any PressEnvironment) -> InPlaceOutcome {
        guard env.isSameApp(item) else { return .gone }
        let before = env.windowSnapshot(item.pid)
        let wasFrontmost = env.isFrontmost(item.pid)
        let (success, elapsed) = env.pressInPlace(item)
        // A press that blocked tracked an NSMenu (closed by now) or hit a hung app.
        let blocked = elapsed >= menuTrackingThreshold
        let timeout = blocked ? quickLook : (success ? openTimeout : 0)
        switch env.shownAfterPress(item.pid, excluding: before, wasFrontmost: wasFrontmost, timeout: timeout) {
        case .windows(let windows):
            env.waitUntilClosed(windows, pid: item.pid)
            return .opened
        case .activated:
            return .opened
        case .nothing:
            if blocked { return success ? .opened : .noResponse }
            return .nothingShown(PressSnapshot(windows: before, wasFrontmost: wasFrontmost))
        }
    }

    package static func run(
        _ item: MenuBarItem, preferred: PressMethod, secondary: Bool = false,
        after previous: PressSnapshot? = nil, env: any PressEnvironment
    ) -> PressOutcome {
        guard env.isSameApp(item) else { return .notDrawn }
        let drawn = env.waitUntilDrawn(item)
        // The first press may have opened a window while MenuBarAgent drew the icon.
        // Look even when drawing timed out. A second press could close that window.
        if let previous {
            switch env.shownAfterPress(
                item.pid, excluding: previous.windows, wasFrontmost: previous.wasFrontmost, timeout: 0)
            {
            case .windows(let windows):
                env.waitUntilClosed(windows, pid: item.pid)
                return .finished(.accessibility)
            case .activated: return .finished(.accessibility)
            case .nothing: break
            }
        }
        guard let drawn else { return .notDrawn }
        // A right click has no Accessibility form that reaches a status item, so it is a
        // real click. An app that ignores it still opens its menu the usual way after.
        var attempts: [Attempt] = preferred == .click ? [.click, .accessibility] : [.accessibility, .click]
        if secondary { attempts.insert(.secondaryClick, at: 0) }
        // One snapshot for all attempts, so a window opened late by the first attempt
        // still counts as new during the second.
        let before = previous?.windows ?? env.windowSnapshot(item.pid)
        func menuWindows(_ timeout: TimeInterval) -> Set<CGWindowID> {
            env.menuWindows(item.pid, anchor: drawn.frame, excluding: before, timeout: timeout)
        }

        for (attempt, method) in attempts.enumerated() {
            // Something may have opened late from the previous attempt: never press again
            // on top of it (a second press would close it).
            if attempt > 0 {
                let late = menuWindows(0)
                if !late.isEmpty {
                    env.waitUntilClosed(late, pid: item.pid)
                    return .finished(attempts[attempt - 1].method)
                }
            }
            switch method {
            case .accessibility:
                let (success, elapsed) = env.axPress(drawn)
                let blocked = elapsed >= menuTrackingThreshold
                // A popover opened by a slow app also makes AXPress slow: look first.
                let opened = menuWindows(blocked ? quickLook : openTimeout)
                if !opened.isEmpty {
                    env.waitUntilClosed(opened, pid: item.pid)
                    return .finished(.accessibility)
                }
                // Blocked with nothing on screen: either an NSMenu was tracked and is closed
                // now (success), or the app hung until the timeout (failure). Either way a
                // second press now would be wrong.
                if blocked { return success ? .finished(.accessibility) : .noResponse }
                if !success { continue }
            case .click, .secondaryClick:
                guard let point = env.safeClickPoint(item),
                    env.click(at: point, secondary: method == .secondaryClick)
                else { continue }
                let opened = menuWindows(openTimeout)
                if !opened.isEmpty {
                    env.waitUntilClosed(opened, pid: item.pid)
                    return .finished(.click)
                }
            }
        }
        return .noResponse
    }

    private enum Attempt {
        case accessibility, click, secondaryClick

        var method: PressMethod { self == .accessibility ? .accessibility : .click }
    }

    // MARK: - System helpers (used by SystemPressEnvironment)

    /// The pid still belongs to the app the item was scanned from (pids get reused).
    static func isSameApp(_ item: MenuBarItem) -> Bool {
        AppIdentity.isRunning(item.bundleID, pid: item.pid)
    }

    /// Re-resolves the item after the reveal and waits until it is drawn where its frame
    /// says and that frame is stable for three reads in a row (the reveal animates it
    /// into place).
    ///
    /// A hidden item can keep its old frame while a neighbour occupies that spot.
    /// After switching the app back on, verify the item at the point before pressing.
    /// `pressInPlace` uses the app's AX element directly and never clicks that point.
    ///
    /// The hit test waits until MenuBarAgent lists the app again: before that the front
    /// app's own menu bar answers at the old spot, and a hung front app would hold the
    /// hit test for the global Accessibility timeout (6 s) on every read. It is asked only
    /// until the first yes: listing walks all of MenuBarAgent's elements (about 15 ms, up
    /// to `MenuBarScanner.slotBudget` while it lays the bar out), and a listed app
    /// stays listed for the rest of the wait.
    static func waitUntilDrawn(_ item: MenuBarItem) -> DrawnItem? {
        let deadline = Date().addingTimeInterval(drawTimeout)
        var settle = FrameSettle()
        var isListed = false
        while Date() < deadline {
            var drawn: DrawnItem?
            if let element = resolve(item), let frame = MenuBarScanner.frame(of: element), isInMenuBar(frame) {
                if !isListed { isListed = MenuBarScanner.hasSlot(pid: item.pid) }
                if isListed, isHitItself(element, frame: frame) { drawn = DrawnItem(frame: frame, element: element) }
            }
            if let drawn {
                if settle.read(drawn.frame) { return drawn }
            } else {
                settle.missed()
            }
            Thread.sleep(forTimeInterval: drawPollInterval)
        }
        return nil
    }

    /// Levels from the hit element up to the item.
    static let hitParentDepth = 2
    /// Levels from a MenuBarAgent element down to the app's item it wraps: on macOS 27.2
    /// two groups wrap each item (see `MenuBarScanner.slotDepth`).
    static let agentWrapDepth = 2

    /// The element the system finds at the centre of `frame` is the item. Every element
    /// read here gets the scanner's short timeout; only the hit test itself runs under the
    /// global one, as a timeout set on the system-wide element would change it for every
    /// Accessibility call CapyBar makes.
    static func isHitItself(_ element: AXUIElement, frame: CGRect) -> Bool {
        var hit: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(
                AXUIElementCreateSystemWide(), Float(frame.midX), Float(frame.midY), &hit) == .success,
            let hit
        else { return false }
        let agentPID = MenuBarAgentWatch.currentPID()
        func bounded(_ element: AXUIElement) -> AXUIElement {
            AXUIElementSetMessagingTimeout(element, MenuBarScanner.messagingTimeout)
            return element
        }
        return isItem(
            hit: bounded(hit), item: element,
            isAgent: { element in
                var pid: pid_t = 0
                return agentPID != nil && AXUIElementGetPid(element, &pid) == .success && pid == agentPID
            },
            parent: { MenuBarScanner.elementAttribute($0, kAXParentAttribute).map(bounded) },
            children: { MenuBarScanner.elementsAttribute($0, kAXChildrenAttribute).map(bounded) })
    }

    /// The hit element shows the item: it is the item or lies inside it, or it is one of
    /// the groups MenuBarAgent wraps the item in (it draws every status item on macOS 27).
    /// A MenuBarAgent element counts only with the item inside it, as at a hidden item's
    /// old spot MenuBarAgent may draw a neighbour of the same width. A pid check is not
    /// enough either: the front app's menu bar answers at its own hidden icon's spot.
    /// Only MenuBarAgent's own elements are opened, so no app's menus are read. Generic so
    /// tests can walk a fake tree; for `AXUIElement`, `==` is `CFEqual`.
    package static func isItem<Element: Equatable>(
        hit: Element, item: Element,
        isAgent: (Element) -> Bool,
        parent: (Element) -> Element?,
        children: (Element) -> [Element]
    ) -> Bool {
        if isWithin(hit, item, parent: parent) { return true }
        guard isAgent(hit) else { return false }
        var pending = [(hit, 0)]
        while let (node, depth) = pending.popLast() {
            for kid in children(node) {
                if kid == item { return true }
                if depth + 1 < agentWrapDepth, isAgent(kid) { pending.append((kid, depth + 1)) }
            }
        }
        return false
    }

    /// `hit` is `item` or lies at most `hitParentDepth` levels inside it. Generic so tests
    /// can walk a fake tree; for `AXUIElement`, `==` is `CFEqual`.
    package static func isWithin<Element: Equatable>(
        _ hit: Element, _ item: Element, parent: (Element) -> Element?
    ) -> Bool {
        var current = hit
        for _ in 0..<hitParentDepth {
            if current == item { return true }
            guard let next = parent(current) else { return false }
            current = next
        }
        return current == item
    }

    /// Finds the same item again. An item scanned with a label must still carry that
    /// label: if it is gone, a different item that moved into its position is never
    /// pressed instead. The position breaks ties between equal labels.
    static func resolve(_ item: MenuBarItem, before deadline: ContinuousClock.Instant? = nil) -> AXUIElement? {
        let kids = MenuBarScanner.children(pid: item.pid, before: deadline)
        let atIndex = kids.indices.contains(item.index) ? kids[item.index] : nil
        guard let label = item.label else { return atIndex }
        if let atIndex, MenuBarScanner.label(of: atIndex, before: deadline) == label { return atIndex }
        for (index, child) in kids.enumerated() where index != item.index {
            if let deadline, ContinuousClock.now >= deadline { break }
            if MenuBarScanner.label(of: child, before: deadline) == label { return child }
        }
        return nil
    }

    /// The frame is item-sized and its top edge touches the top of some display.
    static func isInMenuBar(_ frame: CGRect) -> Bool {
        isInMenuBar(frame, displays: activeDisplayBounds())
    }

    /// Pure geometry behind `isInMenuBar`, testable with made-up displays.
    package static func isInMenuBar(_ frame: CGRect, displays: [CGRect]) -> Bool {
        guard frame.width > 0, frame.height > 0,
            frame.width <= maxItemSize.width, frame.height <= maxItemSize.height
        else { return false }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displays.contains { bounds in
            bounds.contains(center) && frame.minY - bounds.minY <= menuBarTopTolerance
        }
    }

    static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// Where it is safe to click: re-read right before clicking, inside the menu bar, and
    /// the element the system finds at that point is the item itself (see `isItem`).
    /// Returns nil otherwise, so a lying or moved item never turns into a click on
    /// someone else's window or on the front app's own menus.
    static func safeClickPoint(_ item: MenuBarItem) -> CGPoint? {
        guard isSameApp(item), let element = resolve(item),
            let frame = MenuBarScanner.frame(of: element), isInMenuBar(frame),
            isHitItself(element, frame: frame)
        else { return nil }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    // MARK: - Windows (IDs, owner, layer and bounds only: no Screen Recording needed)

    struct WindowInfo {
        let pid: pid_t
        let id: CGWindowID
        let layer: Int
        let bounds: CGRect
        var alpha: Double = 1
        var isOnScreen = true
    }

    static func windowIDs(of pid: pid_t) -> Set<CGWindowID> {
        Set(windows(of: pid).map(\.id))
    }

    static func windows(of pid: pid_t) -> [WindowInfo] {
        onScreenWindows().filter { $0.pid == pid }
    }

    static func onScreenWindows() -> [WindowInfo] {
        listWindows([.optionOnScreenOnly])
    }

    /// Every window, on screen or not, with opacity: a menu on an external main display is
    /// listed off screen inside a larger on-screen window (`MenuBarGeometry.shownFrame`).
    static func allWindows(of pid: pid_t) -> [WindowInfo] {
        listWindows([.optionAll]).filter { $0.pid == pid }
    }

    private static func listWindows(_ options: CGWindowListOption) -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { info in
            // Keys every window record has; a record without them is skipped.
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let layer = info[kCGWindowLayer as String] as? Int,
                let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
                    .flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) })
            else { return nil }
            return WindowInfo(
                pid: pid, id: id, layer: layer, bounds: bounds,
                alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
    }

    /// New windows of `pid` that show what a press on its hidden item opened, or the app
    /// coming to the front. Polls only while waiting for this one press.
    static func waitForShownWindows(
        of pid: pid_t, excluding before: Set<CGWindowID>, menuBars: [CGRect], wasFrontmost: Bool,
        timeout: TimeInterval
    ) -> ShownAfterPress {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let windows = allWindows(of: pid)
            let shown = windows.filter { window in
                guard window.isOnScreen, !before.contains(window.id) else { return false }
                let offScreen = windows.filter { !$0.isOnScreen && $0.layer == window.layer }.map(\.bounds)
                let frame = MenuBarGeometry.shownFrame(window.bounds, offScreen: offScreen)
                return MenuBarGeometry.isShownWindow(frame, alpha: window.alpha, menuBars: menuBars)
            }
            if !shown.isEmpty { return .windows(Set(shown.map(\.id))) }
            if !wasFrontmost, isFrontmost(pid) { return .activated }
            if Date() >= deadline { return .nothing }
            Thread.sleep(forTimeInterval: drawPollInterval)
        }
    }

    static func isFrontmost(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.isActive ?? false
    }

    /// New windows of the item's app that look like its menu or popover: above the normal
    /// window layer, or a window whose top edge hangs right under the menu bar near the
    /// item. An unrelated document window the app opens does not keep the item revealed.
    static func waitForMenuWindows(
        of pid: pid_t,
        anchor: CGRect,
        excluding before: Set<CGWindowID>,
        timeout: TimeInterval
    ) -> Set<CGWindowID> {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let fresh = windows(of: pid).filter { window in
                guard !before.contains(window.id) else { return false }
                if window.layer > 0 { return true }
                guard !window.bounds.isNull else { return false }
                let hangsUnderItem = abs(window.bounds.minY - anchor.maxY) <= popoverVerticalSlack
                let nearItem = window.bounds.insetBy(dx: -popoverHorizontalSlack, dy: 0)
                    .contains(CGPoint(x: anchor.midX, y: window.bounds.midY))
                return hangsUnderItem && nearItem
            }
            if !fresh.isEmpty { return Set(fresh.map(\.id)) }
            if Date() >= deadline { return [] }
            Thread.sleep(forTimeInterval: drawPollInterval)
        }
    }

    /// Waits until none of `windows` is on screen. Asks only about those windows, which
    /// is ~4x cheaper than listing every window on every tick.
    static func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t) {
        let deadline = Date().addingTimeInterval(closeTimeout)
        // The API wants CGWindowID values stored directly in the array, not boxed objects.
        var values: [UnsafeRawPointer?] = windows.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let ids = CFArrayCreate(kCFAllocatorDefault, &values, values.count, nil) else { return }
        while Date() < deadline {
            let described = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]] ?? []
            let stillOpen = described.contains { info in
                (info[kCGWindowIsOnscreen as String] as? Bool) == true
                    && (info[kCGWindowOwnerPID as String] as? pid_t) == pid
            }
            if !stillOpen { return }
            Thread.sleep(forTimeInterval: closePollInterval)
        }
    }

    /// Posts a plain left (or right) click at `point` (global, top-left origin) from a
    /// private event source, so modifier keys the user is holding do not leak into it,
    /// then puts the cursor back.
    static func click(at point: CGPoint, secondary: Bool) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        let (downType, upType, button): (CGEventType, CGEventType, CGMouseButton) =
            secondary ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        guard
            let down = CGEvent(
                mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: button),
            let up = CGEvent(
                mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: button)
        else { return false }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        let original = CGEvent(source: nil)?.location
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.03)
        up.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: clickSettleDelay)
        if let original { CGWarpMouseCursorPosition(original) }
        return true
    }
}

final class SystemPressEnvironment: PressEnvironment {
    /// Menu bar frames read on the main thread before the press (for `pressInPlace`).
    private let menuBars: [CGRect]

    init(menuBars: [CGRect] = []) {
        self.menuBars = menuBars
    }

    func isSameApp(_ item: MenuBarItem) -> Bool { ItemPresser.isSameApp(item) }

    func waitUntilDrawn(_ item: MenuBarItem) -> DrawnItem? { ItemPresser.waitUntilDrawn(item) }

    func axPress(_ drawn: DrawnItem) -> (success: Bool, elapsed: TimeInterval) {
        guard let element = drawn.element else { return (false, 0) }
        AXUIElementSetMessagingTimeout(element, ItemPresser.pressMessagingTimeout)
        let started = Date()
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return (result == .success, Date().timeIntervalSince(started))
    }

    func windowSnapshot(_ pid: pid_t) -> Set<CGWindowID> { ItemPresser.windowIDs(of: pid) }

    func menuWindows(
        _ pid: pid_t, anchor: CGRect, excluding: Set<CGWindowID>, timeout: TimeInterval
    )
        -> Set<CGWindowID>
    {
        ItemPresser.waitForMenuWindows(of: pid, anchor: anchor, excluding: excluding, timeout: timeout)
    }

    func safeClickPoint(_ item: MenuBarItem) -> CGPoint? { ItemPresser.safeClickPoint(item) }

    func click(at point: CGPoint, secondary: Bool) -> Bool { ItemPresser.click(at: point, secondary: secondary) }

    func waitUntilClosed(_ windows: Set<CGWindowID>, pid: pid_t) {
        ItemPresser.waitUntilClosed(windows, pid: pid)
    }

    func pressInPlace(_ item: MenuBarItem) -> (success: Bool, elapsed: TimeInterval) {
        guard let element = ItemPresser.resolve(item) else { return (false, 0) }
        AXUIElementSetMessagingTimeout(element, ItemPresser.pressMessagingTimeout)
        let started = Date()
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return (result == .success, Date().timeIntervalSince(started))
    }

    func isFrontmost(_ pid: pid_t) -> Bool { ItemPresser.isFrontmost(pid) }

    func shownAfterPress(
        _ pid: pid_t, excluding: Set<CGWindowID>, wasFrontmost: Bool, timeout: TimeInterval
    ) -> ShownAfterPress {
        ItemPresser.waitForShownWindows(
            of: pid, excluding: excluding, menuBars: menuBars, wasFrontmost: wasFrontmost, timeout: timeout)
    }
}
