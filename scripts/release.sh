#!/bin/bash
# Makes and publishes a MOSS Mail release (DESIGN.md §43.8, steps in docs/releasing.md).
#
#   scripts/release.sh check              what is set up and what is missing
#   scripts/release.sh build 1.0.1        build, sign, notarize, disk image, update feed → build/releases
#   scripts/release.sh build 1.0.1 --dry-run   the same without Apple (nothing in it can be published)
#   scripts/release.sh publish 1.0.1      upload, after you type the version; then checks the download
#
# Every release needs the owner's yes: `publish` runs only at a terminal and asks.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.conf
SPARKLE_V=2.11.1
SPARKLE_SHA=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
IDENTITY="${RELEASE_IDENTITY:-Developer ID Application: Bite Inc (R433PY2TL9)}"
TEAM=R433PY2TL9
OUT="${RELEASE_OUT:-$PWD/build/releases}"      # feed/ is what the bucket holds; <version>/ keeps the app and its symbols
TOOLS="$PWD/build/sparkle-$SPARKLE_V"
FEED_URL="${RELEASE_FEED_URL:-${PUBLIC_URL:+$PUBLIC_URL/appcast.xml}}"
aws_() {
  local p
  if [ -z "${AWS_USED:-}" ]; then
    for p in $AWS_PROFILES; do aws s3 ls "s3://$BUCKET/$PREFIX/" --profile "$p" >/dev/null 2>&1 && { AWS_USED=$p; break; }; done
  fi
  [ -n "${AWS_USED:-}" ] || return 1
  aws --profile "$AWS_USED" "$@"
}
die() { echo "✗ $*" >&2; exit 1; }
say() { echo "▸ $*"; }

tools() {
  [ -x "$TOOLS/bin/generate_appcast" ] && return
  say "getting Sparkle's release tools $SPARKLE_V"
  local t; t="$(mktemp -d)"
  curl -fsSL --retry 3 -o "$t/s.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_V/Sparkle-$SPARKLE_V.tar.xz"
  [ "$(shasum -a 256 "$t/s.tar.xz" | cut -d' ' -f1)" = "$SPARKLE_SHA" ] || die "Sparkle's download doesn't match its checksum"
  mkdir -p "$t/x" "$TOOLS" && tar -xJf "$t/s.tar.xz" -C "$t/x" && cp -R "$t/x/bin" "$TOOLS/" && rm -rf "$t"
}

# The public half of the update key. RELEASE_KEY_FILE (tests only) is a key file instead of the Keychain.
# Nothing when there is no key: generate_keys prints its error where the key would be.
public_key() {
  { if [ -n "${RELEASE_PUBLIC_KEY:-}" ]; then echo "$RELEASE_PUBLIC_KEY"; else "$TOOLS/bin/generate_keys" --account "$KEY_ACCOUNT" -p 2>/dev/null; fi; } \
    | grep -xE '[A-Za-z0-9+/]{43}=' || true
}
if [ -n "${RELEASE_KEY_FILE:-}" ]; then KEY_ARGS=(--ed-key-file "$RELEASE_KEY_FILE"); else KEY_ARGS=(--account "$KEY_ACCOUNT"); fi

check() {
  tools
  local bad=0
  ok() { echo "✓ $1"; }; no() { echo "✗ $1"; echo "    $2"; bad=1; }
  security find-identity -v -p codesigning | grep -qF "$IDENTITY" && ok "signing certificate" || no "signing certificate" "the Developer ID certificate isn't in the Keychain"
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 && ok "Apple notarization sign-in" \
    || no "Apple notarization sign-in" "xcrun notarytool store-credentials $NOTARY_PROFILE --team-id $TEAM"
  [ -n "$(public_key || true)" ] && ok "update signing key" || no "update signing key" "$TOOLS/bin/generate_keys --account $KEY_ACCOUNT   (then back it up, see docs/releasing.md)"
  if [ -n "$BUCKET" ] && [ -n "$PUBLIC_URL" ]; then
    ok "bucket named in scripts/release.conf"
    aws_ s3 ls "s3://$BUCKET/$PREFIX/" >/dev/null 2>&1 && ok "bucket can be read with your AWS sign-in" || no "bucket can be read with your AWS sign-in" "aws login --profile ${AWS_PROFILES##* }"
  else no "bucket" "fill in BUCKET and PUBLIC_URL in scripts/release.conf"; fi
  return $bad
}

# The version's part of Guide/whats-new.md, without its heading.
notes() { awk -v v="## $1" '$0 == v {on=1; next} /^## / {on=0} on' "${RELEASE_NOTES:-Guide/whats-new.md}" | sed -e '/./,$!d'; }

# Every part another Mac needs, by name: a build step that was skipped shows here.
verify_parts() {
  local p
  for p in "MacOS/MOSS Mail" Helpers/mossmail Helpers/tmux Resources/nvim/bin/nvim Resources/nvim/share/nvim/runtime/syntax/syntax.vim \
    Frameworks/Sparkle.framework/Versions/B/Autoupdate Frameworks/Sparkle.framework/Versions/B/Updater.app Resources/AppIcon.icns \
    Resources/Guide/guide.md Resources/Guide/whats-new.md Resources/Fonts Resources/Licenses/sparkle.txt Resources/Licenses/tmux.txt \
    Resources/Skills Resources/AgentSkills/gmail/SKILL.md; do
    [ -e "$1/Contents/$p" ] || die "missing in the app: $p"
  done
  # Test texts and paths of the Mac it was built on don't belong in it.
  local words='/Users/[a-z]'; [ ! -f owner/app-words ] || words="$words|$(cat owner/app-words)"
  ! LC_ALL=C /usr/bin/grep -rlaE "$words" "$1/Contents" --exclude-dir=nvim || die "private words in the files above"
  [ "$("$1/Contents/Helpers/mossmail" version)" = "mossmail $2" ] || die "mossmail doesn't say it is version $2"
}

# Everything Apple refuses, found here in a second instead of there after minutes.
verify_signing() {
  local app="$1" n=0 f info
  codesign --verify --deep --strict "$app"
  while IFS= read -r -d '' f; do
    file -b "$f" | grep -q 'Mach-O' || continue
    n=$((n + 1)); info="$(codesign -dvv "$f" 2>&1)"
    grep -q "TeamIdentifier=$TEAM" <<<"$info" || die "not signed by us: ${f#"$app"/}"
    case "$f" in *.so) ;; *) grep -q 'flags=.*runtime' <<<"$info" || die "no hardened runtime: ${f#"$app"/}";; esac
    [ -n "$DRY" ] || grep -q '^Timestamp=' <<<"$info" || die "no secure timestamp: ${f#"$app"/}"
    codesign -d --entitlements - "$f" 2>/dev/null | grep -q 'get-task-allow' && die "a debug entitlement: ${f#"$app"/}"
  done < <(find "$app" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0)
  say "$n programs inside, all signed by us"
}

notarize() {
  local r; r="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
  [ "$(plutil -extract status raw -o - - <<<"$r")" = Accepted ] || {
    xcrun notarytool log "$(plutil -extract id raw -o - - <<<"$r")" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    die "Apple didn't accept $(basename "$1")"
  }
}

# The update feed: small updates from the versions before, signed notes, and a signature of its own.
feed() {
  local v="$1" dir="$2" xml="$OUT/feed/appcast.xml"
  # The same version built again before it was released: the build before leaves the feed.
  [ ! -f "$xml" ] || V="$v" perl -0pi -e 's{\s*<item>(?:(?!</item>).)*?<sparkle:shortVersionString>\Q$ENV{V}\E<.*?</item>}{}gs' "$xml"
  "$TOOLS/bin/generate_appcast" "${KEY_ARGS[@]}" --embed-release-notes --maximum-deltas 3 --download-url-prefix "${FEED_URL%/*}/" \
    -o "$xml" "$OUT/feed" >"$dir/appcast.log" 2>&1 || { tail -5 "$dir/appcast.log" >&2; die "the feed wasn't made"; }
  [ "$(grep -c "<sparkle:shortVersionString>$v<" "$xml")" = 1 ] || die "the feed doesn't have $v exactly once"
}

build() {
  local v="$1" n dir="$OUT/$1" key derived="$PWD/build/release-app"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "a version looks like 1.0.1"
  [ -n "$(notes "$v")" ] || die "Guide/whats-new.md has no text under \"## $v\""
  [ -n "$FEED_URL" ] || die "fill in PUBLIC_URL in scripts/release.conf"
  if [ -z "$DRY" ]; then
    [ "$(git branch --show-current)" = master ] || die "releases are made from master"
    [ -z "$(git status --porcelain)" ] || die "there are changes that aren't committed"
    git fetch -q origin master; [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/master)" ] || die "master isn't the same as on GitHub"
    ! git rev-parse -q --verify "refs/tags/v$v" >/dev/null || die "v$v is already released"
  fi
  tools
  key="$(public_key)"; [ -n "$key" ] || die "no update signing key (scripts/release.sh check)"
  n="${RELEASE_BUILD:-$(git rev-list --count HEAD)}"   # grows with every commit; Sparkle compares it
  say "building $v ($n)"
  rm -rf "$dir"; mkdir -p "$dir" "$OUT/feed"
  xcodegen generate >/dev/null
  [ -n "$DRY" ] || ( cd Core && swift test 2>&1 | grep -E 'Executed .* tests' | tail -1 | grep -q ' 0 failures' ) || die "the Core tests fail"
  # Put together anew, so nothing of an earlier build stays in it (what is compiled is kept).
  rm -rf "$derived/Build/Products/Release/MOSS Mail.app" "$derived/Build/Products/Release/MOSS Mail.app.dSYM"
  local extra=(CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO DEPLOYMENT_POSTPROCESSING=YES)
  [ -n "$DRY" ] || extra+=(MOSS_RELEASE=1 OTHER_CODE_SIGN_FLAGS=--timestamp)
  [ -z "${RELEASE_BUNDLE_ID:-}" ] || extra+=("PRODUCT_BUNDLE_IDENTIFIER=$RELEASE_BUNDLE_ID")
  xcodebuild -project MossMail.xcodeproj -scheme MossMail -configuration Release -derivedDataPath "$derived" \
    MARKETING_VERSION="$v" CURRENT_PROJECT_VERSION="$n" MOSS_FEED_URL="$FEED_URL" MOSS_UPDATE_KEY="$key" \
    "${extra[@]}" build >"$dir/build.log" 2>&1 \
    || { grep -E 'error:' "$dir/build.log" | head >&2; die "the build failed ($dir/build.log)"; }
  ditto "$derived/Build/Products/Release/MOSS Mail.app" "$dir/MOSS Mail.app"
  # Crash reports of this version are readable only with these.
  /bin/ls -d "$derived"/Build/Products/Release/*.dSYM >/dev/null 2>&1 && cp -R "$derived"/Build/Products/Release/*.dSYM "$dir/"
  verify_parts "$dir/MOSS Mail.app" "$v"
  verify_signing "$dir/MOSS Mail.app"
  if [ -z "$DRY" ]; then
    say "Apple checks the app"
    ditto -c -k --keepParent "$dir/MOSS Mail.app" "$dir/app.zip"
    notarize "$dir/app.zip"; rm "$dir/app.zip"
    xcrun stapler staple -q "$dir/MOSS Mail.app"
  fi
  say "disk image"
  local dmg="$OUT/feed/MOSS-Mail-$v.dmg"
  scripts/dmg/make.sh "$dir/MOSS Mail.app" "$dmg" "$([ -n "$DRY" ] || echo "$IDENTITY")"
  if [ -z "$DRY" ]; then
    say "Apple checks the disk image"
    notarize "$dmg"; xcrun stapler staple -q "$dmg"
    spctl --assess --type open --context context:primary-signature "$dmg" || die "Gatekeeper refuses the disk image"
  fi
  notes "$v" >"$OUT/feed/MOSS-Mail-$v.md"
  say "update feed"
  feed "$v" "$dir"
  cp "$OUT/feed/appcast.xml" "$dir/"   # to go back to, if the next version is bad
  [ -z "$DRY" ] || touch "$dir/dry-run"
  say "$v is in $OUT/feed ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
}

publish() {
  local v="$1" dir="$OUT/$1" dmg="MOSS-Mail-$1.dmg" to="s3://$BUCKET/$PREFIX" typed
  [ -t 0 ] || die "publish asks before it uploads: run it yourself in a terminal"
  [ -n "$BUCKET" ] && [ -n "$PUBLIC_URL" ] || die "fill in scripts/release.conf"
  [ -f "$OUT/feed/$dmg" ] || die "build $v first"
  ! /bin/ls "$OUT"/*/dry-run >/dev/null 2>&1 || die "build/releases has a dry run in it: delete build/releases and build again"
  xcrun stapler validate -q "$OUT/feed/$dmg" || die "the disk image isn't notarized"
  echo; notes "$v"; echo
  read -r -p "Everyone with MOSS Mail gets $v. Type $v to release it: " typed
  [ "$typed" = "$v" ] || die "not released"
  # The feed goes last: a copy that sees the new version can already download it.
  aws_ s3 sync "$OUT/feed" "$to" --exclude '*' --include '*.dmg' --include '*.delta' --cache-control 'public,max-age=31536000,immutable'
  aws_ s3 cp "$to/$dmg" "$to/MOSS-Mail.dmg" --cache-control 'no-cache' --metadata-directive REPLACE --content-type application/x-apple-diskimage
  aws_ s3 cp "$OUT/feed/appcast.xml" "$to/appcast.xml" --cache-control 'no-cache' --content-type application/xml
  say "checking the download as everybody gets it"
  local t; t="$(mktemp -d)"
  curl -fsSL -o "$t/a.dmg" "$PUBLIC_URL/MOSS-Mail.dmg"; curl -fsSL -o "$t/a.xml" "$PUBLIC_URL/appcast.xml"
  cmp -s "$t/a.dmg" "$OUT/feed/$dmg" && cmp -s "$t/a.xml" "$OUT/feed/appcast.xml" || die "what the web address serves isn't what was built"
  rm -rf "$t"
  git tag -a "v$v" -m "MOSS Mail $v" && git push -q origin "v$v"
  say "released $v · $PUBLIC_URL/MOSS-Mail.dmg"
}

DRY=""; for a in "$@"; do if [ "$a" = --dry-run ]; then DRY=1; fi; done
case "${1:-}" in
  check) check ;;
  build) build "${2:?a version}" ;;
  publish) publish "${2:?a version}" ;;
  *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
