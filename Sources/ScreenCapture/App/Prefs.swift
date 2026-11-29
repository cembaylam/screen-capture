import AppKit

enum AfterCaptureAction: String, CaseIterable, Identifiable {
    case editor, thumbnail, nothing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .editor: "Open editor"
        case .thumbnail: "Show thumbnail"
        case .nothing: "Do nothing"
        }
    }
}

enum ImageFormat: String, CaseIterable, Identifiable {
    case png, jpeg
    var id: String { rawValue }
    var fileExtension: String { self == .png ? "png" : "jpg" }
    var title: String { self == .png ? "PNG" : "JPEG" }
}

enum Prefs {
    enum Key {
        static let afterCapture = "afterCapture"
        static let copyToClipboard = "copyToClipboard"
        static let autoSave = "autoSave"
        static let saveFolder = "saveFolder"
        static let format = "imageFormat"
        static let windowShadow = "windowShadow"
        static let showMagnifier = "showMagnifier"
    }

    private static var defaults: UserDefaults { .standard }

    static func registerDefaults() {
        var values: [String: Any] = [
            Key.afterCapture: AfterCaptureAction.editor.rawValue,
            Key.copyToClipboard: true,
            Key.autoSave: false,
            Key.saveFolder: defaultFolder.path,
            Key.format: ImageFormat.png.rawValue,
            Key.windowShadow: false,
            Key.showMagnifier: true,
        ]
        for action in HotKeyAction.allCases {
            values[action.defaultsKey] = action.defaultShortcut?.rawValue ?? -1
        }
        defaults.register(defaults: values)
    }

    static var defaultFolder: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    static var afterCapture: AfterCaptureAction {
        AfterCaptureAction(rawValue: defaults.string(forKey: Key.afterCapture) ?? "") ?? .editor
    }
    static var copyToClipboard: Bool { defaults.bool(forKey: Key.copyToClipboard) }
    static var autoSave: Bool { defaults.bool(forKey: Key.autoSave) }
    static var windowShadow: Bool { defaults.bool(forKey: Key.windowShadow) }
    static var showMagnifier: Bool { defaults.bool(forKey: Key.showMagnifier) }
    static var format: ImageFormat { ImageFormat(rawValue: defaults.string(forKey: Key.format) ?? "") ?? .png }
    static var saveFolder: URL {
        URL(fileURLWithPath: defaults.string(forKey: Key.saveFolder) ?? defaultFolder.path, isDirectory: true)
    }
}
