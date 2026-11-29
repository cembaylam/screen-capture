import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKeyIDs: [UInt32] = []
    private var overlay: CaptureOverlayController?
    private var scrollSession: ScrollingCaptureSession?
    private var previousApp: NSRunningApplication?
    private var isCapturing = false
    private var lastCapture: (CGImage, CGFloat)?
    private let settings = SettingsWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        NSApp.mainMenu = MainMenu.build()
        setupStatusItem()
        registerHotKeys()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(reloadHotKeys), name: .hotKeysChanged, object: nil)
        nc.addObserver(self, selector: #selector(suspendHotKeys), name: .hotKeyRecordingBegan, object: nil)
        nc.addObserver(self, selector: #selector(reloadHotKeys), name: .hotKeyRecordingEnded, object: nil)

        if CGPreflightScreenCaptureAccess() {
            ScreenCapturer.shared.prewarm()
        }
        DispatchQueue.main.async { Self.enableLaunchAtLoginOnce() }
    }

    /// Launch at login defaults to ON: registered once, on the first launch of an installed copy
    /// (not a build-folder copy). After that the Settings toggle is the source of truth.
    private static func enableLaunchAtLoginOnce() {
        let key = "didSetupLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let path = Bundle.main.bundleURL.deletingLastPathComponent().path
        let installed = path == "/Applications"
            || path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        guard installed else { return }
        if SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(nil)
        return false
    }

    // MARK: - Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Screen Capture")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for action in HotKeyAction.allCases {
            let item = NSMenuItem(title: action.title, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            if let s = action.shortcut, !s.menuKeyEquivalent.isEmpty {
                item.keyEquivalent = s.menuKeyEquivalent
                item.keyEquivalentModifierMask = s.modifierFlags
            }
            menu.addItem(item)
            if action == .ocr { menu.addItem(.separator()) }
        }
        let last = menu.addItem(withTitle: "Open Last Capture", action: #selector(openLastCapture), keyEquivalent: "")
        last.target = self
        last.isEnabled = lastCapture != nil
        let clip = menu.addItem(withTitle: "Edit Image from Clipboard", action: #selector(editClipboard), keyEquivalent: "")
        clip.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit Screen Capture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = HotKeyAction(rawValue: raw) else { return }
        // Let the menu fade out before freezing the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.perform(action) }
    }

    @objc func openSettings(_ sender: Any?) { settings.show() }

    @objc private func openLastCapture() {
        guard let (image, scale) = lastCapture else { return }
        EditorWindowController.open(image: image, scale: scale)
    }

    @objc private func editClipboard() {
        guard let (image, scale) = Clipboard.readImage() else { Toast.show("No image on the clipboard"); return }
        EditorWindowController.open(image: image, scale: scale)
    }

    // MARK: - Hotkeys

    @objc private func reloadHotKeys() { registerHotKeys() }

    @objc private func suspendHotKeys() {
        for id in hotKeyIDs { HotKeyCenter.shared.unregister(id) }
        hotKeyIDs.removeAll()
    }

    private func registerHotKeys() {
        suspendHotKeys()
        for action in HotKeyAction.allCases {
            guard let shortcut = action.shortcut else { continue }
            if let id = HotKeyCenter.shared.register(shortcut, handler: { [weak self] in self?.perform(action) }) {
                hotKeyIDs.append(id)
            }
        }
    }

    // MARK: - Capture flow

    func perform(_ action: HotKeyAction) {
        if action == .pinClipboard {
            guard let (image, scale) = Clipboard.readImage() else { Toast.show("No image on the clipboard"); return }
            PinWindowController.pin(image: image, scale: scale)
            return
        }
        guard !isCapturing, scrollSession == nil else { return }
        guard ensureScreenPermission() else { return }
        isCapturing = true
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front

        Task {
            do {
                if action == .fullscreen {
                    let shot = try await ScreenCapturer.shared.captureScreenUnderMouse()
                    isCapturing = false
                    deliver(shot.image, scale: shot.scale)
                    return
                }
                let windows = WindowInfo.onScreen()
                let shots = try await ScreenCapturer.shared.captureAllDisplays()
                let mode: OverlayMode = action == .window ? .window : .area
                let overlay = CaptureOverlayController(shots: shots, windows: windows, mode: mode) { result in
                    self.overlayFinished(result, action: action)
                }
                self.overlay = overlay
                overlay.show()
            } catch {
                isCapturing = false
                Toast.show("Capture failed: \(error.localizedDescription)")
            }
        }
    }

    private func overlayFinished(_ result: OverlayResult, action: HotKeyAction) {
        overlay = nil
        isCapturing = false
        switch result {
        case .cancelled:
            restorePreviousApp()

        case .region(let shot, let rect):
            switch action {
            case .scrolling:
                startScrolling(shot: shot, rect: rect)
            case .ocr:
                restorePreviousApp()
                if let image = shot.crop(rect) { OCRAction.recognizeAndCopy(image) }
            default:
                if let image = shot.crop(rect) { deliver(image, scale: shot.scale) }
            }

        case .window(let info, let shot):
            Task {
                do {
                    let (image, scale) = try await ScreenCapturer.shared.captureWindow(info.id)
                    deliver(image, scale: scale)
                } catch {
                    // Fall back to the visible part of the window from the frozen screenshot.
                    let rect = shot.localRect(fromQuartz: info.frame).intersection(CGRect(origin: .zero, size: shot.frame.size))
                    if let image = shot.crop(rect) { deliver(image, scale: shot.scale) } else { restorePreviousApp() }
                }
            }
        }
    }

    private func startScrolling(shot: DisplayShot, rect: CGRect) {
        restorePreviousApp()
        let session = ScrollingCaptureSession(shot: shot, rect: rect) { [weak self] result in
            guard let self else { return }
            scrollSession = nil
            if let (image, scale) = result { deliver(image, scale: scale) }
        }
        scrollSession = session
        session.start()
    }

    private func deliver(_ image: CGImage, scale: CGFloat) {
        lastCapture = (image, scale)
        Sound.playCaptured()
        if Prefs.copyToClipboard { Clipboard.copy(image, scale: scale, playSound: false) }
        if Prefs.autoSave { ImageSaver.saveToDefaultFolder(image, scale: scale) }
        switch Prefs.afterCapture {
        case .editor:
            previousApp = nil
            EditorWindowController.open(image: image, scale: scale)
        case .thumbnail:
            restorePreviousApp()
            ThumbnailController.show(image: image, scale: scale)
        case .nothing:
            restorePreviousApp()
            Toast.show(Prefs.copyToClipboard ? "Copied to clipboard" : "Captured")
        }
    }

    private func restorePreviousApp() {
        previousApp?.activate()
        previousApp = nil
    }

    private func ensureScreenPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        let askedKey = "askedScreenPermission"
        if !UserDefaults.standard.bool(forKey: askedKey) {
            UserDefaults.standard.set(true, forKey: askedKey)
            CGRequestScreenCaptureAccess()
            return false
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Screen Recording permission required"
        alert.informativeText = "Enable Screen Capture under System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch the app."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }
}
