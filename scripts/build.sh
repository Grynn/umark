#!/usr/bin/env bash
# Build umark.app, then install it to ~/Applications and start it.
#
#   ./scripts/build.sh               build, install, start
#   ./scripts/build.sh --no-install  build only: build/umark.app
#   ./scripts/build.sh --zip         build only, universal (Apple silicon + Intel), plus build/umark.zip (what CI releases)
#
# Signs with your first "Apple Development" certificate if you have one, so
# macOS keeps umark's permissions across rebuilds. Otherwise signs ad hoc,
# and macOS asks for permissions again after each rebuild.
# UMARK_VERSION=1.2.3 (or v1.2.3) overrides the version in the built app.
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "error: $*" >&2; exit 1; }

mode="${1:-install}"
case "$mode" in install|--no-install|--zip) ;; *) die "unknown option $mode (use --no-install or --zip)";; esac

major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 15 )) || die "umark needs macOS 15 or later (this Mac runs $(sw_vers -productVersion))"

# SwiftUI's macros ship with Xcode, not with the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    for d in "$(xcode-select -p 2>/dev/null || true)" /Applications/Xcode.app/Contents/Developer /Applications/Xcode*.app/Contents/Developer; do
        if [[ "$d" == *.app/Contents/Developer && -d "$d" ]]; then export DEVELOPER_DIR="$d"; break; fi
    done
fi
[[ -n "${DEVELOPER_DIR:-}" ]] || die "Xcode not found. Install Xcode from the App Store (the Command Line Tools alone can't build umark), or set DEVELOPER_DIR."
echo "using $DEVELOPER_DIR"

ARCHS=()
[[ "$mode" == "--zip" ]] && ARCHS=(--arch arm64 --arch x86_64)
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN=$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/umark

APP=build/umark.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/umark"
if [[ -n "${UMARK_VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${UMARK_VERSION#v}" "$APP/Contents/Info.plist"
fi
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

IDENTITY=$(security find-identity -p codesigning -v 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}' || true)
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "built $APP $VERSION (signed: ${IDENTITY:-ad hoc})"

if [[ "$mode" == "--zip" ]]; then
    ZIP="build/umark.zip"
    rm -f "$ZIP"
    ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
    echo "zipped $ZIP"
fi
[[ "$mode" == "install" ]] || exit 0

DEST="$HOME/Applications/umark.app"
pkill -x umark || true
rm -rf "$DEST"
mkdir -p "$HOME/Applications"
cp -R "$APP" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
open -g "$DEST"   # don't take focus from whatever the user is doing
cat <<EOF
installed $DEST
umark is in the menu bar (the link icon). If a permission is missing, its Settings window opens and lists what to grant.
Check from here: "$DEST/Contents/MacOS/umark" doctor
EOF
