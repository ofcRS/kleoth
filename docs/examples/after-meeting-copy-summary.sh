#!/bin/sh
# An example "Run a command" program for Kleoth's After a Meeting (docs/after-meeting.md).
#
# Copies each meeting's summary.md into one folder, named after the meeting:
#   <destination>/<yyyy-MM-dd> <title>.md
#
# Kleoth runs it directly (no shell in between) with the meeting folder as $1 and
# the KLEOTH_* variables set. Exit 0 = done, 75 = try again later, anything else = failed.
#
# Set the destination by editing DEST below. If it is on a disk that is not
# mounted (an external drive, a network share), the script exits 75 and Kleoth
# tries again later, for about 8 hours.
#
# The default is a folder in your home folder, not in Documents, Desktop or
# iCloud Drive: macOS guards those, and a program Kleoth runs gets only the
# access Kleoth has. There, `cp` fails with "Operation not permitted" (exit 1)
# until Kleoth is allowed in System Settings → Privacy & Security → Files and
# Folders.

set -eu

DEST="${HOME}/Kleoth Summaries"

meeting_dir="${1:?Kleoth passes the meeting folder as the first argument}"

# Settings' Test runs this on an invented sample meeting with KLEOTH_TEST=1.
# Say so and stop, or remove these lines to let the test copy the sample too.
if [ "${KLEOTH_TEST:-}" = "1" ]; then
  echo "test run on $(basename "$meeting_dir"): would copy its summary to $DEST"
  exit 0
fi

summary="${KLEOTH_SUMMARY_MD:-$meeting_dir/summary.md}"
if [ ! -f "$summary" ]; then
  echo "no summary.md in $meeting_dir" >&2
  exit 1
fi

if [ ! -d "$(dirname "$DEST")" ]; then
  echo "the destination's parent folder is not there (yet): $(dirname "$DEST")" >&2
  exit 75
fi
mkdir -p "$DEST"

# A file name from the title: no slashes or colons, at most 120 characters.
title="$(printf '%s' "${KLEOTH_MEETING_TITLE:-Meeting}" | tr '/:\\' '---' | cut -c1-120)"
target="$DEST/${KLEOTH_MEETING_DATE:-undated} $title.md"

cp "$summary" "$target"
echo "copied to $target"
