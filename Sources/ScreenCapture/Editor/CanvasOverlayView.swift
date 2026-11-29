import AppKit

/// Transient UI drawn above the canvas: selection handles, crop box, measurements, loupe.
/// Sizes are divided by the zoom level so they stay constant on screen.
final class CanvasOverlayView: NSView {
    weak var canvas: EditorCanvasView?

    enum Hover {
        case ruler(point: CGPoint, span: CGRect)
        case picker(point: CGPoint, hex: String)
    }

    var cropRect: CGRect? { didSet { needsDisplay = true } }
    var measure: (CGPoint, CGPoint)? { didSet { needsDisplay = true } }
    var hover: Hover? {
        didSet {
            let old = hoverExtent
            hoverExtent = hover.map(extent) ?? .null
            let dirty = old.union(hoverExtent)
            if !dirty.isNull { setNeedsDisplay(dirty) }
        }
    }
    private var hoverExtent: CGRect = .null

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var m: CGFloat { canvas?.magnification ?? 1 }

    // MARK: - Geometry

    private let loupePixels = 11
    private var loupeSize: CGFloat { 110 / m }

    private func loupeFrame(at p: CGPoint) -> CGRect {
        let size = loupeSize
        var origin = CGPoint(x: p.x + 18 / m, y: p.y + 18 / m)
        let visible = visibleRect
        if origin.x + size > visible.maxX { origin.x = p.x - 18 / m - size }
        if origin.y + size + 24 / m > visible.maxY { origin.y = p.y - 18 / m - size - 24 / m }
        return CGRect(origin: origin, size: CGSize(width: size, height: size))
    }

    private func extent(_ hover: Hover) -> CGRect {
        let pad = 4 / m
        switch hover {
        case .ruler(let p, let span):
            return span.union(CGRect(x: p.x, y: p.y, width: 160 / m, height: 40 / m)).insetBy(dx: -pad - 8 / m, dy: -pad - 8 / m)
        case .picker(let p, _):
            let f = loupeFrame(at: p)
            return CGRect(x: f.minX, y: f.minY, width: max(f.width, 100 / m), height: f.height + 28 / m).insetBy(dx: -pad, dy: -pad)
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas, let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let a = canvas.selectedAnnotation { drawSelection(a, ctx) }
        if let r = cropRect { drawCrop(r, ctx) }
        if let (a, b) = measure { drawMeasure(a, b, ctx) }
        switch hover {
        case .ruler(let p, let span): drawRuler(p, span, ctx)
        case .picker(let p, let hex): drawLoupe(p, hex, canvas, ctx)
        case nil: break
        }
    }

    private func drawSelection(_ a: Annotation, _ ctx: CGContext) {
        let accent = NSColor.controlAccentColor
        ctx.saveGState()
        ctx.setLineWidth(1 / m)
        ctx.setStrokeColor(accent.cgColor)
        if a.kind.isTwoPoint {
            ctx.setLineDash(phase: 0, lengths: [4 / m, 3 / m])
            if a.kind == .arrow || a.kind == .line {
                ctx.move(to: a.start); ctx.addLine(to: a.end)
            } else {
                ctx.addRect(a.rect)
            }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            let r = 4.5 / m
            for p in [a.start, a.end] {
                let h = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: h)
                ctx.strokeEllipse(in: h)
            }
        } else {
            ctx.setLineDash(phase: 0, lengths: [4 / m, 3 / m])
            ctx.addRect(a.bounds.insetBy(dx: 2 / m, dy: 2 / m))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawCrop(_ r: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.addRect(bounds)
        ctx.addRect(r)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1 / m)
        ctx.stroke(r)
        ctx.restoreGState()
        drawLabel("\(Int(r.width.rounded())) × \(Int(r.height.rounded()))", at: CGPoint(x: r.minX, y: r.maxY + 4 / m))
    }

    private func drawMeasure(_ a: CGPoint, _ b: CGPoint, _ ctx: CGContext) {
        let r = Geometry.rect(a, b)
        ctx.saveGState()
        ctx.setLineWidth(1 / m)
        ctx.setStrokeColor(NSColor.systemPink.withAlphaComponent(0.6).cgColor)
        ctx.setLineDash(phase: 0, lengths: [3 / m, 3 / m])
        ctx.stroke(r)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setStrokeColor(NSColor.systemPink.cgColor)
        ctx.setLineWidth(1.5 / m)
        ctx.move(to: a); ctx.addLine(to: b)
        ctx.strokePath()
        ctx.restoreGState()
        let dist = hypot(b.x - a.x, b.y - a.y)
        drawLabel("\(Int(r.width.rounded())) × \(Int(r.height.rounded()))  ·  \(Int(dist.rounded())) pt",
                  at: CGPoint(x: b.x + 10 / m, y: b.y + 10 / m))
    }

    private func drawRuler(_ p: CGPoint, _ span: CGRect, _ ctx: CGContext) {
        let tick = 5 / m
        ctx.saveGState()
        ctx.setLineWidth(1 / m)
        ctx.setStrokeColor(NSColor.systemPink.cgColor)
        ctx.move(to: CGPoint(x: span.minX, y: p.y)); ctx.addLine(to: CGPoint(x: span.maxX, y: p.y))
        ctx.move(to: CGPoint(x: p.x, y: span.minY)); ctx.addLine(to: CGPoint(x: p.x, y: span.maxY))
        ctx.move(to: CGPoint(x: span.minX, y: p.y - tick)); ctx.addLine(to: CGPoint(x: span.minX, y: p.y + tick))
        ctx.move(to: CGPoint(x: span.maxX, y: p.y - tick)); ctx.addLine(to: CGPoint(x: span.maxX, y: p.y + tick))
        ctx.move(to: CGPoint(x: p.x - tick, y: span.minY)); ctx.addLine(to: CGPoint(x: p.x + tick, y: span.minY))
        ctx.move(to: CGPoint(x: p.x - tick, y: span.maxY)); ctx.addLine(to: CGPoint(x: p.x + tick, y: span.maxY))
        ctx.strokePath()
        ctx.restoreGState()
        let w = span.width, h = span.height
        func fmt(_ v: CGFloat) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }
        drawLabel("\(fmt(w)) × \(fmt(h))", at: CGPoint(x: p.x + 10 / m, y: p.y + 10 / m))
    }

    private func drawLoupe(_ p: CGPoint, _ hex: String, _ canvas: EditorCanvasView, _ ctx: CGContext) {
        let s = canvas.scale
        let image = canvas.state.image
        let n = loupePixels
        let px = Int(p.x * s), py = Int(p.y * s)
        let full = CGRect(x: px - n / 2, y: py - n / 2, width: n, height: n)
        let visible = full.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let frame = loupeFrame(at: p)
        let cell = frame.width / CGFloat(n)

        ctx.saveGState()
        let clip = CGPath(roundedRect: frame, cornerWidth: 8 / m, cornerHeight: 8 / m, transform: nil)
        ctx.addPath(clip)
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(frame)
        if !visible.isEmpty, let crop = image.cropping(to: visible) {
            let r = CGRect(x: frame.minX + (visible.minX - full.minX) * cell, y: frame.minY + (visible.minY - full.minY) * cell,
                           width: visible.width * cell, height: visible.height * cell)
            ctx.interpolationQuality = .none
            AnnotationRenderer.drawImage(crop, in: r, ctx: ctx)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setLineWidth(1.5 / m)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.addPath(clip)
        ctx.strokePath()
        let center = CGRect(x: frame.minX + CGFloat(n / 2) * cell, y: frame.minY + CGFloat(n / 2) * cell, width: cell, height: cell)
        ctx.setStrokeColor(NSColor.systemRed.cgColor)
        ctx.stroke(center)
        ctx.restoreGState()

        drawLabel("\(hex)  — click to copy", at: CGPoint(x: frame.minX, y: frame.maxY + 4 / m))
    }

    @discardableResult
    private func drawLabel(_ text: String, at p: CGPoint) -> CGRect {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11 / m, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad = 5 / m
        let r = CGRect(x: p.x, y: p.y, width: size.width + 2 * pad, height: size.height + pad)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4 / m, yRadius: 4 / m).fill()
        (text as NSString).draw(at: CGPoint(x: r.minX + pad, y: r.minY + pad / 2), withAttributes: attrs)
        return r
    }
}
