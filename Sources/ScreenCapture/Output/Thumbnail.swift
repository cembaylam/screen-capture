import AppKit

/// Floating preview in the bottom-right corner after a capture.
/// Click to edit, drag into another app to drop the file, right-click for actions.
final class ThumbnailController: NSObject, NSDraggingSource {
    private static var current: ThumbnailController?

    static func show(image: CGImage, scale: CGFloat) {
        current?.dismiss(animated: false)
        let c = ThumbnailController(image: image, scale: scale)
        current = c
        c.present()
    }

    let image: CGImage
    let scale: CGFloat
    private let panel: NSPanel
    private var dismissWork: DispatchWorkItem?

    private init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = ThumbnailView(controller: self)
    }

    private func present() {
        let maxSize = CGSize(width: 220, height: 160)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let f = min(maxSize.width / w, maxSize.height / h)
        let size = CGSize(width: max(60, w * f), height: max(40, h * f))
        let screen = NSScreen.underMouse ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        panel.setFrame(CGRect(x: vf.maxX - size.width - 20, y: vf.minY + 20, width: size.width, height: size.height), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        scheduleDismiss()
    }

    func scheduleDismiss() {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss(animated: true) }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    func cancelDismiss() { dismissWork?.cancel() }

    func dismiss(animated: Bool) {
        dismissWork?.cancel()
        if Self.current === self { Self.current = nil }
        let panel = self.panel
        guard animated else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 },
                                             completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
    }

    @objc func openEditor() {
        dismiss(animated: false)
        EditorWindowController.open(image: image, scale: scale)
    }

    @objc func copyImage() {
        Clipboard.copy(image, scale: scale)
        Toast.show("Copied to clipboard")
    }

    @objc func saveImage() {
        ImageSaver.saveToDefaultFolder(image, scale: scale, announce: true)
        dismiss(animated: true)
    }

    @objc func pinImage() {
        dismiss(animated: false)
        PinWindowController.pin(image: image, scale: scale)
    }

    @objc func close() { dismiss(animated: true) }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open in Editor", action: #selector(openEditor), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy", action: #selector(copyImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Save", action: #selector(saveImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Pin to Screen", action: #selector(pinImage), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(close), keyEquivalent: "").target = self
        return menu
    }

    func beginDrag(with event: NSEvent, from view: NSView) {
        guard let url = ImageSaver.temporaryPNG(image, scale: scale) else { return }
        cancelDismiss()
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = NSImage(cgImage: image, size: view.bounds.size)
        item.setDraggingFrame(view.bounds, contents: preview)
        view.beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation.isEmpty { scheduleDismiss() } else { dismiss(animated: true) }
    }
}

private final class ThumbnailView: NSView {
    private weak var controller: ThumbnailController?
    private var downEvent: NSEvent?

    init(controller: ThumbnailController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contents = controller.image
        layer?.contentsGravity = .resizeAspectFill
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { controller?.cancelDismiss() }
    override func mouseExited(with event: NSEvent) { controller?.scheduleDismiss() }

    override func mouseDown(with event: NSEvent) { downEvent = event }

    override func mouseDragged(with event: NSEvent) {
        guard let down = downEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        if hypot(dx, dy) > 4 {
            downEvent = nil
            controller?.beginDrag(with: down, from: self)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if downEvent != nil { controller?.openEditor() }
        downEvent = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = controller?.makeMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
