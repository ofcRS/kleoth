#!/usr/bin/env bash
# The README's pictures from the app's OWN windows over demo data (design: docs/plans/2026-09-24-demo-mode.md).
#
#   bash app/branding-src/demo/make-app-demos.sh
#     → docs/assets/{meeting-page,call-page,menu-bar}-{light,dark}.png, over make-pages-data.ts --readme. ~1 min; no window
#       that can be seen; the screen has to be on
#   KLEOTH_DEMO_FRAMES=<dir> bash app/branding-src/demo/make-app-demos.sh <data-dir>
#     → <dir>/frame-000N-….png: the cover's place on the meeting page, light and dark (verification, no
#       GIF; nothing under docs/); data-dir from make-pages-data.ts, as for the scripts below
#       KLEOTH_DEMO_SCRIPT=meeting or viewer: the frames of a film of a meeting or a playing screen recording; data-dir from
#       make-demo-data.ts. Their window is behind yours; no document shows these films
#       KLEOTH_DEMO_SCRIPT=rating: the cover's rating row and Settings' Covers section instead, no window on screen
#       KLEOTH_DEMO_SCRIPT=pages: one picture per meeting state, the menu, Settings and the welcome steps, light
#       and dark, no window on screen; data-dir from make-pages-data.ts. ~6 min; the screen has to be on
#       KLEOTH_DEMO_SCRIPT=page: checks of the meeting page with mouse and keys (ticks, playing and following, titles,
#       reloading, quick switching) in a window below the desktop picture, over a copy of the data; data-dir from
#       make-pages-data.ts. ~4 min; the screen has to be on
#       and unlocked: without a glass that changed in both directions it ends as incomplete (exit 3)
#       KLEOTH_DEMO_SCRIPT=window: checks of the window (widths, sidebar, links, selection, filter, dictations, several at
#       once), then its pictures, light and dark, over a copy of the data; data-dir from make-pages-data.ts <dir> --window.
#       ~6 min; the screen has to be on
#       KLEOTH_DEMO_SCRIPT=menu: the menu bar window in a real menu bar item (one step per change, what each state says, the clock while
#       it is closed, Dictate after it is gone) and its icon; data-dir as for window. ~3 min
#       KLEOTH_DEMO_SCRIPT=call: the page of a running call with a made-up recorder: levels, what is closed, after Stop, then the
#       pictures; data-dir as for window. ~3 min
#       KLEOTH_DEMO_SCRIPT=settings: every Settings page off, on, lacking what it needs, with a local server here and
#       elsewhere, then the window's own states, the same way; data-dir from make-pages-data.ts. ~5 min
#
# data-dir is a folder make-pages-data.ts or make-demo-data.ts wrote (a stand-in for ~/Kleoth, marked .kleoth-demo),
# or a hand-made folder of fictional copies carrying the same marker. Nothing of yours is read or written:
# the pictures come from a temporary copy of the app, KleothDemo.app, with its own bundle id
# (demo-identity.sh: this run's own defaults, saved state and privacy grants — none) started with
# -KleothDemo, which gates the Keychain, the hotkeys, the pill, the launch sweeps and the
# menu-bar item in code. It runs in a sandbox (demo.sb) that kills it when it looks at ~/Documents, ~/Kleoth
# or your settings. Its window never takes focus; its playback is muted. A crash, a hang, a missing picture or a failed check exits 1.
# Needs ffmpeg and bun.
set -euo pipefail

# Frames mode is chosen by KLEOTH_DEMO_FRAMES being SET. Set but empty is a mistake (an unset
# variable in a caller's script, say): refuse it before anything is built, never fall through
# to README mode, which overwrites the tracked pictures under docs/assets.
if [ -n "${KLEOTH_DEMO_FRAMES+x}" ] && [ -z "${KLEOTH_DEMO_FRAMES}" ]; then
  echo "KLEOTH_DEMO_FRAMES is set but empty: give it the folder for the frames (or unset it for the README's pictures)" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"
source app/branding-src/demo/demo-identity.sh
command -v ffmpeg >/dev/null || { echo "ffmpeg not found (brew install ffmpeg)" >&2; exit 1; }

WORK="$(mktemp -d)"
APP="$WORK/KleothDemo.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
PID=""
cleanup() {
  [ -n "$PID" ] && kill -9 "$PID" 2>/dev/null || true
  pkill -f "$APP/Contents/MacOS/" 2>/dev/null || true
  forget_demo_identity "$DEMO_ID"    # tccutil knows the id only while the copy is registered
  [ -d "$APP" ] && "$LSREGISTER" -u "$APP" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
forget_dead_demo_runs

DATA="${1:-}"
if [ -z "${KLEOTH_DEMO_FRAMES+x}" ]; then
  [ -z "$DATA" ] || { echo "the README's pictures come from make-pages-data.ts --readme: no data-dir, or set KLEOTH_DEMO_FRAMES" >&2; exit 1; }
  DATA="$WORK/data"
  bun app/branding-src/demo/make-pages-data.ts "$DATA" --readme
elif [ -z "$DATA" ]; then
  echo "KLEOTH_DEMO_FRAMES needs a data-dir (make-pages-data.ts)" >&2; exit 1
fi
DATA="$(cd "$DATA" && pwd)"
# Only a folder those scripts made (or hand-made fictional fixtures, marked the same way): never
# ~/Kleoth, whose meetings would land in the README.
[ -f "$DATA/.kleoth-demo" ] || { echo "$DATA was not made by make-pages-data.ts or make-demo-data.ts (no .kleoth-demo)" >&2; exit 1; }

# --- KleothDemo.app: the app under another identity, with nothing it could ask for ---
# The SDK flags make-app.sh links with: the films show the controls the shipped app has.
LINK_FLAGS="$(bash app/sdk-stamp.sh flags)"
# shellcheck disable=SC2086  # several words on purpose
swift build --package-path app --product KleothApp $LINK_FLAGS
bash app/sdk-stamp.sh check app/.build/debug/KleothApp
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp app/bundle/Info.plist "$APP/Contents/Info.plist"
PLIST="$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$DEMO_ID" "$PLIST"
plutil -replace CFBundleName -string "Kleoth Demo" "$PLIST"
plutil -replace CFBundleDisplayName -string "Kleoth Demo" "$PLIST"
# No kleoth:// routing, and no usage strings: a missed gate that reached for the mic,
# system audio or the calendar would crash the copy, not prompt you.
for key in CFBundleURLTypes NSMicrophoneUsageDescription NSAudioCaptureUsageDescription \
           NSCalendarsUsageDescription NSCalendarsFullAccessUsageDescription NSRemindersFullAccessUsageDescription; do
  plutil -remove "$key" "$PLIST"
done
cp app/.build/debug/KleothApp "$APP/Contents/MacOS/Kleoth"
cp -R app/.build/debug/*.bundle "$APP/Contents/Resources/"
# As in make-app.sh: without the framework dyld stops the copy before its first line runs.
mkdir -p "$APP/Contents/Frameworks"
ditto app/.build/debug/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
[ -f app/bundle/Kleoth.icns ] && cp app/bundle/Kleoth.icns "$APP/Contents/Resources/"
# Ad hoc, no entitlements: not the "Kleoth Self-Signed" identity your Keychain item trusts.
codesign --force --sign - "$APP" >/dev/null

film() { # <script> <out dir>
  local log="$2/director.log" status=0 name
  mkdir -p "$2"
  # Started directly, not with `open`, which hides the exit status.
  sandbox-exec -D HOME="$HOME" -f app/branding-src/demo/demo.sb \
    "$APP/Contents/MacOS/Kleoth" -KleothDemo "$DATA" -KleothDemoFilm "$2" -KleothDemoScript "$1" >"$log" 2>&1 &
  PID=$!
  for _ in $(seq 1 "${KLEOTH_DEMO_LIMIT:-930}"); do   # the director gives up by itself after 150 s (page: 900 s; cover, pages, settings, window, find, menu and call: 600 s)
    kill -0 "$PID" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$PID" 2>/dev/null; then
    kill -9 "$PID" 2>/dev/null || true
    echo "demo: $1 failed: it hung" >>"$log"
  fi
  wait "$PID" 2>/dev/null || status=$?
  PID=""
  cat "$log"
  if [ "$status" -eq 3 ]; then
    echo "$1: INCOMPLETE, not passed" >&2
    exit 3
  fi
  if [ "$status" -ne 0 ] || grep -q '^demo: .* failed: ' "$log" || ! grep -q '^demo: wrote ' "$log"; then
    echo "$1: FAILED (exit status $status$([ "$status" -gt 128 ] && echo ", killed by signal $((status - 128)); 9 without a hang is demo.sb"))" >&2
    exit 1
  fi
  # Every picture the list names is there.
  while IFS= read -r name; do
    [ -s "$2/$name" ] || { echo "$1: FAILED ($name is missing)" >&2; exit 1; }
  done < <(sed -n "s/^file '\(.*\)'$/\1/p" "$2/frames.txt")
}

# Verification frames only (plan 2026-09-25): KLEOTH_DEMO_FRAMES=<dir> films the
# `cover` script (or KLEOTH_DEMO_SCRIPT's) into <dir> as PNGs and stops — nothing under docs/ is touched.
# (It still needs ffmpeg: the check above runs first.)
if [ -n "${KLEOTH_DEMO_FRAMES+x}" ]; then
  mkdir -p "$KLEOTH_DEMO_FRAMES"
  # Absolute, as -KleothDemoFilm requires (a relative one is from the repo root, like data-dir).
  FRAMES="$(cd "$KLEOTH_DEMO_FRAMES" && pwd)"
  # Only the director's own files from an earlier run: a stale frames.txt would hide a failed film.
  rm -f "$FRAMES"/frame-*.png "$FRAMES/frames.txt" "$FRAMES/director.log"
  if [[ "${KLEOTH_DEMO_SCRIPT:-}" =~ ^(page|window|find|menu|call)$ ]]; then    # they tick, rename and change files
    cp -Rp "$DATA" "$WORK/page-data"
    DATA="$WORK/page-data"
  fi
  film "${KLEOTH_DEMO_SCRIPT:-cover}" "$FRAMES"
  ls -1 "$FRAMES"/frame-*.png
  exit 0
fi

film still "$WORK/still"
# All of them are there before a tracked file changes. 1,800 px is twice the README's column.
for name in meeting-page call-page menu-bar; do
  for look in light dark; do
    picture="$(ls "$WORK/still"/frame-*-"$name-$look.png")"
    [ "$name" = menu-bar ] || sips --resampleWidth 1800 "$picture" >/dev/null
    mv "$picture" "$WORK/still/$name-$look.png"
  done
done
for name in meeting-page call-page menu-bar; do cp "$WORK/still/$name"-{light,dark}.png docs/assets/; done
ls -lh docs/assets
