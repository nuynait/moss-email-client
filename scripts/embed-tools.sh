#!/bin/bash
# A build step of the app target: puts tmux, agent-browser and Neovim (scripts/vendor.sh) into the app and signs them with
# the app's own identity. Contents/Helpers/tmux and agent-browser; Contents/Resources/nvim (Neovim finds its runtime files next to its binary);
# Contents/Resources/Licenses. Runs again only when the tools changed.
set -euo pipefail
cd "$SRCROOT"
APP="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
SRC="$SRCROOT/build/vendor"
scripts/vendor.sh
mkdir -p "$APP/Helpers" "$APP/Resources"
rsync -a "$SRC/tmux/tmux" "$APP/Helpers/tmux"
rsync -a "$SRC/agent-browser/agent-browser" "$APP/Helpers/agent-browser"
rsync -a --delete "$SRC/nvim/" "$APP/Resources/nvim/"
# Every license the app shows (App/Licenses.swift): the tools' own, and those kept in the repo.
rsync -a "$SRC/licenses/" "$SRCROOT/Licenses/" "$APP/Resources/Licenses/"
rsync -a "$SRCROOT/Skills/agent-browser/LICENSE" "$APP/Resources/Licenses/agent-browser.txt"
rsync -a "$SRCROOT/App/Resources/Fonts/IBM-Plex-OFL.txt" "$APP/Resources/Licenses/ibm-plex.txt"
ID="${EXPANDED_CODE_SIGN_IDENTITY:--}"
# Apple's time stamp needs the network; only a release asks for it (scripts/release.sh).
STAMP="--timestamp=none"; [ "${MOSS_RELEASE:-}" = 1 ] && STAMP="--timestamp"
sign() { codesign --force --sign "$ID" --options runtime "$STAMP" "$@" 2>&1 | grep -v 'replacing existing signature' || true; }
sign --identifier com.bite.moss.email.tmux "$APP/Helpers/tmux"
sign --identifier com.bite.moss.email.agent-browser "$APP/Helpers/agent-browser"
find "$APP/Resources/nvim" -name '*.so' -print0 | while IFS= read -r -d '' f; do sign "$f"; done
# LuaJIT writes machine code while it runs, which the hardened runtime allows only with this entitlement.
sign --identifier com.bite.moss.email.nvim --entitlements "$SRCROOT/scripts/nvim.entitlements" "$APP/Resources/nvim/bin/nvim"
codesign --verify --strict "$APP/Helpers/tmux" "$APP/Helpers/agent-browser" "$APP/Resources/nvim/bin/nvim"
touch "$DERIVED_FILE_DIR/embed-tools.stamp"
