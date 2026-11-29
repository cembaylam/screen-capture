# Screen Capture

A fast, native macOS (27+, Apple Silicon) menu-bar screenshot tool inspired by Shottr.
Swift + AppKit + ScreenCaptureKit, no dependencies.

## Build & run

```sh
scripts/build.sh            # build "build/Screen Capture.app"
scripts/build.sh --run      # build and launch
scripts/build.sh --install  # build, copy to ~/Applications, launch
```

Grant **Screen & System Audio Recording** permission on first capture.
Ad-hoc signed builds lose that permission on every rebuild; run
`scripts/create-signing-identity.sh` once to create a local signing certificate
that keeps it stable.

## Default shortcuts

| Action             | Shortcut |
|--------------------|----------|
| Fullscreen         | ⌘⇧1      |
| Area / window      | ⌘⇧2      |
| Window             | ⌘⇧6      |
| Scrolling capture  | ⌘⇧7      |
| Text (OCR)         | ⌘⇧8      |

All configurable in Settings.

**Capture overlay:** drag to select · click a window · Space toggles window mode ·
Return = whole screen · C copies pixel color · arrows nudge cursor · Esc cancels.

**Editor tools** (single-key shortcuts): V select · A arrow · R rectangle · O ellipse ·
L line · P pen · H highlighter · T text · N step counter · B pixelate · C crop · M measure ·
I color picker. Shift constrains angles/squares. ⌘C copy (and close) · ⌘S save · ⇧⌘S save as ·
⌘P pin · ⇧⌘T copy text · ⌘Z/⇧⌘Z undo/redo · ⌘+/⌘-/⌘0/⌘9 zoom · Esc closes.
⌘C/⌘S/⇧⌘S/⌘P/⇧⌘T work wherever the focus is in the editor.

**Sounds:** a soft chime when the selection overlay opens, a camera shutter when a capture
completes, and a short tick when you copy to the clipboard.

**Pins:** drag to move, scroll/pinch to zoom, ⌥-scroll for opacity, double-click/Esc to close.

## Layout

```
Sources/ScreenCapture/
  App/       entry point, app delegate (capture flow), hotkeys, prefs, main menu
  Capture/   ScreenCaptureKit wrapper, selection overlay, scrolling capture + stitcher
  Editor/    editor window, canvas, annotations/rendering, overlay UI
  Output/    clipboard/encoding/saving, pins, thumbnail, toast, OCR
  Settings/  SwiftUI settings window + shortcut recorder
```
