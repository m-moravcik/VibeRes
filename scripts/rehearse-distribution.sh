#!/usr/bin/env bash
#
# Offline rehearsal of the release distribution steps on a local, ad-hoc ZIP.
#
# Publishes nothing: no tag, push, GitHub release, appcast on main, tap change
# or keychain entry. It uses a scratch Ed25519 key written to the scratch folder,
# never the keychain, and no Developer ID certificate or notary key.
#
# Usage:
#   DERIVED_DATA=<Xcode derived data folder> scripts/rehearse-distribution.sh <zip> [scratch folder]
#
#   <zip>            an ad-hoc build of VibeRes.app, zipped with
#                    `ditto -c -k --keepParent` from `make app`
#   DERIVED_DATA     where SwiftPM put Sparkle's tools (SourcePackages/artifacts)
#   scratch folder   a new folder for the key, the appcast and the copies;
#                    defaults to a new folder in the temporary directory
#
# Checks, in order; the first failure stops the run with a non-zero exit:
#   1. the ZIP holds VibeRes.app with an Info.plist
#   2. make-appcast.sh writes a scratch appcast with an enclosure for that ZIP
#   3. the enclosure's length equals the ZIP's byte length
#   4. the enclosure's signature verifies the ZIP under the scratch key
#   5. the signed feed verifies under the scratch key
#   6. a copy of the ZIP with one byte changed is refused
#
# The public-key check against SUPublicEDKey is not run here: the scratch key is
# not that key. The release checks in RELEASING.md cover it.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

ZIP_SRC="${1:?usage: $0 <zip> [scratch folder]}"
[ -f "$ZIP_SRC" ] || die "no such archive: $ZIP_SRC"
DERIVED_DATA="${DERIVED_DATA:?set DERIVED_DATA to the Xcode derived data folder of this build}"

WORK="${2:-$(mktemp -d "${TMPDIR:-/tmp}/viberes-rehearsal.XXXXXX")}"
mkdir -p "$WORK"
[ -z "$(ls -A "$WORK")" ] || die "scratch folder is not empty: $WORK"

SIGN_UPDATE="$(find "$DERIVED_DATA/SourcePackages/artifacts" -name sign_update -type f -perm +111 2>/dev/null | head -1)"
[ -n "$SIGN_UPDATE" ] || die "sign_update not found under $DERIVED_DATA; build the app first"

# 1. The archive holds the app bundle.
cp "$ZIP_SRC" "$WORK/VibeRes.zip"
unzip -Z1 "$WORK/VibeRes.zip" | grep -x 'VibeRes.app/Contents/Info.plist' >/dev/null \
  || die "the ZIP does not hold VibeRes.app/Contents/Info.plist"
echo "ok 1: archive holds the app bundle"

# Scratch key: Sparkle's key file is the base64 of a 32-byte Ed25519 seed.
python3 -I -c 'import base64, os; print(base64.b64encode(os.urandom(32)).decode())' > "$WORK/key"
chmod 600 "$WORK/key"

# 2. The appcast is built by the same script the release uses.
SPARKLE_EDDSA_PRIVATE_KEY_PATH="$WORK/key" DERIVED_DATA="$DERIVED_DATA" \
  "$REPO_ROOT/scripts/make-appcast.sh" "$WORK/VibeRes.zip" "$WORK/appcast.xml" >/dev/null \
  || die "make-appcast.sh failed"
echo "ok 2: scratch appcast written"

# Read the enclosure's length and signature from the appcast.
read -r ENC_LENGTH ENC_SIG < <(python3 -I - "$WORK/appcast.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
enc = ET.parse(sys.argv[1]).getroot().find("channel/item/enclosure")
if enc is None:
    sys.exit("error: no enclosure in the appcast")
print(enc.get("length"), enc.get("{%s}edSignature" % ns["sparkle"]))
PY
) || die "could not read the enclosure"

# 3. The length matches the archive.
ZIP_LENGTH="$(stat -f%z "$WORK/VibeRes.zip")"
[ "$ENC_LENGTH" = "$ZIP_LENGTH" ] || die "enclosure length $ENC_LENGTH differs from archive length $ZIP_LENGTH"
echo "ok 3: enclosure length equals the archive ($ZIP_LENGTH bytes)"

# 4. The signature verifies the archive under the scratch key.
"$SIGN_UPDATE" --verify -f "$WORK/key" "$WORK/VibeRes.zip" "$ENC_SIG" >/dev/null \
  || die "the enclosure signature does not verify the archive"
echo "ok 4: enclosure signature verifies the archive"

# 5. The signed feed verifies under the scratch key.
"$SIGN_UPDATE" --verify -f "$WORK/key" "$WORK/appcast.xml" >/dev/null \
  || die "the signed feed does not verify"
echo "ok 5: signed feed verifies"

# 6. A changed byte is refused.
python3 -I - "$WORK/VibeRes.zip" "$WORK/tampered.zip" <<'PY'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[len(data) // 2] ^= 0x01
open(sys.argv[2], "wb").write(bytes(data))
PY
if "$SIGN_UPDATE" --verify -f "$WORK/key" "$WORK/tampered.zip" "$ENC_SIG" >/dev/null 2>&1; then
  die "a changed archive still verifies"
fi
echo "ok 6: a changed archive is refused"

echo "rehearsal passed; scratch folder (key and copies, move it to the Trash when done): $WORK"
