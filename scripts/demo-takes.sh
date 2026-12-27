#!/bin/bash
# Render the website's menu screenshots and demo takes from the app, on two
# example displays: a stand-in for a 14-inch MacBook Pro's built-in Retina
# display and a 27-inch 4K monitor (scripts/virtual-display.m). The harness
# process sees only those two (scripts/demo-displays.c), by the names they
# were given (scripts/demo-names.m). The example
# displays are still added to this Mac's desktop, so windows may move until
# they go away at the end. No permission prompt appears. VibeRes must not be
# running: its auto-apply reacts to the set of displays changing and can
# switch the Mac's real modes and main display.
#
#   scripts/demo-takes.sh [output-dir]      # default build/demo-takes
#   scripts/website-media.sh build/demo-takes   # then encode for the website
#
# Writes:
#   shots/     ScreenshotHarness at 4x (root-light.png, root-dark.png, ...)
#   motion/    MotionDemo at 4x, frames-light/ frames-dark/
#   save/      SaveProfileDemo at 3x, frames-light/ frames-dark/
#   profile/   ProfileDemo at 3x, frames-*/ (stage) and popover-*/ (popover alone)
#
# The live takes (save, profile) play the popover in real time and replay
# the take until every frame was sampled on time; on a fast Mac that is a few
# minutes, mostly ProfileDemo. On a busy one it takes longer; if the takes
# never cover the whole clip, the script stops and says what was missing.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:-$PWD/build/demo-takes}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
DERIVED="build/demo-takes-dd"
APP="$PWD/$DERIVED/Build/Products/Debug/VibeRes.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

xcodegen generate >/dev/null
xcodebuild -project VibeRes.xcodeproj -scheme VibeRes -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED" \
    CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO -quiet build
mkdir -p build
clang -fobjc-arc -framework Foundation -framework CoreGraphics scripts/virtual-display.m -o build/virtual-display
clang -dynamiclib -framework CoreGraphics scripts/demo-displays.c -o build/demo-displays.dylib
clang -fobjc-arc -dynamiclib -framework AppKit scripts/demo-names.m -o build/demo-names.dylib

DISPLAYS=""
cleanup() {
    if [ -n "$DISPLAYS" ]; then kill "$DISPLAYS" 2>/dev/null || true; fi
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" >/dev/null 2>&1 || true
}
trap cleanup EXIT

if pgrep -x VibeRes >/dev/null; then
    echo "quit VibeRes first: it could change your displays when the example displays go away" >&2
    exit 1
fi

for part in shots motion save profile; do
    if [ -e "$OUT/$part" ]; then /usr/bin/trash "$OUT/$part"; fi
done

IDS="$OUT/display-ids"
: > "$IDS"
build/virtual-display > "$IDS" &
DISPLAYS=$!
disown "$DISPLAYS"
for _ in $(seq 50); do [ -s "$IDS" ] && break; sleep 0.2; done
[ -s "$IDS" ] || { echo "the example displays did not come up" >&2; exit 1; }
# The takes sample the popover while it animates: keep the displays awake.
caffeinate -u -d -w "$DISPLAYS" &

# Preferences come from launch arguments (argument domain, nothing written).
take() { # harness-variable output simple-mode [VAR=value ...]
    local kind=$1 dir=$2 simple=$3
    shift 3
    env "$kind=$dir" VIBERES_DEMO_DISPLAYS="$(cat "$IDS")" \
        DYLD_INSERT_LIBRARIES="$PWD/build/demo-displays.dylib:$PWD/build/demo-names.dylib" "$@" \
        "$APP/Contents/MacOS/VibeRes" \
        -AppleLanguages "(en)" \
        -VibeRes.OnboardingShown YES \
        -VibeRes.SimpleMode "$simple" \
        -VibeRes.LivePreviewEnabled NO \
        -VibeRes.LivePreviewHintDismissed YES \
        -VibeRes.ConfirmDisplayChanges NO \
        -VibeRes.AutoApplyOnDisplayChange NO
}

take VIBERES_SCREENSHOTS "$OUT/shots" NO VIBERES_SCREENSHOT_SCALE=4
take VIBERES_MOTION_DEMO "$OUT/motion" YES VIBERES_DEMO_SCALE=4
take VIBERES_SAVE_PROFILE_DEMO "$OUT/save" YES
take VIBERES_PROFILE_DEMO "$OUT/profile" YES
