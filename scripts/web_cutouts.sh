#!/usr/bin/env bash
# Product cut-outs for marracat.com's phone homepage (web/server/mobile-home.js),
# nightly from scripts/refresh_ml.sh: the website can't cut a product out of
# its photo the way the iPhone app does, so this Mac does it ahead of time.
#
#   scripts/web_cutouts.sh            # judge new candidates, publish
#   CUTOUTS_NO_PUBLISH=1 scripts/web_cutouts.sh   # judge only (build/web-cutouts/)
#
# 1. the products the page could show (marracat.com/api/mobile-home/candidates)
# 2. each photo not judged before goes through Vision with the app's own
#    LiftCheck (scripts/web_cutouts/main.swift); one that doesn't cut cleanly
#    is remembered and shown whole on the page
# 3. clean cuts become WebP (transparent) and go to the droplet's
#    /var/www/marracat-catalog/cutouts/, the list of them (index.json) last
set -euo pipefail
cd "$(dirname "$0")/.."
HOST="${CATALOG_HOST_SSH:-root@167.71.170.219}"
BASE="${MOBILE_HOME_BASE:-https://marracat.com}"
DEST=/var/www/marracat-catalog/cutouts
WORK=build/web-cutouts
TOOL=build/web_cutouts
mkdir -p "$WORK/webp"

# The tool, rebuilt when its source or the app's rule changes.
if [[ ! -x $TOOL || scripts/web_cutouts/main.swift -nt $TOOL || Marracat/Views/LiftCheck.swift -nt $TOOL ]]; then
  xcrun swiftc -O -o "$TOOL" scripts/web_cutouts/main.swift Marracat/Views/LiftCheck.swift
fi

curl -fsS --compressed --max-time 120 "$BASE/api/mobile-home/candidates" | python3 -c '
import json, re, sys
for p in json.load(sys.stdin)["products"]:
    name, image = p.get("name", ""), p.get("image", "")
    if re.fullmatch(r"[0-9a-f]{16}", name) and image.startswith("https://") and "\t" not in image and "\n" not in image:
        print(f"{name}\t{image}")' > "$WORK/candidates.tsv"
echo "candidates: $(wc -l < "$WORK/candidates.tsv" | tr -d ' ')"

nice -n 10 "$TOOL" "$WORK/candidates.tsv" "$WORK/judged"

for png in "$WORK"/judged/*.png; do
  [[ -e $png ]] || continue
  webp="$WORK/webp/$(basename "$png" .png).webp"
  [[ -s $webp ]] || cwebp -quiet -q 82 -alpha_q 90 "$png" -o "$webp"
done
python3 - "$WORK" <<'PY'
import json, pathlib, sys
work = pathlib.Path(sys.argv[1])
names = sorted(p.stem for p in (work / "webp").glob("*.webp") if p.stat().st_size > 0)
(work / "index.json").write_text(json.dumps({"cut": names}, separators=(",", ":")))
print(f"cut-outs ready: {len(names)}")
PY

[[ "${CUTOUTS_NO_PUBLISH:-0}" == 1 ]] && exit 0
ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" "install -d -m 755 $DEST"
# Real rsync (Homebrew's; see scripts/pull_catalog.sh): only new files go up.
/opt/homebrew/opt/rsync/bin/rsync -rt --ignore-existing --chmod=F644 -e "ssh -o BatchMode=yes -o ConnectTimeout=20" \
  "$WORK"/webp/ "$HOST:$DEST/"
scp -q "$WORK/index.json" "$HOST:$DEST/index.json.tmp"
ssh -o BatchMode=yes "$HOST" "chmod 644 $DEST/index.json.tmp && mv $DEST/index.json.tmp $DEST/index.json"
echo "published to $DEST"
