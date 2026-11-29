import AppKit
import UniformTypeIdentifiers

final class EditorWindowController: NSWindowController, NSWindowDelegate, EditorCanvasDelegate {
    private static var openEditors: [EditorWindowController] = []

    // Remembered across editors.
    private static var lastTool: Tool = .arrow
    private static var lastColor: NSColor = palette[0]
    private static var lastWidthIndex = 1

    private static let palette: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.84, blue: 0.04, alpha: 1),
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),
        NSColor(srgbRed: 0.00, green: 0.48, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1),
        NSColor(srgbRed: 0.00, green: 0.00, blue: 0.00, alpha: 1),
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1),
    ]
    private static let widths: [CGFloat] = [3, 5, 9]

    static func open(image: CGImage, scale: CGFloat) {
        let editor = EditorWindowController(image: image, scale: scale)
        openEditors.append(editor)
        editor.present()
    }

    private let canvas: EditorCanvasView
    private let scrollView = NSScrollView()
    private var toolControl: NSSegmentedControl!
    private var widthControl: NSSegmentedControl!
    private var colorWell: NSColorWell!
    private var swatches: [ColorSwatch] = []
    private let statusLabel = NSTextField(labelWithString: "")
    private var hoverText = ""

    private init(image: CGImage, scale: CGFloat) {
        canvas = EditorCanvasView(image: image, scale: scale)
        let window = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 820, height: 320)
        window.title = "Screenshot"
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.editor = self
        window.delegate = self
        canvas.delegate = self
        buildUI()
        canvas.tool = Self.lastTool
        canvas.color = Self.lastColor
        canvas.strokeWidth = Self.widths[Self.lastWidthIndex]
        syncControls()
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - UI

    private func symbol(_ name: String, _ description: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage(size: CGSize(width: 16, height: 16))
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        toolControl = NSSegmentedControl(images: Tool.allCases.map { symbol($0.symbol, $0.title) },
                                         trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        for tool in Tool.allCases {
            toolControl.setToolTip("\(tool.title) (\(tool.key.uppercased()))", forSegment: tool.rawValue)
        }

        swatches = Self.palette.map { ColorSwatch(color: $0, target: self, action: #selector(swatchClicked(_:))) }
        let swatchStack = NSStackView(views: swatches)
        swatchStack.spacing = 2

        colorWell = NSColorWell(style: .minimal)
        colorWell.target = self
        colorWell.action = #selector(colorWellChanged(_:))
        colorWell.toolTip = "Custom color"

        widthControl = NSSegmentedControl(labels: ["S", "M", "L"], trackingMode: .selectOne,
                                          target: self, action: #selector(widthChanged(_:)))
        widthControl.toolTip = "Line width"

        let ocr = button("text.viewfinder", "Copy Text (⇧⌘T)", #selector(recognizeText(_:)))
        let pin = button("pin", "Pin to Screen (⌘P)", #selector(pinToScreen(_:)))
        let save = button("square.and.arrow.down", "Save (⌘S)", #selector(saveDocument(_:)))
        let copy = button("doc.on.doc", "Copy (⌘C)", #selector(copy(_:)))

        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 10
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        for v in [toolControl!, swatchStack, colorWell!, widthControl!] as [NSView] { bar.addView(v, in: .leading) }
        for v in [ocr, pin, save, copy] { bar.addView(v, in: .trailing) }
        bar.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        let clip = CenteringClipView()
        scrollView.contentView = clip
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 32
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .underPageBackgroundColor
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        NotificationCenter.default.addObserver(self, selector: #selector(magnificationChanged),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(bar)
        content.addSubview(divider)
        content.addSubview(scrollView)
        content.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            divider.topAnchor.constraint(equalTo: bar.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            statusLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
        ])
    }

    private func button(_ symbolName: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: symbol(symbolName, tip), target: self, action: action)
        b.bezelStyle = .push
        b.toolTip = tip
        return b
    }

    /// Height used by the toolbar + status bar around the scroll view.
    private var chromeHeight: CGFloat { 44 + 24 }

    private func present() {
        guard let window else { return }
        let screen = NSScreen.underMouse ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let size = canvas.imageSize
        let titleBar = window.frame.height - window.contentLayoutRect.height
        let maxW = vf.width * 0.92, maxH = vf.height * 0.92 - titleBar - chromeHeight
        let fit = min(1, maxW / size.width, maxH / size.height)
        let contentSize = CGSize(width: max(window.minSize.width, size.width * fit + 2),
                                 height: max(window.minSize.height - titleBar, size.height * fit + chromeHeight + 2))
        window.setContentSize(contentSize)
        let frame = window.frame
        window.setFrameOrigin(CGPoint(x: vf.midX - frame.width / 2, y: vf.midY - frame.height / 2))
        scrollView.magnification = fit
        canvas.magnificationDidChange()
        updateStatus()

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
    }

    private func updateTitle() {
        let s = canvas.imageSize
        window?.title = "Screenshot — \(Int(s.width.rounded())) × \(Int(s.height.rounded()))"
    }

    private func updateStatus() {
        let img = canvas.state.image
        let zoom = Int((scrollView.magnification * 100).rounded())
        statusLabel.stringValue = "\(img.width) × \(img.height) px  ·  \(zoom)%" + (hoverText.isEmpty ? "" : "  ·  " + hoverText)
    }

    private func syncControls() {
        toolControl.selectedSegment = canvas.tool.rawValue
        let color = canvas.selectedAnnotation?.color ?? canvas.color
        for s in swatches { s.isChosen = s.swatchColor == color }
        colorWell.color = color
        let width = canvas.selectedAnnotation?.width ?? canvas.strokeWidth
        widthControl.selectedSegment = Self.widths.firstIndex(of: width) ?? 1
    }

    // MARK: - Control actions

    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        canvasRequestsTool(Tool(rawValue: sender.selectedSegment) ?? .arrow)
    }

    @objc private func swatchClicked(_ sender: ColorSwatch) { setColor(sender.swatchColor) }
    @objc private func colorWellChanged(_ sender: NSColorWell) { setColor(sender.color) }

    private func setColor(_ color: NSColor) {
        canvas.color = color
        Self.lastColor = color
        canvas.applyStyleToSelection(color: color)
        syncControls()
    }

    @objc private func widthChanged(_ sender: NSSegmentedControl) {
        let i = max(0, sender.selectedSegment)
        canvas.strokeWidth = Self.widths[i]
        Self.lastWidthIndex = i
        canvas.applyStyleToSelection(width: Self.widths[i])
    }

    @objc private func magnificationChanged() {
        canvas.magnificationDidChange()
        updateStatus()
    }

    // MARK: - Menu / responder actions

    @objc func copy(_ sender: Any?) {
        guard let image = canvas.renderedImage() else { return }
        Clipboard.copy(image, scale: canvas.scale)
        Toast.show("Copied to clipboard")
        window?.close()
    }

    @objc func saveDocument(_ sender: Any?) {
        guard let image = canvas.renderedImage() else { return }
        ImageSaver.saveToDefaultFolder(image, scale: canvas.scale, announce: true)
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard let window, let image = canvas.renderedImage() else { return }
        let scale = canvas.scale
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = ImageSaver.fileName(ext: Prefs.format.fileExtension)
        panel.directoryURL = Prefs.saveFolder
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let format: ImageFormat = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? .jpeg : .png
            Task {
                do {
                    try await ImageSaver.save(image, scale: scale, to: url, format: format)
                    Toast.show("Saved \(url.lastPathComponent)")
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
        }
    }

    @objc func pinToScreen(_ sender: Any?) {
        guard let image = canvas.renderedImage() else { return }
        PinWindowController.pin(image: image, scale: canvas.scale)
        window?.close()
    }

    @objc func recognizeText(_ sender: Any?) {
        OCRAction.recognizeAndCopy(canvas.state.image)
    }

    @objc func zoomIn(_ sender: Any?) { setZoom(scrollView.magnification * 1.5) }
    @objc func zoomOut(_ sender: Any?) { setZoom(scrollView.magnification / 1.5) }
    @objc func zoomActualSize(_ sender: Any?) { setZoom(1) }

    @objc func zoomToFit(_ sender: Any?) {
        scrollView.magnify(toFit: canvas.bounds)
        magnificationChanged()
    }

    private func setZoom(_ value: CGFloat) {
        let clip = scrollView.contentView
        let center = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        scrollView.setMagnification(value, centeredAt: center)
        magnificationChanged()
    }

    // MARK: - EditorCanvasDelegate

    func canvasDidChangeImageSize() {
        updateTitle()
        updateStatus()
    }

    func canvasSelectionDidChange(_ annotation: Annotation?) {
        syncControls()
    }

    func canvasHoverDidChange(point: CGPoint?, hex: String?) {
        if let point {
            hoverText = "\(Int(point.x)), \(Int(point.y))" + (hex.map { "  ·  \($0)" } ?? "")
        } else {
            hoverText = ""
        }
        updateStatus()
    }

    func canvasRequestsTool(_ tool: Tool) {
        canvas.tool = tool
        Self.lastTool = tool == .crop ? .arrow : tool
        syncControls()
    }

    func canvasRequestsClose() {
        window?.performClose(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        Self.openEditors.removeAll { $0 === self }
        // Hand focus back to the previous app when no editor remains.
        if Self.openEditors.isEmpty && !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0 !== window }) {
            DispatchQueue.main.async { NSApp.deactivate() }
        }
    }
}

/// Handles the editor's main shortcuts before the focused control or the menu sees them,
/// so they work wherever the focus is (toolbar, text annotation being typed, …).
final class EditorWindow: NSWindow {
    weak var editor: EditorWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let editor, mods == .command || mods == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch (key, mods.contains(.shift)) {
        case ("c", false):
            // Copying selected text inside a text annotation keeps working.
            if let text = firstResponder as? NSTextView, text.selectedRange().length > 0 {
                return super.performKeyEquivalent(with: event)
            }
            editor.copy(nil)
        case ("s", false): editor.saveDocument(nil)
        case ("s", true): editor.saveDocumentAs(nil)
        case ("p", false): editor.pinToScreen(nil)
        case ("t", true): editor.recognizeText(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

/// Keeps the document centered when it is smaller than the visible area.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        let f = doc.frame
        if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
        if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
        return r
    }
}

final class ColorSwatch: NSButton {
    let swatchColor: NSColor
    var isChosen = false { didSet { needsDisplay = true } }

    init(color: NSColor, target: AnyObject, action: Selector) {
        swatchColor = color
        super.init(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 20).isActive = true
        heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3.5, dy: 3.5)
        swatchColor.setFill()
        let dot = NSBezierPath(ovalIn: r)
        dot.fill()
        NSColor.separatorColor.setStroke()
        dot.lineWidth = 1
        dot.stroke()
        if isChosen {
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}
