#!/usr/bin/env bash
#
# Offline rehearsal of the release distribution on a local ad-hoc ZIP.
#
# Publishes nothing, changes no tag, tap or keychain entry, and needs no
# Developer ID certificate or notary key. The key is a scratch Ed25519 key in
# the scratch folder, never the keychain. The checks themselves live in
# scripts/verify-distribution.py.
#
# Usage (all paths absolute):
#   DERIVED_DATA=<Xcode derived data folder> scripts/rehearse-distribution.sh <zip> <new scratch folder>
#
# The run stops at the first step whose outcome is not the expected one.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
absolute() { case "$1" in /*) ;; *) die "use an absolute path: $1" ;; esac; }

ZIP_SRC="${1:?usage: $0 <zip> <new scratch folder>}"
WORK="${2:?usage: $0 <zip> <new scratch folder>}"
DERIVED_DATA="${DERIVED_DATA:?set DERIVED_DATA to the Xcode derived data folder of this build}"
absolute "$ZIP_SRC"; absolute "$WORK"; absolute "$DERIVED_DATA"
[ -f "$ZIP_SRC" ] || die "no such archive: $ZIP_SRC"
mkdir -p "$WORK"
[ -z "$(ls -A "$WORK")" ] || die "scratch folder is not empty: $WORK"

ZIP="$WORK/VibeRes.zip"
cp "$ZIP_SRC" "$ZIP"

# Scratch key: Sparkle's key file is the base64 of a 32-byte Ed25519 seed.
python3 -I -c 'import base64, os; print(base64.b64encode(os.urandom(32)).decode())' > "$WORK/key"
chmod 600 "$WORK/key"
PUBLIC_KEY="$(python3 -c '
import base64, sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization
seed = base64.b64decode(open(sys.argv[1]).read().strip())
print(base64.b64encode(Ed25519PrivateKey.from_private_bytes(seed).public_key().public_bytes(
    serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode())
' "$WORK/key")"

SPARKLE_EDDSA_PRIVATE_KEY_PATH="$WORK/key" DERIVED_DATA="$DERIVED_DATA" \
  "$REPO_ROOT/scripts/make-appcast.sh" "$ZIP" "$WORK/appcast.xml" >/dev/null
VERIFY="$REPO_ROOT/scripts/verify-distribution.py"

echo "step 1: the scratch appcast verifies the ZIP under the scratch key"
python3 "$VERIFY" --zip "$ZIP" --appcast "$WORK/appcast.xml" --public-key "$PUBLIC_KEY" >/dev/null \
  || die "the untouched ZIP and its appcast did not verify"

echo "step 2: a changed byte is refused"
python3 -I -c '
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[len(data) // 2] ^= 0x01
open(sys.argv[2], "wb").write(bytes(data))
' "$ZIP" "$WORK/tampered.zip"
if python3 "$VERIFY" --zip "$WORK/tampered.zip" --appcast "$WORK/appcast.xml" --public-key "$PUBLIC_KEY" >/dev/null 2>&1; then
  die "a changed archive still verifies"
fi

echo "step 3: a package of another version is refused"
python3 -I -c '
import plistlib, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zout:
    for item in zin.infolist():
        data = zin.read(item.filename)
        if item.filename == "VibeRes.app/Contents/Info.plist":
            info = plistlib.loads(data)
            info["CFBundleShortVersionString"] = "0.14.0"
            info["CFBundleVersion"] = "34"
            data = plistlib.dumps(info)
        zout.writestr(item, data)
' "$ZIP" "$WORK/other-version.zip"
if python3 "$VERIFY" --zip "$WORK/other-version.zip" --appcast "$WORK/appcast.xml" --public-key "$PUBLIC_KEY" >/dev/null 2>&1; then
  die "a package of another version was accepted"
fi

echo "rehearsal passed; scratch folder with the key and copies, move it to the Trash when done: $WORK"
