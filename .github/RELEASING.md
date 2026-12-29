# Release process

VibeRes releases are published by the [`release.yml`](workflows/release.yml)
workflow, which one tag push (`vX.Y.Z`) starts. Releases are team work and need
a separate approval; nothing in this guide runs one by itself. The
[manual fallback](#manual-fallback-only-when-the-workflow-cannot-run) is only
for when that workflow cannot run, and it must not run alongside it.

Releases are **signed with a Developer ID certificate and notarized by Apple**.
Without that, macOS quarantines the downloaded ZIP and users get "VibeRes is
damaged and can't be opened" — the Gatekeeper error that actually means
"unsigned". See [Signing and notarization](#signing-and-notarization-team-setup-after-release-approval)
below for the one-time setup.

## Prerequisites (team setup, after release approval)

To enable cross-repo sync of the Homebrew formula + cask, the workflow needs
a Personal Access Token with write access to
[`m-moravcik/homebrew-viberes`](https://github.com/m-moravcik/homebrew-viberes).

1. Create a [fine-grained PAT](https://github.com/settings/tokens?type=beta).
   - **Repository access**: only `m-moravcik/homebrew-viberes`.
   - **Permissions**: `Contents: Read and write`.
   - **Expiration**: anything reasonable. The action runs ~once per release;
     a 1-year token is fine.
2. Save the PAT as a repo secret on `m-moravcik/VibeRes`:
   - Settings → Secrets and variables → Actions → **New repository secret**.
   - Name: `TAP_PUSH_TOKEN`.
   - Value: the PAT.

If the secret is missing, the release itself still publishes — only the tap
sync step is skipped (with `continue-on-error: true`). You'd then run the
sync manually.

## Signing and notarization (team setup, after release approval)

Team work after a separate release approval. A person who uses VibeRes does none of these steps.

Two independent things, both required:

- **Code signing** with a *Developer ID Application* certificate proves the
  bundle came from this team and hasn't been modified since.
- **Notarization** uploads the signed bundle to Apple, which scans it and
  issues a *ticket*. `stapler` embeds that ticket into the bundle so Gatekeeper
  can verify it without network access.

Signing alone is not enough on macOS 10.15+: an app that is signed but not
notarized still gets blocked on first launch.

### 1. Developer ID Application certificate

Requires the **Account Holder** or **Admin** role on the Apple Developer team.

1. Xcode → Settings → Accounts → select the account → **Manage Certificates**.
2. `+` → **Developer ID Application**.
3. Verify it landed in the keychain:
   ```bash
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```
   The Team ID is the 10-character string in parentheses at the end of the
   certificate name. `scripts/release-signed.sh` reads it from there, so it is
   not configured anywhere.

You do **not** need *Developer ID Installer* (that signs `.pkg` files) or a
provisioning profile (VibeRes claims no restricted entitlements).

Apple allows a limited number of Developer ID certificates per account, and
the private key exists only on the Mac that created it. **Back up the `.p12`
export from step 3 somewhere safe** — losing it means revoking and reissuing.

### 2. App Store Connect API key for notarytool

An API key is preferable to an Apple ID + app-specific password: it is scoped,
revocable, and does not carry your account credentials into CI.

1. [App Store Connect](https://appstoreconnect.apple.com) → Users and Access →
   Integrations → **App Store Connect API** → Team Keys → `+`.
2. Role: **Developer** is sufficient for notarization.
3. Download the `AuthKey_XXXXXXXX.p8`. **It can only be downloaded once.**
4. Note the **Key ID** (in the row) and the **Issuer ID** (above the table).

Store it locally as a notarytool keychain profile so you never have to pass the
file around:

```bash
xcrun notarytool store-credentials viberes-notary \
  --key ~/path/to/AuthKey_XXXXXXXX.p8 \
  --key-id XXXXXXXX \
  --issuer 12345678-90ab-cdef-1234-567890abcdef
```

### 3. Verify locally before touching CI

Signing-only dry run — no Apple round-trip, fails fast if the certificate is
wrong:

```bash
make signed-app-dry
```

Then the real thing (build → sign → notarize → staple → ZIP into `artifacts/`):

```bash
make signed-app
```

The script fails loudly if the hardened runtime flag, the secure timestamp, or
the Team ID is missing from the resulting signature, and it dumps the Apple
notarization log automatically when a submission is rejected.

Sanity-check the artifact the way a user's Mac would:

```bash
xcrun stapler validate build/Build/Products/Release/VibeRes.app
spctl --assess --type exec --verbose=4 build/Build/Products/Release/VibeRes.app
```

### 4. GitHub Actions secrets

Export the signing identity as a `.p12` first — Keychain Access → My
Certificates → right-click *Developer ID Application: …* → **Export** →
`.p12`, set a password. Then:

```bash
base64 -i DeveloperID.p12          | pbcopy   # -> MACOS_CERT_P12_BASE64
base64 -i AuthKey_XXXXXXXX.p8      | pbcopy   # -> AC_API_KEY_P8_BASE64
```

Settings → Secrets and variables → Actions → New repository secret, six of
them:

| Secret | Value |
| --- | --- |
| `MACOS_CERT_P12_BASE64` | base64 of the exported `.p12` |
| `MACOS_CERT_PASSWORD` | password you set when exporting the `.p12` |
| `KEYCHAIN_PASSWORD` | any random string; secures the throwaway keychain |
| `AC_API_KEY_P8_BASE64` | base64 of the `AuthKey_XXXXXXXX.p8` |
| `AC_API_KEY_ID` | the key's ID |
| `AC_API_ISSUER_ID` | issuer UUID from App Store Connect |

`base64` on macOS emits a single line, which is what the workflow expects. If
you produce the value some other way, make sure it has no wrapped newlines.

The workflow imports the certificate into a keychain scoped to that run only
and deletes both the keychain and the `.p8` in an `if: always()` step, so a
failed build does not leave the private key on the runner.

The release will **fail** rather than silently publish an unsigned build if any
of these secrets is missing.

### How long notarization takes

Usually a few minutes. It is not guaranteed: on 2026-07-31 submissions from
this team took **64 to 125 minutes** while Apple's system status page reported
no incident at all. Plan for that:

- `scripts/release-signed.sh` waits `NOTARY_TIMEOUT` (default 90m). Override it
  for a slow day: `NOTARY_TIMEOUT=3h make signed-app`.
- The release job allows 150 minutes.
- If a run times out, re-run it — notarization is idempotent, and resubmitting
  the same bundle is harmless.

A submission that comes back **Invalid within a minute** is not evidence the
service is fast: entitlement checks are static and run before the malware scan,
so rejections return long before an acceptance would.

### Two verification traps

Both of these report success on a bundle that would fail for a real user, so
the script does not rely on either one alone:

- **`stapler validate` does not prove stapling.** When it finds no ticket in the
  bundle it fetches one from Apple's CloudKit ticket-delivery service and still
  prints "The validate action worked!". It proves the app is notarized
  server-side, not that it launches without network — which is the whole point
  of stapling. The script asserts the ticket exists at
  `VibeRes.app/Contents/CodeResources` instead.
- **`spctl --assess` is meaningless where assessment is disabled.** Check with
  `spctl --status`; if it says `assessments disabled`, an "accepted" verdict
  proves nothing and the output carries `override=security disabled`. The
  script warns in that case. GitHub runners have assessment enabled, so the
  check has teeth in CI.

### Sparkle in-app updates

Releases carry an appcast so the app can update itself. Three things this
depends on, all of them non-obvious:

- **`scripts/make-appcast.sh` writes `appcast.xml` to the repo root and the
  release workflow commits it to `main`.** The feed is served from
  `raw.githubusercontent.com`, not from a release asset. A
  `releases/latest/download/appcast.xml` URL 404s for *every* client,
  permanently, the first time a release ships without that asset attached, and
  no per-release check can stop a future release from omitting it.
- **`SPARKLE_EDDSA_PRIVATE_KEY`** is a repo secret holding the base64 Ed25519
  seed; the matching public key is `SUPublicEDKey` in `project.yml`. The seed is
  also in 1Password. Sparkle can rotate the code-signing certificate **or** this
  key, never both at once, so losing it during a certificate renewal forces
  every user to reinstall by hand.
- **`CURRENT_PROJECT_VERSION` must increase every release.** Sparkle compares
  `sparkle:version`, which is `CFBundleVersion`, not the marketing version. A
  forgotten bump makes every client see "no update" with nothing logged
  anywhere. The release workflow checks it against the previous tag.

### Nested code signing

`xcodebuild`'s embed-and-sign phase signs `Sparkle.framework` but leaves its
contents exactly as shipped — `Updater.app`, `Autoupdate` and the two XPC
services all stay ad-hoc, with no team and no timestamp. Observed on a real
build:

```
Sparkle.framework   Developer ID Application: Pexelo s. r. o. (7TM9VA58W5)
Updater.app         TeamIdentifier=not set
Autoupdate          TeamIdentifier=not set
Downloader.xpc      TeamIdentifier=not set
Installer.xpc       TeamIdentifier=not set
```

Notarization rejects that. `codesign --verify --deep --strict` does **not** catch
it, because a valid ad-hoc signature is still a valid signature — so the check
passes locally and Apple rejects the upload an hour later.

`release-signed.sh` therefore re-signs the nested helpers innermost-first and
then verifies *every* signable target for Developer ID authority, hardened
runtime, secure timestamp and absence of debug entitlements. If you ever see it
fail on a nested target, do not relax the check: it is doing its job.

Debug builds set `ENABLE_HARDENED_RUNTIME: NO`. That is also not optional — the
hardened runtime enables library validation, which refuses to load an
ad-hoc-signed framework, so without it the dependency breaks every local build
rather than only releases. `make app` (a local ad-hoc *Release* build) passes
the same flag on the `xcodebuild` command line for the mirror-image reason:
there the app is ad-hoc while Sparkle keeps its Developer ID signature, and
library validation rejects the Team ID mismatch at launch.

### What is not signed

`Formula/viberes.rb` builds the `viberes` CLI from source on the user's own
machine, so it needs no notarization. If the CLI is ever shipped as a
pre-built binary, it needs its own Developer ID signature — and
`ENABLE_HARDENED_RUNTIME` is currently `NO` for that target in `project.yml`.

## Before the tag

Run these on the release change once it is on `main`, before any tag. They only check: nothing here signs, notarizes, publishes or changes the tap. The block also tries the app on [the oldest supported macOS](#the-oldest-supported-macos). Run the block as a script, not pasted into an interactive shell, and stop at the first failure.

```bash
#!/usr/bin/env bash
set -euo pipefail
VERSION=1.0.1   # the release being cut
fail() { echo "error: $*" >&2; exit 1; }

[ "$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)" = "$VERSION" ] || fail "MARKETING_VERSION in project.yml is not $VERSION"
grep -q "version \"$VERSION\"" Formula/viberes.rb || fail "Formula/viberes.rb version is not $VERSION"
grep -q "tag: \"v$VERSION\"" Formula/viberes.rb || fail "Formula/viberes.rb tag is not v$VERSION"
[ -s "release-notes/$VERSION.md" ] || fail "no release notes at release-notes/$VERSION.md"
if grep -q $'\xe2\x80\x94' "release-notes/$VERSION.md"; then fail "the release notes hold an em dash"; fi
APPLE_LINE='Signed with an Apple Developer ID and notarized by Apple. Requires macOS 15 or later.'
[ "$(grep -v '^[[:space:]]*$' "release-notes/$VERSION.md" | tail -n 1 | sed 's/[[:space:]]*$//')" = "$APPLE_LINE" ] \
  || fail "the last line of the release notes is not the Apple line release.yml expects"

PREV_TAG="$(git tag --sort=-v:refname | head -1)"
[ -n "$PREV_TAG" ] || fail "no previous tag to compare the build number with"
PREV_BUILD="$(git show "$PREV_TAG:project.yml" | awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}')"
BUILD="$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml)"
[ "$PREV_BUILD" -lt "$BUILD" ] || fail "CURRENT_PROJECT_VERSION $BUILD does not increase on $PREV_TAG ($PREV_BUILD)"

python3 scripts/check-dependency-advisories.py || fail "the dependency advisory check failed or could not evaluate an advisory"

python3 -m unittest discover -s scripts/tests || fail "the scripts' unit tests failed"
make test || fail "make test failed"
scripts/check-localisation.sh || fail "the localisation check failed"
python3 scripts/check-oldest-macos.py || fail "the app did not pass on the oldest supported macOS, or could not be tried there"
make app || fail "make app failed"
BUILD_DIR="$(xcodebuild -project VibeRes.xcodeproj -scheme VibeRes -showBuildSettings 2>/dev/null | awk -F= '/ BUILD_DIR =/{print $2}' | tr -d ' ')"
APP_PLIST="$BUILD_DIR/Release/VibeRes.app/Contents/Info.plist"
[ "$(plutil -extract CFBundleShortVersionString raw "$APP_PLIST")" = "$VERSION" ] || fail "the Release bundle's CFBundleShortVersionString is not $VERSION"
[ "$(plutil -extract CFBundleVersion raw "$APP_PLIST")" = "$BUILD" ] || fail "the Release bundle's CFBundleVersion is not $BUILD"
echo "before the tag: all checks passed for $VERSION ($BUILD)"
```

The advisory check reads the pinned Sparkle version from `project.yml` and asks GitHub for its advisories; set `GITHUB_TOKEN` for a higher rate limit. It exits non-zero on any hit, on any advisory it cannot evaluate, and on a feed it cannot read. A non-zero exit stops the release. It is not a warning to skip.

The two bundle values must match `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. Nothing before this point is published. The tag is pushed only after the team approves the release (see below).

### The oldest supported macOS

`scripts/check-oldest-macos.py` builds the checkout and tries it on macOS 15 Sequoia in a virtual machine without a window: the unit tests, the CLI with a resolution change and its restore, the offscreen screenshots, and the real app (change, Keep, the countdown running out, Revert, and a change made while the popover is open). It clicks and changes resolutions only inside that virtual machine; on the Mac that runs it, it only builds. It exits non-zero when a test fails, when the tests do not run, when the app crashes, or when the popover is not under its menu bar icon after a change. A non-zero exit stops the release.

It needs:

- an Apple silicon Mac with Xcode, XcodeGen and [Tart](https://github.com/openai/tart) (`brew install openai/tools/tart`);
- 4 GB of free memory for the virtual machine, and no more than one other virtual machine running (macOS allows two);
- the image `ghcr.io/cirruslabs/macos-sequoia-base`. If it is missing, the script downloads it: 25.5 GB, about 31 GB on disk, and 39 GB must be free. `python3 scripts/check-oldest-macos.py --delete` removes it again after its own run. After the block above has passed, `tart delete ghcr.io/cirruslabs/macos-sequoia-base:latest` frees the space without another run.

Each run works on a fresh copy of the image and deletes it at the end. Logs, the app's readings and the pictures are in `build/oldest-macos/results`. The virtual machine has one plain display, so this says nothing about Retina, several displays, variable refresh or Intel.

When the app's minimum macOS changes, add the matching image to `IMAGES` in the script.

## Preparing the release change

1. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in `project.yml`.
2. Bump `version` and `tag:` in `Formula/viberes.rb`.
3. Write `release-notes/X.Y.Z.md`: short bullets of what changed for the user,
   ending with this line:
   ```
   Signed with an Apple Developer ID and notarized by Apple. Requires macOS 15 or later.
   ```
   The update window is where people decide whether to trust an update, so it
   says who stands behind it. It says exactly what happens: the app is signed
   with a Developer ID certificate Apple issued, and Apple notarizes it, which
   is not the same as Apple signing it. The macOS version follows the
   VibeRes target's `deploymentTarget` in `project.yml`, which its
   `LSMinimumSystemVersion` resolves to (the project-wide
   `MACOSX_DEPLOYMENT_TARGET` only when the target sets none), and "or later"
   says it is the oldest macOS that runs the app, not the only one
   (2026-11-14; 0.14.0 and older name macOS 26, and 0.12.0 and older say
   "Requires macOS 26."; all stay as published, since the appcast that carries
   them is signed). No em dash.
   The workflow refuses notes that are missing, hold an em dash or end with
   anything other than that exact line. They become the GitHub release body
   and Sparkle's update window. Since 0.11.0 the notes
   live there, as in ClipShot and Eject Guard; `CHANGELOG.md` is history up to
   0.10.6 and is never edited by hand.


## Cutting a release (team, after approval)

Run these only after the team approves the release. They publish.

4. Merge the release change to `main` through its pull request, and run the checks in [Before the tag](#before-the-tag) on that commit.
5. Push one tag, and nothing else: `git tag vX.Y.Z && git push origin vX.Y.Z`. The tag push starts the Release workflow, so do not push other tags, and do not run the manual fallback while the workflow is active.
6. The Release workflow then checks the tag against the version, notes and build number, runs the tests, builds and signs the app with the Developer ID certificate, notarizes and staples it, packages `VibeRes-X.Y.Z.zip`, creates the GitHub Release with that ZIP, signs the appcast from the published asset and checks the pairing, commits `appcast.xml` to `main`, and syncs the tap formula and cask.
7. Run [After the release](#after-the-release). The release is not complete until those checks pass.

If something fails midway, fix the cause and re-run via Actions → **Release** → **Run workflow** with the tag name as input. Notarization is idempotent, so resubmitting the same bundle is fine. A re-run publishes again, so it needs the same approval as the release.

## After the release

These checks run against the published ZIP and the public feed, not the local build. They use only public keys, and `scripts/verify-distribution.py` runs the signature and metadata checks. A failure stops the release and is reported to the team.

- In an automatic release, the Release workflow updates the tap during its own run, before these checks. The checks then confirm what the workflow published, and a failure is a reason to stop and report, not to edit the tap by hand.
- In a manual fallback, the tap is written only after steps 1 and 2 pass (see the fallback's own order).

1. Download the published asset into a new folder and compare its SHA-256 with the digest the workflow logged when it packaged the ZIP:
   ```bash
   DL="$(mktemp -d)"
   gh release download "vX.Y.Z" --pattern "VibeRes-X.Y.Z.zip" --dir "$DL"
   shasum -a 256 "$DL/VibeRes-X.Y.Z.zip"
   ```
   A different value stops the release.
2. Fetch the public feed from `SUFeedURL` in `project.yml`, check the release asset it names, and run the verifier on both with the defaults from `project.yml`:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/m-moravcik/VibeRes/main/appcast.xml -o "$DL/feed.xml"
   python3 scripts/verify-distribution.py --zip "$DL/VibeRes-X.Y.Z.zip" --appcast "$DL/feed.xml"
   ```
   The verifier needs the cryptography package. A failure stops the release. Then download the enclosure URL the feed names and compare its bytes with the file from step 1 (`cmp`).
3. Check the tap last: the formula's `version` and `tag`, and the cask's `version` and `sha256`, must match the release, and the cask's `sha256` must equal the SHA-256 from step 1. If the workflow has already synced the tap, this confirms it; if not, update the tap only now and repeat this check. This repository's reference formula must agree on version and tag.

The release is complete only when all three steps pass.

## Local rehearsal (safe, publishes nothing)

Use this to check the distribution steps before a real release. It makes no tag, push, release, tap change or keychain entry, and it uses no Developer ID certificate and no notary key.

1. Build the ad-hoc Release app with `make app`, and zip it with `ditto -c -k --keepParent` into a new folder in your temporary folder, not in the repository.
2. Prepare every input explicitly, outside the repository and outside the keychain:
   - a scratch Ed25519 seed file in a new temporary folder, passed as `SPARKLE_EDDSA_PRIVATE_KEY_PATH` (`make-appcast.sh` falls back to the keychain when it is unset, so the variable is required here);
   - `DERIVED_DATA` set to the Xcode derived data folder of this build;
   - absolute paths for the ZIP and the output appcast in a new temporary folder, never the repository's `appcast.xml`.

   Run `scripts/make-appcast.sh <zip> <scratch appcast>`, then check the scratch appcast with `scripts/verify-distribution.py --zip <absolute ZIP> --appcast <absolute scratch appcast> --public-key <scratch public key>`. The checks must give these outcomes:
   - the untouched ZIP passes;
   - a copy with one changed byte and the same length is refused by the signature check, with the signature message;
   - a separately and validly signed ZIP whose Info.plist names another version is refused by the version check, with the version message.

   Stop at the first unexpected outcome, and treat a missing input as an error before anything runs.
3. The rehearsal does not reach the published asset, the public feed, the tap or `SUPublicEDKey`; those are the [After the release](#after-the-release) steps.
4. Move the scratch folder, including the key, to the Trash. Do not delete it directly.

## Manual fallback (only when the workflow cannot run)

Use this only when the Release workflow is unavailable, and only with the team's approval. Pushing the tag starts the workflow, so the two must never run together. Run the fallback only from a `main` whose [Before the tag](#before-the-tag) checks passed. Run its commands as one script with `set -euo pipefail`, not pasted line by line. The restore in step 9 then runs on any exit.

1. Read the version from the checked `main` and keep it in this shell:
   ```bash
   VERSION="$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)"
   [ -n "$VERSION" ] || { echo "error: no MARKETING_VERSION" >&2; exit 1; }
   ```
2. Record the workflow's state and stop on anything unexpected. Only `active` or `disabled_manually` are known states; any other value stops the fallback. Keep the state and a flag for the restore in step 9:
   ```bash
   WF_STATE_BEFORE="$(gh api repos/m-moravcik/VibeRes/actions/workflows/release.yml --jq .state)"
   case "$WF_STATE_BEFORE" in active|disabled_manually) ;; *) echo "error: unknown workflow state $WF_STATE_BEFORE" >&2; exit 1 ;; esac
   DISABLED_BY_US=0
   restore_workflow() {
     if [ "$DISABLED_BY_US" = 1 ]; then gh workflow enable release.yml --repo m-moravcik/VibeRes; fi
   }
   trap restore_workflow EXIT
   ```
   The restore runs on exit, including after an error. It re-enables the workflow only when this fallback disabled it, so a workflow that was already disabled stays disabled.
3. Disable the workflow only if it is `active`, then confirm both things before anything else happens:
   ```bash
   if [ "$WF_STATE_BEFORE" = "active" ]; then
     gh workflow disable release.yml --repo m-moravcik/VibeRes
     DISABLED_BY_US=1
   fi
   [ "$(gh api repos/m-moravcik/VibeRes/actions/workflows/release.yml --jq .state)" = "disabled_manually" ] || { echo "error: the workflow is not disabled" >&2; exit 1; }
   RUN_STATES="$(gh api --paginate "repos/m-moravcik/VibeRes/actions/workflows/release.yml/runs?per_page=100" --jq '.workflow_runs[].status')" || { echo "error: cannot read the release runs; do not start the fallback" >&2; exit 1; }
   NOT_COMPLETED="$(printf '%s\n' "$RUN_STATES" | grep -v '^completed$' || true)"
   [ -z "$NOT_COMPLETED" ] || { echo "error: a release run is not completed ($NOT_COMPLETED); do not start the fallback" >&2; exit 1; }
   ```
   Check the `queued` and `in_progress` sides after the disable, because a run can start between the state check and the disable.
4. Move any earlier `artifacts/VibeRes-$VERSION.zip` to the Trash, so the file checked here is the one this build writes. Then build, sign, notarize, staple and package with `make signed-app`, with `OUTPUT_DIR` unset. Stop if the build fails, and stop if the ZIP is missing afterwards, since the signing script can finish without it:
   ```bash
   ARCHIVE="artifacts/VibeRes-$VERSION.zip"
   [ -f "$ARCHIVE" ] || { echo "error: no fresh archive at $ARCHIVE" >&2; exit 1; }
   ARCHIVE_SHA="$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)"
   ```
   Later steps use `$ARCHIVE` and `$ARCHIVE_SHA`, not any other copy.
5. Push only the one tag, verify it, then create the release. Each line stops the script on a failure, and no later line runs after one:
   ```bash
   git tag -a "v$VERSION" -m "VibeRes $VERSION"
   git push origin "v$VERSION"
   [ "$(git ls-remote origin "refs/tags/v$VERSION^{}" | cut -f1)" = "$(git rev-parse HEAD)" ] || { echo "error: the remote tag is not this commit" >&2; exit 1; }
   gh release create "v$VERSION" "$ARCHIVE" --verify-tag --title "VibeRes $VERSION" --notes-file "release-notes/$VERSION.md"
   ```
   A failure at any line stops the fallback, including a failed tag push or a failed release creation. Do not create a release by any other command.
6. Download the published asset back into a new folder and compare its SHA-256 with step 4. A difference stops the fallback before anything reaches the feed or the tap:
   ```bash
   DL="$(mktemp -d)"
   gh release download "v$VERSION" --pattern "VibeRes-$VERSION.zip" --dir "$DL"
   [ "$(shasum -a 256 "$DL/VibeRes-$VERSION.zip" | cut -d' ' -f1)" = "$ARCHIVE_SHA" ] || { echo "error: the published asset differs" >&2; exit 1; }
   ```
7. Build the appcast from the downloaded asset, not the local file. Use the same explicit inputs as the [local rehearsal](#local-rehearsal-safe-publishes-nothing), with the key file from the team's approved store, not a path in the repository. Write the output into the download folder and verify it before anything reaches `main`:
   ```bash
   SPARKLE_EDDSA_PRIVATE_KEY_PATH="<the team's approved key file>" DERIVED_DATA="<the Xcode derived data folder of this build>" scripts/make-appcast.sh "$DL/VibeRes-$VERSION.zip" "$DL/appcast.xml"
   python3 scripts/verify-distribution.py --zip "$DL/VibeRes-$VERSION.zip" --appcast "$DL/appcast.xml"
   ```
8. Copy the verified `$DL/appcast.xml` to the repository root, commit it to `main` and push it, as the workflow does.
9. Fetch the public feed and run the [After the release](#after-the-release) step 2 checks on it. Then update the tap as step 3 says. The restore in the trap from step 2 runs when the fallback ends, including when a step failed, and it re-enables the workflow only if step 3 disabled it.
