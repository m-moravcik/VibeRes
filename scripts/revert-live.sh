#!/bin/sh
# Builds the live Revert check against the same Core sources the app and CLI use,
# then runs it for one display. Usage: scripts/revert-live.sh <displayID> <WxH@Hz> <output dir>
# The output dir must be new or empty; the built binary goes there, never into the repository.
set -eu
[ "$#" -eq 3 ] || { echo "usage: $0 <displayID> <WxH@Hz> <output dir>" >&2; exit 2; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$3
mkdir -p "$OUT"
swiftc -swift-version 6 -o "$OUT/revert-live" "$ROOT"/VibeRes/Core/*.swift "$ROOT/scripts/revert-live/main.swift"
"$OUT/revert-live" "$1" "$2"
