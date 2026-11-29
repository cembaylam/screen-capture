import AppKit

/// A floating, always-on-top screenshot. Drag to move, scroll/pinch to zoom,
/// ⌥-scroll to change opacity, double-click or Esc to close, right-click for more.
final class PinWindowController: NSObject, NSWindowDelegate {
    private static var pins: [PinWindowController] = []

    static func pin(image: CGImage, scale: CGFloat) {
        let pin = PinWindowController(image: image, scale: scale)
        pins.append(pin)
        pin.panel.makeKeyAndOrderFront(nil)
    }

    let image: CGImage
    let scale: CGFloat
    private let baseSize: CGSize
    private var zoom: CGFloat = 1
    let panel: PinPanel

    private init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
        baseSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)

        let screen = NSScreen.underMouse ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let fit = min(1, vf.width * 0.7 / baseSize.width, vf.height * 0.7 / baseSize.height)
        zoom = fit
        let size = CGSize(width: baseSize.width * fit, height: baseSize.height * fit)
        let mouse = NSEvent.mouseLocation
        var origin = CGPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2)
        origin.x = min(max(origin.x, vf.minX), vf.maxX - size.width)
        origin.y = min(max(origin.y, vf.minY), vf.maxY - size.height)

        panel = PinPanel(contentRect: CGRect(origin: origin, size: size),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .floating
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.contentView = PinView(controller: self)
    }

    func close() { panel.close() }

    func windowWillClose(_ notification: Notification) {
        Self.pins.removeAll { $0 === self }
    }

    func zoom(by delta: CGFloat, around point: CGPoint? = nil) {
        let newZoom = min(max(zoom * (1 + delta), 0.1), 8)
        guard newZoom != zoom else { return }
        zoom = newZoom
        let old = panel.frame
        let size = CGSize(width: baseSize.width * zoom, height: baseSize.height * zoom)
        let anchor = point ?? CGPoint(x: old.width / 2, y: old.height / 2)
        let fx = anchor.x / old.width, fy = anchor.y / old.height
        let origin = CGPoint(x: old.minX + anchor.x - size.width * fx, y: old.minY + anchor.y - size.height * fy)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    func changeOpacity(by delta: CGFloat) {
        panel.alphaValue = min(max(panel.alphaValue + delta, 0.15), 1)
    }

    @objc func copyImage() {
        Clipboard.copy(image, scale: scale)
        Toast.show("Copied to clipboard")
    }

    @objc func saveImage() {
        ImageSaver.saveToDefaultFolder(image, scale: scale, announce: true)
    }

    @objc func openInEditor() {
        EditorWindowController.open(image: image, scale: scale)
        close()
    }

    @objc func setOpacity(_ sender: NSMenuItem) {
        panel.alphaValue = CGFloat(sender.tag) / 100
    }

    @objc func closePin() { close() }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyImage), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "Save", action: #selector(saveImage), keyEquivalent: "s").target = self
        menu.addItem(withTitle: "Open in Editor", action: #selector(openInEditor), keyEquivalent: "e").target = self
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for value in [100, 75, 50, 25] {
            let item = sub.addItem(withTitle: "\(value)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.tag = value
            item.target = self
            item.state = Int((panel.alphaValue * 100).rounded()) == value ? .on : .off
        }
        opacity.submenu = sub
        menu.addItem(opacity)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(closePin), keyEquivalent: "w").target = self
        return menu
    }
}

final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class PinView: NSView {
    private weak var controller: PinWindowController?

    init(controller: PinWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contents = controller.image
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .nearest
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.25).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            controller?.close()
        } else {
            window?.performDrag(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.04)
        if event.modifierFlags.contains(.option) {
            controller?.changeOpacity(by: delta)
        } else {
            controller?.zoom(by: delta, around: convert(event.locationInWindow, from: nil))
        }
    }

    override func magnify(with event: NSEvent) {
        controller?.zoom(by: event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = controller?.makeMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { controller?.close(); return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "c": controller?.copyImage(); return true
        case "s": controller?.saveImage(); return true
        case "w": controller?.close(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}
