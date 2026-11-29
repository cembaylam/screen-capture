import AppKit
import Carbon.HIToolbox

extension Notification.Name {
    static let hotKeysChanged = Notification.Name("ScreenCapture.hotKeysChanged")
    static let hotKeyRecordingBegan = Notification.Name("ScreenCapture.hotKeyRecordingBegan")
    static let hotKeyRecordingEnded = Notification.Name("ScreenCapture.hotKeyRecordingEnded")
}

/// A key combination in Carbon terms (virtual key code + Carbon modifier mask).
struct Shortcut: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(rawValue: Int) {
        guard rawValue > 0 else { return nil }
        self.init(keyCode: UInt32(rawValue & 0xFFFF), modifiers: UInt32(rawValue >> 16))
        guard modifiers != 0 || Self.functionKeys.contains(Int(keyCode)) else { return nil }
    }

    init?(event: NSEvent) {
        let mods = Self.carbonModifiers(event.modifierFlags)
        let hasRealModifier = mods & UInt32(cmdKey | controlKey | optionKey) != 0
        guard hasRealModifier || Self.functionKeys.contains(Int(event.keyCode)) else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: mods)
    }

    var rawValue: Int { Int(modifiers) << 16 | Int(keyCode) }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        return f
    }

    var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// Key equivalent for menu display (empty for non-character keys).
    var menuKeyEquivalent: String {
        if Self.specialKeys[Int(keyCode)] != nil { return "" }
        return Self.character(for: keyCode)?.lowercased() ?? ""
    }

    static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19,
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
        kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19",
    ]

    static func keyName(_ keyCode: UInt32) -> String {
        if let s = specialKeys[Int(keyCode)] { return s }
        return character(for: keyCode)?.uppercased() ?? "#\(keyCode)"
    }

    /// Character produced by the key in the current keyboard layout.
    static func character(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }
}

enum HotKeyAction: String, CaseIterable, Identifiable {
    case area, fullscreen, window, scrolling, ocr, pinClipboard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .area: "Capture Area"
        case .fullscreen: "Capture Fullscreen"
        case .window: "Capture Window"
        case .scrolling: "Scrolling Capture"
        case .ocr: "Capture Text (OCR)"
        case .pinClipboard: "Pin Image from Clipboard"
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .fullscreen: "display"
        case .window: "macwindow"
        case .scrolling: "arrow.up.and.down.text.horizontal"
        case .ocr: "text.viewfinder"
        case .pinClipboard: "pin"
        }
    }

    var defaultsKey: String { "hotkey." + rawValue }

    var defaultShortcut: Shortcut? {
        let cmdShift = UInt32(cmdKey | shiftKey)
        switch self {
        case .fullscreen: return Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: cmdShift)
        case .area: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: cmdShift)
        case .window: return Shortcut(keyCode: UInt32(kVK_ANSI_6), modifiers: cmdShift)
        case .scrolling: return Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: cmdShift)
        case .ocr: return Shortcut(keyCode: UInt32(kVK_ANSI_8), modifiers: cmdShift)
        case .pinClipboard: return nil
        }
    }

    var shortcut: Shortcut? {
        get { Shortcut(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) }
        nonmutating set { UserDefaults.standard.set(newValue?.rawValue ?? -1, forKey: defaultsKey) }
    }
}

/// System-wide hotkeys via Carbon's RegisterEventHotKey (needs no Accessibility permission).
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard err == noErr else { return err }
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                DispatchQueue.main.async { HotKeyCenter.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    @discardableResult
    func register(_ shortcut: Shortcut, handler: @escaping () -> Void) -> UInt32? {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: 0x5346_5245, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    private func fire(_ id: UInt32) { handlers[id]?() }
}
