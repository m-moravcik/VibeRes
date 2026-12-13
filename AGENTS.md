# Agent instructions for VibeRes

VibeRes is a menu bar app. Agents often work on the owner's own Mac while he is
using it, so live validation follows these rules.

## Never

- Post synthetic mouse or keyboard events (CGEvent, cliclick, AppleScript
  System Events clicks), click the menu bar, or drive the real popover or the
  installed app in /Applications.
- Record or capture the screen (screencapture, ScreenCaptureKit on a display).
  It shows the owner's private windows. Capture only offscreen, from a view the
  harness owns, through NSHostingView.cacheDisplay as
  VibeRes/Preview/ScreenshotHarness.swift does.
- Change real display modes, the arrangement or the main display.
- Touch the owner's profiles in ~/Library/Application Support/VibeRes or the
  app's real preferences.
- Change system settings such as Reduce Motion or the appearance.

## Safe ways to exercise the product

- `make test` and focused Swift Testing suites.
- The viberes CLI built from the branch, with VIBERES_PROFILE_DIR set to a
  temporary directory. Read-only commands (list, modes, current, profile
  list/show) are safe. `set` and `profile apply` change real displays.
- The debug-only offscreen harnesses: `scripts/screenshots.sh <lang>` renders
  the README shots as PNG against a scratch profile directory and never applies
  anything; `scripts/motion-demo.sh` rigs every apply path to abort.
- `DisplayStore.showForDemo`, to stage a display state without touching a
  display.

If a scenario can only be checked by driving the real GUI, do not drive it.
Report it as not live-validated and say what the owner should check by hand.
