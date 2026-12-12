#!/bin/zsh
# Fetches the on-device speaker-separation models into Models/speaker-diarization/, once.
# build-app.sh bundles them into the app, so Minutes itself never downloads anything.
#
# Source: https://huggingface.co/FluidInference/speaker-diarization-coreml (CC-BY-4.0; see NOTICE.md there),
# pinned to one revision. Every file is checked against the size and SHA-256 the repository publishes.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="FluidInference/speaker-diarization-coreml"
REV="7eab74f3463c736418d0eb10296261ae581146c9"
DEST="Models/speaker-diarization"
WANT=(Segmentation.mlmodelc FBank.mlmodelc Embedding.mlmodelc PldaRho.mlmodelc plda-parameters.json LICENSE NOTICE.md)

if [[ -f "$DEST/.complete-$REV" ]]; then
  echo "Speaker models already in $DEST"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL "https://huggingface.co/api/models/$REPO/tree/$REV?recursive=true" -o "$TMP/tree.json"

# The list of files to fetch, with their expected size and hash (LFS files carry a SHA-256).
python3 -I - "$TMP/tree.json" "${WANT[@]}" > "$TMP/files.tsv" <<'EOF'
import json, sys
tree = json.load(open(sys.argv[1]))
want = sys.argv[2:]
for item in tree:
    if item.get("type") != "file":
        continue
    path = item["path"]
    if path.split("/")[0] in want:
        sha = (item.get("lfs") or {}).get("oid", "-")
        print(f"{path}\t{item.get('size', 0)}\t{sha}")
EOF

STAGE="$TMP/stage"
mkdir -p "$STAGE"
while IFS=$'\t' read -r file size sha; do
  case "$file" in *..*|/*) echo "Refusing odd path: $file" >&2; exit 1;; esac
  mkdir -p "$STAGE/$(dirname "$file")"
  curl -fsSL "https://huggingface.co/$REPO/resolve/$REV/$file" -o "$STAGE/$file"
  got_size=$(stat -f %z "$STAGE/$file")
  [[ "$got_size" == "$size" ]] || { echo "Size mismatch for $file ($got_size, expected $size)" >&2; exit 1; }
  if [[ "$sha" != "-" ]]; then
    got_sha=$(shasum -a 256 "$STAGE/$file" | cut -d' ' -f1)
    [[ "$got_sha" == "$sha" ]] || { echo "Checksum mismatch for $file" >&2; exit 1; }
  fi
done < "$TMP/files.tsv"

for name in "${WANT[@]}"; do
  [[ -e "$STAGE/$name" ]] || { echo "Missing $name in $REPO@$REV" >&2; exit 1; }
done

rm -rf "$DEST"
mkdir -p "$(dirname "$DEST")"
mv "$STAGE" "$DEST"
touch "$DEST/.complete-$REV"
echo "Fetched $(wc -l < "$TMP/files.tsv" | tr -d ' ') files ($(du -sh "$DEST" | cut -f1)) into $DEST"
