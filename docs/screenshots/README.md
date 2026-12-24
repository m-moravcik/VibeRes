# Screenshots

These are the app's still pictures. They are rendered from the app, not
captured by hand, and named with a version suffix so a refresh does not
silently replace a picture the root [README](../../README.md) still describes
in the old terms.

| File | Shows |
|---|---|
| `icon.png` | App icon at 512 px, as macOS draws it; the README header |
| `hero-{light,dark}.png` | The popover open under its menu bar icon; no longer embedded, the README hero is the animation below |
| `root-v4-{light,dark}.png` | Root popover: the Work profile pill and one external display card |
| `detail-v4-{light,dark}.png` | Per-display detail: CURRENT mode card, Scaled/Native toggle set to Native, size rows with refresh-rate chips |
| `save-v4-{light,dark}.png` | Inline "Save profile" form with a per-display checkbox and Match any external monitor |
| `settings-shortcuts-v2-{light,dark}.png` | Settings → Shortcuts: Revert with its Use ⌃⌥⌘R button and the Work profile's shortcut set to ⌃⌥W |

## Retaking them

```sh
scripts/screenshots.sh        # English, into build/screenshots/en
scripts/screenshots.sh sk     # Slovak, for the Pexelo portfolio
```

The script builds Debug and runs the harness in
`VibeRes/Preview/ScreenshotHarness.swift`, which renders the real views at 2x
and exits. It also writes `banner-{light,dark}.png`, the 1920x1080 portfolio
image, which is not used here, `onboarding-profile-{light,dark}.png`,
showing the welcome tour's profile step,
`onboarding-confirm-{light,dark}.png`, the tour's step 3 with the *Undo a
size I don't keep* box (unchecked here, because the script passes
`-VibeRes.ConfirmDisplayChanges NO`; a real fresh install starts with it
checked), and `edit-{light,dark}.png`, a
profile's Edit form with its shortcut field, and
`settings-shortcuts-refused-{light,dark}.png`, the Shortcuts tab rows with a
refused combination, to check that the field stays put, and
`revert-{light,dark}.png` and `revert-main-light.png`, the popover with the
footer's Revert row after a size change, and after a size and main display
change, its longest label, to check that the row stays on one line in every
language, and `countdown-{light,dark}.png`, the Keep row of a change waiting
to be confirmed with its bar drained to 7 of 12 seconds, and
`waiting-{light,dark}.png`, a dimmed pill for a profile whose monitor is not
connected beside two that can apply, with its "Waiting for" hint and the
panel a click on it opens, and `recorder-{light,dark}.png`, the shortcut
field's listening border at the Settings and Edit form sizes, to check that
it sits on the button's own rounded edge.

- The displays are the ones connected to the Mac that renders: in the v4 and v2
  set, one external monitor (GN246HL, 1920 × 1080 at 60 Hz) marked as main. Their
  names and modes are hardware, not personal data, but the pictures stop
  matching the README text when the displays change.
- The profiles are invented and live in a throwaway directory, so your own
  catalog never shows up.
- Keep the old suffix files when a refresh is made, and bump the suffix (`-v5`
  next) and update the `<img>` tags in the root README so the two cannot drift
  apart. The v3 and v1 files are kept until nothing links to them.

## The README loops

`docs/hero.gif` and `docs/hero-dark.gif` at the top of the root README show a
profile clicked in the popover. They come from
`VibeRes/Preview/ProfileDemo.swift`:

```sh
scripts/profile-demo.sh                          # into build/profile-demo/en
scripts/profile-demo.sh build/profile-demo/sk sk # Slovak
```

- The cards are this Mac's displays and the loop needs two, the built-in and
  an external, both awake. The README alt text names the external and the
  sizes the take switches between (LG UltraFine, 2560 × 1440 and
  2048 × 1152); a retake on another setup must update that text in the same
  commit.
- Besides the GIFs, the script writes an MP4 and a poster per appearance, and
  a contact sheet to review before publishing. The clips on viberes.app are
  made another way, see [website/README.md](../../website/README.md).

`docs/hero-resolution.gif` and `docs/hero-resolution-dark.gif`, under
"Switching resolution", show a size picked in the display detail. They come
from `VibeRes/Preview/MotionDemo.swift`:

```sh
scripts/motion-demo.sh        # into build/motion; copy hero*.gif to docs/hero-resolution*.gif
```

- The sizes are the built-in display's, so the lid must be open and the screen
  awake. The README alt text names the two sizes the take switches between
  (1800 × 1169 and 1512 × 982); a retake on a Mac with other sizes must update
  that text in the same commit.
- Each take is about 4 MB per appearance and adds that much to the history
  again, so retake only when the popover or the icon animation changed.
