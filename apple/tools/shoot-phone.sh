#!/bin/bash
# Photograph the iPhone app's rule and iCloud screens from an invented setup.
#
#   apple/tools/shoot-phone.sh <booted udid> <CalMirror.app> <out dir>
#
# The app takes the pictures itself (ios/CalMirror/PhoneTour.swift): it never
# asks EventKit and saves nothing.
set -euo pipefail
UDID="$1"; APP="$2"; mkdir -p "$3"; OUT="$(cd "$3" && pwd)"
xcrun simctl install "$UDID" "$APP"
LOG=$(mktemp)
# macOS has no `timeout`; the alarm survives the exec.
perl -e 'alarm shift; exec @ARGV' 240 xcrun simctl launch --console-pty --terminate-running-process \
  "$UDID" io.github.mattbaylor.cal-mirror -CalMirrorFixture -PhoneTour "$OUT" | tee "$LOG"
grep -q "TOUR DONE" "$LOG"
