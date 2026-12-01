#!/bin/zsh
# Usage: Scripts/capture_onscreen.sh <isolated Taskfold.app> <output.png> [launch arguments...]
#
# Like capture.sh, but the PNG is the real screen pixels of the probe's own window area, taken with `screencapture -R`.
# Use it for popovers and anything with a vibrancy material: the in-app per-window composite (capture.sh with
# --capture-details) leaves the material without its backdrop, so a light popover comes out as a grey panel.
# - The area is the union of the probe process's own windows (window_frame.swift, by PID); no other app's window is addressed. Keep the probe frontmost and the area unobstructed while it runs.
# - Needs Screen Recording permission for the terminal. The probe is a new `open -n` instance and is stopped by its PID.
#
# Example: Scripts/capture_onscreen.sh .../Debug/Taskfold.app d3-light.png --preview --capture-details=popover \
#            --select-title="Make time for the big idea" --appearance=light
set -euo pipefail
if (( $# < 2 )); then sed -n '2,12p' "$0" >&2; exit 64; fi
APP="${1%/}"; OUT="$2"; shift 2
PLIST="$APP/Contents/Info.plist"
[[ -f "$PLIST" ]] || { echo "Not an app bundle: $APP" >&2; exit 66; }
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")
EXEC=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")
[[ "$BUNDLE" == "com.dbakp.taskfold.mac" ]] && { echo "Refusing to capture the production bundle ($BUNDLE)." >&2; exit 65; }
BINARY="$(cd "$APP" && pwd -P)/Contents/MacOS/$EXEC"
NAME="capture-$$"
before=(${(f)"$(pgrep -f -x "$BINARY.*" || true)"})
open -n "$APP" --args "$@" "--capture=$NAME.png" "--capture-hold=12"
PID=""
for _ in {1..50}; do
  for candidate in ${(f)"$(pgrep -f -x "$BINARY.*" || true)"}; do
    [[ -n "$candidate" && ${before[(Ie)$candidate]} -eq 0 ]] && PID="$candidate"
  done
  [[ -n "$PID" ]] && break
  sleep 0.2
done
[[ -n "$PID" ]] || { echo "The isolated app did not start." >&2; exit 70; }
# The probe settles (3 s + 1.2 s + the popover wait), then holds for 12 s; wait for its windows, then let it finish drawing.
swiftc -O -o "${TMPDIR:-/tmp}/window_frame-$$" "${0:A:h}/window_frame.swift" 2>/dev/null
sleep 8
RECT=$("${TMPDIR:-/tmp}/window_frame-$$" "$PID") || { kill -TERM "$PID" 2>/dev/null || true; echo "The probe has no window." >&2; exit 77; }
screencapture -x -R "$RECT" "$OUT"
rm -f "${TMPDIR:-/tmp}/window_frame-$$"
kill -TERM "$PID" 2>/dev/null || true
echo "captured $OUT"
