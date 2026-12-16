# Release process

VibeRes releases are published by the [`release.yml`](workflows/release.yml)
workflow, which one tag push (`vX.Y.Z`) starts. Releases are team work and need
a separate approval; nothing in this guide runs one by itself. The
[manual fallback](#manual-fallback-only-when-the-workflow-cannot-run) is only
for when that workflow cannot run, and it must not run alongside it.

Releases are **signed with a Developer ID certificate and notarized by Apple**.
Without that, macOS quarantines the downloaded ZIP and users get "VibeRes is
damaged and can't be opened" — the Gatekeeper error that actually means
"unsigned". See [Signing and notarization](#signing-and-notarization-one-time-setup)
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

Run these on the release change once it is on `main`, before any tag. They only check: nothing here signs, notarizes, publishes or changes the tap. Stop at the first failure.

```bash
VERSION=1.0.0   # the release being cut
test "$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)" = "$VERSION"
grep -q "version \"$VERSION\"" Formula/viberes.rb
grep -q "tag: \"v$VERSION\"" Formula/viberes.rb
test -s "release-notes/$VERSION.md"
! grep -q $'\xe2\x80\x94' "release-notes/$VERSION.md"
tail -n 1 "release-notes/$VERSION.md"   # must be the Apple line, exactly as release.yml checks it
PREV_TAG="$(git tag --sort=-v:refname | head -1)"
test "$(git show "$PREV_TAG:project.yml" | awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}')" -lt "$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml)"
python3 scripts/check-dependency-advisories.py
```

The advisory check reads the pinned Sparkle version from `project.yml` and asks GitHub for its advisories; set `GITHUB_TOKEN` for a higher rate limit. It exits non-zero on any hit, on any advisory it cannot evaluate, and on a feed it cannot read. A non-zero exit stops the release. It is not a warning to skip.

Then the tests, the localisation check and the unsigned build that shows the bundle's version and build number:

```bash
python3 -m unittest discover -s scripts/tests
make test
scripts/check-localisation.sh
make app
BUILD_DIR="$(xcodebuild -project VibeRes.xcodeproj -scheme VibeRes -showBuildSettings 2>/dev/null | awk -F= '/ BUILD_DIR =/{print $2}' | tr -d ' ')"
plutil -extract CFBundleShortVersionString raw "$BUILD_DIR/Release/VibeRes.app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$BUILD_DIR/Release/VibeRes.app/Contents/Info.plist"
```

The two values must match `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. Nothing before this point is published. The tag is pushed only after the team approves the release (see below).

## Preparing the release change

1. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in `project.yml`.
2. Bump `version` and `tag:` in `Formula/viberes.rb`.
3. Write `release-notes/X.Y.Z.md`: short bullets of what changed for the user,
   ending with this line:
   ```
   Signed with an Apple Developer ID and notarized by Apple. Requires macOS 26 or later.
   ```
   The update window is where people decide whether to trust an update, so it
   says who stands behind it. It says exactly what happens: the app is signed
   with a Developer ID certificate Apple issued, and Apple notarizes it, which
   is not the same as Apple signing it. The macOS version follows the
   VibeRes target's `deploymentTarget` in `project.yml`, which its
   `LSMinimumSystemVersion` resolves to (the project-wide
   `MACOSX_DEPLOYMENT_TARGET` only when the target sets none), and "or later"
   says it is the oldest macOS that runs the app, not the only one
   (2026-11-14; 0.12.0 and older say "Requires macOS 26." and stay as
   published, since the appcast that carries them is signed). No em dash.
   The workflow refuses notes that are missing, hold an em dash or end with
   anything other than that exact line. They become the GitHub release body
   and Sparkle's update window. Since 0.11.0 the notes
   live there, as in ClipShot and Eject Guard; `CHANGELOG.md` is history up to
   0.10.6 and is never edited by hand.
## Cutting a release (team, after approval)

4. Merge the release change to `main` through its pull request, and run the checks in [Before the tag](#before-the-tag) on that commit.
5. Push one tag, and nothing else: `git tag vX.Y.Z && git push origin vX.Y.Z`. The tag push starts the Release workflow, so do not push other tags, and do not run the manual fallback while the workflow is active.
6. The Release workflow then checks the tag against the version, notes and build number, runs the tests, builds and signs the app with the Developer ID certificate, notarizes and staples it, packages `VibeRes-X.Y.Z.zip`, creates the GitHub Release with that ZIP, signs the appcast from the published asset and checks the pairing, commits `appcast.xml` to `main`, and syncs the tap formula and cask.
7. Run [After the release](#after-the-release). The release is not complete until those checks pass.

If something fails midway, fix the cause and re-run via Actions → **Release** → **Run workflow** with the tag name as input. Notarization is idempotent, so resubmitting the same bundle is fine. A re-run publishes again, so it needs the same approval as the release.

## After the release

These checks run against the published ZIP, not the local build. The team runs them after the Release workflow finishes. A failure stops the release.

1. Download the published asset: `gh release download "vX.Y.Z" --pattern "VibeRes-X.Y.Z.zip" --dir "$(mktemp -d)"`.
2. Compare its SHA-256 with the digest the workflow logged when it packaged the ZIP, and with the value in the cask. Different values stop the release.
3. Check the channel signature: the newest appcast item must carry the downloaded file's byte length and a `sparkle:edSignature` that verifies against the public key `SUPublicEDKey` in `project.yml`, the key installed clients trust. The workflow already runs this check with its signing key (the "Prove the pairing" step in `release.yml`). A local check must not put the private seed on a laptop, so if the Sparkle tool verifies only with the seed, rely on that logged step and stop if it is missing.
4. Check the feed on `main`: the public appcast at the `SUFeedURL` in `project.yml` must list version 1.0.0 with `sparkle:version` equal to `CURRENT_PROJECT_VERSION`, the same length and signature, and the release asset URL.
5. Check the tap: `version` and `tag` in the tap formula, and the version and SHA-256 in the cask, match the release. This repository's reference formula must agree on version and tag.

The release is complete only when all five pass.

## Local rehearsal (safe, publishes nothing)

Use this to check these steps before a real release. It makes no tag, push, release, tap change or keychain entry, and it uses no Developer ID certificate and no notary key.

1. Make an ad-hoc Release app with `make app`, and zip it with `ditto -c -k --keepParent` into a new folder inside your temporary folder, not in the repository.
2. Create a scratch Ed25519 key in that folder, outside the keychain. Use a file option of the Sparkle tools if they have one. If they can write only to the keychain, stop and report this step as not run.
3. Make a scratch appcast: `SPARKLE_EDDSA_PRIVATE_KEY_PATH=<scratch key file> scripts/make-appcast.sh <zip> <scratch folder>/appcast.xml`.
4. Run the five checks in [After the release](#after-the-release) against the scratch ZIP and appcast, using the scratch public key in place of `SUPublicEDKey`.
5. Change one byte in a copy of the ZIP, and confirm the same check refuses that copy.
6. Move the scratch folder, including the key, to the Trash. Do not delete it directly.

## Manual fallback (only when the workflow cannot run)

Use this only when the Release workflow is unavailable, and only with the team's approval. Pushing the tag starts the workflow, so the two must never run together.

1. Record the Release workflow's state in Actions (enabled or disabled) and whether a run is active. If a run is active, stop and wait for it; do not start the fallback beside it.
2. Disable the workflow for the fallback, and restore the recorded state when the fallback ends.
3. Build, sign, notarize, staple and package the ZIP with `make signed-app`. The ZIP lands in `artifacts/`.
4. Push only the one tag: `git tag "v$VERSION" && git push origin "v$VERSION"`.
5. Create the GitHub Release: `gh release create "v$VERSION" "artifacts/VibeRes-$VERSION.zip" --title "VibeRes $VERSION" --notes-file "release-notes/$VERSION.md"`.
6. Sign the appcast from the published asset and commit it to `main`, as the workflow does: `scripts/make-appcast.sh "artifacts/VibeRes-$VERSION.zip"`, then commit `appcast.xml`.
7. Run [After the release](#after-the-release) before any tap change, then update the tap's formula and cask to the checked values.
