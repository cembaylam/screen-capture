import AppKit
import UniformTypeIdentifiers

enum ImageUtil {
    nonisolated static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Copies an image into a plain RGBA bitmap (detaches it from large IOSurface-backed parents).
    nonisolated static func copy(_ image: CGImage) -> CGImage? {
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? sRGB
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}

nonisolated enum ImageEncoder {
    static func data(_ image: CGImage, type: UTType, scale: CGFloat, quality: Double = 0.9) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        let dpi = 72 * scale
        var props: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if type == .jpeg { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func data(_ image: CGImage, format: ImageFormat, scale: CGFloat) -> Data? {
        data(image, type: format == .png ? .png : .jpeg, scale: scale)
    }
}

enum ImageSaver {
    static func fileName(ext: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: Date())).\(ext)"
    }

    static func uniqueURL(in folder: URL, ext: String) -> URL {
        let base = fileName(ext: ext)
        var url = folder.appendingPathComponent(base)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(base.replacingOccurrences(of: ".\(ext)", with: " (\(i)).\(ext)"))
            i += 1
        }
        return url
    }

    /// Encodes and writes off the main thread.
    static func save(_ image: CGImage, scale: CGFloat, to url: URL, format: ImageFormat) async throws {
        try await Task.detached(priority: .userInitiated) {
            guard let data = ImageEncoder.data(image, format: format, scale: scale) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }.value
    }

    /// Saves to the configured folder; shows a toast on completion.
    @discardableResult
    static func saveToDefaultFolder(_ image: CGImage, scale: CGFloat, announce: Bool = false) -> URL {
        let format = Prefs.format
        let folder = Prefs.saveFolder
        let url = uniqueURL(in: folder, ext: format.fileExtension)
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await save(image, scale: scale, to: url, format: format)
                if announce { Toast.show("Saved to \(folder.lastPathComponent)") }
            } catch {
                Toast.show("Save failed: \(error.localizedDescription)")
            }
        }
        return url
    }

    /// Writes a PNG into the temp directory (used for drag & drop).
    static func temporaryPNG(_ image: CGImage, scale: CGFloat) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenCapture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName(ext: "png"))
        guard let data = ImageEncoder.data(image, type: .png, scale: scale), (try? data.write(to: url)) != nil else { return nil }
        return url
    }
}

enum Clipboard {
    /// Keeps the lazy provider alive while it owns the clipboard.
    private static var provider: ImageDataProvider?

    /// Puts the image on the clipboard lazily: PNG/TIFF encoding happens only when someone pastes.
    static func copy(_ image: CGImage, scale: CGFloat, playSound: Bool = true) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        let p = ImageDataProvider(image: image, scale: scale)
        item.setDataProvider(p, forTypes: [.png, .tiff])
        pb.writeObjects([item])
        provider = p
        if playSound { Sound.playCopied() }
    }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        provider = nil
        Sound.playCopied()
    }

    static func readImage() -> (CGImage, CGFloat)? {
        guard let image = NSImage(pasteboard: .general),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              image.size.width > 0 else { return nil }
        return (cg, max(1, CGFloat(cg.width) / image.size.width))
    }
}

nonisolated final class ImageDataProvider: NSObject, NSPasteboardItemDataProvider {
    let image: CGImage
    let scale: CGFloat

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        let utType: UTType = type == .png ? .png : .tiff
        if let data = ImageEncoder.data(image, type: utType, scale: scale) {
            item.setData(data, forType: type)
        }
    }
}
