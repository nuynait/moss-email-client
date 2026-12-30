#!/bin/bash
# Hands-on test of the debug build without the screen: runs a step file (App/Mail/UIScript.swift) in a copy of the
# app with its own bundle id and settings, on a copy of the data folder, read-only (-previewOnly), invisible.
#   scripts/ui-test.sh <steps.txt> <out folder> [app arguments...]
# UITEST_DATA (default build/uitest-data) is the data copy; scripts/preview-shot.sh --copy makes the first copy.
set -euo pipefail
cd "$(dirname "$0")/.."
STEPS="$1"; OUT="$2"; shift 2
APP="build/uitest/Build/Products/Debug/MOSS Mail.app"
# UITEST_RELEASE=1: an optimized build (the speed the installed app has), still with the test steps.
[ -n "${UITEST_RELEASE:-}" ] && APP="build/uitest-rel/Build/Products/Release/MOSS Mail.app"
# UITEST_APP: any other build of the test copy (a measurement build, for example).
APP="${UITEST_APP:-$APP}"
DATA="${UITEST_DATA:-$PWD/build/uitest-data}"
[ -x "$APP/Contents/MacOS/MOSS Mail" ] || {
  xcodebuild -project MossMail.xcodeproj -scheme MossMail -configuration Debug -derivedDataPath build/uitest \
    PRODUCT_BUNDLE_IDENTIFIER=com.bite.moss.email.uitest build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
}
mkdir -p "$OUT"; rm -f "$OUT"/*.png "$OUT/state.log"
"$APP/Contents/MacOS/MOSS Mail" -dataFolderPath "$DATA" -previewOnly YES -uiScript "$STEPS" -uiOut "$OUT" "$@" >/dev/null 2>&1 &
pid=$!
for _ in $(seq 1 "${UITEST_TIMEOUT:-240}"); do kill -0 $pid 2>/dev/null || break; sleep 1; done
if kill -0 $pid 2>/dev/null; then kill $pid; echo "timed out" >&2; fi
cat "$OUT/state.log" 2>/dev/null || echo "(no state.log)"
