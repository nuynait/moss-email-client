#!/bin/bash
# Build MOSS Mail (Release, Developer ID) and install it:
#   "/Applications/MOSS Mail.app"         the app (internal disk)
#   ~/Local/bin/mossmail -> the CLI inside the app, so it works while the data folder's disk is unplugged
# A running copy is quit first and started again afterwards. The copy from before the rename
# (/Applications/MossMail.app, the same app) is replaced.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
xcodebuild -project MossMail.xcodeproj -scheme MossMail -configuration Release -derivedDataPath build/release \
  build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
APP="build/release/Build/Products/Release/MOSS Mail.app"
DEST="/Applications/MOSS Mail.app"
[ -x "$APP/Contents/Helpers/mossmail" ] || { echo "build failed: $APP" >&2; exit 1; }
codesign --verify --deep --strict "$APP"
was_running=0
# Matched by path: pgrep -x does not match a process name with a space in it.
running() { pgrep -f '^/Applications/(MOSS Mail|MossMail)\.app/Contents/MacOS/' >/dev/null; }
if running; then
  was_running=1
  # By path, so it also quits a copy from before the bundle id changed.
  for old in "$DEST" /Applications/MossMail.app; do
    [ -d "$old" ] && osascript -e "tell application \"$old\" to quit" >/dev/null 2>&1 || true
  done
  for _ in 1 2 3 4 5; do running || break; sleep 1; done
  running && pkill -f '^/Applications/(MOSS Mail|MossMail)\.app/Contents/MacOS/' || true
  sleep 1
fi
rm -rf /Applications/MossMail.app "$DEST"
ditto "$APP" "$DEST"
mkdir -p "$HOME/Local/bin"
ln -sfn "$DEST/Contents/Helpers/mossmail" "$HOME/Local/bin/mossmail"
echo "installed $DEST; ~/Local/bin/mossmail -> $(readlink "$HOME/Local/bin/mossmail")"
[ $was_running = 1 ] && open -g "$DEST"
exit 0
