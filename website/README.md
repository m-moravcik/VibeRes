# Website

The product page for https://viberes.app/. Plain HTML, CSS and a little
JavaScript: no build step, no framework, no trackers, no external fonts. Every
path is relative, so the folder works from any static host root.

The page is dressed as a Mac: its header is a menu bar with an appearance
menu, the demos play on an iMac and a MacBook Pro, and the author's other
apps sit in a Dock. The icon on the right of the menu bar is the app's own menu
bar icon; `site.js` ports its switch animation from `VibeRes/UI/MenuBarIcon.swift`, so change both together.

Preview it locally (the devices stay empty without the bezels, see below):

```sh
python3 -m http.server 8731 --directory website   # http://127.0.0.1:8731/
```

Run `make website-test` to check byte-range handling against a website video.

## Hosting

Cloudflare Pages, project `viberes`, Direct Upload. `scripts/stage-website.sh`
assembles the folder to upload (this one without the README, after checking
that nothing the pages name is missing, the Apple bezels below included):

```sh
scripts/stage-website.sh build/site
npx wrangler pages deploy build/site --project-name=viberes --branch=main
```

After a deploy that adds, removes or renames a page,
[resubmit the sitemap](../docs/search-engines.md#resubmit-the-sitemap) to the
search engines.

`_worker.js` runs in front of the files there: it redirects
`www.viberes.app` to `https://viberes.app/` (301, path and query kept), cuts
byte ranges for the videos (Pages itself answers a range with the whole file,
which Safari may refuse to play), and marks `*.pages.dev` as `noindex`.
`404.html` answers unknown paths. The `.txt` file with a 32-character name is
the site's IndexNow key: it holds its own name, is public by design, and lets
a deploy tell Bing and others that a page changed. To try all of it locally:

```sh
npx wrangler pages dev website   # http://127.0.0.1:8788/
```

## Where the media comes from

The app demos and pictures in `assets/` come from the repository or its
rendering scripts. The presentation film is a separate illustrative production.

| File | Source |
|---|---|
| `media/viberes-presentation-v3.mp4` and `media/viberes-presentation-v3-poster.webp` | The VibeRes presentation film and its poster, with illustrative scenes and app demonstrations. It plays only when requested, with sound and native controls. |
| `media/*-v2*.mp4` and `media/*-v3*.mp4` (hero and the Displays tab, from VibeRes 0.14.0), their posters and `media/switch-{before,after}-v2*.webp` | `scripts/demo-takes.sh`, then `scripts/website-media.sh build/demo-takes`: the app's own harnesses (`VibeRes/Preview/`) on two example displays, set up like a 14-inch MacBook Pro's built-in screen and a 27-inch 4K monitor. The resolution switch is MotionDemo at 4x; the profile loop (hero and the Displays tab) and Save profile are live takes of the real popover at 3x. The stills are frames of the switch at 7.2 s and 3.2 s, shown instead of the clip with Reduce Motion |
| `shots/menu-v2-*.webp` | the menu in the page's menu bar: `root-light.png` and `root-dark.png` from the same `scripts/demo-takes.sh` (ScreenshotHarness at 4x) as lossless WebP, 1200 px for 300 points, enough for the 318 px it gets on a 3x phone |
| `icons/*` | `docs/screenshots/icon.png`, resized; a new file name when it changes; `icon-512-v2.webp` for the About icon (96 px, 288 px on a 3x phone) |
| `og-viberes-v2.png` | the share image, rendered from `docs/og-image.html` (app icon, name, headline and `docs/screenshots/root-v3-light.png`); a new file name when it changes, so link previews fetch it again |
| `apps/*-256.webp` | the icons of Eject Guard and ClipShot, from their repos (512 px), at 256 px for the 64 px Dock on a 3x phone |
| `devices/*.webp` | Apple product bezels (iMac M4 24-inch Purple, MacBook Pro M5 14-inch Silver and Space Black) from https://developer.apple.com/design/resources/#product-bezels, resized only. Not in the repository (below) |

The page says the displays are examples (the note under the menu tour and
the menu in the menu bar).

### Recording the clips: one consistent set

The recorded app demos have to look like the same app on the same desk. The
presentation film is a separate illustrative production, not one of these
recorded demos. Before shipping new recordings, compare each new demo with
every published app demo (hero, hero resolution switch, the Displays, Sizes
and Save profile tabs and any other), by contact frames, on:

- app version: all recorded from the same released VibeRes version;
- popover: the same rows (for example the Revert row and the profile status
  note);
- display names and their resolutions;
- profiles (Desk, Presentation, Code);
- wallpaper and frame style;
- clip dimensions for each role.

Differences that are part of a clip's content are fine: the resolution switch
it shows, the profile it applies, the dimensions of its role. Any other
mismatch (an older popover, another version, other display names or style):
record that clip again from the current release and compare again.
`scripts/demo-takes.sh` records them all in one run, so the simplest way to
keep the set consistent is to record and publish them together.

A recording run adds two example displays to the desktop of the Mac it runs
on, so get the Mac owner's go-ahead first and quit VibeRes (the script stops
if it is running). `scripts/website-media.sh` writes into
`build/website-media`, every clip and still as `-v3`. Copy the reviewed set
into `assets/media/` under names not published yet and update `index.html`.

Every image and clip has at least 2x its largest CSS size, and 3x where
phones show it: the tab clips are 900 px for the 300 CSS px the menu tour
gives them on phones (`styles.css` keeps it at that), the hero clips 1440
and 1680 px for 618 and 760 CSS px. Nothing is enlarged.
Give a changed file a new name: Cloudflare keeps static files in its cache for
up to four hours, and browsers too. `styles.css` and `site.js` keep theirs;
their links in every HTML page carry `?v=` and the first 8 characters of
`cat website/styles.css website/site.js | shasum`, so change that with them.

`robots.txt`, `sitemap.xml` and `llms.txt` assume the site is served at
https://viberes.app/; the JSON-LD block in `index.html` carries only facts the
README states (no version number, no ratings).

## Apple product bezels

`assets/devices/` holds Apple's own product bezels, used under the Apple Design
Resources License (LYL142, shipped inside each bezel DMG) and Apple's
[marketing guidelines](https://developer.apple.com/app-store/marketing/guidelines/):
show them as is and straight on (no shadows, reflections, tilt, crop or
animation of the device), keep them at least 200 px tall, show the app as it
runs, keep the trademark line in the footer, and imply no association with
Apple. The licence does not let the bezels be passed on as files of their own, so
`assets/devices/` is ignored by git. To make them, download the iMac and
MacBook Pro bezels from the URL above, accept the licence, and for each of
`imac-m4-purple`, `macbook-pro-m5-14-silver` and
`macbook-pro-m5-14-space-black` export Apple's PNG at 1000 and 2000 px wide:

```sh
for width in 1000 2000; do
  sips --resampleWidth "$width" "APPLE.png" --out "build/bezel-$width.png"
  cwebp -q 88 -alpha_q 100 -exact "build/bezel-$width.png" \
    -o "website/assets/devices/NAME-$width.webp"
done
```

The screen insets in `styles.css` are the
transparent screen area measured in the original PNGs. Each device sits on a
tinted panel (`.device-stage`), part of the page and not of the image: every
iMac colour has the same near-white front, which would otherwise melt into the
light page, and the guidelines rule out a shadow on the device itself.
