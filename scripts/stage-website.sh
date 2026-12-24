#!/bin/bash
# Assemble what gets deployed to Cloudflare Pages: website/ without its README,
# after checking that every local file the pages name is there. Deploy the
# printed folder, never website/ itself: a checkout has no Apple bezels, and
# deploying it as is would take the devices off the live page.
#
#   scripts/stage-website.sh OUT    # OUT must not exist yet
set -euo pipefail
OUT="${1:?usage: scripts/stage-website.sh OUT}"
[ ! -e "$OUT" ] || { echo "$OUT already exists" >&2; exit 1; }
cd "$(dirname "$0")/.."

python3 - website <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
missing = set()
for page in root.rglob("*.html"):
    text = page.read_text()
    refs = re.findall(r'(?:src|href|poster)="([^"]+)"', text)
    for srcset in re.findall(r'srcset="([^"]+)"', text):
        refs += [part.split()[0] for part in srcset.split(",")]
    refs += re.findall(r'https://viberes\.app(/assets/[^"\s]+)', text)
    for ref in refs:
        path = ref.split("?")[0].split("#")[0]
        if not path or re.match(r"[a-z]+:", path):
            continue
        # A leading slash is from the site root, anything else from the page.
        base = root if path.startswith("/") else page.parent
        if not (base / path.lstrip("/")).exists():
            missing.add(path)
if missing:
    sys.exit("missing from website/ (see website/README.md):\n  " + "\n  ".join(sorted(missing)))
PY

mkdir -p "$OUT"
rsync -a --exclude README.md --exclude .DS_Store website/ "$OUT/"
echo "$OUT"
