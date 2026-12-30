#!/bin/bash
# Photograph the iPhone app's 2.2 screens from a synthetic setup.
#
#   apple/tools/shoot-phone.sh <udid> <CalMirror.app> <out dir>
#
# Everything on screen is invented (Shared/MacFixture.swift): the app is
# launched under -CalMirrorFixture, never asks EventKit and saves nothing.
set -euo pipefail
UDID="$1"; APP="$2"; OUT="$3"
BUNDLE=io.github.mattbaylor.cal-mirror
mkdir -p "$OUT"

# A simctl call on a hosted runner sometimes never returns (screenshots.yml).
sim () {
  for try in 1 2 3; do
    perl -e 'alarm shift; exec @ARGV' 60 xcrun simctl "$@" && return 0
    echo "::warning::simctl $1, try $try failed or stalled" >&2
  done
  return 1
}

sim install "$UDID" "$APP"
for look in light dark; do
  sim ui "$UDID" appearance "$look"
  for screen in main welcome rule rule-off mirror cloud; do
    args=(-CalMirrorFixture)
    [ "$screen" = main ] || args+=(-CalMirrorFixtureScreen "$screen")
    sim launch --terminate-running-process "$UDID" "$BUNDLE" "${args[@]}" >/dev/null
    sleep 4
    sim io "$UDID" screenshot "$OUT/phone-$screen-$look.png" >/dev/null
    echo "  $screen $look"
  done
done
