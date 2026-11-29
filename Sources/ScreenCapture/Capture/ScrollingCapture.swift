import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

/// Captures a screen region repeatedly while the user scrolls, stitching frames into one tall image.
final class ScrollingCaptureSession {
    private let screen: NSScreen
    private let localRect: CGRect
    private let completion: ((CGImage, CGFloat)?) -> Void

    private var frameWindow: NSWindow?
    private var controlPanel: NSPanel?
    private var statusLabel: NSTextField?
    private var hotKeyIDs: [UInt32] = []
    private var loopTask: Task<Void, Never>?
    private var stitcher: Stitcher?
    private var scale: CGFloat = 2
    private var stopped = false

    init(shot: DisplayShot, rect: CGRect, completion: @escaping ((CGImage, CGFloat)?) -> Void) {
        screen = shot.screen
        localRect = rect
        self.completion = completion
    }

    private var globalRect: CGRect { localRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY) }

    func start() {
        showFrame()
        showControls()
        let center = HotKeyCenter.shared
        if let id = center.register(Shortcut(keyCode: UInt32(kVK_Return), modifiers: 0), handler: { [weak self] in self?.finish() }) {
            hotKeyIDs.append(id)
        }
        if let id = center.register(Shortcut(keyCode: UInt32(kVK_Escape), modifiers: 0), handler: { [weak self] in self?.cancel() }) {
            hotKeyIDs.append(id)
        }
        loopTask = Task { await run() }
    }

    private func run() async {
        let setup: RegionCaptureSetup
        do {
            setup = try await ScreenCapturer.shared.regionSetup(screen: screen, localRect: localRect)
        } catch {
            Toast.show("Scrolling capture failed: \(error.localizedDescription)")
            cancel()
            return
        }
        scale = setup.scale
        let stitcher = Stitcher(width: setup.pixelWidth, height: setup.pixelHeight, scale: setup.scale)
        self.stitcher = stitcher
        let filter = setup.filter
        let config = setup.config

        while !stopped {
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            let (status, height) = await Task.detached(priority: .userInitiated) {
                let s = stitcher.add(image)
                return (s, stitcher.stitchedHeight)
            }.value
            updateStatus(status, height: height)
            if status == .full {
                finish()
                break
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func updateStatus(_ status: Stitcher.Status, height: Int) {
        let points = Int(CGFloat(height) / scale)
        switch status {
        case .lost:
            statusLabel?.stringValue = "Scrolled too fast — scroll back up a little"
            statusLabel?.textColor = .systemOrange
        default:
            statusLabel?.stringValue = "Scroll down slowly  ·  \(points) pt"
            statusLabel?.textColor = .labelColor
        }
    }

    @objc func finish() {
        guard !stopped else { return }
        stopped = true
        let loop = loopTask
        Task {
            await loop?.value
            let image = await Task.detached(priority: .userInitiated) { [stitcher] in stitcher?.result() }.value
            teardown()
            completion(image.map { ($0, scale) })
        }
    }

    @objc func cancel() {
        guard !stopped else { return }
        stopped = true
        loopTask?.cancel()
        teardown()
        completion(nil)
    }

    private func teardown() {
        for id in hotKeyIDs { HotKeyCenter.shared.unregister(id) }
        hotKeyIDs.removeAll()
        frameWindow?.orderOut(nil)
        controlPanel?.orderOut(nil)
        frameWindow = nil
        controlPanel = nil
    }

    // MARK: - UI

    private func showFrame() {
        let inset: CGFloat = 4
        let w = NSWindow(contentRect: globalRect.insetBy(dx: -inset, dy: -inset), styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.isReleasedWhenClosed = false
        w.sharingType = .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = RegionFrameView(inset: inset)
        w.orderFrontRegardless()
        frameWindow = w
    }

    private func showControls() {
        let label = NSTextField(labelWithString: "Scroll down slowly  ·  starting…")
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        let done = NSButton(title: "Done ↩", target: self, action: #selector(finish))
        done.keyEquivalent = "\r"
        done.bezelColor = .controlAccentColor
        let stack = NSStackView(views: [label, cancel, done])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 8)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        let size = CGSize(width: max(stack.fittingSize.width, 400), height: stack.fittingSize.height)
        let r = globalRect
        let sf = screen.frame
        var origin = CGPoint(x: r.midX - size.width / 2, y: r.minY - size.height - 12)
        if origin.y < sf.minY + 8 { origin.y = r.maxY + 12 }
        if origin.y + size.height > sf.maxY - 30 { origin.y = sf.minY + 20 }
        origin.x = min(max(origin.x, sf.minX + 8), sf.maxX - size.width - 8)

        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = effect
        panel.orderFrontRegardless()
        controlPanel = panel
        statusLabel = label
    }
}

private final class RegionFrameView: NSView {
    let inset: CGFloat
    init(inset: CGFloat) {
        self.inset = inset
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: inset / 2, dy: inset / 2))
        path.lineWidth = inset - 1
        path.setLineDash([8, 5], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

/// Stitches successive frames of a scrolling region by matching row hashes.
nonisolated final class Stitcher: @unchecked Sendable {
    enum Status: Sendable { case started, appended, unchanged, lost, full }

    private struct Frame {
        let pixels: [UInt8]
        let hashes: [UInt64]
        let uniform: [Bool]
    }

    static let maxHeight = 40_000

    let width: Int
    let height: Int
    private let bytesPerRow: Int
    private let hashWords: Int
    private var output: [UInt8] = []
    private var prev: Frame?
    private var first: Frame?
    private var footer: Int?
    private(set) var stitchedHeight = 0

    init(width: Int, height: Int, scale: CGFloat) {
        self.width = width
        self.height = height
        bytesPerRow = width * 4
        // Ignore the right edge, where overlay scroll bars fade in and out.
        let ignored = min(width / 4, Int(24 * scale))
        hashWords = max(1, (width - ignored) * 4 / 8)
    }

    private func makeFrame(_ image: CGImage) -> Frame? {
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: ImageUtil.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }

        var hashes = [UInt64](repeating: 0, count: height)
        var uniform = [Bool](repeating: true, count: height)
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for y in 0..<height {
                let row = base + y * bytesPerRow
                let firstWord = row.loadUnaligned(as: UInt64.self)
                var h: UInt64 = 0xcbf2_9ce4_8422_2325
                var same = true
                for i in 0..<hashWords {
                    let w = row.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
                    h = (h ^ w) &* 0x0000_0100_0000_01B3
                    h ^= h >> 29
                    if w != firstWord { same = false }
                }
                hashes[y] = h
                uniform[y] = same
            }
        }
        return Frame(pixels: pixels, hashes: hashes, uniform: uniform)
    }

    /// Number of rows at the top / bottom that are identical in both frames (sticky header / footer).
    private func staticEdges(_ p: Frame, _ c: Frame) -> (top: Int, bottom: Int) {
        let limit = height / 3
        var top = 0, bottom = 0
        while top < limit && c.hashes[top] == p.hashes[top] { top += 1 }
        while bottom < limit && c.hashes[height - 1 - bottom] == p.hashes[height - 1 - bottom] { bottom += 1 }
        return (top, bottom)
    }

    /// Finds how far content moved up between frames (dy rows) and the fraction of matching rows.
    /// Static header/footer rows are excluded so they don't penalize the true offset.
    private func findShift(_ p: Frame, _ c: Frame) -> (dy: Int, score: Double)? {
        let h = height
        let (top, bottom) = staticEdges(p, c)
        let minOverlap = max(16, h / 8)
        guard h - minOverlap > 0 else { return nil }
        var bestDy = -1
        var bestScore = 0.0
        p.hashes.withUnsafeBufferPointer { ph in
            c.hashes.withUnsafeBufferPointer { ch in
                p.uniform.withUnsafeBufferPointer { pu in
                    for dy in 0..<(h - minOverlap) {
                        var match = 0, total = 0
                        let end = h - bottom - dy
                        guard end > top else { break }
                        for i in top..<end where !pu[i + dy] {
                            total += 1
                            if ch[i] == ph[i + dy] { match += 1 }
                        }
                        guard total >= 8 else { continue }
                        let score = Double(match) / Double(total)
                        if score > bestScore + 1e-9 {
                            bestScore = score
                            bestDy = dy
                            if score == 1 && dy == 0 { return }
                        }
                    }
                }
            }
        }
        return bestDy >= 0 ? (bestDy, bestScore) : nil
    }

    func add(_ image: CGImage) -> Status {
        guard let cur = makeFrame(image) else { return .unchanged }
        guard let p = prev else {
            prev = cur
            first = cur
            stitchedHeight = height
            return .started
        }
        guard let (dy, score) = findShift(p, cur), score >= 0.8 else { return .lost }
        if dy == 0 { return .unchanged }

        if footer == nil {
            // Rows that stay put at the bottom (sticky footers) are appended only once, at the end.
            var f = 0, distinct = 0
            while f < height / 3 && cur.hashes[height - 1 - f] == p.hashes[height - 1 - f] {
                if !cur.uniform[height - 1 - f] { distinct += 1 }
                f += 1
            }
            if distinct * 3 < f || f + dy >= height { f = 0 }
            footer = f
            if let first {
                output.append(contentsOf: first.pixels[0..<((height - f) * bytesPerRow)])
                self.first = nil
            }
        }
        let f = footer ?? 0
        let startRow = height - f - dy
        guard startRow >= 0 else { return .lost }
        output.append(contentsOf: cur.pixels[(startRow * bytesPerRow)..<((height - f) * bytesPerRow)])
        prev = cur
        stitchedHeight = output.count / bytesPerRow + f
        return stitchedHeight >= Self.maxHeight ? .full : .appended
    }

    func result() -> CGImage? {
        guard let last = prev else { return nil }
        var data: [UInt8]
        if let first {
            data = first.pixels
        } else {
            data = output
            let f = footer ?? 0
            data.append(contentsOf: last.pixels[((height - f) * bytesPerRow)..<(height * bytesPerRow)])
        }
        let rows = data.count / bytesPerRow
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: ImageUtil.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
