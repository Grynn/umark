#!/usr/bin/env bash
# Build umark.app, then install it to ~/Applications and start it.
#
#   ./scripts/build.sh               build, install, start
#   ./scripts/build.sh --no-install  build only: build/umark.app
#   ./scripts/build.sh --zip         build only, universal (Apple silicon + Intel), plus build/umark.zip (CI artifact, signed ad hoc)
#
# Signs with your first "Apple Development" certificate if you have one, so
# macOS keeps umark's permissions across rebuilds. Otherwise signs ad hoc,
# and macOS asks for permissions again after each rebuild.
# UMARK_RELEASE=1 requires a certificate and builds both architectures for release.sh.
# UMARK_SIGN_IDENTITY selects a signing identity by SHA-1 or exact name.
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

# SwiftPM links the framework via @rpath. The installed app carries its own copy.
link_flags=(-Xlinker -rpath -Xlinker @executable_path/../Frameworks)
if [[ "$mode" == "--zip" || "${UMARK_RELEASE:-0}" == 1 ]]; then
    # Universal: one build per architecture, then lipo. (A single multi-arch
    # `swift build --arch … --arch …` rejects swiftLanguageMode on Xcode 16.)
    # Copy each slice out at once: some toolchains reuse one output folder.
    mkdir -p build
    for arch in arm64 x86_64; do
        swift build -c release --triple "$arch-apple-macosx15.0" "${link_flags[@]}"
        cp "$(swift build -c release --triple "$arch-apple-macosx15.0" --show-bin-path)/umark" "build/umark-$arch"
    done
    BIN=build/umark-universal
    lipo -create build/umark-arm64 build/umark-x86_64 -output "$BIN"
else
    swift build -c release "${link_flags[@]}"
    BIN=$(swift build -c release --show-bin-path)/umark
fi

APP=build/umark.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/umark"
FW="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/Frameworks"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$FW"
if [[ -n "${UMARK_BUILD:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $UMARK_BUILD" "$APP/Contents/Info.plist"
fi
if [[ -n "${UMARK_VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${UMARK_VERSION#v}" "$APP/Contents/Info.plist"
fi
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

# `find-identity -v` still lists revoked certificates (marked CSSMERR_TP_CERT_REVOKED);
# macOS refuses to launch an app signed with one, so skip any marked identity.
# Sign by fingerprint: a renewed certificate keeps the old one's name, which codesign calls ambiguous.
identity=-
if [[ "$mode" != "--zip" ]]; then
    identities=$(security find-identity -p codesigning -v)
    # A name can match a renewed certificate; use the first valid match by hash.
    identity=$(awk -F'"' -v wanted="${UMARK_SIGN_IDENTITY:-}" '
        /CSSMERR/ || NF < 3 { next }
        { split($1, fields, " "); hash = fields[2] }
        (wanted == "" && $2 ~ /^Apple Development:/) ||
          (wanted != "" && ($2 == wanted || toupper(wanted) == toupper(hash))) { print hash; exit }
    ' <<<"$identities")
    if [[ -z "$identity" && ( -n "${UMARK_SIGN_IDENTITY:-}" || "${UMARK_RELEASE:-0}" == 1 ) ]]; then
        die "no matching code-signing identity in the Keychain"
    fi
    identity=${identity:--}
fi

# Sign inside out. Downloader keeps the entitlements from this Sparkle distribution.
sign() { codesign --force --sign "$identity" --options runtime --timestamp=none "$@"; }
helpers="$FW/Versions/B"
sign "$helpers/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$helpers/XPCServices/Downloader.xpc"
sign "$helpers/Autoupdate"
sign "$helpers/Updater.app"
sign "$FW"
# Keep the app's existing signing options for Apple Events and Accessibility.
codesign --force --sign "$identity" "$APP"
codesign --verify --deep --strict "$APP"
echo "built $APP $VERSION"

if [[ "$mode" == "--zip" ]]; then
    ZIP="build/umark.zip"
    rm -f "$ZIP"
    ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
    echo "zipped $ZIP"
fi
[[ "$mode" == "install" ]] || exit 0

DEST="$HOME/Applications/umark.app"
pkill -x umark || true
# Launching while the old process is still exiting fails with error -600.
for _ in {1..40}; do pgrep -x umark >/dev/null || break; sleep 0.1; done
rm -rf "$DEST"
mkdir -p "$HOME/Applications"
cp -R "$APP" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
# -g: don't take focus from whatever the user is doing.
for attempt in 1 2 3 4 5; do
    open -g "$DEST" && break
    (( attempt < 5 )) || die "could not start $DEST"
    sleep 1
done
cat <<EOF
installed $DEST
umark is in the menu bar (the link icon). If a permission is missing, its Settings window opens and lists what to grant.
Check from here: "$DEST/Contents/MacOS/umark" doctor
EOF
