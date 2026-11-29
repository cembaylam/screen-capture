import AppKit
import QuartzCore

enum OverlayMode {
    case area, window
}

enum OverlayResult {
    case cancelled
    /// Rect is local to the shot's screen, in points with bottom-left origin.
    case region(DisplayShot, CGRect)
    case window(WindowInfo, DisplayShot)
}

/// Shows the frozen screenshot full-screen on every display and lets the user pick a region or window.
final class CaptureOverlayController {
    private let shots: [DisplayShot]
    let windows: [WindowInfo]
    private(set) var mode: OverlayMode
    private var overlayWindows: [OverlayWindow] = []
    private var completion: ((OverlayResult) -> Void)?

    init(shots: [DisplayShot], windows: [WindowInfo], mode: OverlayMode, completion: @escaping (OverlayResult) -> Void) {
        self.shots = shots
        self.windows = windows
        self.mode = mode
        self.completion = completion
    }

    func show() {
        overlayWindows = shots.map { OverlayWindow(shot: $0, controller: self) }
        NSApp.activate()
        for window in overlayWindows { window.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        let target = overlayWindows.first { NSMouseInRect(mouse, $0.frame, false) } ?? overlayWindows.first
        target?.makeKey()
        for window in overlayWindows { window.overlayView.syncToMouse() }
        NSCursor.crosshair.set()
        Sound.playSelectionStart()
    }

    func toggleMode() {
        mode = mode == .area ? .window : .area
        for window in overlayWindows { window.overlayView.syncToMouse() }
    }

    func window(atQuartz point: CGPoint) -> WindowInfo? {
        windows.first { $0.frame.contains(point) }
    }

    func mouseEntered(_ window: OverlayWindow) {
        if !window.isKeyWindow { window.makeKey() }
        for other in overlayWindows where other !== window { other.overlayView.clearHover() }
    }

    func finish(_ result: OverlayResult) {
        guard let completion else { return }
        self.completion = nil
        for window in overlayWindows { window.orderOut(nil) }
        overlayWindows.removeAll()
        completion(result)
    }
}

/// Non-activating panel: it becomes key (receives Esc/Space/Return) even if the system
/// declines to activate the app.
final class OverlayWindow: NSPanel {
    let overlayView: OverlayView

    init(shot: DisplayShot, controller: CaptureOverlayController) {
        overlayView = OverlayView(shot: shot, controller: controller)
        super.init(contentRect: shot.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlayView
        setFrame(shot.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    private let shot: DisplayShot
    private unowned let controller: CaptureOverlayController

    private let root = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let hLine = CALayer()
    private let vLine = CALayer()
    private let sizeLabel = OverlayLabel()
    private let loupe = CALayer()
    private let loupeImage = CALayer()
    private let loupeCenter = CALayer()
    private let infoLabel = OverlayLabel()

    private var mouse: CGPoint?
    private var dragStart: CGPoint?
    private var selection: CGRect?
    private var hovered: WindowInfo?

    private let loupePixels = 15
    private let loupeSize: CGFloat = 135

    init(shot: DisplayShot, controller: CaptureOverlayController) {
        self.shot = shot
        self.controller = controller
        super.init(frame: CGRect(origin: .zero, size: shot.frame.size))

        root.contents = shot.image
        root.contentsGravity = .resize
        root.actions = Self.noActions
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true

        let scale = shot.screen.backingScaleFactor
        for l in [dimLayer, borderLayer, hLine, vLine, loupe, loupeImage, loupeCenter] as [CALayer] {
            l.actions = Self.noActions
            l.contentsScale = scale
        }

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.35).cgColor
        root.addSublayer(dimLayer)

        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1
        root.addSublayer(borderLayer)

        for line in [hLine, vLine] {
            line.backgroundColor = NSColor.white.cgColor
            line.compositingFilter = "differenceBlendMode"
            root.addSublayer(line)
        }

        loupe.frame = CGRect(x: 0, y: 0, width: loupeSize, height: loupeSize)
        loupe.backgroundColor = NSColor.black.cgColor
        loupe.cornerRadius = 10
        loupe.masksToBounds = true
        loupe.borderWidth = 1.5
        loupe.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        loupeImage.magnificationFilter = .nearest
        loupe.addSublayer(loupeImage)
        let cell = loupeSize / CGFloat(loupePixels)
        let half = CGFloat(loupePixels / 2)
        loupeCenter.frame = CGRect(x: half * cell, y: half * cell, width: cell, height: cell)
        loupeCenter.borderWidth = 1.5
        loupeCenter.borderColor = NSColor.systemRed.cgColor
        loupe.addSublayer(loupeCenter)
        root.addSublayer(loupe)

        sizeLabel.setup(scale: scale)
        infoLabel.setup(scale: scale)
        root.addSublayer(sizeLabel)
        root.addSublayer(infoLabel)

        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let noActions: [String: CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "path": NSNull(), "contents": NSNull(),
        "hidden": NSNull(), "frame": NSNull(), "sublayers": NSNull(), "string": NSNull(),
    ]

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    // MARK: - State

    func syncToMouse() {
        guard let window else { return }
        let global = NSEvent.mouseLocation
        if NSMouseInRect(global, window.frame, false) {
            mouse = CGPoint(x: global.x - window.frame.minX, y: global.y - window.frame.minY)
            updateHover()
        } else {
            mouse = nil
            hovered = nil
        }
        update()
    }

    func clearHover() {
        mouse = nil
        hovered = nil
        update()
    }

    private func updateHover() {
        guard selection == nil, let mouse else { hovered = nil; return }
        hovered = controller.window(atQuartz: shot.quartzPoint(fromLocal: mouse))
    }

    private func hoveredRect() -> CGRect? {
        guard let hovered else { return nil }
        let r = shot.localRect(fromQuartz: hovered.frame).intersection(bounds)
        return r.isEmpty ? nil : r
    }

    private func pixelAligned(_ r: CGRect) -> CGRect {
        let s = shot.scale
        let x0 = (r.minX * s).rounded() / s, y0 = (r.minY * s).rounded() / s
        let x1 = (r.maxX * s).rounded() / s, y1 = (r.maxY * s).rounded() / s
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    // MARK: - Rendering

    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let b = bounds
        let hole: CGRect?
        let isSelection: Bool
        if let selection {
            hole = selection
            isSelection = true
        } else {
            hole = hoveredRect()
            isSelection = false
        }

        let dim = CGMutablePath()
        if let hole {
            dim.addRect(b)
            dim.addRect(hole)
        }
        dimLayer.path = dim

        if let hole {
            borderLayer.path = CGPath(rect: hole.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            borderLayer.strokeColor = (isSelection ? NSColor.white : NSColor.controlAccentColor).cgColor
            borderLayer.lineWidth = isSelection ? 1 : 2
            borderLayer.fillColor = isSelection ? nil : NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        } else {
            borderLayer.path = nil
        }

        guard let mouse else {
            hLine.isHidden = true
            vLine.isHidden = true
            loupe.isHidden = true
            infoLabel.isHidden = true
            sizeLabel.isHidden = true
            return
        }

        let showCrosshair = controller.mode == .area
        hLine.isHidden = !showCrosshair
        vLine.isHidden = !showCrosshair
        let lineWidth = 1 / shot.screen.backingScaleFactor
        hLine.frame = CGRect(x: 0, y: floor(mouse.y), width: b.width, height: lineWidth)
        vLine.frame = CGRect(x: floor(mouse.x), y: 0, width: lineWidth, height: b.height)

        // Size label
        if let selection {
            sizeLabel.isHidden = false
            sizeLabel.text = "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))"
            var origin = CGPoint(x: selection.minX, y: selection.maxY + 6)
            if origin.y + sizeLabel.frame.height > b.maxY { origin.y = selection.maxY - sizeLabel.frame.height - 6 }
            origin.x = min(max(origin.x, 4), b.maxX - sizeLabel.frame.width - 4)
            sizeLabel.frame.origin = origin
        } else {
            sizeLabel.isHidden = true
        }

        // Magnifier
        let s = shot.scale
        let px = Int(floor(mouse.x * s))
        let py = Int(floor((b.height - mouse.y) * s))
        let showLoupe = Prefs.showMagnifier && controller.mode == .area
        loupe.isHidden = !showLoupe
        if showLoupe {
            let n = loupePixels
            let full = CGRect(x: px - n / 2, y: py - n / 2, width: n, height: n)
            let visible = full.intersection(CGRect(x: 0, y: 0, width: shot.image.width, height: shot.image.height))
            let cell = loupeSize / CGFloat(n)
            if !visible.isEmpty, let crop = shot.image.cropping(to: visible) {
                loupeImage.contents = crop
                loupeImage.frame = CGRect(x: (visible.minX - full.minX) * cell,
                                          y: (full.maxY - visible.maxY) * cell,
                                          width: visible.width * cell, height: visible.height * cell)
            } else {
                loupeImage.contents = nil
            }
        }

        let hex = PixelSampler.hex(in: shot.image, x: px, y: py) ?? ""
        infoLabel.text = "\(Int(mouse.x)), \(Int(b.height - mouse.y))   \(hex)"
        infoLabel.isHidden = controller.mode != .area

        // Place the magnifier + info below-right of the cursor, flipping near edges.
        let blockWidth = max(showLoupe ? loupeSize : 0, infoLabel.frame.width)
        let blockHeight = (showLoupe ? loupeSize + 4 : 0) + infoLabel.frame.height
        var x = mouse.x + 22
        var y = mouse.y - 22 - blockHeight
        if x + blockWidth > b.maxX - 4 { x = mouse.x - 22 - blockWidth }
        if y < b.minY + 4 { y = mouse.y + 22 }
        infoLabel.frame.origin = CGPoint(x: x, y: y)
        loupe.frame.origin = CGPoint(x: x, y: y + infoLabel.frame.height + 4)
    }

    // MARK: - Events

    override func mouseEntered(with event: NSEvent) {
        if let window = window as? OverlayWindow { controller.mouseEntered(window) }
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        mouse = convert(event.locationInWindow, from: nil)
        updateHover()
        update()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        dragStart = p
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        guard controller.mode == .area, let start = dragStart else { update(); return }
        var end = p
        if event.modifierFlags.contains(.shift) {
            let side = max(abs(p.x - start.x), abs(p.y - start.y))
            end = CGPoint(x: start.x + (p.x >= start.x ? side : -side), y: start.y + (p.y >= start.y ? side : -side))
        }
        let r = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                       width: abs(end.x - start.x), height: abs(end.y - start.y)).intersection(bounds)
        if r.width >= 2 || r.height >= 2 {
            selection = pixelAligned(r)
            hovered = nil
        }
        update()
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        if let selection, selection.width >= 3, selection.height >= 3 {
            controller.finish(.region(shot, selection))
            return
        }
        selection = nil
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        updateHover()
        if let hovered, let rect = hoveredRect() {
            if controller.mode == .window {
                controller.finish(.window(hovered, shot))
            } else {
                controller.finish(.region(shot, pixelAligned(rect)))
            }
            return
        }
        update()
    }

    override func rightMouseDown(with event: NSEvent) {
        controller.finish(.cancelled)
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: // Esc
            controller.finish(.cancelled)
        case 49: // Space
            selection = nil
            dragStart = nil
            controller.toggleMode()
        case 36, 76: // Return: whole display
            controller.finish(.region(shot, bounds))
        case 8: // C: copy color under cursor
            if let mouse {
                let s = shot.scale
                if let hex = PixelSampler.hex(in: shot.image, x: Int(mouse.x * s), y: Int((bounds.height - mouse.y) * s)) {
                    Clipboard.copyText(hex)
                    controller.finish(.cancelled)
                    Toast.show("Copied \(hex)")
                }
            }
        case 123, 124, 125, 126: // Arrows: nudge cursor by one point
            let d: CGPoint = switch Int(event.keyCode) {
            case 123: CGPoint(x: -1, y: 0)
            case 124: CGPoint(x: 1, y: 0)
            case 125: CGPoint(x: 0, y: 1)
            default: CGPoint(x: 0, y: -1)
            }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let current = NSEvent.mouseLocation
            let quartz = CGPoint(x: current.x + d.x * step, y: ScreenGeometry.primaryHeight - current.y + d.y * step)
            CGWarpMouseCursorPosition(quartz)
            CGAssociateMouseAndMouseCursorPosition(1)
            syncToMouse()
        default:
            super.keyDown(with: event)
        }
    }
}

/// Small rounded text badge used in the overlay.
final class OverlayLabel: CALayer {
    private let textLayer = CATextLayer()
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            textLayer.string = text
            let size = (text as NSString).size(withAttributes: [.font: font])
            bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 12, height: ceil(size.height) + 6)
            textLayer.frame = bounds.insetBy(dx: 6, dy: 3)
        }
    }

    func setup(scale: CGFloat) {
        actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        anchorPoint = .zero
        backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        cornerRadius = 4
        contentsScale = scale
        textLayer.contentsScale = scale
        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.foregroundColor = NSColor.white.cgColor
        textLayer.actions = ["contents": NSNull(), "string": NSNull(), "bounds": NSNull(), "position": NSNull()]
        addSublayer(textLayer)
        text = " "
    }
}

enum PixelSampler {
    /// sRGB color of a single pixel (top-left origin pixel coordinates).
    static func rgb(in image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8)? {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: ImageUtil.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return ok ? (bytes[0], bytes[1], bytes[2]) : nil
    }

    static func hex(in image: CGImage, x: Int, y: Int) -> String? {
        rgb(in: image, x: x, y: y).map { hexString($0.0, $0.1, $0.2) }
    }

    static func hexString(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> String {
        String(format: "#%02X%02X%02X", r, g, b)
    }
}
