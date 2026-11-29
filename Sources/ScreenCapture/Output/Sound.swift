import AppKit

/// Short UI feedback sounds, taken from macOS's own UI sound set (loaded once).
enum Sound {
    private static let dir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/"
    private static let selectionStart = load("siri/jbl_begin_short.caf", fallback: "Tink")
    private static let copied = load("system/acknowledgment_sent.caf", fallback: "Pop")
    private static let captured = load("system/Screen Capture.aif", fallback: "Grab")

    private static func load(_ file: String, fallback: String) -> NSSound? {
        NSSound(contentsOfFile: dir + file, byReference: true) ?? NSSound(named: fallback)
    }

    static func playSelectionStart() { play(selectionStart) }
    static func playCopied() { play(copied) }
    static func playCaptured() { play(captured) }

    private static func play(_ sound: NSSound?) {
        guard let sound else { return }
        if sound.isPlaying { sound.stop() }
        sound.play()
    }
}
