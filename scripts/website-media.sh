#!/bin/bash
# Encode the website's demo clips, posters and stills from the harnesses'
# frames, at the sizes the page needs on Retina screens. Nothing is enlarged:
# every output is the frames' own size or smaller.
#
#   scripts/website-media.sh IN [OUT]    # OUT defaults to build/website-media
#
# Never written straight into website/assets/media: published names are cached,
# so a reviewed set goes in under new names (website/README.md).
#
# IN holds the takes, rendered on the example displays (see
# scripts/demo-takes.sh):
#   IN/motion/frames-{light,dark}      MotionDemo at 4x, 2240 px wide
#   IN/profile/frames-{light,dark}     ProfileDemo at 3x, 1800 px wide, with the seam frame
#   IN/profile/popover-{light,dark}    the same take, the popover alone, 900 px
#   IN/save/frames-{light,dark}        SaveProfileDemo at 3x, 900 px
#
# Writes, light and dark (-dark):
#   hero-v3.mp4             the profile loop on its stage, 1440 px (618 CSS px at most)
#   hero-resolution-v3.mp4  the resolution switch, 1680 px (760 CSS px at most)
#   tab-displays-v3.mp4     the profile loop, popover alone, 900 px
#   tab-sizes-v3.mp4        the resolution switch, popover crop, 900 px
#   tab-save-v3.mp4         saving a profile, 900 px
#   *-poster.webp           the first frame of each, at its size
#   switch-{before,after}-v3.webp   stills of the switch for Reduce Motion, 1290 px
# The tab clips are 900 px for the 300 CSS px the menu tour gives them at
# most on 3x phones (362 at 2x).
set -euo pipefail
cd "$(dirname "$0")/.."

IN="$1"
OUT="${2:-build/website-media}"
mkdir -p "$OUT"
FPS=30
X264=(-c:v libx264 -preset veryslow -tune animation -movflags +faststart -an -pix_fmt yuv420p)

clip() { # name suffix frames-pattern count crf filter
    local name=$1 suffix=$2 frames=$3 count=$4 crf=$5 filter=$6
    ffmpeg -v error -y -framerate $FPS -i "$frames" -frames:v "$count" \
        -vf "$filter,crop=trunc(iw/2)*2:trunc(ih/2)*2:0:0" "${X264[@]}" -crf "$crf" "$OUT/$name$suffix.mp4"
    ffmpeg -v error -y -i "$OUT/$name$suffix.mp4" -frames:v 1 -f image2 -c:v png "$TMP/poster.png"
    cwebp -quiet -q 78 -m 6 "$TMP/poster.png" -o "$OUT/$name$suffix-poster.webp"
}

still() { # name suffix frame-png
    ffmpeg -v error -y -i "$3" -vf "scale=1290:-2:flags=lanczos" -f image2 -c:v png "$TMP/still.png"
    cwebp -quiet -q 88 -m 6 "$TMP/still.png" -o "$OUT/$1$2.webp"
}

TMP="$(mktemp -d)"
trap '/usr/bin/trash "$TMP"' EXIT

for scheme in light dark; do
    suffix=""; [ "$scheme" = dark ] && suffix="-dark"
    motion="$IN/motion/frames-$scheme/frame_%04d.png"
    motionCount=$(ls "$IN/motion/frames-$scheme" | grep -c '^frame_')
    # ProfileDemo writes one frame past the loop (equal to the first); leave it out.
    profileCount=$(( $(ls "$IN/profile/frames-$scheme" | grep -c '^frame_') - 1 ))
    saveCount=$(ls "$IN/save/frames-$scheme" | grep -c '^frame_')

    clip hero-v3 "$suffix" "$IN/profile/frames-$scheme/frame_%04d.png" "$profileCount" 20 "scale=1440:-2:flags=lanczos"
    clip hero-resolution-v3 "$suffix" "$motion" "$motionCount" 20 "scale=1680:-2:flags=lanczos"
    clip tab-displays-v3 "$suffix" "$IN/profile/popover-$scheme/frame_%04d.png" "$profileCount" 18 "null"
    # The popover at the larger text size: 300 points from x 250, y 30 on
    # the 560-point stage, 2 points in from its rounded corners, down to the
    # stage's bottom. At 4x.
    clip tab-sizes-v3 "$suffix" "$motion" "$motionCount" 18 "crop=1184:1392:1008:128,scale=900:-2:flags=lanczos"
    clip tab-save-v3 "$suffix" "$IN/save/frames-$scheme/frame_%04d.png" "$saveCount" 18 "null"

    # Before at 7.2 s (back at 1512 x 982), after at 3.2 s (1800 x 1169).
    still switch-before-v3 "$suffix" "$(printf "%s/motion/frames-%s/frame_%04d.png" "$IN" "$scheme" 216)"
    still switch-after-v3 "$suffix" "$(printf "%s/motion/frames-%s/frame_%04d.png" "$IN" "$scheme" 96)"
done

ls -l "$OUT"/*-v3*
