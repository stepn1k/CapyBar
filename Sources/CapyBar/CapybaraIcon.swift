import AppKit
import CapyBarCore
import ImageIO
import QuartzCore

/// A capybara standing three-quarters on, drawn in code so it stays sharp at any scale.
/// `turn` swings the head from profile, looking left (0), to facing the viewer (1);
/// `blink` closes the eyes (1 = shut); `shield` adds a checked shield badge on the
/// capybara's back, cut out of it the way SF Symbols badge a glyph; `dot` draws the ring
/// under the chin that frames the coloured microphone or camera dot (see `CaptureDotView`),
/// which a template image can't draw itself.
enum CapybaraIcon {
    static let size = NSSize(width: 20, height: 18)
    /// Bottom-leading, under the chin and in front of the legs: clear of the head in every
    /// pose and of the shield, so both can show at once. Top-left origin, like the drawing.
    static let dotCenter = NSPoint(x: 3.6, y: 15.1)
    static let dotRadius: CGFloat = 2.1
    static let dotRing: CGFloat = 0.8

    /// `glyph` replaces the capybara with another picture (a symbol or the user's PNG); the
    /// badge and dot knockouts are drawn the same way over it.
    static func image(
        turn: CGFloat = 0, blink: CGFloat = 0, shield: Bool = false, dot: Bool = false, glyph: NSImage? = nil
    ) -> NSImage {
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
        func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
        }

        let image = NSImage(size: size, flipped: true) { _ in
            if let glyph {
                draw(glyph)
            } else {
                drawCapybara(turn: turn, blink: blink)
            }
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            if dot {
                // A disc in the capybara's colour that shows as a ring around the coloured
                // dot, which alone is hard to see on a light menu bar, with the shield's
                // 1 pt gap around it.
                let ring = dotRadius + dotRing
                oval(dotCenter.x, dotCenter.y, ring + 1, ring + 1).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                oval(dotCenter.x, dotCenter.y, ring, ring).fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
            }

            if shield {
                // A 1 pt knockout around the badge, the smallest gap that survives 1x.
                let badge = shieldPath(in: badgeRect)
                badge.lineWidth = 2
                badge.lineJoinStyle = .round
                badge.fill()
                badge.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                badge.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                let r = badgeRect
                let check = NSBezierPath()
                check.move(to: point(r.minX + 0.27 * r.width, r.minY + 0.5 * r.height))
                check.line(to: point(r.minX + 0.44 * r.width, r.minY + 0.67 * r.height))
                check.line(to: point(r.minX + 0.75 * r.width, r.minY + 0.33 * r.height))
                check.lineWidth = 1.25
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                check.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "CapyBar"
        return image
    }

    /// The capybara itself, with its eyes and nostrils cut out.
    private static func drawCapybara(turn t: CGFloat, blink: CGFloat) {
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
        }
        // The far eye, ear and nostril come into view during the second half of the turn.
        let far = smoothstep((t - 0.35) / 0.65)

        NSColor.black.setFill()

        let body = NSBezierPath()
        body.move(to: point(8.5, 3.4))
        body.curve(to: point(10.2, 3.7), controlPoint1: point(9.3, 3.4), controlPoint2: point(9.6, 3.5))
        body.curve(to: point(18.9, 12.2), controlPoint1: point(14.8, 4.4), controlPoint2: point(18.8, 7.4))
        body.curve(to: point(17.2, 17), controlPoint1: point(19.0, 15.0), controlPoint2: point(18.2, 16.7))
        body.line(to: point(14.4, 17))
        body.curve(to: point(13.2, 15.0), controlPoint1: point(14.3, 16.0), controlPoint2: point(13.9, 15.2))
        body.line(to: point(11.0, 14.9))
        body.line(to: point(10.6, 17))
        body.line(to: point(8.4, 17))
        body.curve(to: point(7.3, 11.8), controlPoint1: point(8.5, 15.0), controlPoint2: point(8.2, 12.9))
        body.line(to: point(7.0, 8.0))
        body.close()
        body.fill()

        let p = zip(profileHead, frontHead).map { point(mix($0.x, $1.x, t), mix($0.y, $1.y, t)) }
        let head = NSBezierPath()
        head.move(to: p[0])
        for i in stride(from: 1, to: p.count, by: 3) {
            head.curve(to: p[i + 2], controlPoint1: p[i], controlPoint2: p[i + 1])
        }
        head.close()
        head.fill()

        let ear = mix(1.15, 1.05, t)
        oval(mix(9.15, 8.7, t), mix(2.75, 2.9, t), ear, ear).fill()
        oval(mix(4.6, 2.9, far), mix(4.0, 2.9, far), 1.05 * far, 1.05 * far).fill()

        NSGraphicsContext.current?.compositingOperation = .destinationOut
        let eyeHeight = 0.65 * (1 - blink * 0.85)
        oval(mix(6.65, 7.3, t), mix(5.25, 5.8, t), 0.65, eyeHeight).fill()
        oval(mix(3.2, 4.3, far), 5.8, 0.65 * far, eyeHeight * far).fill()
        let nostril = mix(0.45, 0.42, t)
        oval(mix(2.35, 4.9, t), mix(6.85, 9.6, t), nostril, nostril).fill()
        oval(mix(5.8, 6.7, far), 9.6, 0.42 * far, 0.42 * far).fill()
    }

    /// Fits `glyph` into the canvas, keeping its aspect, as a black silhouette: the menu
    /// bar tints it like every other icon.
    private static func draw(_ glyph: NSImage) {
        let scale = min(size.width / glyph.size.width, size.height / glyph.size.height)
        let fitted = NSSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
        let rect = NSRect(
            x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
            width: fitted.width, height: fitted.height)
        glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSColor.black.setFill()
        NSRect(origin: .zero, size: size).fill(using: .sourceIn)
    }

    /// The picture for a choice, or nil for the capybara. A custom icon that is missing or
    /// won't decode also gives nil: the menu bar item must never end up blank.
    static func glyph(for icon: MenuBarIcon, customPNG: Data?) -> NSImage? {
        if let name = icon.symbolName {
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        }
        guard icon == .custom, let customPNG else { return nil }
        if let cached = keyedCache, cached.png == customPNG { return cached.image }
        guard let image = keyedImage(from: customPNG) else { return nil }
        keyedCache = (customPNG, image)  // decoded once per change, not per redraw
        return image
    }

    nonisolated(unsafe) private static var keyedCache: (png: Data, image: NSImage)?

    /// The stored PNG as a silhouette. A PNG stored before background keying existed is keyed
    /// here; a keyed one has real transparency, so `templateAlpha` leaves it alone.
    private static func keyedImage(from png: Data) -> NSImage? {
        guard let image = NSImage(data: png), image.size.width > 0, image.size.height > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
            var (rep, pixels) = rgbaPixels(of: cg)
        else { return image }
        MenuBarIcon.templateAlpha(width: cg.width, height: cg.height, rgba: &pixels)
        pixels.withUnsafeBytes {
            rep.bitmapData!.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: $0.count)
        }
        let keyed = NSImage(size: image.size)
        keyed.addRepresentation(rep)
        return keyed
    }

    struct IconProblem: Error { let reason: String }

    /// A picked file as the PNG to store: 36 px tall (the 18 pt slot at 2x) and at most 144 px
    /// wide, so it stays a few KB. Throws why it can't be used. The pixel size is read before
    /// anything is decoded and only a thumbnail is decoded, so a huge image costs nothing.
    static func customIconPNG(from url: URL) throws -> Data {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? .max) <= 8 * 1024 * 1024,
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            CGImageSourceGetCount(source) > 0,
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w * h <= 100_000_000,
            let thumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 144,
                ] as CFDictionary)
        else { throw IconProblem(reason: "it can’t be read as an image") }
        let scale = min(36 / CGFloat(thumb.height), 144 / CGFloat(thumb.width))
        let width = max(1, Int((CGFloat(thumb.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(thumb.height) * scale).rounded()))
        guard var (out, pixels) = rgbaPixels(of: thumb, width: width, height: height) else {
            throw IconProblem(reason: "it can’t be read as an image")
        }
        // A shape on a solid background becomes a silhouette before it is checked and stored.
        MenuBarIcon.templateAlpha(width: width, height: height, rgba: &pixels)
        if let reason = MenuBarIcon.customProblem(width: width, height: height, rgba: pixels) {
            throw IconProblem(reason: reason)
        }
        pixels.withUnsafeBytes {
            out.bitmapData!.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: $0.count)
        }
        // Stored at 2x: 72 dpi pixels would make it 36 pt tall.
        out.size = NSSize(width: CGFloat(width) / 2, height: CGFloat(height) / 2)
        guard let png = out.representation(using: .png, properties: [:]) else {
            throw IconProblem(reason: "it can’t be read as an image")
        }
        return png
    }

    /// The image drawn into a fresh RGBA bitmap, with its pixels packed (rows can be padded).
    /// The rows are exactly `width * 4` bytes, so pixels can be written straight back.
    private static func rgbaPixels(
        of image: CGImage, width: Int? = nil, height: Int? = nil
    ) -> (NSBitmapImageRep, [UInt8])? {
        let width = width ?? image.width
        let height = height ?? image.height
        guard
            let out = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4, bitsPerPixel: 32),
            out.bytesPerRow == width * 4, let context = NSGraphicsContext(bitmapImageRep: out)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        context.cgContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return (out, Array(UnsafeBufferPointer(start: out.bitmapData!, count: width * height * 4)))
    }

    /// Top-trailing, on the capybara's back and inside its 20 pt canvas, clear of the head in
    /// every pose. Half-point edges sit on the Retina pixel grid.
    private static let badgeRect = NSRect(x: 12.5, y: 2.5, width: 6.8, height: 8.5)

    /// A heater shield: a gently arched top, straight sides, and a rounded point.
    private static func shieldPath(in r: NSRect) -> NSBezierPath {
        func at(_ fx: CGFloat, _ fy: CGFloat) -> NSPoint {
            NSPoint(x: r.minX + fx * r.width, y: r.minY + fy * r.height)
        }
        let path = NSBezierPath()
        path.move(to: at(0.5, 0))
        path.curve(to: at(1, 0.16), controlPoint1: at(0.72, 0.1), controlPoint2: at(0.8, 0.14))
        path.line(to: at(1, 0.5))
        path.curve(to: at(0.5, 1), controlPoint1: at(1, 0.78), controlPoint2: at(0.78, 0.93))
        path.curve(to: at(0, 0.5), controlPoint1: at(0.22, 0.93), controlPoint2: at(0, 0.78))
        path.line(to: at(0, 0.16))
        path.curve(to: at(0.5, 0), controlPoint1: at(0.2, 0.14), controlPoint2: at(0.28, 0.1))
        path.close()
        return path
    }

    private static func smoothstep(_ x: CGFloat) -> CGFloat {
        let x = min(max(x, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// Head outline: a start point, then cubic segments (control, control, end). The edge
    /// from the neck down to the chest runs inside the body, so at `turn` 0 the
    /// silhouette is the original profile.
    private static let profileHead: [NSPoint] = [
        NSPoint(x: 1.3, y: 7.6),
        NSPoint(x: 1.3, y: 5.0), NSPoint(x: 3.6, y: 3.1), NSPoint(x: 6.4, y: 3.0),
        NSPoint(x: 7.8, y: 2.95), NSPoint(x: 9.0, y: 3.2), NSPoint(x: 10.2, y: 3.7),
        NSPoint(x: 10.2, y: 7.0), NSPoint(x: 8.4, y: 10.5), NSPoint(x: 7.3, y: 11.8),
        NSPoint(x: 6.3, y: 10.9), NSPoint(x: 5.0, y: 10.7), NSPoint(x: 3.8, y: 10.4),
        NSPoint(x: 2.3, y: 10.0), NSPoint(x: 1.3, y: 9.2), NSPoint(x: 1.3, y: 7.6),
    ]

    private static let frontHead: [NSPoint] = [
        NSPoint(x: 2.4, y: 7.0),
        NSPoint(x: 2.4, y: 4.2), NSPoint(x: 3.8, y: 2.6), NSPoint(x: 5.8, y: 2.6),
        NSPoint(x: 7.8, y: 2.6), NSPoint(x: 9.2, y: 4.2), NSPoint(x: 9.2, y: 7.0),
        NSPoint(x: 9.2, y: 9.0), NSPoint(x: 8.9, y: 11.3), NSPoint(x: 7.4, y: 11.7),
        NSPoint(x: 6.6, y: 11.8), NSPoint(x: 4.8, y: 11.5), NSPoint(x: 3.6, y: 11.2),
        NSPoint(x: 2.6, y: 11.0), NSPoint(x: 2.4, y: 9.0), NSPoint(x: 2.4, y: 7.0),
    ]
}

/// Turns the capybara on a status bar button to face the viewer and blinks once, or
/// turns it back. Redraws the button only while an animation runs.
@MainActor
final class CapybaraIconAnimator {
    private static let turnDuration: CFTimeInterval = 0.28
    private static let turnBackDuration: CFTimeInterval = 0.2
    private static let blinkStart: CFTimeInterval = 0.32
    private static let blinkDuration: CFTimeInterval = 0.15

    /// The shield badge, shown while a VPN is connected.
    var shield = false {
        didSet {
            guard shield != oldValue else { return }
            redraw()
        }
    }

    /// Another icon in place of the capybara, nil for the capybara. Decoded once by whoever
    /// sets it, not per frame; it never turns or blinks.
    var glyph: NSImage? {
        didSet {
            guard glyph !== oldValue else { return }
            // Back to the capybara standing in profile, whatever the turn was when it left.
            timer?.invalidate()
            timer = nil
            facing = false
            turn = 0
            redraw()
        }
    }

    /// The microphone or camera dot, shown while an app uses one.
    var dot: CaptureStatus.Dot? {
        didSet {
            guard dot != oldValue else { return }
            showDot()
            redraw()
        }
    }

    private weak var button: NSStatusBarButton?
    private var dotView: CaptureDotView?
    /// Keeps the frame observer removable: NotificationCenter holds a block observer
    /// until it is removed with this token.
    private var frameObserver: NSObjectProtocol?
    private var timer: Timer?
    private var facing = false
    private var turn: CGFloat = 0
    private var from: CGFloat = 0
    private var start: CFTimeInterval = 0

    init(button: NSStatusBarButton) {
        self.button = button
        button.image = CapybaraIcon.image()
        // The image stays centred when the menu bar resizes the button; the dot follows it.
        button.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: button, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeDot() }
        }
    }

    isolated deinit {
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        timer?.invalidate()
    }

    func face(_ facing: Bool) {
        guard glyph == nil, facing != self.facing else { return }
        self.facing = facing
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stop()
            return
        }
        from = turn
        start = CACurrentMediaTime()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // .common keeps it running while the popover or a menu tracks events.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let elapsed = CACurrentMediaTime() - start
        var blink: CGFloat = 0
        let finished: Bool
        if facing {
            turn = from + (1 - from) * Self.easeOutBack(min(elapsed / Self.turnDuration, 1))
            let b = (elapsed - Self.blinkStart) / Self.blinkDuration
            if b > 0, b < 1 { blink = sin(b * .pi) }
            finished = elapsed >= Self.blinkStart + Self.blinkDuration
        } else {
            let x = min(elapsed / Self.turnBackDuration, 1)
            turn = from * (1 - Self.easeInOut(x))
            finished = x >= 1
        }
        if finished {
            stop()
        } else {
            button?.image = CapybaraIcon.image(turn: turn, blink: blink, shield: shield, dot: dot != nil, glyph: glyph)
        }
    }

    /// Draws the icon as it stands now; a running animation does it on its next frame.
    private func redraw() {
        guard timer == nil else { return }
        button?.image = CapybaraIcon.image(turn: turn, shield: shield, dot: dot != nil, glyph: glyph)
    }

    /// The dot is a view over the button, so the capybara stays a template image that
    /// the menu bar tints like every other icon.
    private func showDot() {
        guard let button else { return }
        guard let dot else {
            dotView?.removeFromSuperview()
            dotView = nil
            return
        }
        let view = dotView ?? CaptureDotView()
        view.color = dot.color
        if view.superview == nil { button.addSubview(view) }
        dotView = view
        placeDot()
    }

    /// Over the ring in the image, wherever the button draws it (normally centred).
    private func placeDot() {
        guard let button, let view = dotView else { return }
        let size = CapybaraIcon.size
        let image =
            button.cell?.imageRect(forBounds: button.bounds)
            ?? NSRect(
                x: button.bounds.midX - size.width / 2, y: button.bounds.midY - size.height / 2,
                width: size.width, height: size.height)
        let center = CapybaraIcon.dotCenter
        let y = button.isFlipped ? image.minY + center.y : image.maxY - center.y
        let r = CapybaraIcon.dotRadius
        view.frame = NSRect(x: image.minX + center.x - r, y: y - r, width: r * 2, height: r * 2)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        turn = facing ? 1 : 0
        button?.image = CapybaraIcon.image(turn: turn, shield: shield, dot: dot != nil, glyph: glyph)
    }

    /// Overshoots a little and settles back, so the turn has some life.
    private static func easeOutBack(_ x: CGFloat) -> CGFloat {
        let s: CGFloat = 1.6
        let x = x - 1
        return x * x * ((s + 1) * x + s) + 1
    }

    private static func easeInOut(_ x: CGFloat) -> CGFloat {
        x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
    }
}

extension CaptureStatus.Dot {
    /// Like macOS's own indicator: green for the camera, orange for the microphone. The
    /// dot on the capybara and the panel's row use it.
    var color: NSColor {
        switch self {
        case .camera: .systemGreen
        case .microphone: .systemOrange
        }
    }
}

/// The coloured microphone or camera dot over the capybara. It redraws its colour when the
/// appearance changes and lets clicks through to the button.
private final class CaptureDotView: NSView {
    var color = NSColor.systemOrange {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = bounds.width / 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
