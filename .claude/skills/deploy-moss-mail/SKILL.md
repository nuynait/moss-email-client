---
name: deploy-moss-mail
description: Release a new version of MOSS Mail, the Mac email app, to everyone who has it. Covers the whole way from a bug fix to the update on other Macs - test and commit the change, ask the owner for patch, minor or major, raise the version, write the release notes, build, sign and notarize with Apple, upload the download and the update feed to AWS, make the GitHub release, and check that an installed copy updates itself. Use it whenever the user says "deploy", "release", "ship", "publish the app", "new version", "patch release", "bump the version" or "push an update" about MOSS Mail, also when it is only the end of a request ("fix this bug and release it"), and for questions like "what isn't released yet?", "why didn't my app update?" or "take the last release back". Not for the website jerryshan.com or its MOSS Mail page (that is the publish skill), and not for other apps.
---

# Deploy MOSS Mail

A release reaches every Mac that has MOSS Mail. Copies look for updates every 6 hours, install them by themselves, and
never go back to a lower version. A mistake can only be followed by a higher version, never taken back. That is why the
owner decides about each release, and why the script checks so much.

`scripts/release.sh` does the work. Don't build, sign, upload or tag by hand: it does these in an order that never
leaves people with half a release.

## Before you start

Run everything from the repo. This skill lives in it, also when you opened it through a link:

```sh
cd "$(git -C <the folder of this SKILL.md> rev-parse --show-toplevel)"
git pull --ff-only && git status --short
```

Read `AGENTS.md`, and `owner/README.md` if it is there: the owner's private notes, with where the keys and sign-ins are.
Without that folder you are probably not on the owner's Mac, and a release isn't possible. Changes you didn't make belong
to someone else: leave them alone and ask, because a release takes everything on `master`.

## 1. Make the change

Skip this when the change is already on `master`.

1. Find the cause first. Make the bug happen in a test, or in a test copy of the app with the made-up mailbox
   (`AGENTS.md`, "Hands-on tests"). Never test with real mail, and never send anything.
2. Fix it. What the app should do is in `DESIGN.md`; a decision goes there in the same commit.
3. Run the Core tests (`cd Core && swift test --parallel`). If something on screen changed, look at it in both looks, Mail
   and Terminal, light and dark.
4. Commit (`fix: …`, `feat: …`) and push. Everything pushed is public for good, also the messages: no real names,
   customers or mail.
5. `scripts/install.sh` puts it on the owner's Mac. Say what to try, and let them try it before it goes to everyone.

## 2. Ask which version

See what would go out:

```sh
git fetch --tags; git log --oneline "$(git describe --tags --abbrev=0 --match 'v*')..origin/master"
```

Check that every change you were told about is really in that list. If the version in `project.yml` has no tag
(`git tag -l "v…"`), an earlier release was started and not finished: put the new changes into that version instead of
raising it again.

Tell the owner in plain words what people will notice, recommend one of the three, and ask:

| | when | example |
|---|---|---|
| **patch** 1.0.1 → 1.0.2 | fixes, wording, speed. Nothing new to learn | a button that did nothing works |
| **minor** 1.0.1 → 1.1.0 | something new, or something works differently | several accounts |
| **major** 1.0.1 → 2.0.0 | people have to do something, or can't go on as before | sign in again, a newer macOS |

> This would go to everyone who has MOSS Mail: the search finds old mail again. I'd make it a patch, 1.0.2. Release it?

Their answer is the yes for that one version, so don't ask again before publishing. "Make a patch release" already
answers both. If new changes come in after the yes, ask again.

The yes covers: raising the version, commit and push, Apple's check, the upload, the tag and the GitHub release. It
doesn't cover deleting anything from the bucket, AWS settings, making the repo public or private, or the website.

## 3. Raise the version

```sh
scripts/release.sh check          # all ✓? Otherwise it says what to do
scripts/release.sh bump patch     # or minor, major
```

`bump` changes `project.yml` and adds a heading to `Guide/whats-new.md`. Write under it what is different, for people
who use the app: one bullet for each change they can notice, the name in bold, then a sentence or two. No commit words,
no file names. The app shows this text next to the update, and GitHub on the release page.

```sh
git commit -am "chore(release): 1.0.2" && git push
```

Then open a library of the version before with the new code, in both looks. People update from that, and nothing else
tests it: 1.0.3 almost went out with an invisible page that took every key. It needs the test copy of the app
(`AGENTS.md`, "Hands-on tests"); `$T` is an empty temporary folder:

```sh
git worktree add --detach $T/old "$(git describe --tags --abbrev=0 --match 'v*')"
(cd $T/old/Core && swift run demo-mailbox $T/library)      # one library for each look
UITEST_DATA=$T/library scripts/ui-test.sh <steps> $T/out -look mail -testLibrary YES     # then -look terminal
git worktree remove --force $T/old
```

Take a picture first, answer what it asks, press a few mail keys, and look at the pictures. The mail files have to be the
same before and after.

## 4. Build

```sh
scripts/release.sh build 1.0.2
```

It takes about 5 minutes, most of it Apple's check, so run it in the background. It runs the tests, builds the app, signs
it with the Developer ID certificate, sends app and disk image to Apple, and writes the signed update feed to
`build/releases/feed`. Nothing is public yet.

It must end with `▸ 1.0.2 is in …/build/releases/feed`. The version comes from a clean `master` that is the same as on
GitHub, so commit and push everything first.

## 5. Publish

Only with the owner's yes for exactly this version:

```sh
scripts/release.sh publish 1.0.2 --owner-said-yes
```

It uploads the disk image and then the feed, downloads both again and compares them, tags the commit that was built, and
makes the GitHub release with the disk image. Then a copy of the version before updates itself from the web address,
the way it happens on everyone's Mac.

It must end with `▸ released 1.0.2 …`. If it stops earlier, say so and don't call it released. Fix the reason and run
the same command again: what is done stays done.

## 6. Afterwards

- `scripts/install.sh`: the copy on the owner's Mac is built there and doesn't update itself, so it still has the old
  version number.
- Tell the owner: the version, what people get, the two addresses (`https://jerryshan.com/moss-mail/` and the GitHub
  release), and that other Macs follow within 6 hours, or at once with Settings → General → Check for Updates.
- If the page on the website or its pictures now show something old, say so. Changing it is the `publish` skill, with
  its own yes.

## When it stops

| message | what to do |
|---|---|
| the AWS sign-in has run out | the owner runs `aws login --profile personal` (it opens the browser), then run it again. Don't make access keys instead |
| Apple notarization sign-in ✗ | the owner runs the command that `check` prints; it asks for a password |
| Apple didn't accept … | Apple's log is printed above it. Usually a program inside the app isn't signed: see `scripts/sign-sparkle.sh` and `scripts/embed-tools.sh` |
| Keychain asks to use a key | the owner clicks Allow. You never do |
| no update signing key | stop and tell the owner. Never make a new key: installed copies accept only the old one |
| master isn't the same as on GitHub | someone pushed, or you didn't. Pull, look at what is new, ask again if it changes the release |
| private words, or the push is refused | change the commit itself. Never go around the check |
| … is released, but a copy of … can't update | the release is out. Tell the owner at once, find the reason, and follow with a higher version |

## If a release is bad

Tell the owner right away. A fixed version with a higher number is the way out; the same steps, as a patch. To keep the
bad one from spreading until then, `docs/releasing.md` ("If a release is bad") puts back the feed of the version before.
That changes files that are public, so it needs the owner's yes.

Two things can never be undone, so never do them: restarting the git history (the build number counts the commits, and
copies only take a higher one) and losing the update key.
