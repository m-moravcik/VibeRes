<p align="center"><img src="docs/screenshots/icon.png" width="160" height="160" alt="VibeRes app icon"></p>

# VibeRes

**Website:** [viberes.app](https://viberes.app/)

A modern menubar resolution switcher for macOS. Native SwiftUI, live hover preview, multi-display profiles, Shortcuts.app integration, and a sibling CLI. Spiritual successor to the abandoned [EasyRes](http://easyres.softwar.io/).

Available in six languages: English, Slovak, Czech, German, Spanish and French.

> Requires **macOS 26 Tahoe** or later. Universal binary — developed and tested on Apple silicon, and the Intel slice ships for the Macs Tahoe still supports. See [Older macOS](#older-macos) for backporting notes.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/hero-dark.gif">
    <img src="docs/hero.gif" alt="A demo desktop with the VibeRes popover open under the menu bar and the Desk profile active. The pointer clicks the Presentation pill and the screens go dark for a moment. A note drops in under the pills, the LG UltraFine card rolls from 2560 × 1440 to 2048 × 1152 and glows, the MAIN badge moves to the LG UltraFine, and the Presentation checkmark bounces while the menu bar icon, enlarged in a loupe at the top left, plays its switch animation. Then the pointer clicks Desk and everything goes back.">
  </picture>
</p>

[![CI](https://github.com/m-moravcik/VibeRes/actions/workflows/ci.yml/badge.svg)](https://github.com/m-moravcik/VibeRes/actions/workflows/ci.yml)
![Tests](https://img.shields.io/badge/tests-passing-brightgreen)
![License](https://img.shields.io/badge/license-MIT-blue)
[![Buy me a coffee](https://img.shields.io/badge/buy%20me%20a%20coffee-pexelo-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/pexelo)

---

## Install

### Homebrew (recommended)

```bash
brew install --cask m-moravcik/viberes/viberes-app   # GUI menu-bar app
brew install        m-moravcik/viberes/viberes       # CLI companion
```

Upgrade later: `brew upgrade --cask m-moravcik/viberes/viberes-app` and `brew upgrade m-moravcik/viberes/viberes`. A file downloaded from the internet carries macOS's quarantine flag. Releases are Developer ID signed and notarized by Apple, but the cask does not remove that flag, so macOS may still ask you to confirm the first time you open VibeRes. Both formula and cask live in [m-moravcik/homebrew-viberes](https://github.com/m-moravcik/homebrew-viberes).

### Manual

If you don't use Homebrew, download `VibeRes-*.zip` from [Releases](https://github.com/m-moravcik/VibeRes/releases) and unzip it into `/Applications`. Releases are Developer ID signed, notarized and stapled, so macOS can check them on first open; that first open may still ask you to confirm it, with no right-click → **Open** step.

### Build from source

```bash
make install-cli   # → /usr/local/bin/viberes
```

Or use Xcode (`make app`) — see [Build](#build) below.

---

## Switching resolution

Click the menu-bar icon, a small display with a window in its corner. The popover shows every connected display with its current mode. When a switch goes through, from the popover, a profile or Revert, the window in the icon springs out to fill the screen and settles back, so you can tell it worked without opening anything. Reduce Motion turns the animation off.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/root-v4-dark.png">
    <img src="docs/screenshots/root-v4-light.png" width="300" alt="Root popover: the Work profile pill, active, beside the Save pill; below it one external display, GN246HL at 1920 × 1080 and 60 Hz, marked MAIN">
  </picture>
</p>

Click a display card to drill in. Each row is one logical size; refresh rates appear as a segmented control on the right, unless Simple mode is on (Settings → Display → Simple mode). Click anywhere on the row to apply it at the rate the variable-refresh rule below picks, or click a specific rate. With Simple mode on the chips are hidden, so a row click is the only choice. The current size is highlighted in accent colour with a **CURRENT** pill at the top.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/detail-v4-dark.png">
    <img src="docs/screenshots/detail-v4-light.png" width="300" alt="Per-display detail for GN246HL: the CURRENT 1920 × 1080 at 60 Hz card, the Scaled and Native toggle set to Native, and size rows with refresh-rate chips for 24, 50 and 60 Hz">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/hero-resolution-dark.gif">
    <img src="docs/hero-resolution.gif" alt="A demo desktop with VibeRes open on the built-in display's sizes. The pointer moves up the list with the hover preview of each size, clicks 1800 × 1169, the screen goes dark for a moment and comes back with more room, while the menu bar icon plays its switch animation, shown enlarged in a loupe at the top left. Then it switches back to 1512 × 982.">
  </picture>
</p>

**Scaled vs Native.** The toggle at the top switches between two families of modes:

- **Scaled** is the default for built-in Retina displays. macOS renders at high DPI and downsamples to the panel's physical pixel grid, so text stays sharp at any "Looks like" size. This is what System Settings → Displays calls "Looks like 1800 × 1169" — the number is the *visual* size, not the framebuffer.
- **Native** is 1:1 pixel mapping — one logical point per physical pixel. Useful for non-Retina externals where scaling adds nothing but wastes GPU time.

VibeRes deduplicates NTSC drop-frame variants (59.94, 47.95) against their integer counterparts (60, 48) automatically.

Variable refresh rate (Adaptive Sync, FreeSync, ProMotion) is supported: a monitor that offers both a variable and a fixed mode at the same rate gets a separate **VRR** chip, and a row click keeps a display that runs Variable on Variable: the highest Variable rate wins, even when a fixed rate is higher. Otherwise the highest rate wins, and a tie between a fixed and a variable rate goes to the fixed one.

**A way back from a black screen.** With **Confirm resolution changes** on, a size or rate you click applies for this session only, and a *Keep this resolution?* row counts down 12 seconds. Click **Keep** to make it stick; do nothing and it goes back on its own, which is what saves you when the new mode leaves the screen unreadable. It is on for a new install; turn it off in the last step of the welcome tour or in Settings → Display. Skipping the tour keeps it on. An existing install keeps its setting. Profiles, shortcuts and auto-apply never ask.

### Simple mode

Simple mode is on for new installs. One click on a size applies it at the rate the variable-refresh rule above picks, so the refresh-rate chips stay out of the way. Turn it off in Settings → Display → Simple mode to pick a rate for each size yourself.

### Preview on hover

Hover any row other than the current one and a small sketch appears in the top-right corner of the list: the thin outline is the mode you're on, the filled rectangle inside it is the mode you're about to pick, both drawn at the same scale — so shrinking and growing read the same way. It sits in a fixed corner instead of following the cursor, which is deliberate: a popover anchored to the hovered row kept eating the first click and lagging behind fast pointer movement.

The row's tooltip carries what a rectangle can't say — mode family, true pixel count, and the change in screen space: *"Scaled (HiDPI) · 3456 × 2234 pixels · +12% screen space"*.

**Live preview** *(off by default)* fills that inner rectangle with a real screenshot of the display, cropped to the proposed aspect ratio, so you see *which part of your desktop survives the switch* rather than just how big the box gets. Enable it in **Settings → Preview → Live preview on hover**; macOS asks for Screen Recording the first time, and the app tells the system why.

It is deliberately frugal with that permission: one still per display view you open — never a continuous capture stream — cached while the popover is open and dropped when it closes. The screenshot is rendered on your Mac and never leaves it. If the permission is denied or a capture fails, the preview quietly falls back to the plain outline version; see [Troubleshooting](#live-preview-keeps-re-prompting-for-screen-recording) if the prompt keeps coming back.

---

## Profiles

A profile is a named multi-display preset. Save once, switch with one click.

In step 2 of the welcome tour, keep the suggested name or enter your own, then click **Save profile**. Return in the name field also saves and keeps you on that step. This captures every connected display at its current settings, bound to that specific monitor, and leaves the main display unchanged. **Next** moves on without saving. To try it later, use **Settings → General → Replay welcome tour**.

The tour confirms the saved name inline. A duplicate name or failed write shows an inline error so you can retry; monitors that report the same identity produce a warning because their settings cannot be restored independently.

For more control, the popover's full save form is a per-display checklist:

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/save-v4-dark.png">
    <img src="docs/screenshots/save-v4-light.png" width="300" alt="Inline Save profile form: a name field, a checkbox for GN246HL with Match any external monitor unchecked, the Main display picker set to Don't change, and Cancel and Save">
  </picture>
</p>

For each external display you choose:

- **Specific monitor** *(default)* — locked to that exact monitor by EDID. Survives reboots and USB-C reconnects on the same physical hardware.
- **Match any external monitor** — the entry binds by role, not identity. Use it for a "Presentation" profile that should work with whatever projector or hotel TV you plug into. The saved refresh rate is only a ceiling here: if the display already runs slower (say a TV that only manages 30 Hz through an adapter), it stays at its own rate.

Built-in is always specific. Excluded displays are left untouched, so a "Code" profile can touch only the laptop and ignore externals.

Pill icons telegraph the type at a glance. `[🖥 Work]` is locked to specific monitors, `[🖥 Presentation ✱]` carries the small `✱` badge that means *"this profile travels"*, `[💻 Code]` uses the laptop icon when the profile only touches the built-in. The profile that matches what the displays are currently doing is highlighted with a checkmark and an accent border — that one is *on*, the others are one click away. A pill none of whose displays is connected is dimmed, and its tooltip says which monitor it is waiting for; clicking it still opens the panel that explains why there is nothing to apply.

When you click a pill, a note under the pills shows the outcome. A green check means it applied as saved, and the note clears itself after a few seconds. An orange triangle means the closest available mode was used as a fallback (e.g. *"LG UltraFine: wanted 2 560 × 1 440 · 75 Hz, used 2 560 × 1 440 · 60 Hz (closest available)"*); a red one means a display had no usable mode or the switch failed. Those stay until you dismiss them or close the popover. A display the profile names that isn't connected is mentioned on a quieter second line; only when none of them is connected does it become the note itself, in orange.

### Editing a profile

Right-click any pill to apply, update, rename, or delete. Delete asks first: there is no undo for a profile, and Revert undoes display changes, not profile ones. **Update with current setup** rewrites the profile's saved resolutions from whatever the displays are currently doing — useful when you've fine-tuned the setup and want to overwrite the snapshot without losing the profile's identity. **Make flexible / Make specific** flips external entries between EDID-locked and "any external" without recreating the profile. When saving or editing, you can optionally choose which display becomes main (hosts the menu bar) when the profile applies; the default "Don't change" keeps today's behaviour. For a one-off change without a profile, drill into a display and hit **Make main display** — the menu bar moves there, relative positions stay put, and Revert takes it back.

### Keyboard shortcuts

Give a profile a global shortcut and it applies from any app, without opening VibeRes. Set one in the profile's Edit form (right-click the pill, **Edit…**) or in **Settings → Shortcuts**, which lists every profile and **Revert last change**. Nothing is set until you record one; for Revert, Settings offers ⌃⌥⌘R with one click. Once the Revert shortcut is set and active, the popover shows it next to Revert.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-shortcuts-v2-dark.png">
    <img src="docs/screenshots/settings-shortcuts-v2-light.png" width="470" alt="Settings, Shortcuts tab: Revert last change with a Use ⌃⌥⌘R button and a Record Shortcut field, and the Work profile row with its shortcut set to ⌃⌥W">
  </picture>
</p>

Click the field and press the keys: Esc cancels, Delete removes the shortcut. Click elsewhere or leave the window to stop recording. In the profile's Edit form, click **Save** to keep the shortcut; Settings saves it immediately. Use two modifier keys, one of them ⌃, ⌥ or ⌘ (F1–F20 work on their own).

A combination macOS already uses, another VibeRes shortcut has, or another app holds exclusively is refused with the reason when its key reaches the recorder. Carbon can consume another app's combination first, running that app's action while recording; after you release the modifiers, VibeRes shows a hint instead, without requesting Accessibility permission. Conflicts with other apps' non-exclusive registrations cannot be detected. If a saved shortcut cannot be registered, VibeRes shows *Not active* and why, and the popover shows a dismissable note; one that another app held goes live once that app quits. In Settings, prompts and warnings wrap below the row title while the shortcut field stays on the right; in the Edit form, they appear below the field. See [the shortcut contract](PRD.md#411-global-shortcuts) for the technical limits.

A profile shortcut applies what the profile can apply right now, with no confirmation, and Revert (or its shortcut) takes it back. When the press missed something, such as a display that isn't connected or nothing left to revert, you hear the alert sound. With VoiceOver on, VoiceOver also says what happened, such as the profile's name and result or *Nothing to revert*. No permission is needed.

---

## Command-line companion

VibeRes ships with `viberes`, a sibling executable that links the same Core code as the GUI. Same profile store, same `CGDisplay` APIs, same scoring. See [Install](#install) above for `brew` and `make` paths.

Reference:

```text
viberes list                              List displays + current mode
viberes modes <display>                   Show available modes
viberes current [<display>]               Print current mode (one or all)
viberes set <display> <WxH[@Hz][-hidpi|-native]>
                                          Switch to closest matching mode
                                          (@160vrr or @vrr: the variable refresh mode)

viberes profile list
viberes profile show <name>
viberes profile save <name> [--any-external] [--only <display>...]
viberes profile apply <name>              Per-display outcome (exit 2 on fallback)
viberes profile update <name>             Refresh from current state
viberes profile flex <name>               Toggle specific ↔ flexible externals
viberes profile rename <old> <new>
viberes profile delete <name>
```

`<display>` is a case-insensitive substring of the display name *or* its numeric ID (`1`, `3`, etc.). `<name>` is a profile name (case-insensitive) *or* the id `viberes profile list` prints. Profile names are unique, so a name always identifies one profile — a catalog saved by an older version could hold duplicates, and those are reported rather than guessed between. Examples:

```bash
viberes set "Built-in" 1800x1169@120
viberes set LG 2560x1440-native
viberes set LG 2560x1440@160vrr            # Adaptive Sync instead of fixed 160 Hz
viberes profile save Presentation --any-external
viberes profile save Code --only Built-in
viberes profile apply Presentation
# # applied profile "Presentation"
#   ✓ Built-in Retina Display → 1280x800 @60Hz
#   ~ LG UltraFine: wanted 1920x1080 @60Hz, used 1920x1080 @60Hz (closest available)
```

`list`, `current`, `set` and `profile show` print `VRR` after the rate of a variable refresh mode, and `modes` lists it as `160vrr`, the spelling `set` accepts.

Set `VIBERES_PROFILE_DIR` to read and write profiles somewhere other than
`~/Library/Application Support/VibeRes` — useful for scripting against a
throwaway set, and how the CLI's own tests avoid touching yours.

Exit code is `0` for full success, `1` for an error (including a profile write failure or a profile catalog that cannot be read), and `2` if anything fell back or was skipped. Easy to drop into shell pipelines or git hooks.

A few commands behave as follows:

- `viberes current <display>` with no connected display matching the name prints an error on stderr and exits `1`. Without a name it lists every display.
- `viberes set` exits `2` with a warning when it used a different mode than the one you typed.
- `viberes profile save` refuses a 201st profile, with a message that names the 200 limit.

---

## Shortcuts.app

Three AppIntents auto-register with Shortcuts, Spotlight, and Siri:

- **Apply Profile**: pick one of your saved profiles from the list. It applies exactly like the profile's pill and its global shortcut, with no confirmation. The result says what happened, as the note under the pills does, for example `Desk: Already at the saved settings.`. A profile whose displays are all missing, or whose switches all fail, fails the action so a Shortcut can branch on it.
- **Set Display Resolution**: pick a display + width + height (+ optional refresh, HiDPI and variable refresh preference). Closest-match scoring.
- **Get Current Resolution**: for conditional workflows ("if my MacBook is at 1800×1169, switch to 1280×800").

Apply Profile and Set Display Resolution record **Revert** like a click in the popover, so Revert in the popover, or its global shortcut, takes back what a Shortcut changed. The `viberes` CLI is a separate process and does not record Revert yet.

Set Display Resolution and Get Current Resolution return the resolution as text like `2560 × 1440 @ 160 Hz`. When a display that offers both a variable and a fixed mode at that rate runs the variable one, the text reads `2560 × 1440 @ 160 Hz VRR`, so a Shortcut comparing the text can tell Variable from fixed. A variable mode without a fixed twin, such as ProMotion's 120 Hz, keeps the plain `@ 120 Hz`.

For a profile or Revert, VibeRes has [its own shortcuts](#keyboard-shortcuts). For anything else, you can assign a global hotkey to any Shortcut from Shortcuts.app's settings, and pressing it from anywhere in the system flips the relevant displays. Stream Deck, BetterTouchTool, and Loupedeck inherit it for free since they all trigger Shortcuts.

---

## Build

```bash
brew install xcodegen
make app          # GUI
make cli          # viberes binary
make test         # the Swift Testing suite
```

`project.yml` is the source of truth. `*.xcodeproj` is regenerated and not committed.

Which changes fit the project and which it resists is in [`VISION.md`](VISION.md). What the app is meant to do, and why it is built this way, is in [`PRD.md`](PRD.md). Product decisions and deferred ideas are in [`BACKLOG.md`](BACKLOG.md).

### Releasing

Releases are team work after a separate approval. The checks in [`.github/RELEASING.md`](.github/RELEASING.md#before-the-tag) run first on `main`; then one tag push starts the [Release workflow](.github/workflows/release.yml), which builds, signs, notarizes, staples and publishes to GitHub Releases, and then syncs the Homebrew formula and cask. Pushing a tag publishes, so do not push one to test. The checks after the release are in [`.github/RELEASING.md`](.github/RELEASING.md#after-the-release).

---

## Troubleshooting

### Live preview keeps re-prompting for Screen Recording

The prompt comes from the first time you hover a resolution row with [Live preview](#preview-on-hover) on — that is the point the app needs the permission, and it captures one still per display view. Seeing it once per session is expected the first time; seeing it every single time is not.

Released builds have been Developer ID signed, notarized and stapled since 0.8.2, so the grant survives `brew upgrade --cask`. Builds you make yourself (`make app`) are ad-hoc signed, and macOS keys Screen Recording grants by code-signature hash rather than bundle ID — replacing such a bundle leaves a stale grant behind, and `CGPreflightScreenCaptureAccess` keeps reporting no access even though VibeRes looks enabled in System Settings → Privacy & Security → Screen Recording.

Two ways out, cheapest first:

1. Toggle **Live preview on hover** off and back on. That clears the cached denial and lets the next preview ask again — no relaunch needed since 0.8.6.
2. If the grant itself is stale, reset it and grant it once more:

   ```bash
   tccutil reset ScreenCapture sk.moravcik.VibeRes
   ```

   Then relaunch VibeRes, click the menu-bar icon, drill into a display, and allow Screen Recording when asked.

VibeRes also stops nagging on its own: after two failed grant attempts it stops calling `ScreenCaptureKit` for the rest of the session and draws the geometric preview instead.

## Older macOS

The current code targets macOS 26 because it leans on every modern API at once. Lowering the deployment target is mostly a one-line change in `project.yml` for **macOS 15 Sequoia** — everything compiles. **macOS 14 Sonoma** should also work as-is. **macOS 13 Ventura** needs a small refactor (~30 lines): `@Observable` is macOS 14+, so `DisplayStore` and `ProfileStore` would have to fall back to `ObservableObject` + `@Published`. **macOS 12 Monterey** and older would be a rewrite — `MenuBarExtra(.window)`, `NavigationStack`, `SMAppService.mainApp`, and AppIntents all arrived in 13.

---

## Privacy

VibeRes sends no telemetry: no analytics, no crash reporter, no account. The one network request it makes by itself is the update check, which downloads the signed appcast from this repository on GitHub and sends no system profile; turn it off in Settings, Updates (Homebrew installs leave updates to `brew`).

Diagnostics stay on your Mac until you decide otherwise. Everything is logged locally through `os.Logger` (subsystem `sk.moravcik.VibeRes`, readable in Console.app). **Settings, Debug** can additionally write a log file to `~/Library/Logs/VibeRes/` (off by default, capped at about 1 MB), and **Copy diagnostics** puts a redacted summary on the clipboard to paste into a [bug report](https://github.com/m-moravcik/VibeRes/issues/new?template=bug_report.yml): app and macOS version, Mac model, a few settings, your displays by type, manufacturer code and mode, and the latest log lines. It never contains display names, serial numbers or file paths; display names are not written to the log file either. **Report a problem** opens that bug report in your browser with the same summary already filled in. The summary travels to GitHub in the link, so it also sits in your browser history, but nothing is posted until you submit the issue. When the link would get too long, the oldest log lines are left out first (the report says how many); if even the summary alone does not fit, the form opens empty and the full summary goes on the clipboard.

## Support

VibeRes is free and open source. If it saves you time, you can [buy me a coffee](https://buymeacoffee.com/pexelo). It helps cover the Apple Developer account that keeps releases signed and notarized.

## License

MIT — see [LICENSE](./LICENSE). Inspired by EasyRes by Chris Miles.

Built by [Michal Moravčík](https://github.com/m-moravcik). [More projects](https://www.pexelo.com/portfolio).
