#!/bin/bash
# Render the website's "Save profile" clip (the current displays saved as a
# new profile from the popover) from the app itself and encode it. See
# VibeRes/Preview/SaveProfileDemo.swift.
#
#   scripts/save-profile-demo.sh [output-dir] [lang]   # default build/save-profile-demo/<lang>, en
#
# Writes, per appearance (light, then dark with a -dark suffix):
#   save.mp4      7 s loop of the popover, at the 3x render's own width
#                 (900 px, not resampled), 30 fps
#   poster.png    the first frame, at the MP4's size
#   contact.png   six key frames, 480 px each
#   frames-light/ frames-dark/   the 3x PNG frames
# The take plays in real time and is replayed until the samples leave no
# gap wider than a frame and a half, so it takes a minute or more.
#
# The display cards are this Mac's displays; nothing is switched or
# rearranged, and no screen is recorded, so no permission is needed. The
# profiles are invented and live in a scratch directory; preferences come from
# launch arguments (argument domain, nothing written).
set -euo pipefail
cd "$(dirname "$0")/.."

LANG_CODE="${2:-en}"
OUT="${1:-$PWD/build/save-profile-demo/$LANG_CODE}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
DERIVED="${VIBERES_PROFILE_DEMO_DERIVED:-build/profile-demo-dd}"
APP="$PWD/$DERIVED/Build/Products/Debug/VibeRes.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Contact sheet tiles only; the clip keeps the frames' own size.
WIDTH=480
FPS=30

trash() {
    if [ -e "$1" ]; then /usr/bin/trash "$1"; fi
}

xcodegen generate >/dev/null
xcodebuild -project VibeRes.xcodeproj -scheme VibeRes -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED" \
    CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO -quiet build
cleanup() {
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" >/dev/null 2>&1 || true
}
trap cleanup EXIT

for scheme in light dark; do
    trash "$OUT/frames-$scheme"
done

VIBERES_SAVE_PROFILE_DEMO="$OUT" "$APP/Contents/MacOS/VibeRes" \
    -AppleLanguages "($LANG_CODE)" \
    -VibeRes.OnboardingShown YES \
    -VibeRes.SimpleMode YES \
    -VibeRes.LivePreviewEnabled NO \
    -VibeRes.LivePreviewHintDismissed YES \
    -VibeRes.ConfirmDisplayChanges NO \
    -VibeRes.AutoApplyOnDisplayChange NO

for scheme in light dark; do
    dir="$OUT/frames-$scheme"
    suffix=""; [ "$scheme" = dark ] && suffix="-dark"
    ffmpeg -v error -y -framerate $FPS -i "$dir/frame_%04d.png" \
        -vf "crop=trunc(iw/2)*2:trunc(ih/2)*2:0:0,format=yuv420p" \
        -c:v libx264 -preset veryslow -tune animation -crf 18 -movflags +faststart -an "$OUT/save$suffix.mp4"
    ffmpeg -v error -y -i "$dir/frame_0000.png" -vf "crop=trunc(iw/2)*2:trunc(ih/2)*2:0:0" "$OUT/poster$suffix.png"
    # The start, the press on + Save, the form, the name typed, the press on
    # Save, the new pill.
    ffmpeg -v error -y -framerate $FPS -i "$dir/frame_%04d.png" \
        -vf "select='eq(n\,0)+eq(n\,39)+eq(n\,58)+eq(n\,95)+eq(n\,120)+eq(n\,150)',scale=$WIDTH:-1:flags=lanczos,tile=6x1" \
        -frames:v 1 "$OUT/contact$suffix.png"
done

ls -l "$OUT"/save*.mp4 "$OUT"/poster*.png "$OUT"/contact*.png
