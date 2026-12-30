#!/bin/bash
# scripts/dmg/make.sh <MOSS Mail.app> <out.dmg> [signing identity]: the disk image with its window ("Drag MOSS Mail to
# Applications"). It is also what an update downloads.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$1"; OUT="$2"; ID="${3:-}"
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
ditto "$APP" "$ROOT/MOSS Mail.app"
ln -s /Applications "$ROOT/Applications"
mkdir "$ROOT/.background"
cp "$HERE/background.tiff" "$ROOT/.background/background.tiff"
[ -f "$HERE/DS_Store" ] && cp "$HERE/DS_Store" "$ROOT/.DS_Store"
rm -f "$OUT"
# LZMA: the smallest download; every supported macOS reads it.
hdiutil create -quiet -volname "MOSS Mail" -srcfolder "$ROOT" -fs HFS+ -format "${DMG_FORMAT:-ULMO}" "$OUT"
if [ -n "$ID" ]; then codesign --force --sign "$ID" --timestamp "$OUT"; fi
