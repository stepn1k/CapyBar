import AppKit

/// Delivers mouse-down locations, in screen coordinates (AppKit's, origin bottom left).
@MainActor
package protocol ClickSource: AnyObject {
    func startWatching(_ handler: @escaping @MainActor (CGPoint) -> Void) -> AnyObject
    func stopWatching(_ token: AnyObject)
}

/// `NSPopover.transient` alone is not enough: it closes the panel only while CapyBar is
/// the active app. Opening the panel activates CapyBar, but that isn't guaranteed to
/// hold (macOS may decline the activation, and clicking another menu bar item doesn't
/// change the active app), so clicks outside are watched directly as well.
@MainActor
package final class OutsideClickWatcher {

    private let source: ClickSource
    /// Areas where a click is not "outside": the panel itself and our menu bar icon,
    /// whose own action toggles the panel.
    private let insideFrames: () -> [CGRect]
    private let onOutsideClick: () -> Void
    private var token: AnyObject?

    package var isWatching: Bool { token != nil }

    package init(
        source: ClickSource = SystemClickSource(),
        insideFrames: @escaping () -> [CGRect],
        onOutsideClick: @escaping () -> Void
    ) {
        self.source = source
        self.insideFrames = insideFrames
        self.onOutsideClick = onOutsideClick
    }

    package func start() {
        guard token == nil else { return }
        token = source.startWatching { [weak self] point in self?.clicked(at: point) }
    }

    package func stop() {
        guard let token else { return }
        self.token = nil
        source.stopWatching(token)
    }

    package static func isOutside(_ point: CGPoint, of frames: [CGRect]) -> Bool {
        !frames.contains { $0.contains(point) }
    }

    private func clicked(at point: CGPoint) {
        guard isWatching, Self.isOutside(point, of: insideFrames()) else { return }
        // Stop first: closing may post more events (an item's menu being pressed).
        stop()
        onOutsideClick()
    }
}

/// Real clicks: a global monitor for clicks in other apps (and the menu bar), plus a
/// local one for clicks in our own windows. Mouse monitors need no extra permission.
@MainActor
package final class SystemClickSource: ClickSource {

    private final class Monitors {
        let tokens: [Any]
        init(_ tokens: [Any]) { self.tokens = tokens }
    }

    private static let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    package nonisolated init() {}

    package func startWatching(_ handler: @escaping @MainActor (CGPoint) -> Void) -> AnyObject {
        // Monitors run on the main thread.
        let global = NSEvent.addGlobalMonitorForEvents(matching: Self.mask) { _ in
            MainActor.assumeIsolated { handler(NSEvent.mouseLocation) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: Self.mask) { event in
            MainActor.assumeIsolated { handler(NSEvent.mouseLocation) }
            return event
        }
        return Monitors([global, local].compactMap { $0 })
    }

    package func stopWatching(_ token: AnyObject) {
        guard let monitors = token as? Monitors else { return }
        monitors.tokens.forEach(NSEvent.removeMonitor)
    }
}
