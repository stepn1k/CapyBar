import AppKit

/// Menu bars and the windows that hang from them, in global top-left coordinates (the
/// window server's, which `CGWindowListCopyWindowInfo` reports).
package enum MenuBarGeometry {
    /// How far below a menu bar the top of what an item opens may start.
    package static let gap: CGFloat = 24
    /// Least opacity, and least width and height in points, of a window that shows anything.
    package static let minVisibleAlpha = 0.05
    package static let minVisibleSide: CGFloat = 4
    /// How much the margins of a window listed round what it shows may differ, in points.
    package static let marginTolerance: CGFloat = 1

    /// The menu bar of every display. Call on the main thread (it reads `NSScreen`).
    @MainActor
    package static func menuBarFrames() -> [CGRect] {
        guard let primaryHeight = NSScreen.screens.first?.frame.maxY else { return [] }
        return NSScreen.screens.map { screen in
            let height = max(
                screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top,
                NSStatusBar.system.thickness)
            return CGRect(
                x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: height)
        }
    }

    /// Whether a window with `frame` and `alpha` shows anything. Some utilities keep a nearly
    /// transparent, tiny window on screen at a high level to keep a service going
    /// (MonitorControl's is 1 by 1 point at 0.01 opacity); it is never a menu.
    package static func isVisible(_ frame: CGRect, alpha: Double) -> Bool {
        alpha >= minVisibleAlpha && frame.width >= minVisibleSide && frame.height >= minVisibleSide
    }

    /// Whether `window` covers one of `menuBars`, reaching past its middle: a full-screen
    /// overlay, not something an item opened.
    package static func coversMenuBar(_ window: CGRect, menuBars: [CGRect]) -> Bool {
        menuBars.contains { bar in
            window.minY < bar.midY && window.maxY > bar.minY && window.maxX > bar.minX && window.minX < bar.maxX
        }
    }

    /// Whether `window`'s top edge hangs from one of `menuBars`: in its lower half or up to
    /// `gap` below it. A popover hangs from its item, not from the bar's edge: its arrow
    /// reaches 4 points into a 30-point bar, and 5 or 6 into the 33-point bar of a Mac with
    /// a notch, whose items end above the bar's edge.
    package static func hangsFromMenuBar(_ window: CGRect, menuBars: [CGRect]) -> Bool {
        menuBars.contains { bar in
            window.minY >= bar.midY && window.minY <= bar.maxY + gap
                && window.maxX > bar.minX && window.minX < bar.maxX
        }
    }

    /// The part of `window` that shows, given its app's off-screen windows at the same level.
    /// Measured on macOS 27.2 with an external display as the main one: a status item's menu
    /// is listed on screen 75 points larger on every side, its top above the screen, and the
    /// menu itself is listed off screen. So a window with an off-screen one centred inside it,
    /// the same margin on every side, is taken as that one. Any other window is returned as is.
    package static func shownFrame(_ window: CGRect, offScreen: [CGRect]) -> CGRect {
        offScreen.first { inner in
            guard inner.width >= minVisibleSide, inner.height >= minVisibleSide else { return false }
            let margins = [
                inner.minX - window.minX, window.maxX - inner.maxX, inner.minY - window.minY, window.maxY - inner.maxY,
            ]
            guard let least = margins.min(), let most = margins.max() else { return false }
            return least > 0 && most - least <= marginTolerance
        } ?? window
    }

    /// Level of pop-up menus and popovers (`NSPopUpMenuWindowLevel`).
    package static let popUpMenuLevel = 101

    /// Whether a window that came on screen right after a press on an app's hidden item is
    /// that app's answer, though it hangs from no menu bar: visible, above normal windows
    /// and below the cursor, not inside a menu bar (an item of its own), and either covering
    /// a menu bar or at the pop-up menu level. Measured on macOS 27.3: Claude's Quick Entry
    /// is a transparent window at level 1000 covering the whole display. Floating panels
    /// (level 3) don't count: the app's own utility panels come back whenever it is
    /// activated again, as when the panel closes.
    package static func isPressResponse(
        _ frame: CGRect, layer: Int, alpha: Double, menuBars: [CGRect], cursorLevel: Int
    ) -> Bool {
        guard isVisible(frame, alpha: alpha), layer > 0, layer < cursorLevel else { return false }
        guard !menuBars.contains(where: { $0.contains(frame) }) else { return false }
        return layer >= popUpMenuLevel || coversMenuBar(frame, menuBars: menuBars)
    }

    /// Whether a window shows something an item opened: visible, hanging from a menu bar and
    /// not covering one.
    package static func isShownWindow(_ frame: CGRect, alpha: Double, menuBars: [CGRect]) -> Bool {
        isVisible(frame, alpha: alpha) && hangsFromMenuBar(frame, menuBars: menuBars)
            && !coversMenuBar(frame, menuBars: menuBars)
    }
}
