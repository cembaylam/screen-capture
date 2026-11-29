import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum Tool: Int, CaseIterable {
    case select, arrow, rect, ellipse, line, pen, highlight, text, step, blur, crop, ruler, picker

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .pen: "pencil.tip"
        case .highlight: "highlighter"
        case .text: "textformat"
        case .step: "1.circle"
        case .blur: "checkerboard.rectangle"
        case .crop: "crop"
        case .ruler: "ruler"
        case .picker: "eyedropper"
        }
    }

    var title: String {
        switch self {
        case .select: "Select & Move"
        case .arrow: "Arrow"
        case .rect: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .pen: "Pen"
        case .highlight: "Highlighter"
        case .text: "Text"
        case .step: "Step Counter"
        case .blur: "Pixelate"
        case .crop: "Crop"
        case .ruler: "Measure"
        case .picker: "Color Picker"
        }
    }

    var key: String {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rect: "r"
        case .ellipse: "o"
        case .line: "l"
        case .pen: "p"
        case .highlight: "h"
        case .text: "t"
        case .step: "n"
        case .blur: "b"
        case .crop: "c"
        case .ruler: "m"
        case .picker: "i"
        }
    }

    var annotationKind: AnnotationKind? {
        switch self {
        case .arrow: .arrow
        case .rect: .rect
        case .ellipse: .ellipse
        case .line: .line
        case .pen: .pen
        case .highlight: .highlight
        case .text: .text
        case .step: .step
        case .blur: .blur
        default: nil
        }
    }
}

enum AnnotationKind: Equatable {
    case arrow, rect, ellipse, line, pen, highlight, text, step, blur

    /// Shapes defined by two draggable end points.
    var isTwoPoint: Bool { self != .text && self != .step && self != .pen }
}

/// Coordinates are in image points, top-left origin.
struct Annotation: Equatable {
    var id = UUID()
    var kind: AnnotationKind
    var start: CGPoint
    var end: CGPoint
    var color: NSColor
    var width: CGFloat
    var text = ""
    var number = 0
    /// Freehand stroke (pen only).
    var points: [CGPoint] = []

    var rect: CGRect {
        if kind == .pen, let first = points.first {
            var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var font: NSFont { .systemFont(ofSize: 12 + width * 2.5, weight: .semibold) }
    var stepRadius: CGFloat { 9 + width * 1.6 }
    var textAttributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: color] }
    var textSize: CGSize { (text as NSString).size(withAttributes: textAttributes) }

    /// Area affected when drawing (includes stroke, arrow head and shadow).
    var bounds: CGRect {
        switch kind {
        case .text:
            return CGRect(origin: start, size: textSize).insetBy(dx: -6, dy: -6)
        case .step:
            let r = stepRadius + 6
            return CGRect(x: start.x - r, y: start.y - r, width: 2 * r, height: 2 * r)
        case .arrow:
            let pad = width * 3 + 14
            return rect.insetBy(dx: -pad, dy: -pad)
        default:
            let pad = width + 6
            return rect.insetBy(dx: -pad, dy: -pad)
        }
    }

    var isTooSmall: Bool {
        switch kind {
        case .text, .step: false
        case .pen: points.count < 2
        default: hypot(end.x - start.x, end.y - start.y) < 3
        }
    }

    func hitTest(_ p: CGPoint, tolerance t: CGFloat) -> Bool {
        switch kind {
        case .arrow, .line:
            return Geometry.distance(from: p, toSegment: start, end) <= t + width
        case .pen:
            guard rect.insetBy(dx: -(t + width), dy: -(t + width)).contains(p) else { return false }
            return zip(points, points.dropFirst()).contains { Geometry.distance(from: p, toSegment: $0, $1) <= t + width }
        case .rect, .ellipse:
            let pad = t + width
            return rect.insetBy(dx: -pad, dy: -pad).contains(p) && !rect.insetBy(dx: pad, dy: pad).contains(p)
        case .highlight, .blur:
            return rect.insetBy(dx: -t, dy: -t).contains(p)
        case .text:
            return CGRect(origin: start, size: textSize).insetBy(dx: -t, dy: -t).contains(p)
        case .step:
            return hypot(p.x - start.x, p.y - start.y) <= stepRadius + t
        }
    }

    mutating func offset(dx: CGFloat, dy: CGFloat) {
        start.x += dx; start.y += dy
        end.x += dx; end.y += dy
        for i in points.indices { points[i].x += dx; points[i].y += dy }
    }
}

enum Geometry {
    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Shift-constrain: 45° angles for lines, squares for boxes.
    static func constrain(_ p: CGPoint, from s: CGPoint, kind: AnnotationKind) -> CGPoint {
        let dx = p.x - s.x, dy = p.y - s.y
        switch kind {
        case .arrow, .line:
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let len = hypot(dx, dy)
            return CGPoint(x: s.x + cos(angle) * len, y: s.y + sin(angle) * len)
        default:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: s.x + (dx < 0 ? -side : side), y: s.y + (dy < 0 ? -side : side))
        }
    }
}

/// Draws annotations into a flipped (top-left origin) context.
enum AnnotationRenderer {
    static func drawImage(_ image: CGImage, in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.minY + r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: r)
        ctx.restoreGState()
    }

    static func draw(_ a: Annotation, in ctx: CGContext, pixelated: (CGImage, CGRect)?) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        if a.kind != .highlight && a.kind != .blur {
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        }
        let color = a.color.cgColor
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(a.width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch a.kind {
        case .arrow:
            guard let path = arrowPath(a) else { return }
            ctx.addPath(path)
            ctx.setLineWidth(1)
            ctx.drawPath(using: .fillStroke)
        case .line:
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()
        case .pen:
            ctx.addPath(penPath(a.points))
            ctx.strokePath()
        case .rect:
            let r = a.rect
            let radius = min(a.width, r.width / 2, r.height / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()
        case .ellipse:
            ctx.strokeEllipse(in: a.rect)
        case .highlight:
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(a.color.withAlphaComponent(0.45).cgColor)
            ctx.fill(a.rect)
        case .blur:
            if let (image, rect) = pixelated {
                ctx.interpolationQuality = .none
                drawImage(image, in: rect, ctx: ctx)
            }
        case .text:
            withNSContext(ctx) {
                (a.text as NSString).draw(at: a.start, withAttributes: a.textAttributes)
            }
        case .step:
            let r = a.stepRadius
            ctx.fillEllipse(in: CGRect(x: a.start.x - r, y: a.start.y - r, width: 2 * r, height: 2 * r))
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let label = "\(a.number)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: r * 1.1, weight: .bold),
                .foregroundColor: a.color.isLight ? NSColor.black : NSColor.white,
            ]
            let size = label.size(withAttributes: attrs)
            withNSContext(ctx) {
                label.draw(at: CGPoint(x: a.start.x - size.width / 2, y: a.start.y - size.height / 2), withAttributes: attrs)
            }
        }
    }

    private static func withNSContext(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Smooth stroke: quadratic curves through the midpoints of the sampled points.
    static func penPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        guard pts.count > 2 else {
            path.addLine(to: pts.last!)
            return path
        }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts.last!)
        return path
    }

    /// Tapered arrow: thin tail widening towards a solid head.
    static func arrowPath(_ a: Annotation) -> CGPath? {
        let s = a.start, e = a.end
        let dx = e.x - s.x, dy = e.y - s.y
        let len = hypot(dx, dy)
        guard len > 1 else { return nil }
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux
        let w = a.width
        let headLen = min(len * 0.6, max(14, w * 4.5))
        let headHalf = max(8, w * 2.4)
        let shaftEnd = max(2, w * 0.7)
        let shaftStart = max(0.8, w * 0.2)
        let base = CGPoint(x: e.x - ux * headLen, y: e.y - uy * headLen)
        func p(_ c: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: c.x + nx * k, y: c.y + ny * k) }
        let path = CGMutablePath()
        path.addLines(between: [
            p(s, shaftStart), p(base, shaftEnd), p(base, headHalf), e,
            p(base, -headHalf), p(base, -shaftEnd), p(s, -shaftStart),
        ])
        path.closeSubpath()
        return path
    }
}

extension NSColor {
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.7
    }
}

/// Pixelated versions of image regions, cached per annotation.
final class PixelateCache {
    private var cache: [UUID: (CGRect, CGImage, CGRect)] = [:]
    private let context = CIContext(options: [.cacheIntermediates: false])

    func image(for a: Annotation, base: CGImage, scale: CGFloat) -> (CGImage, CGRect)? {
        let r = a.rect
        if let hit = cache[a.id], hit.0 == r { return (hit.1, hit.2) }
        let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
        guard px.width >= 1, px.height >= 1, let crop = base.cropping(to: px) else { return nil }
        let input = CIImage(cgImage: crop)
        let filter = CIFilter.pixellate()
        filter.inputImage = input.clampedToExtent()
        filter.scale = Float(max(8, 6 * scale))
        filter.center = .zero
        guard let output = filter.outputImage?.cropped(to: input.extent),
              let cg = context.createCGImage(output, from: input.extent) else { return nil }
        let drawRect = CGRect(x: px.minX / scale, y: px.minY / scale, width: px.width / scale, height: px.height / scale)
        cache[a.id] = (r, cg, drawRect)
        return (cg, drawRect)
    }

    func removeAll() { cache.removeAll() }
}

/// Raw sRGB pixels of an image for fast color lookups and edge detection.
final class PixelBuffer {
    let width: Int
    let height: Int
    private var data: [UInt32]

    init?(image: CGImage) {
        width = image.width
        height = image.height
        data = [UInt32](repeating: 0, count: width * height)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: ImageUtil.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if !ok { return nil }
    }

    func contains(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }

    @inline(__always) func pixel(_ x: Int, _ y: Int) -> UInt32 { data[y * width + x] }

    func hex(_ x: Int, _ y: Int) -> String? {
        guard contains(x, y) else { return nil }
        let p = pixel(x, y)
        return PixelSampler.hexString(UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF))
    }

    @inline(__always) private func similar(_ a: UInt32, _ b: UInt32, _ tol: Int) -> Bool {
        if a == b { return true }
        for shift in stride(from: 0, to: 24, by: 8) {
            let ca = Int((a >> UInt32(shift)) & 0xFF), cb = Int((b >> UInt32(shift)) & 0xFF)
            if abs(ca - cb) > tol { return false }
        }
        return true
    }

    /// Extent of the same-colored run through (x, y) horizontally and vertically (inclusive pixel indices).
    func span(x: Int, y: Int, tolerance: Int = 10) -> (left: Int, right: Int, top: Int, bottom: Int)? {
        guard contains(x, y) else { return nil }
        let c = pixel(x, y)
        var l = x, r = x, t = y, b = y
        while l > 0 && similar(pixel(l - 1, y), c, tolerance) { l -= 1 }
        while r < width - 1 && similar(pixel(r + 1, y), c, tolerance) { r += 1 }
        while t > 0 && similar(pixel(x, t - 1), c, tolerance) { t -= 1 }
        while b < height - 1 && similar(pixel(x, b + 1), c, tolerance) { b += 1 }
        return (l, r, t, b)
    }
}
