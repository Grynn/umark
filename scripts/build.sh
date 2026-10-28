#!/usr/bin/env bash
# Build umark.app and install it to ~/Applications.
# Signs with the first Apple Development identity so TCC grants
# (Accessibility, Automation) survive rebuilds; falls back to ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
# CommandLineTools lacks the SwiftUI macro plugins (@State); use Xcode's toolchain.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

swift build -c release
BIN=$(swift build -c release --show-bin-path)/umark

APP=build/umark.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/umark"

IDENTITY=$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP"

DEST="$HOME/Applications/umark.app"
if [[ "${1:-}" != "--no-install" ]]; then
    pkill -x umark || true
    rm -rf "$DEST"
    mkdir -p "$HOME/Applications"
    cp -R "$APP" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
    open "$DEST"
    echo "installed $DEST (signed: ${IDENTITY:-ad-hoc})"
fi
