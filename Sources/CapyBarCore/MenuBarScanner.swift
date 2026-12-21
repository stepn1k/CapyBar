import AppKit
import ApplicationServices
import Synchronization

package struct MenuBarItem: Sendable, Hashable, Identifiable {
    package let bundleID: String
    package let pid: pid_t
    /// Position among the app's own status items (AX child index).
    package let index: Int
    /// Best human-readable label: AX title, description, help or identifier.
    package let label: String?

    package var id: String { "\(bundleID)#\(pid)#\(index)" }

    package init(bundleID: String, pid: pid_t, index: Int, label: String?) {
        self.bundleID = bundleID
        self.pid = pid
        self.index = index
        self.label = label
    }
}

/// One scan: every status item found plus apps whose icon only MenuBarAgent knows of.
package struct MenuBarScan: Sendable {
    package let items: [MenuBarItem]
    /// Only these processes actually have a place in the bar. Hidden apps can still publish AX items.
    package let slotPIDs: Set<pid_t>?
    /// Apps whose icon is folded behind macOS's overflow arrow; nil when MenuBarAgent did
    /// not answer in time, so the caller can keep what it knew.
    package let folded: Set<String>?
}

/// Reads other apps' status items through Accessibility (`AXExtrasMenuBar`).
///
/// All calls block on IPC to other processes, so they must run off the main thread.
/// Nothing here polls: callers scan when the panel or settings open, or an app launches.
package enum MenuBarScanner {

    /// Per-element IPC timeout. Unresponsive helper processes would otherwise stall a
    /// sweep for the default 6 s each.
    static let messagingTimeout: Float = 0.25
    /// The attribute holding an app's status items.
    static let extrasMenuBar = "AXExtrasMenuBar"
    /// Apps read in parallel, so a few hung apps cost one timeout, not one each.
    static let sweepWidth = 8
    /// The longest MenuBarAgent's windows are read in one scan. MenuBarAgent stops
    /// answering while it lays the bar out again, and its lane must not hold up the
    /// sweep for one timeout per element. A healthy read takes about 15 ms.
    static let slotBudget: Duration = .milliseconds(500)

    /// Status items of every given app plus the apps whose icon is folded behind the
    /// overflow arrow, or nil when Accessibility is not granted. MenuBarAgent is read on
    /// a lane of its own while the apps are swept, so it adds no time unless it is the
    /// slowest lane.
    package static func scan(_ apps: [(pid: pid_t, bundleID: String)]) -> MenuBarScan? {
        guard AccessibilityTrust.isTrusted else { return nil }
        let slots = Mutex([[MenuBarItem]](repeating: [], count: apps.count))
        let agentPIDs = Mutex<Set<pid_t>?>(nil)
        DispatchQueue.concurrentPerform(iterations: sweepWidth + 1) { lane in
            guard lane < sweepWidth else {
                let found = agentSlotPIDs()
                agentPIDs.withLock { $0 = found }
                return
            }
            for index in stride(from: lane, to: apps.count, by: sweepWidth) {
                let found = items(pid: apps[index].pid, bundleID: apps[index].bundleID)
                slots.withLock { $0[index] = found }
            }
        }
        let swept = slots.withLock { $0.flatMap { $0 } }
        let slotPIDs = agentPIDs.withLock { $0 }
        let folded = slotPIDs.map { foldedOwners(slotPIDs: $0, apps: apps, scanned: swept) }
        return MenuBarScan(items: swept, slotPIDs: slotPIDs, folded: folded)
    }

    /// Apps with a place in MenuBarAgent's bar but no status item in the sweep: icons
    /// macOS folded behind its overflow arrow, whose apps publish no extras bar until the
    /// icon is drawn. Matched by pid, so an app that quit and came back is not confused
    /// with its old process, and only apps the caller asked about count.
    package static func foldedOwners(
        slotPIDs: Set<pid_t>, apps: [(pid: pid_t, bundleID: String)], scanned: [MenuBarItem]
    ) -> Set<String> {
        let found = Set(scanned.map(\.bundleID))
        let folded = apps.lazy.filter { slotPIDs.contains($0.pid) && !found.contains($0.bundleID) }
        return Set(folded.map(\.bundleID))
    }

    /// Groups MenuBarAgent wraps each app's item in (two on macOS 27.2).
    package static let agentWrapDepth = 2
    /// Levels below a MenuBarAgent window where an app's element sits: under its wrapping
    /// groups. Searching no deeper keeps out the apps' own menus.
    package static let slotDepth = agentWrapDepth + 1
    /// How often `waitForItems` asks the app again.
    static let itemPollInterval: TimeInterval = 0.05

    /// Whether the app has a place in MenuBarAgent's bar right now, drawn or folded
    /// behind the overflow arrow. False also when MenuBarAgent does not answer.
    package static func hasSlot(pid: pid_t) -> Bool {
        guard AccessibilityTrust.isTrusted else { return false }
        return agentSlotPIDs()?.contains(pid) ?? false
    }

    /// Processes owning an element in MenuBarAgent's windows (one per display), or nil
    /// when MenuBarAgent is not running, does not answer or runs out of `slotBudget`.
    package static func agentSlotPIDs() -> Set<pid_t>? {
        guard let agentPID = MenuBarAgentWatch.currentPID() else { return nil }
        let root = application(agentPID)
        // MenuBarAgent always has a window per display: none means it did not answer.
        let windows = elementsAttribute(root, kAXWindowsAttribute)
        guard !windows.isEmpty else { return nil }
        let deadline = ContinuousClock.now + slotBudget
        return slotPIDs(
            windows: windows,
            agentPID: agentPID,
            isExpired: { ContinuousClock.now >= deadline },
            children: { element in
                AXUIElementSetMessagingTimeout(element, messagingTimeout)
                return elementsAttribute(element, kAXChildrenAttribute)
            },
            pid: pid(of:))
    }

    /// The process that owns the element, or nil if Accessibility doesn't say.
    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// Walks MenuBarAgent's windows down to `depth` levels. MenuBarAgent's own elements
    /// (wrapping groups, system items, the overflow arrow) are opened; an element of any
    /// other process is recorded and not opened, so an app's menus are never read.
    /// Nil when `isExpired` turns true before the walk ends: a partial list would make
    /// apps vanish.
    package static func slotPIDs<Node>(
        windows: [Node],
        agentPID: pid_t,
        depth limit: Int = slotDepth,
        isExpired: () -> Bool = { false },
        children: (Node) -> [Node],
        pid: (Node) -> pid_t?
    ) -> Set<pid_t>? {
        var found = Set<pid_t>()
        var pending = windows.map { ($0, 0) }
        while let (node, depth) = pending.popLast() {
            if isExpired() { return nil }
            for kid in children(node) {
                guard let owner = pid(kid) else { continue }
                if owner != agentPID {
                    found.insert(owner)
                } else if depth + 1 < limit {
                    pending.append((kid, depth + 1))
                }
            }
        }
        return found
    }

    /// Identifier of MenuBarAgent's overflow arrow («), a direct child of its window. While
    /// the bar is expanded it reads `menu-bar-overflow-indicator-expanded` (macOS 27.3).
    package static let overflowIdentifier = "menu-bar-overflow-indicator"

    /// One app's place in MenuBarAgent's live window: the app's own elements in their slot
    /// groups, and the overflow arrow of that same window with its identifier.
    package struct AgentBar<Node> {
        package var slots: [Node] = []
        package var overflow: (node: Node, isExpanded: Bool)?
    }

    /// Finds the app's elements and the overflow arrow in MenuBarAgent's live window: the
    /// one holding the app's slot, else the first one holding any app's slot. MenuBarAgent
    /// keeps a copy of its window per Space or display, and only the live one's arrow
    /// follows the bar; pressing a stale copy toggles the bar the wrong way. Stale copies
    /// list the same slot elements without a frame (macOS 27.3), so only an element with a
    /// frame counts as a slot. Walks like `slotPIDs`, never opening an app's element. Nil
    /// when out of time.
    package static func agentBar<Node>(
        windows: [Node],
        agentPID: pid_t,
        target: pid_t,
        depth limit: Int = slotDepth,
        isExpired: () -> Bool = { false },
        children: (Node) -> [Node],
        pid: (Node) -> pid_t?,
        identifier: (Node) -> String?,
        hasFrame: (Node) -> Bool = { _ in true }
    ) -> AgentBar<Node>? {
        var anyLive: AgentBar<Node>?
        for window in windows {
            var bar = AgentBar<Node>()
            var hasSlots = false
            var pending = [(window, 0)]
            while let (node, depth) = pending.popLast() {
                if isExpired() { return nil }
                for kid in children(node) {
                    guard let owner = pid(kid) else { continue }
                    if owner != agentPID {
                        guard hasFrame(kid) else { continue }
                        hasSlots = true
                        if owner == target { bar.slots.append(kid) }
                        continue
                    }
                    if depth == 0, bar.overflow == nil, let id = identifier(kid), id.hasPrefix(overflowIdentifier) {
                        bar.overflow = (kid, id != overflowIdentifier)
                    } else if depth + 1 < limit {
                        pending.append((kid, depth + 1))
                    }
                }
            }
            if !bar.slots.isEmpty { return bar }
            if hasSlots, anyLive == nil { anyLive = bar }
        }
        return anyLive ?? AgentBar()
    }

    /// `agentBar` read from MenuBarAgent, the app's elements in x order (the order a scan
    /// lists them in). Nil when MenuBarAgent is not running, does not answer or runs out of
    /// `slotBudget`.
    package static func agentBar(pid target: pid_t) -> AgentBar<AXUIElement>? {
        guard let agentPID = MenuBarAgentWatch.currentPID() else { return nil }
        let windows = elementsAttribute(application(agentPID), kAXWindowsAttribute)
        guard !windows.isEmpty else { return nil }
        let deadline = ContinuousClock.now + slotBudget
        guard
            var bar = agentBar(
                windows: windows, agentPID: agentPID, target: target,
                isExpired: { ContinuousClock.now >= deadline },
                children: { element in
                    AXUIElementSetMessagingTimeout(element, messagingTimeout)
                    return elementsAttribute(element, kAXChildrenAttribute)
                },
                pid: pid(of:),
                identifier: { stringAttribute($0, kAXIdentifierAttribute) },
                hasFrame: { frame(of: $0) != nil })
        else { return nil }
        bar.slots.sort { (frame(of: $0)?.minX ?? .infinity) < (frame(of: $1)?.minX ?? .infinity) }
        return bar
    }

    /// Status items of one app; empty when it has none or does not answer. Reads only
    /// labels: the press re-reads geometry when it needs it, so frames are not fetched.
    static func items(pid: pid_t, bundleID: String) -> [MenuBarItem] {
        children(pid: pid).enumerated().map { index, element in
            MenuBarItem(bundleID: bundleID, pid: pid, index: index, label: label(of: element))
        }
    }

    /// Whether the app publishes a status item now, drawn or not: a switched-off app keeps
    /// its items in its own extras bar.
    package static func publishesItems(pid: pid_t) -> Bool { !children(pid: pid).isEmpty }

    /// Polls one app until it publishes status items or `timeout` passes. An app whose
    /// item was created while hidden publishes it only once MenuBarAgent lays it out.
    package static func waitForItems(pid: pid_t, bundleID: String, timeout: TimeInterval) -> [MenuBarItem] {
        let deadline = Date().addingTimeInterval(timeout)
        var fold = FoldWatch()
        while true {
            let found = items(pid: pid, bundleID: bundleID)
            if !found.isEmpty || Date() >= deadline { return found }
            // A folded icon never gets an item: stop waiting as soon as that is clear.
            if fold.read(isFolded(pid: pid)) { return [] }
            Thread.sleep(forTimeInterval: itemPollInterval)
        }
    }

    /// How far a folded slot's right edge may sit from the overflow arrow's.
    static let foldedEdgeSlack: CGFloat = 2

    /// Whether the app's icons are folded behind the overflow arrow: the arrow is folded
    /// and each of the app's slot elements ends at its right edge. macOS 27.3 stacks the
    /// slots of folded apps there, while a drawn icon's slot sits where it is drawn.
    package static func isFolded(slots: [CGRect], arrow: CGRect?, arrowExpanded: Bool) -> Bool {
        guard let arrow, !arrowExpanded, !slots.isEmpty else { return false }
        return slots.allSatisfy { abs($0.maxX - arrow.maxX) <= foldedEdgeSlack }
    }

    /// `isFolded` read from MenuBarAgent's live window. False when it doesn't answer.
    package static func isFolded(pid: pid_t) -> Bool {
        guard let bar = agentBar(pid: pid), let arrow = bar.overflow else { return false }
        return isFolded(
            slots: bar.slots.compactMap(frame(of:)), arrow: frame(of: arrow.node), arrowExpanded: arrow.isExpanded)
    }

    static func children(pid: pid_t, before deadline: ContinuousClock.Instant? = nil) -> [AXUIElement] {
        guard let bar = elementAttribute(application(pid), extrasMenuBar, before: deadline) else { return [] }
        AXUIElementSetMessagingTimeout(bar, messagingTimeout)
        let kids = elementsAttribute(bar, kAXChildrenAttribute, before: deadline)
        for kid in kids { AXUIElementSetMessagingTimeout(kid, messagingTimeout) }
        return kids
    }

    /// The app's Accessibility element, answering within `timeout` (the default is seconds).
    static func application(_ pid: pid_t, timeout: Float = messagingTimeout) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    static func label(of element: AXUIElement, before deadline: ContinuousClock.Instant? = nil) -> String? {
        for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute] {
            if let text = stringAttribute(element, name, before: deadline), !text.isEmpty { return text }
        }
        return nil
    }

    /// Global frame, top-left origin (the same space as CGEvent).
    static func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = valueAttribute(element, kAXPositionAttribute),
            let extent = valueAttribute(element, kAXSizeAttribute),
            AXValueGetValue(position, .cgPoint, &origin),
            AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    // MARK: - Typed attribute reads (CF type IDs checked: another app controls the values)

    static func rawAttribute(
        _ element: AXUIElement, _ name: String, before deadline: ContinuousClock.Instant? = nil
    ) -> CFTypeRef? {
        // A menu read shares one deadline across all of its IPC calls.
        if let deadline {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return nil }
            let timeout = min(messagingTimeout, Float(remaining / .seconds(1)))
            AXUIElementSetMessagingTimeout(element, timeout)
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func elementAttribute(
        _ element: AXUIElement, _ name: String, before deadline: ContinuousClock.Instant? = nil
    ) -> AXUIElement? {
        guard let value = rawAttribute(element, name, before: deadline), CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func valueAttribute(_ element: AXUIElement, _ name: String) -> AXValue? {
        guard let value = rawAttribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }

    static func stringAttribute(
        _ element: AXUIElement, _ name: String, before deadline: ContinuousClock.Instant? = nil
    ) -> String? {
        rawAttribute(element, name, before: deadline) as? String
    }

    static func elementsAttribute(
        _ element: AXUIElement, _ name: String, before deadline: ContinuousClock.Instant? = nil
    ) -> [AXUIElement] {
        guard let value = rawAttribute(element, name, before: deadline), CFGetTypeID(value) == CFArrayGetTypeID(),
            let array = value as? [CFTypeRef]
        else { return [] }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeDowncast(item, to: AXUIElement.self) : nil
        }
    }
}
