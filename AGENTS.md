# Agent instructions — MOSS Mail

`CLAUDE.md`, `CODEX.md` and `GEMINI.md` are symlinks to this file. Claude Code,
Codex and Antigravity (`agy`, which reads `AGENTS.md`) all follow it. Edit this
file only, never a link. If there is an `owner/README.md`, read it too: rules for the
owner's own Mac, which are not part of the public repo.

## What this is

A native macOS Gmail client. It is completely keyboard-driven, it keeps the
status and the reply deadline of every tracked thread on its own, it shares
drafts with agent sessions through files, and it runs its own Claude Code,
Codex and Antigravity sessions beside a thread.

**Read `DESIGN.md` before any change.** It is the product spec: features,
screens, the keyboard map, the data-folder layout and the contracts with the
agent skills. If code and `DESIGN.md` disagree, ask; do not silently change
either one. A decision goes into `DESIGN.md` in the same commit as the code
that follows it.

## Build, run, test

| What | Command |
|---|---|
| Core tests | `cd Core && swift test` |
| Generate the Xcode project | `xcodegen generate` (after editing `project.yml`; the `.xcodeproj` is committed) |
| Debug build | `xcodebuild -project MossMail.xcodeproj -scheme MossMail -configuration Debug -derivedDataPath build/debug build` |
| Debug build without a signing certificate | the same with `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` before `build` |
| Run a debug build without stealing focus | `open -g "build/debug/Build/Products/Debug/MOSS Mail.app" --args -startScreen settings` (`settings` or `1`…`8`) |
| Install | `scripts/install.sh` → `/Applications/MOSS Mail.app` (Developer ID), `~/Local/bin/mossmail` → `Contents/Helpers/mossmail`. Needs your own signing identity in `project.yml` |
| Release | the skill `.claude/skills/deploy-moss-mail/SKILL.md`: asks the owner for patch, minor or major, then `scripts/release.sh` signs, uploads and makes the GitHub release. Only with the owner's yes for that version |
| Unplug test (the data folder's disk goes away) | `hdiutil create -size 20m -fs APFS -volname MMTest t.dmg`, `mkdir mnt && chmod 555 mnt`, `hdiutil attach -nobrowse -mountpoint mnt t.dmg`, `mossmail init -dataFolderPath <mnt>`, run the app with `--args -dataFolderPath <mnt>`, then `hdiutil detach` / `attach` |
| Open a screen for a screenshot | `-startThread <id or first> [-startMessage n] [-startHTML YES]`, `-startSearch <query>`, `-startOverlay help` |
| Screenshot the window | `screencapture -x -o -l<window id>`; find the id with `CGWindowListCopyWindowInfo` (owner "MOSS Mail") |

- **Testing never sends email to anyone but the person testing**, and only after they said yes. Better: use the
  made-up mailbox (below), which can't send.
- An explicit foreground launch focuses the main window. Background launches (`open -g`, login items) open the window without taking keyboard focus.
- SwiftTerm is pinned to v1.18.0, the last release without a build-tool plugin; don't bump it past that without
  asking (newer ones need Xcode plugin approval).
- **Never drive the app with synthetic keystrokes (`osascript … keystroke`) while the user works.** They go to
  whatever app is in front. Use `-startScreen`, the CLI, or ask the user.
- Idle budget (DESIGN.md §23.8): about 0 % CPU, no wake-ups, under 100 MB. Measured 2026-12-10 with the
  window open: 0.0 % CPU, 0 idle wake-ups, ~27 MB (`top -l 7 -s 5 -pid <pid> -stats pid,cpu,mem,idlew`).

## Git

The mainline is `master`. Use Conventional Commits (`feat:`, `fix:`, `docs:`,
`chore:` …), and never force-push `master`.

## Stack

- Swift + SwiftUI, AppKit where SwiftUI falls short (key handling, the
  terminal view, window chrome). macOS only.
- Gmail REST API with OAuth 2.0 (loopback redirect + PKCE). Tokens live in
  the data folder (`accounts/<id>/auth`, readable only by the Mac user), never in git.
- Vim editing (off by default) and agent sessions (`claude`, `codex`, `agy`)
  use the app's own Neovim, tmux and agent-browser, never the person's (DESIGN.md §43.2–43.4, §25).
  `scripts/vendor.sh` builds or downloads them once into `build/vendor` (pinned
  checksums); a build phase copies and signs them.
- Hands-on tests: `scripts/ui-test.sh` with a made-up mailbox
  (`cd Core && swift run demo-mailbox <new folder>`). Screenshots that leave
  this Mac use only that mailbox, never a copy of real mail.

## Rules that must not break

1. **A data folder that has been ready is never recreated or repaired.** The
   data folder is any folder (default `~/MossEmail`); its marker file decides.
   If the folder or its marker is missing (for example its disk is unplugged),
   show the "library isn't available" state, stop every read and write, and wait
   until it comes back. No fallback folder, no cache elsewhere. A folder is
   made only when the first setup step is left on a Mac that never had one,
   by File → New Library…, or by the explicit Initialize action (Settings,
   `mossmail init`). See DESIGN.md §4, §24 and §44. On screen the data folder
   is called the **library**. A new setting is added to `LibrarySettings.names`,
   so it is kept in the library, unless it is about the Mac.
2. **Nothing is sent without the user.** Only the app's own Send action sends
   mail. Agents and the CLI write drafts; they never send.
3. **One open message at a time** in the thread view, oldest at the top,
   newest at the bottom and preselected.
4. **Every feature is reachable from the keyboard**, and `?` shows the cheat
   sheet on every screen. A new feature without a key binding and a cheat-sheet
   entry is not done.
5. **Several accounts** (DESIGN.md §46, §48). Every stored record is keyed by account
   id and every path sits under `accounts/<account-id>/`. Never write
   account-less global mail state, and never assume the account on screen: a
   notification, a send or an agent's request belongs to the account it is about.
   Test with two accounts (`demo-mailbox <folder> --two`), one at a time and in
   All Accounts (⌘0), in both looks. In All Accounts `hub.current` is the account
   of the row under the cursor; what lists several rows reads `model.listed`.
6. **App-owned sessions leave no history behind** when the user archives them.
7. **A change in what the library stores needs a migration step.** Old libraries
   and backups are opened by new versions. Read DESIGN.md §45 before you rename,
   move or reshape a stored file or setting: it says how to add a step, and that a
   released step is never changed. A new setting with a sensible default needs none.

## Logs

A new feature writes to the log what it did, how long it took and what failed (`AppLog.info/warn/error`,
`MailController.failed` for errors people see). Ids, counts and times only: no subjects, names, addresses, search words,
typed text or file names. People attach these logs to public issues (DESIGN.md §43.9).

## Secrets

Never commit OAuth client secrets, tokens, `.env` files or credential JSON. The OAuth client file and tokens stay outside
git. Do not print tokens or authorization headers in logs or output.

## Skills shipped with the app

`Skills/` is copied into `Contents/Resources/Skills`, and from there into
every agent session's working folder (`skills/`, plus `.claude/skills/` for
Claude Code; DESIGN.md §25). `Skills/mossmail-wake-up` is MOSS Mail's own
wake-up (the `./wake-me` script and the app's popup); it must never depend on
anything outside the app.
`Skills/agent-browser` is an unchanged copy from the agent-browser package
(Apache-2.0, LICENSE kept). The program itself ships in the app too
(`Contents/Helpers/agent-browser`, pinned in `scripts/vendor.sh`) and must be the
same version as the skill. To update: raise both numbers in `vendor.sh`, run
`scripts/update-agent-browser-skill.sh`, renew `Licenses/agent-browser-libraries.txt`
and try the browser test below with all three agents.
A session's own tools are small scripts in its working folder (`./agent-browser`,
`./google-client`, `./wake-me`, `./library-repair`), so a skill never needs anything
installed on the Mac: no Node, Python or Homebrew. Browser test:
`-testAgentSession claude|codex|antigravity -testAgentPrompt browser` with a made-up
library. Edit `Skills/mossmail-google-setup`
when Google Cloud Console changes.
