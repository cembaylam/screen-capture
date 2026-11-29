#!/bin/zsh
# Builds "Screen Capture.app" into ./build.
#   scripts/build.sh            build only
#   scripts/build.sh --run      build and launch
#   scripts/build.sh --install  build, copy to ~/Applications and launch
set -euo pipefail
cd "$(dirname "$0")/.."

APP="Screen Capture"     # bundle / display name
EXE=ScreenCapture        # SwiftPM product = CFBundleExecutable
# Internal certificate name (kept from the project's original name; never shown to the user).
IDENTITY="${SIGN_IDENTITY:-ShottrFree Dev}"

swift build -c release --arch arm64
BIN_DIR=$(swift build -c release --arch arm64 --show-bin-path)

OUT="build/$APP.app"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/$EXE" "$OUT/Contents/MacOS/$EXE"
cp Resources/Info.plist "$OUT/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$OUT/Contents/Resources/"

# A stable signing identity keeps the Screen Recording permission across rebuilds.
# Without one we fall back to ad-hoc signing (permission must be re-granted after each rebuild).
if security find-identity -v -p codesigning | grep -q "\"$IDENTITY\""; then
  codesign --force --options runtime --sign "$IDENTITY" "$OUT"
else
  echo "note: signing identity '$IDENTITY' not found, using ad-hoc signature (see scripts/create-signing-identity.sh)"
  codesign --force --sign - "$OUT"
fi

quit_running() {
  # -x is case-sensitive, so the system's /usr/sbin/screencapture is never matched.
  pkill -x "$EXE" 2>/dev/null && while pgrep -x "$EXE" >/dev/null; do sleep 0.05; done
  return 0
}

case "${1:-}" in
  --run)
    quit_running
    # LaunchServices may still see the old instance quitting (error -600); retry briefly.
    for _ in 1 2 3 4 5; do open "$OUT" 2>/dev/null && break; sleep 0.3; done
    ;;
  --install)
    quit_running
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/$APP.app"
    cp -R "$OUT" "$HOME/Applications/"
    # LaunchServices may still see the old instance quitting (error -600); retry briefly.
    for _ in 1 2 3 4 5; do open "$HOME/Applications/$APP.app" 2>/dev/null && break; sleep 0.3; done
    echo "installed to ~/Applications/$APP.app"
    ;;
esac
