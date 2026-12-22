#!/usr/bin/env bash
# Build KleothApp and package it as a runnable, code-signed macOS .app bundle.
#
# Usage:  bash app/make-app.sh [debug|release]      (default: debug; installs to /Applications)
#         KLEOTH_NO_INSTALL=1 bash app/make-app.sh release   (app/dist/Kleoth.app only)
# Then:   open app/dist/Kleoth.app
#
# Ad-hoc signing (`--sign -`) is enough to run locally and trigger the
# microphone permission prompt. For distribution, re-sign with a Developer ID +
# hardened runtime and notarize (see BUILD-APP.md).
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"     # the app/ package directory
CONFIG="${1:-debug}"

# SwiftPM's `Bundle.module` finds a resource bundle only at the .app ROOT or in THIS Mac's build
# folder, and calls fatalError otherwise: fine here, a crash on every other Mac (#17 at launch; the
# vendored KeyboardShortcuts in Settings → General). App code loads resources through
# `KleothAssets.resources` (Contents/Resources) instead.
if grep -rnE 'Bundle\.module|bundle: *\.module' "$DIR/Sources" --include='*.swift' | grep -vE '^[^:]+:[0-9]+: *//'; then
    echo "error: Bundle.module in app code — use KleothAssets.url(forResource:withExtension:) (issue #17)" >&2
    exit 1
fi

echo "==> swift build ($CONFIG)"
# The app says which SDK it was built with, or macOS 26 and 27 draw it with the old controls
# (app/sdk-stamp.sh). By product: the flags hold the app's minimum, which the tool below must not get.
LINK_FLAGS="$(bash "$DIR/sdk-stamp.sh" flags)"
# shellcheck disable=SC2086  # several words on purpose
swift build --package-path "$DIR" -c "$CONFIG" --product KleothApp $LINK_FLAGS
# The `kleoth` command-line tool rides along for `kleoth mcp` (meetings-MCP design §8): built from
# the root package through this one, so KleothCore compiles once.
swift build --package-path "$DIR" -c "$CONFIG" --product kleoth

BIN="$DIR/.build/$CONFIG/KleothApp"
CLI="$DIR/.build/$CONFIG/kleoth"
APP="$DIR/dist/Kleoth.app"

bash "$DIR/sdk-stamp.sh" check "$BIN"

# The same trap in any DEPENDENCY: a live `Bundle.module` leaves this Mac's build path in the binary
# (a release build strips the unused ones). Allowed: swift-transformers' Hub, reached only for a
# tokenizer config without `tokenizer_class`, which WhisperKit's Whisper configs always have.
if [ "$CONFIG" = release ]; then
    LIVE="$(strings "$BIN" "$CLI" | grep -E '/\.build/.*\.bundle$' | grep -v '/swift-transformers_Hub\.bundle$' || true)"
    if [ -n "$LIVE" ]; then
        echo "error: Bundle.module is live for (a crash on every other Mac):" >&2
        echo "$LIVE" | sed 's/^/    /' >&2
        exit 1
    fi
fi

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$DIR/bundle/Info.plist" "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/Kleoth"
# Helpers, not MacOS: `kleoth` and `Kleoth` are one name on a case-insensitive disk.
mkdir -p "$APP/Contents/Helpers"
cp "$CLI" "$APP/Contents/Helpers/kleoth"

# App icon (classic .icns; CFBundleIconFile = "Kleoth" in Info.plist).
if [ -f "$DIR/bundle/Kleoth.icns" ]; then
    cp "$DIR/bundle/Kleoth.icns" "$APP/Contents/Resources/Kleoth.icns"
    echo "    bundled app icon Kleoth.icns"
fi

# Every SwiftPM resource bundle goes in Contents/Resources, where `KleothAssets.resources` and the
# vendored KeyboardShortcuts look (and where a signed app's resources belong). These two are required.
for NAME in KleothApp_KleothApp KeyboardShortcuts_KeyboardShortcuts; do
    if [ ! -d "$DIR/.build/$CONFIG/$NAME.bundle" ]; then
        echo "error: $NAME.bundle is missing — the app would run without its images or strings" >&2
        exit 1
    fi
done
for RESBUNDLE in "$DIR/.build/$CONFIG/"*.bundle; do
    cp -R "$RESBUNDLE" "$APP/Contents/Resources/"
    echo "    bundled resources $(basename "$RESBUNDLE")"
done

# Sparkle (in-app updates, docs/plans/2026-11-16-updater.md): the framework SwiftPM put next to
# the binary goes in Contents/Frameworks, where the binary's `@executable_path/../Frameworks`
# rpath finds it. `ditto` keeps its symlinks; the headers stay behind, as Xcode's embed does.
SPARKLE="$DIR/.build/$CONFIG/Sparkle.framework"
if [ ! -d "$SPARKLE" ]; then
    echo "error: $SPARKLE is missing — the app would not launch (dyld: Sparkle not loaded)" >&2
    exit 1
fi
if ! otool -l "$BIN" | grep -q '@executable_path/../Frameworks'; then
    echo "error: the binary has no @executable_path/../Frameworks rpath (app/Package.swift linkerSettings)" >&2
    exit 1
fi
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
FW="$APP/Contents/Frameworks/Sparkle.framework"
for STRIP in Headers PrivateHeaders Modules; do
    rm -rf "${FW:?}/$STRIP" "$FW/Versions/"*/"$STRIP"
done
echo "    embedded Sparkle.framework $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$FW/Resources/Info.plist")"

echo "==> codesigning (inside-out: Sparkle's helpers, the framework, the app)"
KC="$HOME/Library/Keychains/kleoth-codesign.keychain-db"
IDENTITY="Kleoth Self-Signed"
if security find-identity "$KC" 2>/dev/null | grep -q "$IDENTITY"; then
    security unlock-keychain -p kleoth-codesign "$KC" 2>/dev/null || true
    bash "$DIR/codesign-app.sh" "$APP" "$IDENTITY" --keychain "$KC"
    echo "    signed with stable identity '$IDENTITY' (TCC grants persist across rebuilds; updates must match it)"
else
    bash "$DIR/codesign-app.sh" "$APP" -
    echo "    signed ad-hoc — run 'bash $DIR/setup-signing.sh' for a stable identity"
fi
codesign --verify --deep --strict "$APP"
echo "    signature verifies (--deep --strict)"
codesign -dv "$APP" 2>&1 | sed -n '1,2p' || true

# The bundled tool must answer an MCP client: one server/discover over a pipe, on an empty folder.
EMPTY="$(mktemp -d)"
DISCOVER='{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}'
if ! echo "$DISCOVER" | "$APP/Contents/Helpers/kleoth" mcp --dir "$EMPTY" 2>/dev/null | grep -q '"supportedVersions"'; then
    rmdir "$EMPTY"
    echo "error: Contents/Helpers/kleoth mcp did not answer server/discover" >&2
    exit 1
fi
rmdir "$EMPTY"
echo "    Contents/Helpers/kleoth answers MCP (server/discover)"

# A release build must open its screens with this Mac's build folders out of reach before it
# replaces /Applications/Kleoth.app or goes into a DMG: a crash there is a crash on every Mac
# that did not build it (#17 at launch, #22 in Settings). ~20 s; app/smoke-test.sh.
if [ "$CONFIG" = release ]; then
    echo "==> smoke test"
    bash "$DIR/smoke-test.sh" "$APP"
fi

# Install to /Applications so it behaves like a normal, double-clickable app — unless
# KLEOTH_NO_INSTALL=1 (CI, or a branch build you only want to smoke-test).
if [ "${KLEOTH_NO_INSTALL:-}" = 1 ]; then
    echo "==> done. $APP (not installed: KLEOTH_NO_INSTALL=1)"
    exit 0
fi
INSTALLED="/Applications/Kleoth.app"
echo "==> installing to $INSTALLED"
rm -rf "$INSTALLED"
cp -R "$APP" "$INSTALLED"

echo "==> done. Installed at $INSTALLED"
echo "    launch with:  open \"$INSTALLED\""
