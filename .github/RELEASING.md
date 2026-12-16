# Release process

VibeRes ships releases automatically through the
[`release.yml`](workflows/release.yml) workflow. A tag push (`vX.Y.Z`) drives
end-to-end publication. The [manual fallback](#manual-fallback-no-action) is
only for when that workflow cannot run, and it must not run alongside it.

Releases are **signed with a Developer ID certificate and notarized by Apple**.
Without that, macOS quarantines the downloaded ZIP and users get "VibeRes is
damaged and can't be opened" — the Gatekeeper error that actually means
"unsigned". See [Signing and notarization](#signing-and-notarization-one-time-setup)
below for the one-time setup.

## Prerequisites (one-time setup)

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

## Signing and notarization (one-time setup)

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

Run these on the release change once it is on `main`, before any tag. The first
block repeats what the workflow checks, so a mistake shows up here rather than
after a notarization has run.

```bash
VERSION=1.0.0   # the release being cut
grep -n "MARKETING_VERSION: \"$VERSION\"" project.yml
grep -n "CURRENT_PROJECT_VERSION" project.yml
grep -n "version \"$VERSION\"" Formula/viberes.rb
test -s "release-notes/$VERSION.md"
! grep -q $'\xe2\x80\x94' "release-notes/$VERSION.md"
tail -n 1 "release-notes/$VERSION.md"   # the Apple line, exactly
```

Then the tests and the advisory check, then the unsigned build that shows the
bundle's version and build number:

```bash
make test
scripts/check-localisation.sh
make app
BUILD_DIR="$(xcodebuild -project VibeRes.xcodeproj -scheme VibeRes -showBuildSettings 2>/dev/null | awk -F= '/ BUILD_DIR =/{print $2}' | tr -d ' ')"
plutil -extract CFBundleShortVersionString raw "$BUILD_DIR/Release/VibeRes.app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$BUILD_DIR/Release/VibeRes.app/Contents/Info.plist"
```

The two values must match `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`.

After `make signed-app` has produced the final ZIP (a remaining step that needs
the Developer ID certificate and the notary key), check the Sparkle channel
against that exact ZIP before the appcast is committed. Write the feed to a
scratch file, not to the repo root:

```bash
scripts/make-appcast.sh "artifacts/VibeRes-$VERSION.zip" "$(mktemp -d)/appcast.xml"
```

The new item must carry the ZIP's byte length, `sparkle:version` equal to
`CURRENT_PROJECT_VERSION`, and an enclosure that points at the GitHub release
asset `VibeRes-$VERSION.zip`. Only then copy it over `appcast.xml`.

## Cutting a release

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
4. Run the checks in [Before the tag](#before-the-tag), then merge the release
   change to `main` through its pull request.
5. Tag and push. This is the trigger: a pushed `vX.Y.Z` tag starts the Release
   workflow in step 6, so push the tag only once the change is on `main` and
   those checks pass.
   ```bash
   git tag vX.Y.Z
   git push --tags
   ```
6. Watch [Actions](https://github.com/m-moravcik/VibeRes/actions). The
   `Release` workflow will:
   - Verify the tag matches `MARKETING_VERSION`.
   - Run the test suite.
   - Import the Developer ID certificate into a run-scoped keychain.
   - Build, sign, **notarize** and **staple** VibeRes.app, then package the
     stapled bundle as `VibeRes-X.Y.Z.zip` and compute its SHA256
     (`scripts/release-signed.sh`).
   - Take `release-notes/X.Y.Z.md` as the release notes (checked to exist
     before anything is built).
   - Create the GitHub Release with the ZIP attached.
   - Update `Formula/viberes.rb` and `Casks/viberes-app.rb` in the tap, then
     commit and push.

If something fails midway, fix the cause and re-run via Actions →
**Release** → **Run workflow** with the tag name as input. Notarization is
idempotent — resubmitting the same bundle is fine.

## Manual fallback (no Action)

```bash
# 1. Build + sign + notarize + staple + ZIP into ./artifacts
#    Prints the SHA256 you need for the cask.
make signed-app

# 2. Stop the Release workflow first. Pushing the tag starts it, and it would
#    publish the same release a second time. Disable it under Actions and
#    re-enable it once this fallback is finished.

# 3. Tag + GitHub Release
git tag "v${VERSION}" && git push origin "v${VERSION}"
gh release create "v${VERSION}" "artifacts/VibeRes-${VERSION}.zip" \
  --title "VibeRes ${VERSION}" --notes-file "release-notes/${VERSION}.md"

# 4. Appcast: the workflow commits this file to main; the fallback must too
scripts/make-appcast.sh "artifacts/VibeRes-${VERSION}.zip"
git add appcast.xml && git commit -m "chore: publish appcast for ${VERSION}"

# 5. Sync tap
git clone https://github.com/m-moravcik/homebrew-viberes /tmp/tap
cp Formula/viberes.rb /tmp/tap/Formula/viberes.rb
# (manually update version + sha256 in /tmp/tap/Casks/viberes-app.rb)
cd /tmp/tap && git add -A && git commit -m "viberes ${VERSION}" && git push
```
