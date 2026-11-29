import AppKit
import ServiceManagement
import SwiftUI
import Carbon.HIToolbox

final class SettingsWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView())
            let w = NSWindow(contentViewController: host)
            w.title = "Screen Capture Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            window = w
            w.center()
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @AppStorage(Prefs.Key.afterCapture) private var afterCapture = AfterCaptureAction.editor.rawValue
    @AppStorage(Prefs.Key.copyToClipboard) private var copyToClipboard = true
    @AppStorage(Prefs.Key.autoSave) private var autoSave = false
    @AppStorage(Prefs.Key.saveFolder) private var saveFolder = Prefs.defaultFolder.path
    @AppStorage(Prefs.Key.format) private var format = ImageFormat.png.rawValue
    @AppStorage(Prefs.Key.windowShadow) private var windowShadow = false
    @AppStorage(Prefs.Key.showMagnifier) private var showMagnifier = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Shortcuts") {
                ForEach(HotKeyAction.allCases) { action in
                    LabeledContent(action.title) {
                        ShortcutRecorder(action: action)
                            .frame(width: 140, height: 24)
                    }
                }
            }

            Section("After capture") {
                Picker("Then", selection: $afterCapture) {
                    ForEach(AfterCaptureAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Copy to clipboard", isOn: $copyToClipboard)
                Toggle("Save to folder automatically", isOn: $autoSave)
                LabeledContent("Save folder") {
                    HStack {
                        Text((saveFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Picker("Format", selection: $format) {
                    ForEach(ImageFormat.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }

            Section("Capture") {
                Toggle("Include window shadow", isOn: $windowShadow)
                Toggle("Show magnifier while selecting", isOn: $showMagnifier)
            }

            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }

            Section {
                Text("In the capture overlay: drag to select, click a window to capture it, Space toggles window mode, Return captures the whole screen, C copies the color under the cursor, arrow keys nudge the cursor, Esc cancels.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: saveFolder)
        if panel.runModal() == .OK, let url = panel.url { saveFolder = url.path }
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let action: HotKeyAction

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        ShortcutRecorderButton(hotKeyAction: action)
    }

    func updateNSView(_ nsView: ShortcutRecorderButton, context: Context) {}
}

final class ShortcutRecorderButton: NSButton {
    private let hotKeyAction: HotKeyAction
    private var recording = false {
        didSet { refresh() }
    }

    init(hotKeyAction: HotKeyAction) {
        self.hotKeyAction = hotKeyAction
        super.init(frame: .zero)
        bezelStyle = .push
        target = self
        action = #selector(clicked)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        if recording {
            title = "Type shortcut…"
        } else {
            title = hotKeyAction.shortcut?.displayString ?? "None"
        }
    }

    @objc private func clicked() {
        guard !recording else { stopRecording(); return }
        recording = true
        NotificationCenter.default.post(name: .hotKeyRecordingBegan, object: nil)
        window?.makeFirstResponder(self)
    }

    private func stopRecording() {
        guard recording else { return }
        recording = false
        NotificationCenter.default.post(name: .hotKeyRecordingEnded, object: nil)
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        switch Int(event.keyCode) {
        case kVK_Escape:
            stopRecording()
        case kVK_Delete, kVK_ForwardDelete:
            hotKeyAction.shortcut = nil
            stopRecording()
        default:
            guard let shortcut = Shortcut(event: event) else { NSSound.beep(); return }
            for other in HotKeyAction.allCases where other != hotKeyAction && other.shortcut == shortcut {
                other.shortcut = nil
            }
            hotKeyAction.shortcut = shortcut
            stopRecording()
            // Refresh sibling recorders that may have lost their shortcut.
            superview?.window?.contentView?.needsDisplay = true
        }
    }
}
