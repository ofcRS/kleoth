#!/usr/bin/env bash
# Which macOS SDK the app says it was built with. macOS draws current controls only for an app that names
# a current SDK in its LC_BUILD_VERSION; SwiftPM writes the minimum version there instead (`sdk 14.4`), so
# macOS 26 and 27 drew Kleoth with the old ones.
#
#   bash app/sdk-stamp.sh flags          the linker flags for `swift build --product …` (app, demo copy, pill
#                                        films); stops when this Mac's SDK is older than 26
#   bash app/sdk-stamp.sh check <binary> fails unless the binary says minimum = the app's and SDK 26 or newer
#
# The minimum is LSMinimumSystemVersion in app/bundle/Info.plist. Never for the `kleoth` tool: its own is 13.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OLDEST_SDK=26
MINIMUM="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$DIR/bundle/Info.plist")"

case "${1:-}" in
flags)
    SDK="$(xcrun --sdk macosx --show-sdk-version)"
    if ! [ "${SDK%%.*}" -ge "$OLDEST_SDK" ] 2>/dev/null; then
        echo "error: this Mac has the macOS SDK ${SDK:-(none)}; Kleoth needs $OLDEST_SDK or newer (install a current Xcode)" >&2
        exit 1
    fi
    echo "-Xlinker -platform_version -Xlinker macos -Xlinker $MINIMUM -Xlinker $SDK"
    ;;
check)
    BINARY="${2:?usage: sdk-stamp.sh check <binary>}"
    # One "minos sdk" line per architecture.
    STAMPS="$(otool -l "$BINARY" | awk '/cmd LC_BUILD_VERSION/ {seen=1} seen && $1 == "minos" {min=$2} seen && $1 == "sdk" {print min, $2; seen=0}')"
    [ -n "$STAMPS" ] || { echo "error: $BINARY has no LC_BUILD_VERSION" >&2; exit 1; }
    while read -r MIN SDK; do
        if [ "$MIN" != "$MINIMUM" ] || ! [ "${SDK%%.*}" -ge "$OLDEST_SDK" ] 2>/dev/null; then
            echo "error: $(basename "$BINARY") says minos $MIN, sdk $SDK; it must say minos $MINIMUM, sdk $OLDEST_SDK or newer" >&2
            exit 1
        fi
        echo "    $(basename "$BINARY"): minos $MIN, sdk $SDK"
    done <<<"$STAMPS"
    ;;
*)
    echo "usage: sdk-stamp.sh flags | check <binary>" >&2
    exit 2
    ;;
esac
