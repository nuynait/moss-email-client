# Releasing MOSS Mail

For the maintainer. People install MOSS Mail from a disk image once; after that it updates itself (DESIGN.md §43.8).
Every release needs the maintainer's yes: `publish` asks for it.

An agent does a release with the skill [`deploy-moss-mail`](../.claude/skills/deploy-moss-mail/SKILL.md): say "make a
patch release". This page has the same steps by hand, and what is set up once.

## Once, before the first release

`scripts/release.sh check` lists what is still missing.

1. **Bucket.** `https://jerryshan.com/moss-mail`, named in `scripts/release.conf`. The address is built into the app and
   can't change later without a release that moves people over.
2. **Apple.** `xcrun notarytool store-credentials moss-mail --team-id R433PY2TL9` asks for an Apple ID on the team and
   an app-specific password (account.apple.com → Sign-In and Security → App-Specific Passwords).
3. **Update key.** `build/sparkle-2.11.1/bin/generate_keys --account moss-mail` puts it in the Keychain. Then the backup:
   `… generate_keys --account moss-mail -x ~/key.txt`, keep the text in a password manager, delete the file.
   **Without this key no installed copy can be updated again.** It never goes into git.
4. **GitHub.** `gh auth login`, for the tag and the release page.

## A release

1. `scripts/release.sh bump patch` (or `minor`, `major`) raises the version in `project.yml`. Describe the changes in
   `Guide/whats-new.md` under the new heading. The app shows them in Help → What's New and next to a waiting update.
2. Commit and push. Releases are made from a clean `master`.
3. `scripts/release.sh build 1.0.1` runs the tests, builds, signs, lets Apple check the app and the disk image, and
   writes the feed to `build/releases/feed`. Open the disk image and try the app.
4. `scripts/release.sh publish 1.0.1` shows the changes, asks you to type the version, uploads, checks the download,
   tags `v1.0.1` and makes the GitHub release with the disk image. At the end a copy of the version before updates
   itself. If it stops halfway, fix the reason and run it again: what is done stays done.

Running copies look for updates every 6 hours. New people start at `https://jerryshan.com/moss-mail/`; its
button always loads the latest version (`MOSS-Mail.dmg` next to it).

## Pictures for the README and the guide

`docs/images` (README), `Guide/images` (guide, inside the app) and the website's `img` show a made-up mailbox, never real
mail:

1. `cd Core && swift run demo-mailbox <folder> --two` writes the mailbox, with the accounts Work and Personal. README and
   website show the same one, so take all pictures on the same day: dates and counts then agree.
2. `scripts/ui-test.sh <steps> <out>` with `-uiShotScale 2` draws a test copy of the app at twice the size. With
   `CFFIXED_USER_HOME=<home>` and the mailbox at `<home>/MossEmail` the app shows `~/MossEmail`. `-previewAgentText
   scripts/pictures/agent.ansi` puts a captured answer into the agent pane. `-accountLast <account id>` chooses the
   account the app starts with.
   `-dimInactiveSide NO` keeps both sides at full brightness, `-startConfirm <draft id> -startConfirmAgent claude` opens
   an agent's send window, and `-renderMenu <file>` draws the menu bar's menu.
3. `scripts/pictures/frame.swift` cuts and frames them (usage at its top). README and website use WebP
   (`cwebp -q 86`).

## Good to know

Keep `build/releases`: the small updates (a few KB instead of 15 MB) are made from the disk images of earlier versions,
and the `.dSYM` folders make crash reports of a version readable. On a new Mac, copy the bucket into
`build/releases/feed` first.

## If a release is bad

Publish a fixed version with a higher number; copies never go back to a lower one. To stop a bad update from
spreading at once, put back the feed and the download of the version before it, and mark the GitHub release as a
pre-release (`gh release edit v<bad> --prerelease`):

```sh
source scripts/release.conf; to="s3://$BUCKET/$PREFIX"; before=1.0.1
aws s3 cp "build/releases/$before/appcast.xml" "$to/appcast.xml" --cache-control no-cache --content-type application/xml --profile <profile>
aws s3 cp "$to/MOSS-Mail-$before.dmg" "$to/MOSS-Mail.dmg" --cache-control no-cache --metadata-directive REPLACE \
  --content-type application/x-apple-diskimage --profile <profile>
```

## Trying it without Apple or the bucket

`scripts/release.sh build 1.0.1 --dry-run`. The feed address, key, bundle id and folder can be set for a test copy with
`RELEASE_FEED_URL`, `RELEASE_KEY_FILE` + `RELEASE_PUBLIC_KEY`, `RELEASE_BUNDLE_ID`, `RELEASE_BUILD` and `RELEASE_OUT`.
In the copy's settings `testUpdates` lets a made-up mailbox update for real, and `updateQuietSeconds` shortens the wait.
