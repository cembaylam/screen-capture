import AppKit

struct EditorState {
    var image: CGImage
    var annotations: [Annotation]

    func isSame(as other: EditorState) -> Bool {
        image === other.image && annotations == other.annotations
    }
}

protocol EditorCanvasDelegate: AnyObject {
    func canvasDidChangeImageSize()
    func canvasSelectionDidChange(_ annotation: Annotation?)
    func canvasHoverDidChange(point: CGPoint?, hex: String?)
    func canvasRequestsTool(_ tool: Tool)
    func canvasRequestsClose()
}

/// Displays the screenshot and its annotations. Coordinates: image points, top-left origin.
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    weak var delegate: EditorCanvasDelegate?
    let scale: CGFloat
    private(set) var state: EditorState

    var tool: Tool = .arrow {
        didSet {
            endTextEditing()
            overlay.measure = nil
            overlay.hover = nil
            if tool != .select && tool.annotationKind == nil { select(nil) }
            window?.invalidateCursorRects(for: self)
        }
    }
    var color: NSColor = .systemRed
    var strokeWidth: CGFloat = 5

    private(set) var selectedID: UUID?
    private let overlay = CanvasOverlayView()
    private let pixelCache = PixelateCache()
    private var pixelBuffer: PixelBuffer?

    private enum Drag {
        case none
        case creating(UUID)
        case moving(UUID, CGPoint, Annotation)
        case handle(UUID, Bool, Annotation)
        case cropping(CGPoint)
        case measuring(CGPoint)
    }
    private var drag: Drag = .none
    private var changeOrigin: EditorState?

    private var textField: NSTextField?
    private var editingAnnotation: Annotation?

    init(image: CGImage, scale: CGFloat) {
        self.scale = scale
        state = EditorState(image: image, annotations: [])
        super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        overlay.canvas = self
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var imageSize: CGSize {
        CGSize(width: CGFloat(state.image.width) / scale, height: CGFloat(state.image.height) / scale)
    }

    var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }

    var selectedAnnotation: Annotation? {
        guard let selectedID else { return nil }
        return state.annotations.first { $0.id == selectedID }
    }

    var pixels: PixelBuffer? {
        if pixelBuffer == nil { pixelBuffer = PixelBuffer(image: state.image) }
        return pixelBuffer
    }

    func magnificationDidChange() {
        needsDisplay = true
        overlay.needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = magnification >= 2 ? .none : .high
        AnnotationRenderer.drawImage(state.image, in: bounds, ctx: ctx)
        ctx.interpolationQuality = .high
        let editingID = textField != nil ? editingAnnotation?.id : nil
        for a in state.annotations where a.id != editingID && a.bounds.intersects(dirtyRect) {
            AnnotationRenderer.draw(a, in: ctx, pixelated: pixelated(a))
        }
    }

    private func pixelated(_ a: Annotation) -> (CGImage, CGRect)? {
        a.kind == .blur ? pixelCache.image(for: a, base: state.image, scale: scale) : nil
    }

    /// Final image with annotations burned in, at full pixel resolution.
    func renderedImage() -> CGImage? {
        endTextEditing()
        let image = state.image
        guard !state.annotations.isEmpty else { return image }
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? ImageUtil.sRGB
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(image.height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.interpolationQuality = .none
        AnnotationRenderer.drawImage(image, in: CGRect(origin: .zero, size: imageSize), ctx: ctx)
        ctx.interpolationQuality = .high
        for a in state.annotations {
            AnnotationRenderer.draw(a, in: ctx, pixelated: pixelated(a))
        }
        return ctx.makeImage()
    }

    private func invalidate(_ a: Annotation?) {
        guard let a else { return }
        setNeedsDisplay(a.bounds)
    }

    // MARK: - State & undo

    private func beginChange() {
        if changeOrigin == nil { changeOrigin = state }
    }

    private func endChange() {
        guard let old = changeOrigin else { return }
        changeOrigin = nil
        if !old.isSame(as: state) { registerUndo(old) }
    }

    private func registerUndo(_ old: EditorState) {
        undoManager?.registerUndo(withTarget: self) { canvas in
            let current = canvas.state
            canvas.apply(old)
            canvas.registerUndo(current)
        }
    }

    private func apply(_ newState: EditorState) {
        endTextEditing()
        let imageChanged = newState.image !== state.image
        state = newState
        if imageChanged {
            pixelBuffer = nil
            pixelCache.removeAll()
            setFrameSize(imageSize)
            delegate?.canvasDidChangeImageSize()
        }
        if let selectedID, !state.annotations.contains(where: { $0.id == selectedID }) { select(nil) }
        needsDisplay = true
        overlay.needsDisplay = true
    }

    private func index(of id: UUID) -> Int? { state.annotations.firstIndex { $0.id == id } }

    private func replace(_ a: Annotation) {
        guard let i = index(of: a.id) else { return }
        invalidate(state.annotations[i])
        state.annotations[i] = a
        invalidate(a)
        overlay.needsDisplay = true
    }

    private func select(_ id: UUID?) {
        guard selectedID != id else { return }
        selectedID = id
        overlay.needsDisplay = true
        delegate?.canvasSelectionDidChange(selectedAnnotation)
    }

    func applyStyleToSelection(color: NSColor? = nil, width: CGFloat? = nil) {
        guard var a = selectedAnnotation else { return }
        beginChange()
        if let color { a.color = color }
        if let width { a.width = width }
        replace(a)
        endChange()
    }

    func deleteSelection() {
        guard let id = selectedID, let i = index(of: id) else { return }
        beginChange()
        invalidate(state.annotations[i])
        state.annotations.remove(at: i)
        select(nil)
        endChange()
    }

    private func topmost(at p: CGPoint) -> Annotation? {
        let tol = 5 / magnification
        return state.annotations.last { $0.hitTest(p, tolerance: tol) }
    }

    private func nextStepNumber() -> Int {
        (state.annotations.filter { $0.kind == .step }.map(\.number).max() ?? 0) + 1
    }

    // MARK: - Mouse

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        let wasEditingText = textField != nil
        endTextEditing()
        window?.makeFirstResponder(self)
        let p = point(event)
        overlay.measure = nil

        // Grab the selected annotation's handles/body with any shape tool.
        if tool == .select || tool.annotationKind != nil, let sel = selectedAnnotation {
            let r = 7 / magnification
            if sel.kind.isTwoPoint && hypot(p.x - sel.start.x, p.y - sel.start.y) <= r {
                beginChange(); drag = .handle(sel.id, true, sel); return
            }
            if sel.kind.isTwoPoint && hypot(p.x - sel.end.x, p.y - sel.end.y) <= r {
                beginChange(); drag = .handle(sel.id, false, sel); return
            }
            if sel.hitTest(p, tolerance: 5 / magnification) && tool != .text {
                if event.clickCount == 2 && sel.kind == .text { beginEditing(sel); return }
                beginChange(); drag = .moving(sel.id, p, sel); return
            }
        }

        switch tool {
        case .select:
            if let hit = topmost(at: p) {
                select(hit.id)
                if event.clickCount == 2 && hit.kind == .text { beginEditing(hit); return }
                beginChange()
                drag = .moving(hit.id, p, hit)
            } else {
                select(nil)
            }
        case .text:
            if let hit = topmost(at: p), hit.kind == .text {
                select(hit.id)
                beginEditing(hit)
            } else if !wasEditingText {
                let a = Annotation(kind: .text, start: p, end: p, color: color, width: strokeWidth)
                beginEditing(a)
            } else {
                select(nil)
            }
        case .step:
            beginChange()
            let a = Annotation(kind: .step, start: p, end: p, color: color, width: strokeWidth, number: nextStepNumber())
            state.annotations.append(a)
            invalidate(a)
            select(a.id)
            endChange()
        case .crop:
            drag = .cropping(p)
        case .ruler:
            drag = .measuring(p)
        case .picker:
            copyColor(at: p)
        default:
            guard let kind = tool.annotationKind else { return }
            beginChange()
            let a = Annotation(kind: kind, start: p, end: p, color: color, width: strokeWidth, points: kind == .pen ? [p] : [])
            state.annotations.append(a)
            select(a.id)
            drag = .creating(a.id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .none:
            return
        case .creating(let id):
            guard let i = index(of: id) else { return }
            var a = state.annotations[i]
            if a.kind == .pen {
                // Skip sub-point jitter to keep the stroke light.
                guard let last = a.points.last, hypot(p.x - last.x, p.y - last.y) >= 1 / magnification else { return }
                a.points.append(p)
                a.end = p
            } else {
                a.end = shift ? Geometry.constrain(p, from: a.start, kind: a.kind) : p
            }
            replace(a)
        case .moving(_, let origin, let original):
            var a = original
            a.offset(dx: p.x - origin.x, dy: p.y - origin.y)
            replace(a)
        case .handle(_, let isStart, let original):
            var a = original
            if isStart {
                a.start = shift ? Geometry.constrain(p, from: a.end, kind: a.kind) : p
            } else {
                a.end = shift ? Geometry.constrain(p, from: a.start, kind: a.kind) : p
            }
            replace(a)
        case .cropping(let s):
            let end = shift ? Geometry.constrain(p, from: s, kind: .rect) : p
            overlay.cropRect = Geometry.rect(s, end).intersection(bounds)
        case .measuring(let s):
            overlay.measure = (s, shift ? Geometry.constrain(p, from: s, kind: .line) : p)
        }
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .creating(let id):
            if let i = index(of: id), state.annotations[i].isTooSmall {
                invalidate(state.annotations[i])
                state.annotations.remove(at: i)
                select(nil)
            }
            endChange()
        case .moving, .handle:
            endChange()
        case .cropping:
            if let r = overlay.cropRect, r.width >= 4, r.height >= 4 { crop(to: r) }
            overlay.cropRect = nil
        default:
            break
        }
        drag = .none
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        updateHover(p)
    }

    override func mouseExited(with event: NSEvent) {
        overlay.hover = nil
        delegate?.canvasHoverDidChange(point: nil, hex: nil)
    }

    private func updateHover(_ p: CGPoint) {
        let px = Int(p.x * scale), py = Int(p.y * scale)
        let hex = pixels?.hex(px, py)
        delegate?.canvasHoverDidChange(point: p, hex: hex)
        switch tool {
        case .ruler:
            if let pb = pixels, let span = pb.span(x: px, y: py) {
                let r = CGRect(x: CGFloat(span.left) / scale, y: CGFloat(span.top) / scale,
                               width: CGFloat(span.right - span.left + 1) / scale,
                               height: CGFloat(span.bottom - span.top + 1) / scale)
                overlay.hover = .ruler(point: p, span: r)
            } else {
                overlay.hover = nil
            }
        case .picker:
            overlay.hover = hex.map { .picker(point: p, hex: $0) }
        default:
            if overlay.hover != nil { overlay.hover = nil }
        }
    }

    override func resetCursorRects() {
        let cursor: NSCursor = switch tool {
        case .select: .arrow
        case .text: .iBeam
        default: .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    private func copyColor(at p: CGPoint) {
        guard let hex = pixels?.hex(Int(p.x * scale), Int(p.y * scale)) else { return }
        Clipboard.copyText(hex)
        Toast.show("Copied \(hex)")
    }

    // MARK: - Crop

    private func crop(to r: CGRect) {
        let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: state.image.width, height: state.image.height))
        guard !px.isEmpty, let cropped = state.image.cropping(to: px) else { return }
        let image = ImageUtil.copy(cropped) ?? cropped
        let dx = px.minX / scale, dy = px.minY / scale
        var new = state
        new.image = image
        for i in new.annotations.indices { new.annotations[i].offset(dx: -dx, dy: -dy) }
        let old = state
        apply(new)
        registerUndo(old)
        delegate?.canvasRequestsTool(.arrow)
    }

    // MARK: - Text

    private func beginEditing(_ a: Annotation) {
        endTextEditing()
        let field = NSTextField(string: a.text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.font = a.font
        field.textColor = a.color
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        let lineHeight = ceil(a.font.ascender - a.font.descender + a.font.leading)
        field.frame = CGRect(x: a.start.x - 2, y: a.start.y, width: max(80, a.textSize.width + 40), height: lineHeight + 2)
        addSubview(field)
        textField = field
        editingAnnotation = a
        invalidate(a)
        window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = textField, let font = field.font else { return }
        let width = (field.stringValue as NSString).size(withAttributes: [.font: font]).width
        field.frame.size.width = max(80, width + 40)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endTextEditing()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSResponder.insertNewline(_:)) {
            endTextEditing()
            return true
        }
        return false
    }

    private func endTextEditing() {
        guard let field = textField, var a = editingAnnotation else { return }
        textField = nil
        editingAnnotation = nil
        a.text = field.stringValue
        field.delegate = nil
        field.removeFromSuperview()

        beginChange()
        if let i = index(of: a.id) {
            invalidate(state.annotations[i])
            if a.text.isEmpty { state.annotations.remove(at: i) } else { state.annotations[i] = a }
        } else if !a.text.isEmpty {
            state.annotations.append(a)
        }
        invalidate(a)
        if !a.text.isEmpty { select(a.id) } else if selectedID == a.id { select(nil) }
        endChange()
        window?.makeFirstResponder(self)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case 51, 117: // delete
            deleteSelection()
            return
        case 53: // esc
            if selectedID != nil || overlay.measure != nil {
                select(nil)
                overlay.measure = nil
            } else {
                delegate?.canvasRequestsClose()
            }
            return
        case 123, 124, 125, 126:
            guard var a = selectedAnnotation else { break }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let d: (CGFloat, CGFloat) = switch Int(event.keyCode) {
            case 123: (-step, 0)
            case 124: (step, 0)
            case 125: (0, step)
            default: (0, -step)
            }
            beginChange()
            a.offset(dx: d.0, dy: d.1)
            replace(a)
            endChange()
            return
        default:
            break
        }
        if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased(),
           let t = Tool.allCases.first(where: { $0.key == ch }) {
            delegate?.canvasRequestsTool(t)
            return
        }
        super.keyDown(with: event)
    }

    @objc func delete(_ sender: Any?) { deleteSelection() }
}
