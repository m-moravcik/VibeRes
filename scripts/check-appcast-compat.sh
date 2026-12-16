#!/usr/bin/env bash
# Offline check that the Sparkle tool a release would use produces what clients
# built with the previous Sparkle can still read.
#
# Clients keep their old Sparkle until they update, so a newer sign_update must
# emit byte-identical signatures and signed feeds to the previous one, and the
# previous one must verify them. Uses a throwaway key generated here and local
# files only: no keychain, no real signing key, no updater, no network.
#
# Usage: scripts/check-appcast-compat.sh <new sign_update> <previous sign_update>
#   The previous tool is bin/sign_update from the previous pinned Sparkle's
#   release archive.
set -euo pipefail

NEW="${1:?usage: $0 <new sign_update> <previous sign_update>}"
OLD="${2:?usage: $0 <new sign_update> <previous sign_update>}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Sparkle's key file is the base64 of a 32-byte Ed25519 seed.
python3 -c 'import base64, os; print(base64.b64encode(os.urandom(32)).decode())' > "$WORK/key"
head -c 20000 /dev/urandom > "$WORK/archive.zip"

NEW_SIG="$("$NEW" -f "$WORK/key" -p "$WORK/archive.zip")"
OLD_SIG="$("$OLD" -f "$WORK/key" -p "$WORK/archive.zip")"
[ "$NEW_SIG" = "$OLD_SIG" ] || die "archive signatures differ between tools"
"$OLD" --verify -f "$WORK/key" "$WORK/archive.zip" "$NEW_SIG" >/dev/null \
  || die "previous tool rejects the new tool's archive signature"

# The feed under test is the shipped appcast with its signature trailer removed.
sed '/^<!-- sparkle-signatures/,$d' "$REPO_ROOT/appcast.xml" > "$WORK/feed-new.xml"
cp "$WORK/feed-new.xml" "$WORK/feed-old.xml"
"$NEW" -f "$WORK/key" --disable-signing-warning "$WORK/feed-new.xml" >/dev/null
"$OLD" -f "$WORK/key" --disable-signing-warning "$WORK/feed-old.xml" >/dev/null
cmp -s "$WORK/feed-new.xml" "$WORK/feed-old.xml" || die "signed feeds differ between tools"
"$OLD" --verify -f "$WORK/key" "$WORK/feed-new.xml" >/dev/null \
  || die "previous tool rejects the new tool's signed feed"

# The trailer shape the shipped appcast (made by the previous tool) already has.
python3 -I - "$WORK/feed-new.xml" "$REPO_ROOT/appcast.xml" <<'PY'
import re, sys
shape = re.compile(
    r"<!-- sparkle-signatures:\nedSignature: [A-Za-z0-9+/]{86}==\nlength: [0-9]+\n-->\n?\Z"
)
for path in sys.argv[1:]:
    if not shape.search(open(path).read()):
        sys.exit(f"error: {path} does not end in the expected sparkle-signatures trailer")
PY

echo "ok: new and previous Sparkle tools agree on archive and feed signatures"
