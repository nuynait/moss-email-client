#!/bin/bash
# Screenshot the debug build's window without touching the real app or Google (DESIGN.md §41):
#   scripts/preview-shot.sh <out.png> [app arguments…]
# e.g. scripts/preview-shot.sh /tmp/t.png -look mail -appearance dark -startScreen 2 -startThread first
# The window draws from a copy of the data folder (no sign-in files) with -previewOnly: nothing is fetched,
# changed in Gmail, sent or notified; the window is invisible and click-through. Make the copy once with
#   scripts/preview-shot.sh --copy
# PREVIEW_DATA (default ../mm-preview-data, next to this repo) is the copy; PREVIEW_DELAY (default 6) the seconds before
# the shot.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${PREVIEW_DATA:-$(dirname "$PWD")/mm-preview-data}"
if [ "${1:-}" = "--copy" ]; then
  rm -rf "$DATA"; mkdir -p "$DATA"
  rsync -a --exclude 'auth/' --exclude 'clients/' --exclude 'index.sqlite*' --exclude 'tmp/' \
    --exclude '/.Spotlight-V100' --exclude '/.fseventsd' --exclude '/.DocumentRevisions-V100' \
    --exclude '/.TemporaryItems' --exclude '/.Trashes' "$HOME/MossEmail/" "$DATA/"
  sqlite3 "$HOME/MossEmail/index.sqlite" ".backup '$DATA/index.sqlite'"
  echo "copied to $DATA"; exit 0
fi
OUT="$1"; shift
APP="build/debug/Build/Products/Debug/MOSS Mail.app/Contents/MacOS/MOSS Mail"
[ -x "$APP" ] || { echo "build the debug app first" >&2; exit 1; }
[ -f "$DATA/.moss-email-root.json" ] || { echo "no preview data at $DATA: run $0 --copy" >&2; exit 1; }
rm -f "$OUT"
"$APP" -dataFolderPath "$DATA" -previewOnly YES -shot "$OUT" -shotQuit YES -shotDelay "${PREVIEW_DELAY:-6}" "$@" >/dev/null 2>&1 &
pid=$!
for _ in $(seq 1 40); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null || true
[ -f "$OUT" ] && echo "$OUT" || { echo "no screenshot" >&2; exit 1; }
