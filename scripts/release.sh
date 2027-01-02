#!/bin/bash
# Makes and publishes a MOSS Mail release (DESIGN.md §43.8, steps in docs/releasing.md and the skill deploy-moss-mail).
#
#   scripts/release.sh check              what is set up and what is missing
#   scripts/release.sh bump patch         the next version (patch, minor or major): project.yml and a heading for its notes
#   scripts/release.sh build 1.0.1        build, sign, notarize, disk image, update feed → build/releases
#   scripts/release.sh build 1.0.1 --dry-run   the same without Apple (nothing in it can be published)
#   scripts/release.sh publish 1.0.1      download address, tag and GitHub release; then a copy of the version before
#                                         updates itself. Can be run again if it stopped halfway
#
# Every release needs the owner's yes: `publish` asks for it at a terminal. An agent asks the owner itself, for exactly
# this version, and passes --owner-said-yes only after that.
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
  [ -x "$TOOLS/bin/generate_appcast" ] && [ -d "$TOOLS/Sparkle.framework" ] && return
  say "getting Sparkle's release tools $SPARKLE_V"
  local t; t="$(mktemp -d)"
  curl -fsSL --retry 3 -o "$t/s.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_V/Sparkle-$SPARKLE_V.tar.xz"
  [ "$(shasum -a 256 "$t/s.tar.xz" | cut -d' ' -f1)" = "$SPARKLE_SHA" ] || die "Sparkle's download doesn't match its checksum"
  mkdir -p "$t/x" "$TOOLS" && tar -xJf "$t/s.tar.xz" -C "$t/x" && cp -R "$t/x/bin" "$t/x/Sparkle.framework" "$TOOLS/" && rm -rf "$t"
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
  gh release list --limit 1 >/dev/null 2>&1 && ok "GitHub sign-in" || no "GitHub sign-in" "gh auth login"
  return $bad
}

# The version this code is, in project.yml: the last release, or the next one once `bump` ran.
version() { sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml; }

bump() {
  local now next a b c last
  now="$(version)"; IFS=. read -r a b c <<<"$now"
  case "$1" in
    patch) next="$a.$b.$((c + 1))" ;;
    minor) next="$a.$((b + 1)).0" ;;
    major) next="$((a + 1)).0.0" ;;
    *) die "patch, minor or major?" ;;
  esac
  git fetch -q --tags origin
  git rev-parse -q --verify "refs/tags/v$now" >/dev/null || say "note: $now was never released"
  sed -i '' "s/^\( *MARKETING_VERSION: \)\"$now\"\$/\1\"$next\"/" project.yml
  [ "$(version)" = "$next" ] || die "project.yml still says $(version)"
  xcodegen generate >/dev/null
  NEXT="$next" perl -0pi -e 's/^(?=## )/## $ENV{NEXT}\n\n/m' Guide/whats-new.md
  say "$now → $next. Say what changed under \"## $next\" in Guide/whats-new.md. Commits since the last release:"
  last="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)"
  git log --oneline "${last:+$last..}HEAD"
}

# The version's part of Guide/whats-new.md, without its heading.
notes() { awk -v v="## $1" '$0 == v {on=1; next} /^## / {on=0} on' "${RELEASE_NOTES:-Guide/whats-new.md}" | sed -e '/./,$!d'; }

# Every part another Mac needs, by name: a build step that was skipped shows here.
verify_parts() {
  local p
  for p in "MacOS/MOSS Mail" Helpers/mossmail Helpers/tmux Helpers/agent-browser Resources/nvim/bin/nvim Resources/nvim/share/nvim/runtime/syntax/syntax.vim \
    Frameworks/Sparkle.framework/Versions/B/Autoupdate Frameworks/Sparkle.framework/Versions/B/Updater.app Resources/AppIcon.icns \
    Resources/Guide/guide.md Resources/Guide/whats-new.md Resources/Fonts Resources/Licenses/sparkle.txt Resources/Licenses/tmux.txt \
    Resources/Skills Resources/AgentSkills/gmail/SKILL.md; do
    [ -e "$1/Contents/$p" ] || die "missing in the app: $p"
  done
  # Test texts and paths of the Mac it was built on don't belong in it. (Neovim and agent-browser are their projects' own
  # builds, checked against a pinned checksum.)
  local words='/Users/[a-z]'; [ ! -f owner/app-words ] || words="$words|$(cat owner/app-words)"
  ! LC_ALL=C /usr/bin/grep -rlaE "$words" "$1/Contents" --exclude-dir=nvim --exclude=agent-browser || die "private words in the files above"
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
    [ "$(version)" = "$v" ] || die "project.yml says $(version), not $v (scripts/release.sh bump patch|minor|major)"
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
  git rev-parse HEAD >"$dir/commit"   # what `publish` tags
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

# The newest version made before $1 whose app is still here.
version_before() {
  { /bin/ls -d "$OUT"/*/"MOSS Mail.app" 2>/dev/null | sed -e 's|/MOSS Mail.app$||' -e 's|.*/||'; echo "$1"; } \
    | sort -uV | awk -v v="$1" '$0 == v {print last} {last = $0}'
}

# A copy of the version before updates itself from the web address, as on everybody's Mac.
try_update() {
  local v="$1" prev t got id=com.bite.moss.email checked
  prev="$(version_before "$v")"
  [ -n "$prev" ] || { say "no earlier version here to try the update with"; return; }
  say "a copy of $prev updates itself"
  t="$(mktemp -d)"
  ditto "$OUT/$prev/MOSS Mail.app" "$t/MOSS Mail.app"
  swiftc -swift-version 5 -suppress-warnings -F "$TOOLS" -framework Sparkle -Xlinker -rpath -Xlinker "$TOOLS" scripts/try-update.swift -o "$t/try-update"
  checked="$(defaults read $id SULastCheckTime 2>/dev/null || true)"
  "$t/try-update" "$t/MOSS Mail.app" | sed 's/^/    /' || die "$v is released, but a copy of $prev can't update to it"
  # Sparkle notes the check in the settings that the app on this Mac has too.
  [ -n "$checked" ] || defaults delete $id SULastCheckTime 2>/dev/null || true
  for _ in $(seq 1 60); do
    got="$(plutil -extract CFBundleShortVersionString raw "$t/MOSS Mail.app/Contents/Info.plist" 2>/dev/null || true)"
    [ "$got" = "$v" ] && break; sleep 0.5
  done
  [ "$got" = "$v" ] && codesign --verify --deep --strict "$t/MOSS Mail.app" || die "$v is released, but a copy of $prev is still ${got:-broken} after the update"
  rm -rf "$t"
}

publish() {
  local v="$1" dir="$OUT/$1" dmg="MOSS-Mail-$1.dmg" to="s3://$BUCKET/$PREFIX" typed t
  [ -n "$YES" ] || [ -t 0 ] || die "ask the owner first, for exactly $v. After their yes: scripts/release.sh publish $v --owner-said-yes"
  [ -n "$BUCKET" ] && [ -n "$PUBLIC_URL" ] || die "fill in scripts/release.conf"
  [ -f "$OUT/feed/$dmg" ] && [ -f "$dir/commit" ] || die "build $v first"
  ! /bin/ls "$OUT"/*/dry-run >/dev/null 2>&1 || die "build/releases has a dry run in it: delete build/releases and build again"
  xcrun stapler validate -q "$OUT/feed/$dmg" || die "the disk image isn't notarized"
  aws_ s3 ls "s3://$BUCKET/$PREFIX/" >/dev/null || die "the AWS sign-in has run out: aws login --profile ${AWS_PROFILES##* }"
  gh release list --limit 1 >/dev/null || die "GitHub isn't signed in: gh auth login"
  tools
  echo; notes "$v"; echo
  if [ -z "$YES" ]; then
    read -r -p "Everyone with MOSS Mail gets $v. Type $v to release it: " typed
    [ "$typed" = "$v" ] || die "not released"
  fi
  say "uploading"
  # The feed goes last: a copy that sees the new version can already download it.
  aws_ s3 sync "$OUT/feed" "$to" --exclude '*' --include '*.dmg' --include '*.delta' --cache-control 'public,max-age=31536000,immutable' --no-progress
  aws_ s3 cp "$to/$dmg" "$to/MOSS-Mail.dmg" --cache-control 'no-cache' --metadata-directive REPLACE --content-type application/x-apple-diskimage --no-progress
  aws_ s3 cp "$OUT/feed/appcast.xml" "$to/appcast.xml" --cache-control 'no-cache' --content-type application/xml --no-progress
  say "checking the download as everybody gets it"
  t="$(mktemp -d)"
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "$t/a.dmg" "$PUBLIC_URL/MOSS-Mail.dmg"
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "$t/a.xml" "$PUBLIC_URL/appcast.xml"
  cmp -s "$t/a.dmg" "$OUT/feed/$dmg" && cmp -s "$t/a.xml" "$OUT/feed/appcast.xml" || die "what the web address serves isn't what was built"
  say "GitHub"
  git rev-parse -q --verify "refs/tags/v$v" >/dev/null || git tag -a "v$v" "$(cat "$dir/commit")" -m "MOSS Mail $v"
  git push -q origin "v$v"
  if ! gh release view "v$v" >/dev/null 2>&1; then
    { notes "$v"; printf '\n---\n\nFor Macs with Apple silicon and macOS 26. An installed MOSS Mail updates itself. New here? Start at %s/ · [What came in earlier versions](https://github.com/%s/blob/v%s/Guide/whats-new.md)\n' \
        "$PUBLIC_URL" "$(gh repo view --json nameWithOwner -q .nameWithOwner)" "$v"; } >"$t/notes.md"
    gh release create "v$v" "$OUT/feed/$dmg" --verify-tag --latest --title "MOSS Mail $v" --notes-file "$t/notes.md" >/dev/null
  fi
  [ "$(gh release view "v$v" --json isDraft,assets -q '"\(.isDraft) \(.assets[0].size)"')" = "false $(stat -f %z "$OUT/feed/$dmg")" ] \
    || die "GitHub's release isn't complete: delete it there (not the tag) and run publish again"
  rm -rf "$t"
  try_update "$v"
  say "released $v · $PUBLIC_URL/MOSS-Mail.dmg · $(gh release view "v$v" --json url -q .url)"
  [ "$(gh repo view --json visibility -q .visibility)" = PUBLIC ] || say "note: the GitHub repo is private, so nobody else sees the release there"
}

DRY=""; YES=""
for a in "$@"; do case "$a" in --dry-run) DRY=1 ;; --owner-said-yes) YES=1 ;; esac; done
case "${1:-}" in
  check) check ;;
  bump) bump "${2:-}" ;;
  build) build "${2:?a version}" ;;
  publish) publish "${2:?a version}" ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
