import AppKit
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main
    }
}

/// Converts between Cocoa global coordinates (origin bottom-left of the primary screen)
/// and Quartz global coordinates (origin top-left of the primary screen).
enum ScreenGeometry {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}

/// A frozen image of one display.
struct DisplayShot {
    let screen: NSScreen
    /// Screen frame (Cocoa global) at capture time.
    let frame: CGRect
    let image: CGImage

    var scale: CGFloat { CGFloat(image.width) / frame.width }

    /// Window rect in Quartz global coordinates -> rect local to this screen (bottom-left origin).
    func localRect(fromQuartz r: CGRect) -> CGRect {
        ScreenGeometry.flip(r).offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    func quartzPoint(fromLocal p: CGPoint) -> CGPoint {
        CGPoint(x: p.x + frame.minX, y: ScreenGeometry.primaryHeight - (p.y + frame.minY))
    }

    /// Crops a screen-local rect (points, bottom-left origin) out of the frozen image.
    func crop(_ local: CGRect) -> CGImage? {
        let s = scale
        let px = CGRect(x: local.minX * s, y: (frame.height - local.maxY) * s,
                        width: local.width * s, height: local.height * s)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !px.isEmpty, let cropped = image.cropping(to: px) else { return nil }
        return ImageUtil.copy(cropped) ?? cropped
    }
}

struct WindowInfo {
    let id: CGWindowID
    /// Quartz global coordinates.
    let frame: CGRect

    /// On-screen windows of other apps, front to back.
    static func onScreen() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { d in
            guard let layer = d[kCGWindowLayer as String] as? Int, layer >= 0, layer < 20,
                  let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let number = d[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = d[kCGWindowBounds as String],
                  let frame = CGRect(dictionaryRepresentation: boundsDict as! CFDictionary),
                  frame.width > 40, frame.height > 40 else { return nil }
            if let alpha = d[kCGWindowAlpha as String] as? Double, alpha < 0.01 { return nil }
            return WindowInfo(id: number, frame: frame)
        }
    }
}

enum CaptureError: LocalizedError {
    case noDisplay, windowNotFound

    var errorDescription: String? {
        switch self {
        case .noDisplay: "Could not find the display to capture."
        case .windowNotFound: "Could not find the window to capture."
        }
    }
}

struct RegionCaptureSetup {
    let filter: SCContentFilter
    let config: SCStreamConfiguration
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: CGFloat
}

final class ScreenCapturer {
    static let shared = ScreenCapturer()

    private var content: SCShareableContent?
    private var screenObserver: NSObjectProtocol?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { ScreenCapturer.shared.content = nil }
        }
    }

    /// Fetching shareable content is the slowest part of a capture, so keep it warm.
    func prewarm() {
        Task { _ = try? await shareableContent(refresh: true) }
    }

    func shareableContent(refresh: Bool = false) async throws -> SCShareableContent {
        if !refresh, let content { return content }
        let fresh = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        content = fresh
        return fresh
    }

    private func displays(for screens: [NSScreen]) async throws -> [(NSScreen, SCDisplay)] {
        for attempt in 0..<2 {
            let content = try await shareableContent(refresh: attempt > 0)
            let pairs = screens.compactMap { screen -> (NSScreen, SCDisplay)? in
                guard let id = screen.displayID,
                      let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
                return (screen, display)
            }
            if pairs.count == screens.count { return pairs }
        }
        throw CaptureError.noDisplay
    }

    func captureDisplays(_ screens: [NSScreen]) async throws -> [DisplayShot] {
        let pairs = try await displays(for: screens)
        let frames = pairs.map { $0.0.frame }
        let images = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, pair) in pairs.enumerated() {
                let display = pair.1
                group.addTask { (index, try await Self.capture(display: display)) }
            }
            var images = [CGImage?](repeating: nil, count: pairs.count)
            for try await (index, image) in group { images[index] = image }
            return images
        }
        return pairs.indices.compactMap { i in
            images[i].map { DisplayShot(screen: pairs[i].0, frame: frames[i], image: $0) }
        }
    }

    func captureAllDisplays() async throws -> [DisplayShot] {
        try await captureDisplays(NSScreen.screens)
    }

    func captureScreenUnderMouse() async throws -> DisplayShot {
        guard let screen = NSScreen.underMouse,
              let shot = try await captureDisplays([screen]).first else { throw CaptureError.noDisplay }
        return shot
    }

    nonisolated private static func capture(display: SCDisplay) async throws -> CGImage {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((CGFloat(display.width) * scale).rounded())
        config.height = Int((CGFloat(display.height) * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Captures a single window, unobstructed, optionally with its shadow.
    func captureWindow(_ id: CGWindowID) async throws -> (CGImage, CGFloat) {
        // Always refresh: the cached SCWindow may carry a stale frame.
        guard let window = try await shareableContent(refresh: true).windows.first(where: { $0.windowID == id }) else {
            throw CaptureError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        config.ignoreShadowsSingleWindow = !Prefs.windowShadow
        config.shouldBeOpaque = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, scale)
    }

    /// Prepares repeated captures of a fixed screen region, excluding this app's own windows.
    func regionSetup(screen: NSScreen, localRect: CGRect) async throws -> RegionCaptureSetup {
        let content = try await shareableContent(refresh: true)
        guard let id = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == me }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let scale = CGFloat(filter.pointPixelScale)
        let source = CGRect(x: localRect.minX, y: screen.frame.height - localRect.maxY,
                            width: localRect.width, height: localRect.height)
        let config = SCStreamConfiguration()
        config.sourceRect = source
        config.width = Int((source.width * scale).rounded())
        config.height = Int((source.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        return RegionCaptureSetup(filter: filter, config: config,
                                  pixelWidth: config.width, pixelHeight: config.height, scale: scale)
    }
}
