#!/bin/bash
# A build step of the app target: Sparkle's helpers come signed by its project; Apple's notarization wants them signed
# as part of this app. Its XPC services are only for sandboxed apps.
set -euo pipefail
FW="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Frameworks/Sparkle.framework"
[ -d "$FW" ] || exit 0
# Done already, in a build where Xcode copied nothing: signing again would break the app's own seal.
if [ ! -d "$FW/Versions/B/XPCServices" ] && codesign -dvv "$FW/Versions/B/Autoupdate" 2>&1 | grep -q "TeamIdentifier=${DEVELOPMENT_TEAM:-none}"; then exit 0; fi
STAMP="--timestamp=none"; [ "${MOSS_RELEASE:-}" = 1 ] && STAMP="--timestamp"
rm -rf "$FW/XPCServices" "$FW/Versions/B/XPCServices"
for part in Versions/B/Autoupdate Versions/B/Updater.app .; do
  codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime "$STAMP" "$FW/$part" 2>&1 | grep -v 'replacing existing signature' || true
done
codesign --verify --deep --strict "$FW"
