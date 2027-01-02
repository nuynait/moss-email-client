# MOSS Email Client — Design

The product spec. Every feature, screen, key binding, file format and
integration the app needs. Agents read this before building anything
(`AGENTS.md`). Version 0.1, 2026-12-10, written from the user's brief.

Contents:
1. Goals
2. Words used here
3. Platform and architecture
4. Data folder (external disk)
5. Accounts and sign-in
6. Screens
7. Keyboard map
8. MOSS tracking and reply deadlines
9. Defer
10. Drafts shared with agents
11. Sending, code blocks and the HTML email
12. The Vim editor
13. Sessions and the Session Center
14. Automatic summaries
15. Session hand-off
16. The `mossmail` CLI (how MOSS controls the app)
17. Changes outside this repo
18. Notifications
19. Visual design
20. Build phases
21. Decisions
22. Open questions

---

## 1. Goals

1. **A complete everyday Gmail client** for one Gmail account now and several
   later: sign in, inbox, read threads, archive, compose, reply, reply all,
   attachments, search, labels.
2. **Keyboard-first, everywhere**, the login screen included. Every action has
   a key, and `?` opens the cheat sheet for the current screen.
3. **Email threads are followed up in the app**, not in a separate to-do list.
   It tracks every `moss`-labelled thread, knows when a reply is due, and shows
   it in the list.
4. **No AI needed to know who owes a reply.** The app computes reply
   deadlines, overdue state and deferrals itself and writes them to the data
   folder. MOSS (§2) reads the result and makes no judgment of its own.
5. **Drafts are shared files.** MOSS, Gmail-skill sessions and the app's own
   sessions write and edit the same draft; the user reviews and sends from
   the app.
6. **Agent sessions per thread**, run from the app, for follow-ups, edits and
   summaries.
7. **All mail data in one data folder**, which may be on an external disk;
   fail-closed when that disk is unplugged.

Non-goals for version 1: calendar, contacts management, non-Gmail providers,
iOS, multiple signed-in accounts (designed for, not built).

## 2. Words used here

| Word | Meaning |
|---|---|
| **Thread** | One Gmail conversation (Gmail `threadId`). The user's brief also calls this a *topic*. |
| **Message** | One email inside a thread. The user's brief calls these the "threads" inside a topic. |
| **Tracked thread** | A thread carrying the `moss` Gmail label. |
| **Outbound** | A message in the thread sent by the signed-in account. |
| **Reply deadline** | When the app expects an answer to the last outbound. |
| **Draft** | A reply or new email waiting to be sent, stored as files in the data folder. |
| **App session** | A Claude / Codex / Antigravity session the app started for a thread. |
| **Data folder** | The app's on-disk store; it may be on an external disk. The app calls it the **library** (§44). |
| **MOSS** | The maker's own assistant, optional: an outside agent that uses the `mossmail` command like any other (§24). |

## 3. Platform and architecture

- **macOS app**, Swift + SwiftUI, AppKit for key handling, the terminal view
  and window details. Target: the current macOS on the user's Mac.
- **Gmail REST API** (`gmail.modify` + `gmail.send` scopes), OAuth 2.0 desktop
  flow: system browser, loopback redirect, PKCE. Refresh tokens in the
  Keychain, one item per account.
- **Sync engine**: first sync pulls the inbox, the `moss` label and recent
  Sent mail; after that it follows Gmail's history API (`historyId`) on a poll
  (default 60 s, sooner while the window is focused). Push through Pub/Sub is
  not used (it needs a public endpoint).
- **Local store**: plain files in the data folder (JSON, `.eml`, attachments)
  plus a SQLite index that can always be rebuilt from the files.
- **Shared Swift package `MossMailCore`**: data-folder guard, models, store,
  tracking rules. Both the app and the `mossmail` CLI use it, so they apply the
  same rules.
- **Vim**: embedded Neovim in a SwiftTerm view, opened with `⌘E` from the plain editor.
- **Sessions**: `claude`, `codex`, `agy` processes in tmux, launched and
  driven by the app.

```mermaid
flowchart LR
    gmail[(Gmail API)] <--> sync[Sync engine]
    sync --> data[(Data folder)]
    app[App UI] <--> data
    cli[mossmail CLI] <--> data
    moss[MOSS / Gmail skill sessions] --> cli
    app --> tmux[tmux: app sessions<br/>claude / codex / agy]
    tmux --> data
```

## 4. Data folder (external disk)

### Where

The path is a setting, defaulting to **`~/MossEmail`**. On screen the data
folder is the **library**, and another one can be opened (§44). It may be a volume on an external disk, mounted at that path. The placeholder folder
under such a mount can be root-owned and locked (`555`), so nothing can be
written there while the disk is away.

### Fail-closed rule

The app and the CLI check, before every launch, every sync cycle and every
write:

1. The data folder path exists and is a mount point (not a folder on the
   internal disk).
2. The marker file `<data>/.moss-email-root.json` exists and names this app
   (format version, created date).

If either check fails, the app:

- shows the full-window **"Your library isn't available"** screen (path, what is
  missing, "Waiting for the disk…" with a live spinner);
- stops sync, sessions' file writes and every disk write; open editors keep
  their text in memory and are not saved;
- **never** creates a folder, a marker, a cache or a fallback anywhere;
- watches mount notifications (plus a 30 s backup check) and resumes by itself
  when both checks pass, then flushes what was held in memory.
- **closes the index file** (`index.sqlite`) for everything holding it (sync
  engine, Gmail search), not only drops its own reference. SQLite shares one
  lock and shared-memory record per file within a process: a connection left
  open on the unplugged disk made every new connection after the disk came
  back fail with "disk I/O error" (or crash) until the app quit (2026-12-22:
  the app then showed the Login screen and the user signed in again for
  nothing).
- if the index still won't open, retries three times 2 s apart, then shows
  its own screen, never the Login screen, since the sign-in is fine. When the
  files can't be read or written (SQLite I/O, can't-open, read-only or
  permission errors, POSIX/Cocoa file errors, or the folder failing its check):
  **"Your library is not accessible."** with the folder path (mode
  FOLDER); otherwise **"Your mail index can't be opened."** with the path
  (mode INDEX). Both show the error and `↩` tries again; the status bar says
  "sync stopped".

The CLI exits with code 3 and the message `data folder not found: <path>`.

Only these create the marker: leaving the first setup step (§43.6), **File → New
Library…** (§44), and **Initialize** in Settings or `mossmail init` on a missing
or empty folder.

### Layout

```
~/MossEmail/
  .moss-email-root.json            marker (see above)
  settings.json                    the library's settings (section 44); a damaged one is kept as settings.damaged.json
  migrations/                      only while a library update is unfinished (section 45)
  clients/<kind>.json              a Google client file that waits for a sign-in (section 46)
  events.jsonl                     append-only event log (drafts, sends, defers, sessions)
  index.sqlite                     rebuildable search/list index
  accounts/
    <account-id>/                  account id = stable hash of the Gmail address
      account.json                 address, name, description, color, label ids, notification settings
      auth/                        the sign-ins and their Google client files, readable only by the Mac user
      sync.json                    historyId, last full sync, cursors
      threads/<threadId>/
        thread.json                subject, participants, labels, message ids, snippet
        messages/<messageId>.json  headers, dates, labels, parsed parts
        messages/<messageId>.eml   raw RFC 822 message
        attachments/<messageId>/<n>-<filename>
        tracking.json              reply-deadline state (section 8)
        summary.json               summaries (section 14)
      drafts/<draftId>/
        draft.md                   the body (Markdown-lite, section 11)
        draft.json                 headers + metadata (section 10)
        attachments/               files to attach
      sent/<yyyy-mm>/<draftId>.json  record of each draft sent from the app
  sessions/<sessionId>/
    session.json                   agent, model, effort, thread, tmux target, state
```

The app reads its settings from its preferences on the internal disk, so it can
still start and explain the missing library. All but the library's place belong
to the library (section 44).

## 5. Accounts and sign-in

- **Login screen**: app mark, "Sign in with Google" (focused, `↩`), a short
  line on where data is stored. Keyboard: `↩` starts the browser sign-in,
  `⌘,` opens Settings, `?` cheat sheet, `⌘Q` quit.
- Sign-in opens the system browser; the app shows "Waiting for Google…" with
  `esc` to cancel and `r` to reopen the browser.
- After sign-in the app finds or creates the `moss` label, records its id in
  `account.json`, and starts the first sync with a progress line.
- **Several accounts** since 2026-12-30: section 46. Every record is under
  `accounts/<account-id>/`, the sign-ins too.

## 6. Screens

### 6.1 Main window

Three regions: **sidebar** (mailboxes and counts), **list** (threads), and a
**status bar** (sync state, data folder, active sessions, key hints). The
thread detail does **not** show next to the list; it replaces the list when
opened (`o`) and `esc` returns to the list with the same selection.

Sidebar entries:

| Entry | Shows | Key |
|---|---|---|
| Inbox | Gmail's inbox only (2026-12-12; tracked threads, in the inbox or archived, are all in 2:tracked); see §23.2 | `g i` |
| MOSS | All tracked threads, inbox or not | `g m` |
| Waiting | Tracked threads waiting on a reply, overdue first | `g w` |
| Drafts | Threads with a draft, and new-email drafts | `g d` |
| Sent | Sent mail | `g t` |
| Archive / All mail | All mail | `g a` |
| Sessions | Session Center, with the active count | `g s` |

### 6.2 Thread list row

One row per thread, newest activity first. A row shows:

- sender(s) and message count; unread in bold;
- subject, one line;
- **for tracked threads**: a MOSS mark (accent bar + label chip), and the
  **status line**:
  - *awaiting*: "You wrote 3h ago · reply due in 21h";
  - *overdue*: red, with a warning sign: "No reply · sent 1d 6h ago · 6h
    overdue", plus inline actions **Defer** (`d`) and **Follow up** (`f`);
  - *new reply*: "June replied 2h ago · not answered";
  - *deferred*: "Deferred to Mon 14 Dec";
- **summary line** (tracked threads with replies since the last outbound):
  "Since you wrote Tue: Priya asked the terminal for the unloading time; June
  says the truck has to come before 9:00." Marked as AI-written.
- badges: draft (who wrote it: you / MOSS / session), session (active,
  working, needs input), attachment.
- time of the latest message on the right.

**Archive** (`e`): the row slides left and fades (180 ms), the rows below
close the gap (200 ms, ease-out), selection moves to the next row. `u` undoes
it (undo list, §23.3).

### 6.3 Thread view

- Header: subject, labels (MOSS chip toggles with `L`), participants,
  tracking status line, defer and session controls.
- The **topic summary** (section 14) under the header when present.
- **Messages oldest at the top, newest at the bottom.** Every message is
  collapsed to one row (sender, one-line summary or snippet, time, attachment
  and draft marks). The newest is selected when the thread opens.
- `j`/`k` move the selection; `o` opens the selected message and closes any
  other: **only one message is open at a time**. `O` (shift) collapses it.
- The open message shows the full body (HTML in a sandboxed web view; remote
  images blocked until `i`), attachments (`a` to pick one, `↩` to open with
  Quick Look, `s` save).
- A draft on this thread shows as the last row, after the newest message:
  "Draft · by MOSS · 10 min ago"; `↩` or `o` opens it.

### 6.4 Compose / draft view

- Fields: From (account), To, Cc, Bcc, Subject, then the body. `tab` /
  `⇧tab` move between fields; recipients autocomplete from known addresses.
- The body is the **Vim editor** (section 12), opened with hard wrap.
- Under the editor, when an **app session** owns or is attached to the
  draft: the **session dialog**, a one-line input (`⌘L` to focus) and the
  last few session turns. Text typed there goes to the session ("make it
  shorter", "add the log excerpt"); the session edits `draft.md`, and the
  editor reloads it.
- Status line: who last edited (you / MOSS / session name), saved state,
  "changed outside — reload / keep mine" when someone else edited while you
  typed.
- `⌘↩` send (confirm sheet: recipients and subject, `⌘↩` to confirm, `esc`
  to cancel), `⌘S` settle a version, `esc` close (keeps the draft), `⌘⌫` delete draft
  (confirm; outside the text, where ⌘⌫ deletes to the line start). See §39 for drafts per topic and versions.

### 6.5 Session Center

Opened with `g s` (or the status-bar session count). A list of app sessions:
agent icon, model and effort, thread subject, state (working / idle / needs
input / finished), age.

Actions: `↩` open the session's thread (and draft), `t` open the live
terminal, `x` archive = delete forever (confirm), `X` close all (confirm,
lists what will be deleted and what is only detached), `m` hand-off (§15, not
built), `n` new session for the selected thread.

The defaults panel (`⌘,` → Sessions) picks the **agent** (Claude, Codex,
Antigravity), **model** and **effort** for new sessions; `N` creates a
session with a one-off agent/model/effort choice.

### 6.6 Settings (`⌘,`)

Tabs, all keyboard-navigable (`⌘[` / `⌘]` switch tabs):

- **General**: the library (open, new, back up; + Initialize), default reply window,
  business-days toggle.
- **Account**: signed-in account, sign out, the `moss` label name.
- **Sessions**: default agent / model / effort, maximum concurrent sessions,
  auto-summary on/off, tmux session name.
- **Editor**: wrap width (default 72), Neovim path.
- **Notifications**.

### 6.7 Overlays

- **Cheat sheet** (`?`, everywhere): the keys for the current screen first,
  then global keys; `esc` or `?` closes it; typing filters it.
- **Command palette** (`⌘K`): every action by name, with its key shown.
- **Defer picker** (`d`): presets and a typed date (section 9).
- **Data folder not found** (section 4).

## 7. Keyboard map

Single letters work when no text field has focus. In text fields, `esc`
leaves the field first.

### Global

| Key | Action |
|---|---|
| `?` | Cheat sheet for this screen |
| `⌘K` | Command palette |
| `g` then `i` / `m` / `w` / `d` / `t` / `a` / `s` | Go to Inbox / MOSS / Waiting / Drafts / Sent / All mail / Sessions |
| `/` | Search: local first; `⇧↩` all of Gmail by keyword, `⌘↩` the app agent (§23.1) |
| `u` | Undo (the undo list, §23.3) |
| `c` | Compose new email (in the thread view: reply) |
| `⌘,` | Settings |
| `⌘R` | Sync now |
| `⌃1`…`⌃9` | Switch account (reserved) |

### Thread list

| Key | Action |
|---|---|
| `j` / `k` | Next / previous thread |
| `o` or `↩` | Open thread |
| `e` | Archive (animated) |
| `u` | Undo the last archive / moss-label removal / send (undo list, §23.3) |
| `c` | Compose new email |
| `r` | Reply to the latest message of the selected thread |
| `⇧R` | Reply all to the latest message |
| `L` | Toggle the `moss` label |
| `d` | Defer the reply deadline |
| `n` | No reply needed (tracked thread goes `idle`, the clock stops) |
| `E` | Open Gmail's new-filter page for the sender (§43.5) |
| `f` | 6:all: show / hide the mail Gmail filters keep off this Mac (§43.5) |
| `f` | Follow up: a session drafts a follow-up |
| `s` | Open or start this thread's session |
| `x` | Select (multi-select for archive / label) |
| `#` | Delete (trash) |
| `!` | Spam |
| `⇧U` / `⇧I` | Mark unread / read (`⇧I` on a topic, or in its subtopic list: every thread in it) |
| `G` / `gg` | Last / first thread |

### Thread view

| Key | Action |
|---|---|
| `j` / `k` | Next / previous message |
| `o` | Open the selected message (closes the open one) |
| `⇧O` | Collapse the open message |
| `esc` | Back to the list |
| `c` or `r` | Reply to the selected message |
| `⇧R` | Reply all to the selected message |
| `F` | Forward |
| `e` | Archive and go back to the list |
| `L` | Toggle the `moss` label |
| `d` | Defer |
| `n` | No reply needed |
| `E` | Open Gmail's new-filter page for the sender (§43.5) |
| `f` | Follow up with a session |
| `s` | Thread session: open or start |
| `a` | Focus attachments |
| `i` | Load remote images in this message |
| `D` | Open this thread's draft |

### Draft view

| Key | Action |
|---|---|
| `⌘↩` | Send (with confirm) |
| `⌘S` | Settle a version now (drafts save as you type, §39) |
| `⌘O` | The topic's drafts (or the new emails): load, preview, `x x` delete |
| `⌘N` | New draft of the same sort (the open one stays in the list) |
| `⌘⇧R` | Reply ⇄ reply all (adds or removes the message's other recipients) |
| `⌘Y` | Versions; `↩` rolls back |
| `⌘⇧C` | Code block |
| `i` | Back to the text (after `esc` left it) |
| `⌘L` | Focus the session dialog |
| `⌘E` | Edit the body in Vim |
| `tab` / `⇧tab` | Next / previous header field |
| `⌘⇧A` | Attach a file |
| `⌘⌫` | Delete the draft |
| `esc` | Close (draft kept) |

Inside the Vim editor all keys belong to Vim; `:w` saves, `:q` closes the
editor and returns focus to the draft view.

### Session Center

| Key | Action |
|---|---|
| `j` / `k` | Move |
| `↩` | Open the session's thread / draft |
| `t` | Open the live terminal |
| `n` / `N` | New session (defaults / pick agent, model, effort) |
| `m` | Hand-off to another tool (§15, not built) |
| `x` | Archive (delete forever) |
| `X` | Close all sessions |

## 8. MOSS tracking and reply deadlines

### Tracking

- A thread is tracked while it carries the `moss` label; the label is the only
  signal. `L` adds or removes it on the whole thread.
  Labels set in Gmail's web UI are picked up on the next sync.
- **Sending tracks.** Every email you send (from the app, or from Gmail web /
  phone, seen through sync) adds `moss` to its thread. Remove it with `L`.
  Archiving (`e`) removes both the inbox and the `moss` label (§23.2).
- Tracked threads are highlighted everywhere: the MOSS mark in the list, the
  MOSS sidebar entry, the chip in the thread view.

### States (computed by the app, no AI)

For each tracked thread, after every sync and every minute:

| State | When |
|---|---|
| `received` | The newest message is inbound (someone wrote; you have not answered). |
| `awaiting` | The newest message is your outbound and the deadline is in the future. |
| `overdue` | The newest message is your outbound, the deadline passed, and no inbound arrived after it. |
| `deferred` | The user (or MOSS through the CLI) deferred the thread and the defer time is in the future. |
| `idle` | Tracked, nothing expected (e.g. the user marked "no reply needed"). |

- **Deadline** = sent time + the reply window. Default: **the next business
  day** (skips Saturday and Sunday), same time of day. The Send confirm screen
  shows it and lets the user change it for this email before sending.
- Your own new outbound restarts the clock. Any inbound message clears
  `awaiting` / `overdue` and makes the state `received`.
- `received` waits for the user: it becomes `awaiting` when the user replies,
  or `idle` with `n` ("no reply needed") in the list or thread view.

### `tracking.json`

```json
{
  "version": 1,
  "threadId": "19b0c2…",
  "state": "overdue",
  "lastOutbound": { "messageId": "…", "at": "2026-12-08T15:04:00-05:00", "to": ["…"], "summary": "Asked for the new arrival date" },
  "lastInbound":  { "messageId": "…", "at": "2026-12-07T10:12:00-05:00", "from": "…" },
  "deadline": "2026-12-09T15:04:00-05:00",
  "deferredUntil": null,
  "deferReason": null,
  "updatedAt": "2026-12-10T09:00:00-05:00",
  "updatedBy": "app"
}
```

MOSS reads these files (through `mossmail threads --tracked --json`) and
knows, without judging anything, which threads are overdue, since when, what
was sent and to whom.

## 9. Defer

- `d` on a row or in the thread view opens the defer picker: **Tomorrow 9:00,
  In 2 days, Next Monday, In a week, Custom** (type a date like `fri`,
  `dec 18`, `3d`). `↩` confirms; an optional reason line (`tab`).
- A deferred thread shows "Deferred to …" and leaves the Waiting list until
  then. When the time comes and still no reply has arrived, it becomes
  `overdue` again. A reply that arrives during the deferral wakes it at once
  (state `received`).
- MOSS can defer through the CLI (`mossmail defer`); the record says who did
  it (`updatedBy: "moss"`).
- The user's brief asks for defer "in the listings as well as the
  subthreads": both the list and the thread view have it (see open question
  Q4 about per-message deferral).

## 10. Drafts shared with agents

### Files

A draft is a folder `accounts/<acct>/drafts/<draftId>/`:

- `draft.md`: the body, Markdown-lite (section 11). This is the file people
  and agents edit.
- `draft.json`:

```json
{
  "version": 1,
  "draftId": "d-20261210-0912-7f3a",
  "kind": "reply",
  "threadId": "19b0c2…",
  "inReplyTo": "<message-id@…>",
  "replyMode": "reply-all",
  "from": "<account address>",
  "to": ["…"], "cc": ["…"], "bcc": [],
  "subject": "Re: Container 4471: new arrival date",
  "attachments": ["attachments/release-form-4471.pdf"],
  "createdBy": "moss",
  "lastEditedBy": "session:s-4c1e",
  "rev": 7,
  "status": "draft",
  "updatedAt": "2026-12-10T09:12:00-05:00"
}
```

- `kind`: `reply` (needs `threadId`) or `new`.
- One draft per thread at a time; a new reply draft on a thread that has one
  edits the existing one.

### Who writes them

- **The app** (compose, reply).
- **MOSS and any Gmail-skill session**, through `mossmail draft …` (section
  16).
- **App sessions**, by editing `draft.md` directly (their prompt names the
  path) or through the CLI.

### Live editing

- Every writer bumps `rev` and sets `lastEditedBy`. Writes are atomic
  (temp file + rename).
- The app watches the drafts folder (FSEvents). An open draft reloads when it
  changes and the editor has no unsaved typing. If the user is typing, the
  status line says "Changed by MOSS — `⌘⇧R` reload, or keep typing to
  overwrite"; the other side's version is kept as `draft.md.theirs` until one
  wins.
- The thread list and thread view show a draft badge naming the last editor.

### Send and after

- Only the app sends (`⌘↩` + confirm). An agent may *request* a send with
  `mossmail send`; the app brings up the same confirm screen and only the
  user's `⌘↩` sends (§23.4). Every send is held 10 s first (§23.3).
- After Gmail accepts it, the app: writes `sent/<yyyy-mm>/<draftId>.json`
  (headers, Gmail message id, sent time, body hash), appends a `draft.sent`
  event to `events.jsonl`, deletes the draft folder, and restarts the reply
  clock if the thread is tracked.
- Sessions learn it was sent through `mossmail draft status <draftId>`
  (answers `sent` with the Gmail message id) or by reading `events.jsonl`.

### `events.jsonl`

One JSON object per line, append-only:

```json
{"at":"2026-12-10T09:20:11-05:00","type":"draft.sent","account":"a-1","draftId":"d-…","threadId":"19b0c2…","gmailMessageId":"18f…"}
```

Types: `draft.created`, `draft.updated`, `draft.deleted`, `draft.sent`,
`thread.deferred`, `thread.label`, `session.started`, `session.finished`,
`session.archived`, `summary.updated`.

## 11. Sending, code blocks and the HTML email

### Draft body format (Markdown-lite)

- Paragraphs separated by blank lines.
- Fenced code blocks (```` ``` ```` with an optional language).
- Inline code (`` `x` ``), bare URLs, `- ` bullet lists, `>` quotes.
- Nothing else is interpreted; other characters are sent as typed.

### What is sent

`multipart/alternative`:

- **text/plain**: the paragraphs (joined, not hard-wrapped), fences kept as
  they are, so a plain-text reader still sees the code.
- **text/html**: paragraphs as `<p>`, code blocks as `<pre><code>` with
  **inline styles only** (Gmail drops most `<style>` rules):

```html
<pre style="margin:12px 0;padding:12px 14px;background:#f6f8fa;border:1px solid #d0d7de;border-radius:6px;overflow-x:auto;font-family:SFMono-Regular,Menlo,Consolas,'Liberation Mono',monospace;font-size:13px;line-height:1.45;color:#1f2328;white-space:pre"><code>…</code></pre>
```

  Inline code: `<code style="padding:1px 5px;background:#eff1f3;border-radius:4px;font-family:…;font-size:90%">`.
  Optional syntax colours as inline `<span style="color:…">` (phase 3+).
- Replies quote the previous message the Gmail way (`gmail_quote` block) so
  Gmail folds it.
- Test matrix before release: Gmail web (light and dark), Gmail iOS, Apple
  Mail, Outlook web.

The app renders code blocks the same way in its own message view.

## 12. The Vim editor

Every block of text the user types (draft bodies, the session dialog's
longer input, the defer reason) can be edited in Vim.

- **Plain editor first, Vim on `⌘E` (user rules 2026-12-12).** The draft body
  opens in a plain text editor: the app's mono font, lines soft-wrapped at the
  wrap width (as stored: one line per paragraph) with the dashed guide, spell
  check, no smart quotes or Writing Tools button; `tab` goes to the fields.
  Saved as you type (about a second after typing stops); `⌘S` settles a
  version (§39).
- Code blocks: `⌘⇧C` puts fences around the selected lines, or an empty block
  at the cursor (on the next line when the line has text); `↩` at the end of
  an opening fence adds the closing one. Fenced lines are drawn in a tinted
  box in their own colour (teal), fences dimmed; `tab` inside code indents
  four spaces. The send review's text view, the draft and version previews and
  the thread's text view (a `<pre>` block, as code is sent) show code boxes too.
- `⌘E` opens the same body in Vim (hard-wrapped while there). While Vim is
  open it has every key, `⌘` shortcuts included; the fields and the tab bar
  are dimmed and take no clicks; a green `VIM` strip names the ways out and
  the bottom badge reads `VIM`. `:w` writes to the draft and stays; `:wq` /
  `ZZ` write and return; `:q!` / `ZQ` return and drop what wasn't written;
  `:q` with unwritten changes is refused as Vim does (E37). The plain editor
  then has the body again.
- The Vim buffer is `acwrite`, so `:w` reaches the app (it was `nofile`, which
  refused `:w` with E382; only `:wq` and `ZZ` had saved). Unwritten changes are
  edits since the last load or write (a change counter; scratch buffers don't
  set `modified`). Scratch folders and sockets left by a stopped app are
  removed at launch.

- The editor is an isolated Neovim with its own `editor.lua`, no plugins, no
  shada/swap/undo files, clipboard `unnamedplus`, shown in a SwiftTerm view.
- **Hard wrap on open, by default.** The editor opens already wrapped at the
  wrap width (default 72): each paragraph becomes hard-wrapped lines (`gqq`).
- **Unwrap on save/close** ("join on save"): the lines of each paragraph are
  joined back into one line before the text is stored in `draft.md`. Blank
  lines stay.
  Changed 2026-12-12: a wrap break is marked by one trailing space on the line
  before it (format=flowed style). The app's wrap adds it, and Vim's `gq`
  keeps it (`formatoptions+=w`); on save only marked breaks are joined, so a
  line ended with `↩` ("Thanks," / "Robin", an address) stays its own line.
  (The 2026-12-10 rule, "join when the next line's first word would not have
  fitted", joined a sign-off typed right under a nearly full wrapped line.)
  Stray trailing spaces are trimmed when Vim opens. List items and `>` quotes
  keep their prefixes. The wrap and the join are done in Swift (`DraftWrap`).
- **Code is never touched**: lines from a ```` ``` ```` fence to its closing
  fence are never wrapped, never joined, no blank lines are inserted.
- Neovim scratch files go in the app's temporary folder on the internal disk
  and hold only the open text; the saved result is written to the data folder
  (blocked when it is missing, section 4).

## 13. Sessions and the Session Center

### What an app session is

A Claude, Codex or Antigravity CLI process the app starts in tmux for **one
thread**, working in its own folder in the data folder (`sessions/<id>/work/`,
with the app's skills copied in; §24). One thread has at most one app session;
the session is reused until it is archived.

### Starting one

- `f` (follow up), `s` (thread session), "Summarize" (section 14), or `n` in
  the Session Center.
- Agent, model and effort: the Session Center defaults, or picked with `N`.
  Launch flags and model/effort selection are per agent (agy:
  `--model … --effort …`, trust prompt, `/clear` before the first message).
- The first prompt names: the thread id, the data-folder paths of the thread
  and draft, the `mossmail` commands, the task ("draft a follow-up asking …"),
  and the output rules (edit `draft.md`; print the summary markers).

### Lifecycle

| State | Shown as |
|---|---|
| `starting` | spinner |
| `working` | animated dot, "Working…" |
| `needs-input` | amber, "Needs you" (a question or permission prompt in the pane) |
| `idle` | "Ready" |
| `finished` | "Draft ready" when it produced a draft |

- When a session finishes a draft: a notification "Draft ready — <subject>";
  clicking it (or `D` on the thread) opens the draft with the session dialog.
- **Keep**: the session stays in the Session Center for later use.
- **Archive (`x`) = delete forever**: stop the process, kill its tmux window,
  delete its transcript and state (Claude: `~/.claude/projects/<cwd-slug>/<id>.jsonl`;
  Codex: its rollout file under `~/.codex/sessions/`; Antigravity: its
  `conversations/<id>.db` and `brain/<id>/`), and remove
  `sessions/<sessionId>/`. Nothing is left behind.
- **Close all (`X`)**: the same for every session, except sessions handed to
  another tool (§15, not built), which are only removed from the app (their
  history stays).
- The status bar always shows the count of active sessions.

### Limits

- Maximum concurrent sessions (default 3). Summary requests queue when the
  limit is reached.

## 14. Automatic summaries

- **Trigger**: a new inbound message arrives on a tracked thread.
- The app reuses the thread's app session if one exists, otherwise starts one
  (it appears in the Session Center like any other).
- It sends a prompt asking for:
  1. a one-line summary of **each new message**;
  2. a **topic summary** of everything since the user's last outbound: who
     said what, in order ("Priya asked the terminal for the unloading time;
     June says the truck has to come before 9:00").
- The answer must be wrapped in markers, which the app catches with a regular
  expression in the session's transcript:

```
<<<MOSS-SUMMARY v1 thread=19b0c2…>>>
{"headline":"No new date for container 4471 yet → Priya asked the terminal",
 "full":"Priya (freight agent) wrote that the ship waited two days outside the port because of fog, and asked the terminal for the unloading time. June (your coworker) replied that the roastery closes its loading door at 9:30, so the truck has to come before 9:00. Nobody has given the new arrival date itself yet.",
 "messages":[{"id":"18f…","from":"Priya","line":"Fog delayed the ship; asked the terminal"},
             {"id":"18g…","from":"June","line":"The truck has to come before 9:00"}],
 "suggestedAction":"follow-up"}
<<<END-MOSS-SUMMARY>>>
```

- **One summary, two lengths** (user decision 2026-12-10, after asking how a
  long summary fits one list line):
  - `headline`: at most ~90 characters, **written short by the session** (a
    rewrite, not a cut). Shown on line 2 of every list row that is not under
    the cursor. The app cuts with `…` only as a last resort.
  - `full`: any length. Shown when the cursor (`j`/`k`) is on the row: that
    row alone opens, line 2 becomes the full summary wrapped over up to 4
    lines; longer ends with "… `o` to read all". It closes when the cursor
    moves on. Also shown in full at the top of the thread view.
  - `messages[].line`: one line per new message, shown on its collapsed row
    in the thread view.
- The app validates the JSON and writes `summary.json` (with the message ids
  covered and the session id).
- Summaries are marked as AI-written in the UI.
- If the markers never appear (timeout 15 min) the row shows "Summary failed —
  `S` to retry".

## 15. Session hand-off

Hand-off of a session to another tool (`m` in the Session Center): not built.
The plan: a session handed over keeps its history when the app archives or
closes it (the app only forgets it); until then it stays out of other tools.

## 16. The `mossmail` CLI (how MOSS controls the app)

A command-line tool shipped inside the app bundle
(`MOSS Mail.app/Contents/Helpers/mossmail`) and linked into a folder on the
PATH (§43.6; on the internal disk, so it can report a missing data folder). It
reads and writes the data folder with the same rules as the app;
Gmail-side changes (labels) go to a request queue the app processes. It never
sends mail itself: `mossmail send` only asks the app, which shows Send
confirm (§23.4).

| Command | Does |
|---|---|
| `mossmail status` | Data folder, account, app running, last sync |
| `mossmail threads --tracked --json` | Every tracked thread with its `tracking.json` and summary |
| `mossmail threads --state overdue,received --json` | Filtered |
| `mossmail thread <threadId> --json` | Messages (headers + text), tracking, draft, session |
| `mossmail draft create --thread <id> [--reply-all] --body-file <f>` | New reply draft (or edits the thread's draft) |
| `mossmail draft create --to … --subject … --body-file <f>` | New email draft |
| `mossmail draft show <draftId|--thread id>` | Prints `draft.md` + `draft.json` |
| `mossmail draft update <draftId> --body-file <f>` | Replaces the body (bumps `rev`) |
| `mossmail draft status <draftId>` | `draft` / `sent <gmail id>` / `deleted`, then who changed it and how the last send request ended (§23.4) |
| `mossmail defer <threadId> --until <date> [--reason …]` | Defer |
| `mossmail label <threadId> --moss on|off` | Queue a label change |
| `mossmail events --since <ts>` | Read the event log |

Exit codes: 0 ok, 2 usage, 3 data folder not found, 4 not found, 5 conflict
(rev changed).

## 17. Changes outside this repo

Done in later phases, each with the user's review:

1. **MOSS and other agents that work with the user's mail**:
   - Read reply state from `mossmail threads --tracked --json` instead of
     judging it; report overdue / received threads from that data.
   - Drafts: write through `mossmail draft create/update`; never send.
   - Deferrals: `mossmail defer`.
2. **gmail skill** (`~/.claude/skills/gmail`, `~/.codex/skills/gmail`): writes
   app drafts through `mossmail`; a sending command of its own is reserved for
   when the app is not in use (open question Q3).

## 18. Notifications

macOS notifications (each can be turned off):

- Draft ready (session finished a draft).
- Session needs input.
- **Arriving mail, Settings → Accounts → Notifications** (2026-12-11, user rules; per account since section 46):
  three options, each email notifies once under the narrowest one that is
  on (tracked reply → reply in any thread → every new email):
  - *Tracked thread replies* (on by default), with the sub-option *wait for
    its summary* (on): the notification waits until the message summary is
    written and shows its headline; a failed summary notifies at once;
    never more than 20 min late; off when message summaries are off.
  - *Replies in any thread* (off): a new email in a thread that already
    has messages.
  - *Every new email* (off): anything arriving in the inbox.
  The sync engine reports each fetch's arrivals (inbox, not sent by you,
  thread stored); more than three at once post one count.
- New reply on a tracked thread (2026-12-11): every message from someone
  else on a tracked thread, whatever its status (one set with `t` too;
  finished threads aside), once per message, only for messages of the last
  day. Title "New reply · sender", the subject, the message's opening line;
  with a sound. More than three at once: one count. Shown while MOSS Mail is
  the app in front too (macOS hides them then by default); a click opens
  the thread (its topic, if linked).
- A tracked thread became overdue (once per thread per day).
- Data folder missing / back.

## 19. Visual design

**Chosen style: C · Terminal** (2026-12-10, from several style variations):

- All monospace (IBM Plex Mono in the mockup; the app may use SF Mono / a
  bundled Plex Mono), near-black ground `#0A0B09`, warm phosphor text
  `#D8D4C4`, bright text `#F2EEDC`, dim `#8A8775` / `#A9A592`.
- Amber `#FFB547` = MOSS and the active element (current tab, mode badge,
  section titles, the `M` mark). Green `#9BD36A` = running session, data ok.
- **MOSS state tags** (taken from style A, user choice 2026-12-10): upper-case
  monospace tags, 12 px, letter-spacing .04em, radius 4 px, padding 2×8 px:

  | State | Text | Background | Text colour | Border |
  |---|---|---|---|---|
  | received | `NEW REPLY · UNANSWERED` | `#2A2112` | `#F2B544` | — |
  | overdue | `⚠ NO REPLY · 6h LATE` (warning icon) | `#3A1512` | `#FF7A6E` | `1px solid #6B2620` |
  | draft ready | `DRAFT READY · SESSION` (or `· MOSS`, `· YOU`) | `#10291F` | `#4FD1A1` | — |
  | awaiting | `REPLY DUE IN 21h` | `#151C26` | `#9CC7EE` | — |
  | deferred | `DEFERRED → MON 14 DEC` | `#171A1F` | `#AEB6C0` | `1px dashed #3A424C` |

  Time detail (user choice 2026-12-10) goes on line 2 under the tag, dim:
  "sent 1d 6h ago · due yesterday 15:04" (the overdue part in light red),
  "June replied 1h ago · you wrote Tue", "sent 3h ago · due tomorrow 06:30",
  "sent Mon · wakes Mon 09:00", "they wrote 08:47 · draft 12m ago".
  Session status has its own SESSION column: open-circle green = running,
  grey circle = idle, amber = needs you. Defer / follow-up keys live in the
  bottom bar, not in rows.
- Top bar = tmux-style numbered tabs for the mailboxes
  (`1:inbox 2:moss 3:waiting 4:drafts 5:sent 6:all 7:sessions`), with account,
  sync and data-folder state on the right. `7:sessions` replaces a sessions
  panel in the list.
- **Every row is exactly two lines on one column grid** (redesign
  2026-12-10, after the first version's uneven rows):

  | Column | Line 1 | Line 2 |
  |---|---|---|
  | cursor / `M` (28 px) | `›` cursor, `M` if tracked | — |
  | WHEN (56 px) | time of the latest message | — |
  | FROM (200 px) | counterparty (bold when unread) | message count |
  | SUBJECT · SUMMARY (flex) | subject (bold when unread) | summary since your last email, or `you:` gist of what you sent, or `draft:` gist; snippet for untracked threads. Spans into the SESSION column. |
  | SESSION (172 px) | icon + `agent · model · effort`, coloured by state | (summary continues) |
  | MOSS STATE (290 px) | state tag | time detail |

  Line 2 is one line: the summary's `headline` (section 14). The row under
  the cursor opens to the `full` summary (up to 4 lines); every other row
  stays two lines.
- `M` in the first column = tracked by MOSS; the list header carries the
  legend ("M = tracked by MOSS · L toggles"). `›` = the cursor.
- Bottom bar = vim-style mode badge (`TOPIC` on a list of email topics, `SUBTOPIC` in a parent topic's list (`o`),
  `THREAD` inside one, `DRAFT` …; 2026-12-12), the key
  hints, then session status with icon and colour (`◔ 1 running` green,
  `○ 1 idle` dim, `needs you` amber when any), then `? help`.

### All screens (phase 0, 2026-12-10)

Every screen is designed in style C as a clickable prototype. Conventions they
fixed:

| Screen | Notes |
|---|---|
| Login / Signing in | Tab bar shown greyed out; `› MOSS MAIL` wordmark; sign-in lists the Gmail scopes and says the token lives in the Keychain; steps: browser opened → consent → find/create `moss` label → first sync. `r` reopen browser, `y` copy sign-in link. |
| Inbox | As approved: two-line grid, headline / full summary on the cursor row. |
| Thread | Header with `esc inbox`, tag, participants, session chip and a mark for a handed-off session (§15, not built); full summary block (blue rule) with "AI summary by this thread's <agent> session · `S` refresh"; message rows FROM / MESSAGE (one-line summary) / attachment / WHEN; the open message shows from/to/cc, body, "··· N earlier messages quoted, hidden". |
| Waiting (`3`) | Grouped OVERDUE / DUE / DEFERRED with counts; columns SENT / TO / SUBJECT · WHAT YOU SENT / ACTIONS / MOSS STATE; a COMING UP list of next deadlines and wake-ups. |
| Drafts (`4`) | Columns EDITED / TO / SUBJECT · DRAFT / BY (you · MOSS · session, three colours) / STATE; second section "SENT FROM THIS APP · LAST 7 DAYS" read from `sent/` + `events.jsonl`. |
| Draft | Header fields on a label grid + REPLYING strip; plain editor (Vim after `⌘E`, §12) with a dashed `┊` guide at the wrap column from the top of the editor to the bottom (left out on a line whose text runs past it, so it never covers a character; code lines run past it untouched), statusline `NORMAL · draft.md · wrapped 72 · join on save · rev N`; "last edit: <who> · rev · saved"; session dialog at the bottom ("your typing above wins until you save"). |
| Send confirm | Recipients, subject, body summary, a white Gmail-look preview of the code block, and what happens after sending (reply clock restarts with the new due time, draft removed, sessions and MOSS notified). |
| Session Center (`7`) | Two-line rows SESSION · THREAD / AGENT · MODEL · EFFORT (+ tmux window) / STATE / STARTED / FLAGS (handed off: §15, not built) / DRAFT; transcript of the selected session, where tool calls show as their `mossmail` commands; SELECTED and DEFAULTS boxes; state legend; x / X explained. |
| New session | Three picker columns AGENT / MODEL / EFFORT, TASK row (follow up / summarize / custom prompt, prefilled from the thread's state), `space` remembers the choice as default. Only for a thread without a session (one per thread). |
| Defer | Options "WAKE ME / AT" 1–5, custom date parsed live, optional reason, the missed deadline shown in the title. |
| Cheat sheet | Three columns: this screen first, then GLOBAL + GO TO + DRAFT, THREAD + SESSIONS, plus IN THE VIM EDITOR; filter field focused on open. |
| Palette | Near the top; ACTIONS then THREADS (`tab` switches); matched letters amber; actions without a key say "no key"; thread-specific actions name the thread. |
| Settings | Full screen, tab list left; General editable, other tabs previewed; changes save immediately; Initialize shown disabled once initialized. |
| Data folder not found | Red PAUSED mode; tab bar unlinked; checks ✗/✓, what it means (incl. the draft edit held in memory and that sessions keep running but cannot save), "since" + "last check", replug hint. |

Overlays draw the screen underneath dimmed with a dark scrim; the modal is
`#11120D` with a 1 px amber border; the primary action is a solid amber
`↩` button; the bottom bar switches to the overlay's mode badge (DEFER, HELP,
PALETTE, CONFIRM, NEW SESSION) and keys.

Requirements that hold in any style:

- One accent reserved for MOSS (tracked threads), a separate warning red for
  overdue, amber for "needs you", a calm colour for awaiting.
- Key hints visible on screen (status bar) without opening `?`.
- Dense list, readable at a glance; the summary line is the second most
  prominent text in a tracked row.
- Motion only where it explains: archive slide, message expand/collapse,
  session working pulse.
- Light and dark appearance.

## 20. Build phases

| # | Phase | Contents |
|---|---|---|
| 0 | Design | This document, style exploration, full clickable prototype |
| 1 | Skeleton | Xcode project, `MossMailCore`, data-folder guard and missing screen, Settings |
| 2 | Read mail | OAuth sign-in, sync, list, thread view, archive, labels, `L`, cheat sheet, search |
| 3 | Write mail | Compose / reply / reply all, Vim editor with wrap, Markdown-lite → HTML, code blocks, send |
| 4 | Tracking | `tracking.json`, states, deadlines, defer, Waiting view, notifications |
| 5 | MOSS contract | Shared drafts, live reload, `events.jsonl`, `mossmail` CLI, MOSS + gmail skill updates |
| 6 | Sessions | Session Center, launch/drive claude/codex/agy, session dialog, follow-up, summaries |
| 7 | Hand-off | Session hand-off to another tool (§15): not built |

## 21. Decisions

| Decision | Date |
|---|---|
| App name: MOSS Email Client. Repo `moss-email-client` | 2026-12-10 |
| Native Swift / SwiftUI, reusing the Vim editor and session code of the maker's other app | 2026-12-10 |
| Data folder: `~/MossEmail`, also when it is a volume on an external disk | 2026-12-10 |
| Design deliverable: one page in several style variations first; then all screens as a clickable prototype in the chosen style | 2026-12-10 |
| One account in v1, data model multi-account ready | 2026-12-10 |
| Several accounts, one on screen at a time (section 46); library updates in numbered steps (section 45) | 2026-12-30 |
| Thread detail is not shown beside the list; it opens on `o` | 2026-12-10 |
| Visual style C · Terminal; no sessions panel in the list (tab 7 has them); running/idle session counts in the bottom bar | 2026-12-10 |
| All 15 screens designed in style C; `n` = no reply needed added to the key map | 2026-12-10 |
| Only the app sends mail | 2026-12-10 |
| Summaries come from a per-thread session, caught by markers in its transcript | 2026-12-10 |
| Pre-build decisions in §23: OAuth, Google's agent rules, search + app agent, sent mail tracked, archive, undo, delayed send, agent send, retention, menu bar app | 2026-12-10 |
| Opening the app from Finder or Alfred brings its main window to the front. A closed window reopens and a minimized window is restored. Background launches leave keyboard focus with the current app. | 2026-12-13 |
| Click an inline image to preview it in the center of the window. Click the preview or press Escape to close it. The bottom Save button and S save the image to Downloads. | 2026-12-13 |
| In the image preview, pinch around the pointer to zoom, pan by scrolling or dragging, and twist to rotate. Smart zoom, actual pixels, quarter turns and fit/reset are available in the viewer. | 2026-12-13 |

## 22. Open questions

| # | Question | Proposed default |
|---|---|---|
| Q1 | ~~Default reply window~~ | **Decided:** next business day, changeable on Send confirm |
| Q2 | ~~Drafts in Gmail's Drafts?~~ | **Decided:** local only |
| Q3 | ~~May agents send?~~ | **Decided:** agents request, the app confirms (§23.4) |
| Q4 | "Defer in subthreads": per message, or the thread view's defer of the whole thread? | Whole thread, available in the thread view |
| Q5 | ~~Which OAuth client?~~ | **Decided:** a new, non-agentic client for the app (§23.5) |
| Q6 | The Vim and session code of the maker's other app: copy the files, or extract a shared Swift package used by both apps? | Copy in v1, extract later |
| Q7 | How to keep app sessions out of other tools until hand-off (separate tmux server vs. an ignore rule)? | Investigate in phase 6 |
| Q8 | Should non-tracked threads also get summaries on demand (`S`)? | Yes, on demand only |
| Q9 | Should `c` in the list reply to the selected thread (the brief says "create a new email or reply")? | `c` = new email in the list, reply in the thread view; `r` replies from the list |

## 23. Pre-build decisions (2026-12-10)

Decided with the user after the screens were approved. Where this section
and an earlier one disagree, this section wins.

### 23.1 Search and the app agent

- **`/` local search** covers only what the app stores, through the SQLite
  full-text index; results appear while typing. Common Gmail operators work
  locally: `from:` `to:` `subject:` `has:attachment` `label:` `before:`
  `after:`.
- **`⇧↩` all of Gmail by keyword.** The app runs Gmail's own search with its
  normal sign-in (a user action; no agent involved).
- **`⌘↩` the app agent.** One session for the whole app, not tied to a thread,
  reused for every app-level agent job (search by description, help writing a
  new email). It first asks: `↩` reuse the existing app agent (default, so a
  follow-up search keeps context) or `n` start a new one; then keyword or
  description mode. One job at a time; a second waits its turn.
- The agent searches all of Gmail with a skill shipped inside the app. For
  now that skill uses the agent's existing Gmail tool; moving it to Google's
  Workspace MCP server with an agentic OAuth client is a later migration, due
  before **1 Feb 2027**.
- The agent prints results in batches as marker-wrapped JSON (same pattern as
  summaries): thread id, RFC `Message-ID` (fallback match), subject, from,
  date, a short "why it matched", capped at 30 (a key asks for more). The app
  checks every id it has locally; ids it does not have are shown as "found by
  the agent" and are checked when downloaded ("not found in Gmail" if wrong).
- **Results tab `8:search`** keeps the latest search plus a history of the
  last 10 to step back through. Rows use the list's two-line format, marked
  local / not downloaded / downloading (progress in the row) / downloaded.
  `j` `k` move through all of them.
  - `↩` on a local thread opens it; `esc` returns to the results.
  - `↩` on a thread not yet downloaded starts the download (whole thread and
    attachments, progress in place); after it finishes, `↩` opens it.
  - `x` selects several, `D` downloads them.
- Downloaded-from-search threads stay out of the main list (they show in
  `6:all` and the results), are not tracked unless `L`, and are not re-synced
  unless something new arrives in them.
- **Compose with the agent.** `⌘J` in the compose screen switches between
  writing yourself and the app agent. Text already in the draft is offered
  to the agent with the prompt (on by default, can be left out). When that
  email is sent, **the app agent session becomes the new thread's session**
  (its earlier context goes with it); the next app-level job starts a new app
  agent.
- The app agent is listed at the top of the Session Center as APP AGENT and
  can be archived or handed off (§15) like any session.

### 23.2 The main list, sent mail and archive

- **`1:inbox` = Gmail's inbox only** (user rule 2026-12-12; it was inbox ∪
  tracked). `2:tracked` lists every tracked thread, in the inbox or archived.
- **The moss label on the send confirm (2026-12-12, user rules):** both
  confirms (the short one for a send you start, the full review of an
  agent's request) carry a band for the tracking label. `⇧L` attaches or
  detaches it.
  - Attached: amber band, filled `◆ MOSS` tag, "MOSS LABEL ATTACHED": after
    sending the thread gets `moss` and is followed up in 2:tracked.
  - Not attached: dashed grey band, hollow `◇ MOSS`, "NO MOSS LABEL": not
    tracked.
  - A thread already tracked starts attached ("MOSS LABEL KEPT", or "· DONE"
    for a finished one, which stays finished); detaching it shows a red band,
    "MOSS LABEL REMOVED": after sending the thread loses its tracking label
    and status.
  - Where the toggle starts for an untracked thread or a new email:
    **Settings → General → Track every email I send** (`⇧L` there; off by default).
    On also tracks mail sent from Gmail web or the phone when sync sees it;
    emails sent from the app follow the choice made on their confirm (kept in
    the sent record as `tracked`).
  - The SENDING bar shows `◆ MOSS` during the hold when the label is on.
  - The full review keeps each key by what it changes: `s` swap on the
    SIGNATURE line, `⇧L` on the band, a TEXT / AS SENT switch (`h`) with the
    size above the body; under the body only the reading keys.
- `L` on the list still tracks or untracks a thread at any time.
- **`e` archive** removes the inbox label **and** the `moss` label.
  - A sent-only tracked thread (not in Gmail's inbox): `e` removes `moss`, so
    it leaves the main list.
  - If a reply later arrives, Gmail puts the thread back in the inbox, so it
    reappears in the main list, no longer tracked.
- The app never adds threads to Gmail's inbox; Gmail web and phone look as
  they do today.

### 23.3 Undo and delayed send

- **`u` undoes**, from an undo list (newest first, press again for the one
  before). Undoable: archive, removing the `moss` label, and a send during its
  10 s hold. Mark unread / read moved to `⇧U` / `⇧I`; `esc` alone leaves the
  thread view.
- The undo list lives in memory for the app's lifetime (archive and label
  undo re-apply the Gmail labels).
- **Undo is animated** (user ask 2026-12-10): archive slides the row out to
  the left; `u` brings it back the reverse way (it starts left and faded, the
  rows below make room, it slides in) and selects it. The restored row then
  carries an amber tint and left-edge bar for 1.5 s, fading over 0.6 s. A
  label undo, where the row never left, gets the highlight only.
- **Full message view** (`v`, 2026-12-10): the short view hides quoted and
  forwarded history and images, and now says so ("··· 4 earlier messages
  quoted · 7 images not shown · v show all"). `v` shows the open message in
  full: the HTML part as text with history kept, `[image: name]` where each
  image was (alt text or file name; 1×1 tracking pixels left out), `<hr>` as
  a line; text-only messages show the whole text part. In the full view `j`
  and `k` scroll; `v` or `esc` return to the short view. Blank-looking lines
  (non-breaking and zero-width spaces, common in Outlook HTML) count as blank.
- **HTML view height**: the HTML version is as tall as its content (measured
  after load, again as late images settle, and when the width changes), not a
  fixed 560 pt box. It has no scroll of its own; trackpad scrolling and
  `⌃D`/`⌃U` move the whole thread. Images are capped at the view's width and
  long words wrap.
- **HTML view starts before `h`** (2026-12-11): WebKit renders in its own
  processes, slow to start. Opening a thread that has HTML starts one web view
  (2 pt, invisible, in a corner of the window: off screen it doesn't start
  everything it draws with), so `h` only hands it the message. One view is
  kept while the window is open, back in reserve when a message closes;
  closing the window ends it and WebKit's processes. Every HTML view shares
  one in-memory data store. Until the page has drawn the frame says
  "rendering HTML"; after 2 s it says WebKit is slow and offers `h`.
  Remote content is blocked by a WebKit rule list with one trigger per scheme
  (`^https?:`, `^ftp:`; rule patterns have no `|`, so the earlier
  `^(https?|ftp)://` never compiled and blocked nothing). If the list fails
  to compile the HTML is not shown with remote content.
  Known macOS fault: WebKit's GPU process asks the audio service for the
  default device when it starts; a hung `coreaudiod` stalls every new web
  view 3 s per step (`sudo killall coreaudiod` restarts it).
- **`⌃D` / `⌃U`**: half a page down / up: the thread view scrolls; the lists
  move the selection 10 rows. Not taken inside a text field.
- **Links in plain-text bodies are clickable** (2026-12-10): addresses in the
  text (`https://…`, `www.…`, email addresses) and labels of the HTML part's
  links ("Register your account") when that label appears in the text, since
  many text parts drop the address. http, https and mailto only; underlined,
  blue; a click opens the default browser (`MessageLinks`).
- **Every send is held 10 s.** A countdown bar shows at the top; `u` cancels
  and reopens the email as a draft, directly in the draft view. When the
  countdown ends the app sends:
  - window open: a distinctive "sent" animation;
  - window closed: it sends in the background and posts a notification.
- **⌘⇧↩ sends it now** (both looks, 2026-12-30; before, only the Mail look had a button). Once Gmail has been asked,
  the bar says "on its way": `u` and a second "send now" do nothing, so an email can't go out twice and can't come
  back as a draft after it left.
- The held email is in memory only. Edge cases (defaults):
  - `⌘Q` during a hold asks: send now and quit, or cancel the quit. If the hold ends while it asks, the app quits;
    if the email is already on its way, it quits when Gmail has answered.
  - A crash during a hold sends nothing; the draft is still on disk, marked
    "send interrupted" on next launch.
  - If the data folder disappears during a hold, the countdown pauses and
    resumes when the disk is back (nothing is sent that cannot be recorded).
- **Draft lists and a thread's draft card follow the send** (user report
  2026-12-23: the card stayed after the reply went out, and Open Draft said
  "Draft not found"). The drafts are reread when a hold starts and when it ends
  (sent: the draft folder is gone; undone or failed: a draft again). During the
  hold the card says SENDING with Undo; once sent it is gone. A card or `⇧D`
  that finds its draft gone ("sent or deleted") rereads the drafts too.

### 23.4 Agent-requested send

- `mossmail send <draftId>` (from MOSS, the gmail skill, any session) brings
  the app forward with the Send confirm screen for that draft. `⌘↩` sends
  (with the 10 s hold), `esc` cancels. The command returns `sent` or
  `cancelled`; a `draft.sent` / `draft.send-cancelled` event goes to
  `events.jsonl` for every session.
- If the user does not answer: the confirm stays up, the draft shows "send
  requested by <agent>" in Drafts and on the thread, and the command returns
  `waiting` after 10 minutes. Nothing is ever sent without the user's `↩`.
- The draft records how the user turned a request down (`declined`: `no` for
  `esc`, `edit` for `e`, with `declinedAt`); the next request clears it. After
  `no` the command prints `declined` (exit 6). After `edit` it prints
  `returned for editing` and keeps waiting within the same time limit:
  `sent <id> · the user edited it before sending` followed by the changed
  headers and the text that went out (exit 0), `deleted` (exit 4), or
  `still a draft …` with what changed so far (exit 7). The agent never has to
  guess whether the user changed or sent it.
- `mossmail draft status` adds the same facts after the first word
  (`draft · taken back from the send review to edit at 18:07 · edited by the
  user after claude …`, `sent <id> · at 18:08 · the user edited it before
  sending`), and `draft show` prints a NOTE and `Last saved: <time> by <who>`.
- MOSS label requests work the same way: MOSS asks through `mossmail`, the
  app shows the request on the thread, one key approves.

### 23.5 Google sign-in and Google's agent rules

- Google's notices (12 Oct and 24 Nov 2026) say: from **1 Feb 2027** AI agents
  must reach Workspace data through Google's MCP servers with an OAuth client
  marked "agentic"; apps that are not AI agents and use the Gmail REST API
  are unaffected.
- The app is a normal mail client: its **own new OAuth client in a new Google
  Cloud project, not marked agentic**. All Gmail calls the app makes are its
  own sync or something the user did (key press, confirm).
- Agents never call Gmail through the app. They read the local copy through
  `mossmail`; anything not stored locally (all-mail search) goes through the
  agent's own tooling (later Google's Gmail MCP server with a separate agentic
  client).

### 23.6 Retention

- The topic summary ("since you wrote …", headline + full) is deleted when you
  send a new email on the thread (a new summary window starts) and when the
  thread is archived. Per-message one-liners and the mail itself are kept.
- Session records are kept until the session is archived.
- Mail is stored in the data folder like any mail client stores it. The app
  does not encrypt it (user decision).

### 23.7 First sync

- Download: everything in the inbox, every `moss` thread in full, and all mail
  from the last 90 days. Older mail downloads when opened or searched.
- Mail matching a ticked Gmail filter (§43.5; fetch rules then) is left out. Measured 2026-12-10
  on a mailbox that gets automated error logs: 20,152 threads / 373,959 messages
  in 90 days, of which 19,492 threads are error logs. What is left:
  **658 threads / 1,225 messages**, about 26 min at the app's budget.

### 23.8 Menu bar app and resource use

The app lives in the menu bar all day, so it must stay light:

- **Menu bar item** with the overdue count; the main window opens on click
  (and a global shortcut). Closing the window keeps the app running; its
  views are torn down, not hidden.
- **Regular app while the window is open** (2026-12-10): the app starts as
  an accessory (`LSUIElement`) and switches to a regular app (Dock icon,
  ⌘Tab) when the main window opens, back to accessory when it closes. Tiling
  window managers such as AeroSpace only track regular apps; as an accessory
  the window was picked up only when focused, then misplaced and hidden in a
  screen corner.
- **No busy polling.**
  - Gmail sync is one `history.list` call (2 units) per interval: 20 s while
    the window is in front, 60 s otherwise; paused on sleep and when the data
    folder is missing (§23.11).
  - Timers use generous tolerance so macOS can coalesce them; deadline
    changes are scheduled for the exact time they happen, not ticked every
    minute.
  - The data folder is watched through mount / unmount notifications
    (`NSWorkspace`), not a 2 s loop.
  - Draft files are watched with FSEvents.
- **Bounded memory.** Thread bodies load on demand from the data folder; only list
  rows stay cached. Search uses SQLite FTS, with no in-memory index.
- **No idle work.**
  - No WebView stays alive while the window is closed.
  - Agent sessions run in tmux as separate processes; the app only reads
    their output when it needs a marker (summaries, search results).
  - Summaries run only when a new email arrives on a tracked thread.
- **Measure it.** Phase 1 sets a budget, checked in Activity Monitor or
  Instruments before each phase ships: about 0 % CPU and under 100 MB memory
  when idle in the background, and no "significant energy" flag.
- **Redraws stay where they belong** (2026-12-23). Every change notice of
  `AppModel` redraws each view that watches it (about 90): one empty pass is
  24 M main-thread instructions, 42 M on All mail's 495 rows. State that only
  one part of the window shows lives in its own small object, watched by that
  part:
  - the thread beside the list: `PeekState`, watched by `MailWorkspace`
    (20 quick moves in All mail: −27 % main-thread work);
  - the selection: `ListSelection` (`mail.selectedId` reads and writes it),
    watched only by the views that draw it — `MailListPane`,
    `MailPreviewPane`, `MailWorkspace`, `MailLinkList`, and the Terminal
    look's `MailListView` and `LinkList`. A new view that shows the selection
    must watch it too, or it stops following `j`/`k`. A move now sends no
    model-wide notice; a selection pass costs 22 M on All mail.
  What a move still costs is mostly drawing the newly selected thread.
  Measured with `scripts/ui-test.sh`: the `cpu` step's main-thread
  instructions and model-change count, and `nudge model|mail|selection N`
  for one pass.
- **Drawing a thread** (2026-12-23, spaced `j` moves, ~470 M main-thread
  instructions each on All mail). Switching parts off showed where it goes:
  message cards 43 % (the open message's text 22 %, its header 7 %, the
  Simple/Whole/Web row 4 %), the action row 10 %, the status card 7 %, the
  subject 3 %. Tooltips, hover, clear button shadows and the inline-icon task
  cost nothing measurable; body text selection 6 %.
  - The thread's frame (`MailThreadPane`: action row, agent session beside)
    stays from thread to thread; only its messages (`MailThreadMessages`) are
    made new per thread (`.id`). Updating the action row is cheap, making it
    again was not: −12 % per move on All mail, −7 % on Inbox. The row is above
    the scroll view, no longer a pinned header inside it, so `zt` puts the
    message right under it (it used to slide under the pinned row).
  - Not this way: keeping the scroll view and making only its contents new
    (+16 % / +33 %), or keeping the messages too (+50–100 %).
  - Selectable text adds an AppKit view per text (`AppKitTextInteractionView`).
    The thread's text (body, subject, summary, sender, recipients, tables,
    code) is selectable while the thread has the keys or the pointer is over
    the pane (`mailSelectable`, set by `MailThreadPane`); a thread shown beside
    the list while j/k move through it is drawn without it: −10 % per move on
    All mail, −5 % on Inbox. A person who selects points at the text first,
    which turns it on (one redraw; the layout does not move).
  - Together: −21 % main-thread work per `j` on All mail, −12 % on Inbox.
- **Typing in the search box** (2026-12-23). The text lives in `SearchText`
  (`mail.localQuery` reads and writes it), watched only by the two search
  fields. Before, every key was a `MailController` change, forwarded to the
  model: the whole window redrew per key. The list's subtitle, empty state
  and Gmail fallback redraw when the results come and show the query those
  results are for. Four quick keys: −37 % main-thread work; three more keys
  and their search: −55 %; a search with results: −18 % (the search itself is
  off the main thread; what remains is the list and the first result drawn
  beside it).

### 23.9 Build order and new screens

- Build order stays as in §20. Read-only `mossmail` is not pulled earlier,
  because all-mail search stays on the existing tooling until its own
  migration.
- Seven screens added in style C: Search, AgentSearch, AgentPrompt,
  ComposeAgent, SendCountdown, Sent, MenuBar. The 15 earlier screens were
  updated: `8:search` tab, undo `u`, `⇧U`/`⇧I`, reply-due line on Send
  confirm, APP AGENT row in the Session Center, Settings reply window / sync /
  menu bar rows, mount-watching on Data folder not found.

### 23.10 Keys and details fixed by the new screens

| Where | Key / detail |
|---|---|
| Search results | `[` / `]` older / newer search; `D` download selected; `↩` open or download; `t` watch the agent; `⌃C` stop the agent; `esc` leaves the tab while the search keeps running |
| Search states | ON THIS MAC · NOT DOWNLOADED · DOWNLOADING n% (messages, size) · DOWNLOADED · NOT FOUND IN GMAIL (subject struck through); WHERE column: inbox / all mail / Gmail only |
| App-agent prompt | `r` reuse (default) / `n` new; `k` keyword / `d` describe; `↩` runs with the current choices; `⇧↩` plain Gmail keyword search instead |
| Go to | `g /` search results |
| Compose | `⌘J` you ⇄ app agent; agent edits show `▎` changed / `+` added in the gutter; Vim `u` brings back your text |
| Send confirm | REPLY DUE row, `t` changes it (`mon 9am`, `+3d`, `none`); "sends after a 10 s hold · `u` undo" |
| Send hold | 44 px SENDING bar under the tabs with seconds left and a draining line; the list keeps working |
| Sent animation | collapse 0–180 ms (bar → 2 px line, amber → `#7CFF9A` glow), sweep 180–720 ms (scanline across the row, green wash), stamp 720–1100 ms ("SENT ✓ time" types on), hold 1600 ms, settle 400 ms; reduce motion: crossfade 150 ms, hold 1.5 s, fade 300 ms; window closed: notification only. `#7CFF9A` is used only here |
| Menu bar item | states: clear · new replies (amber count) · overdue (red count + `!`) · agent send waiting (green ↗) · paused, data folder missing (dashed red ring) · sent ✓ (2 s) |
| Menu bar dropdown | count tiles, at most 6 threads (overdue, agent send requests, new replies) with `f` / `d` / `↩`; status line; Open `⌥⌘M` (global), Session Center `⌥⌘7`, Settings `⌘,`, Quit `⌘Q` |

### 23.11 Fetching, rate limits and stall warning

Google's published limits for the app's own Cloud project (checked
2026-12-10, [Gmail API quotas](https://developers.google.com/workspace/gmail/api/reference/quota)):
6,000 quota units per user per minute, 1,200,000 per project per minute; no
daily cap for the REST API on the Standard tier. Costs: `history.list` 2,
`labels.list` 1, `messages.get` 20 (metadata) / 60 (full), `threads.get` 40 /
120 (full), `attachments.get` 20, `threads.modify` 10, `messages.send` 100.
Failed calls (4xx, 5xx) count too. Sending has its own daily limit (about
2,000 emails a day for a Workspace account).

**Cadence**

- Fetch every **20 s** while the window is in front, **60 s** otherwise
  (menu bar only).
- Fetch at once on: wake from sleep, network back, opening the menu bar
  dropdown, after archive / label / send, and `⌘R`.
- Nothing while the Mac sleeps or the data folder is missing.
- **Show it.** While the window is in front, the top-right status shows
  "fetched 6 s ago · next 0:14" as a live countdown. The menu bar dropdown
  shows "last fetch 09:41:02 · next 0:42".

**Budget**

- A client-side token bucket allows the app at most **3,000 units/min**
  (half the limit) and **4 requests in flight**.
- User actions go first (open, archive, label, send, a requested
  download). First sync, 90-day backfill and search downloads use what is
  left.
- First sync order: inbox and `moss` threads in full, then the rest of the
  90 days in the background, with progress in the status bar.

**When Google refuses (403 `userRateLimitExceeded` / 429)**

- All Gmail traffic pauses together (one circuit, not per-request retries).
  The wait follows `Retry-After` if given, else 2 → 4 → 8 … ≤ 300 s with
  jitter.
- Then one probe request; normal traffic resumes only after it succeeds.
  Because nothing is sent while waiting, the per-minute window drains and
  the app recovers by itself, usually within a minute.
- Status bar: "Gmail rate limited · retrying in 0:32". `mossmail status`
  reports `rate-limited` with the retry time.
- **Archive and labels** apply locally at once and are sent when traffic
  resumes ("waiting for Gmail" on the row).
- **A send** whose hold ended waits: "waiting for Gmail · sends when allowed".
- **Sends are never blindly retried.** After an ambiguous failure (timeout,
  connection drop, 5xx) the app searches Sent for the email's `Message-ID`
  before retrying, so nothing goes out twice.
- **The daily sending limit** returns the email to Drafts with a red "Gmail
  sending limit reached"; no retry until the next day.
- If `history.list` answers 404 (history too old, e.g. after a long time
  unplugged), the app re-lists recent threads to catch up instead of
  re-downloading everything.

**Stall warning**

- If there has been **no successful fetch for 3 minutes** while the app
  should be fetching (not asleep, data folder present):
  - the menu bar item turns **red** with `!`;
  - a red **NOT FETCHING** banner shows under the tab bar, with the last
    successful fetch, the cause (rate limited and the retry countdown, no
    network, Google sign-in expired, Gmail error) and `⌘R` retry now;
  - **one** macOS notification per stall: "Not fetching mail for 3 minutes ·
    <cause>".
- When fetching works again the banner and red state clear, and a recovery
  notification says "Fetching again · N new messages".
- Screen: FetchStalled.

### 23.12 Fetch rules (replaced)

Until 2026-12-29 the app had its own rules that kept error logs out of the download, with `mossmail rules` and an
exclude overlay on `E`. The user's own Gmail filters do that now: §43.5.

## 24. Decisions, 2026-12-10: an app for everyone, MOSS optional

- **Every feature belongs to the app.** Tracking, reply deadlines and follow-up
  reminders, the tracked label and tab, drafts, sessions and summaries all work
  without MOSS. MOSS is one outside client of `mossmail`: it reads mail and
  tracking, adds drafts and asks for a send confirmation, like any agent
  session. The app has no MOSS setting: the path setting from phase 1 was
  removed on 2026-12-28 (user), since nothing read it once each session got its
  own working folder.
- **Tracked label.** New accounts get a `tracked` Gmail label. The first
  account kept `moss`, the label MOSS already used (`account.json` keeps the
  label name per account; the field is still spelled `mossLabel…`).
- **Data folder is any folder.** Default `~/MossEmail`. A disk mounted there
  is treated like any folder. The guard is the marker file alone: a folder
  without `.moss-email-root.json` is not used, and Initialize writes only into
  a missing or empty, writable folder. On the first launch on a Mac a missing
  default folder is created; once a folder has been ready, a missing or
  unmarked one is only reported, so data never splits between a disk that went
  away and the Mac's own disk.
- **Google client per account kind.** Free in both cases; no Google
  verification for a few users.
  - *workspace* (company account): a project under the company's
    organization, Audience **Internal** (no 7-day expiry, teammates share the
    client file). File `<data folder>/clients/workspace.json`.
  - *personal* (gmail.com): Google's **Personal mode** (user type
    "Personal", changed 2026-12-29). One form makes the project, turns on the
    Workspace APIs and creates the client; no consent screen, scopes page or
    test users. No verification, no "unverified app" warning, no 7-day end of
    the sign-in. Only the Google account that made the client can sign in
    (`client_user_mismatch` for others), so it is never shared. The form's
    link takes Google's own parameters: `apis=ws` (`wsmcp` for the agents'
    client; single API names are refused), `clientType=desktop`,
    `isAgent=true`. The user type is chosen once per project: an old External
    project can't become Personal. Google's page shows the project's name,
    `personal-mode-app`. File `<data folder>/clients/personal.json`.
    Tested live with the app's scopes and the Gmail MCP server on 2026-12-29:
    both clients in one project, no end date in Google's token answer.
  - Before 2026-12-29 personal meant External + Testing, which ends the
    sign-in every 7 days.
  - Gmail API off in the project (`accessNotConfigured`): the Login screen
    says so and `o` opens the API's page for the client's own project
    (`project_id` in the client file).
  - `account.json` records `clientKind`; token refresh uses that client. A
    file in `Contents/Resources/google-oauth-client-<kind>.json` is used when
    the person has none.
- **Login screen.** `w` / `p` pick the account kind; the screen shows the
  steps for it, `i` imports a client file, `o` opens Cloud Console, `y` copies
  the path, and `a` starts the setup agent, an app-managed session (§25) shown
  in a pane beside the steps, whose `.claude/skills/` gets the app's
  `Skills/` folder (`mossmail-google-setup` plus a copy of `agent-browser`,
  Apache-2.0). The session drives a headed browser and stops whenever Google
  wants the person to sign in, verify or accept terms. The screen watches for
  the file and offers sign-in (`↩`) as soon as it is there.

## 25. App-managed agent sessions (built 2026-12-10)

- **Everything in the data folder** (user rule, 2026-12-10). The app keeps
  all its files there; only sign-in tokens stay in the Keychain
  (`DataPaths`):
  `clients/<kind>.json` (0600, holds the client secret), `browser/setup/`
  (setup browser profile), `tmp/downloads/` (the setup browser's downloads;
  the app moves the client JSON out, and deleting the session empties it),
  `tmp/tmux.conf`, `tmp/ab/` (agent-browser sockets; a long data folder path
  falls back to `~/.config/mossmail/ab`, since a socket path may be at most
  103 bytes). Files in the old `~/.config/mossmail` move in when the data
  folder is attached. The setup profile moves when its browser isn't running.

- **Every agent runs inside the app.** No Terminal windows. The app starts
  each agent (today Claude Code) on its **own tmux server**
  (`tmux -L mossmail`, config written to `<data folder>/tmp/tmux.conf`: no
  status bar, no prefix key, mouse on, focus events on, panes kept after the
  agent exits), separate from the user's tmux. tmux keeps a session alive
  while the window closes or the app restarts; the app reattaches.
- **Record and folder.** `sessions/<id>/session.json` (kind `google-setup`,
  `thread` or `app`; agent; title; account and thread ids; working folder;
  tmux session name `mm-<id>`) and `sessions/<id>/work/`, the session's own
  working folder. The app copies its `Skills/` into `work/.claude/skills` and
  writes `work/prompt.md`; the agent starts with that prompt. Each session has
  its own working folder (§24).
- **Agent pane.** A terminal view inside the window attached to the session
  (`tmux attach`). While the pane has the keyboard, every key goes to the
  agent except the app's ⌘ shortcuts; `⌘J` moves the keyboard between the
  pane and the app.
- **Delete** (`X` on the Login screen; `x` in the Session Center later) stops
  the agent, closes its tmux session, and deletes `sessions/<id>/` and the
  agent's transcript folder (`~/.claude/projects/<slug of work>/`). Logged as
  `session.created` / `session.deleted` in `events.jsonl`.
- **Every new session asks first** (the new-session picker): agent (Claude
  Code, Codex, Antigravity; ones not installed are marked and can't start),
  model, effort. `j`/`k` move, `h`/`l` or `tab` switch column, `1`–`3` pick
  the agent, `↩` start, `esc` cancel. Defaults: the last choice per agent,
  else the agent's own default (Codex: `~/.codex/config.toml`). Model lists:
  Claude and Antigravity from the app's own `AgentCatalog`; Codex
  from `~/.codex/models_cache.json` (visibility `list`). The choice is passed
  as launch flags, so the agent's own saved defaults never decide and are
  never changed: `claude --model --effort … -- <prompt>`,
  `codex -c check_for_update_on_startup=false -m -c model_reasoning_effort=… -- <prompt>`,
  `agy --dangerously-skip-permissions --model --effort --prompt-interactive <prompt>`.
- **Skills come from the app, for every agent.** The working folder gets
  `skills/` (all agents), `.claude/skills/` (Claude's own loader) and the
  same context text in `AGENTS.md`, `CLAUDE.md` and `GEMINI.md`: what the
  session is, the skill list with paths, and the rules (never send email, no
  secrets, stop for sign-ins). Prompts name the skill paths too.
- **Antigravity trust prompt**: every session folder is new, so the app
  answers agy's "Do you trust the contents of this project?" with yes for its
  own panes only (watches the pane up to 30 s; Enter once, only while that
  question shows this folder with "Yes" selected).
- **Status** comes from tmux (`pane_dead`, `pane_dead_status`): running,
  ended (exit n), gone. An ended pane stays visible so its last output can be
  read.
- **Delete** cleans each agent's own history a few seconds after stopping it
  (agents write on exit): Claude `~/.claude/projects/<slug of work>/`; Codex
  rollout files whose `session_meta.cwd` is the folder (the thread row in
  `~/.codex/state_5.sqlite` stays: open question); Antigravity
  `agy conversations clean -y <id>`, `brain/<id>/` and the folder's entry in
  `cache/last_conversations.json` (verified 2026-12-10).
- **Browser sessions** (kind `usesBrowser`, today the setup agent): the app
  opens the browser, not the agent. `SessionBrowser` starts Google Chrome
  through Launch Services (`open -n -a`) with its own profile
  (`<data folder>/browser/setup`, never the person's Chrome) and a free
  DevTools port, and writes `work/agent-browser.json`
  (`{"cdp": port, "session": "mm<last 4 of id>"}`), which agent-browser reads
  from the working folder before env and flags, and `work/agent-browser`, the
  script agents run (next point). So every agent drives the
  same window, and Codex stays in its sandbox (network on, writable: socket
  folders, client folder, Downloads). Why: a Chrome started by an agent
  inherits that agent's process context. On 2026-12-10, Codex reused an old
  agent-browser process whose Chrome showed Google's sign-in, but the window
  took no typing. `browser.json` in the session folder records port and pid.
  `b` reopens a closed window. Delete closes it and stops the session's
  agent-browser process (socket in `<data folder>/tmp/ab`, or
  `~/.agent-browser` when the agent's shell drops `AGENT_BROWSER_SOCKET_DIR`,
  as Codex does). Verified 2026-12-10 with all three agents: example.com read
  with no approval prompts; delete left nothing running.
- **Nothing to install for the setup agent, except Chrome** (user decision
  2027-01-01). Before, the app shipped only the agent-browser skill and the
  setup silently needed agent-browser (so Homebrew or Node) and Python. Now:
  - agent-browser itself is in the app (`Contents/Helpers/agent-browser`, the
    official build with a pinned checksum, 6 MB, same version as the skill).
    `./agent-browser` in the working folder runs it, so a session doesn't
    depend on the PATH and never uses another version on the Mac. Claude may
    run `./agent-browser` and `./google-client` without asking, and no other
    agent-browser.
  - `./google-client workspace|personal|agent` (`mossmail google-client`)
    checks the downloaded client file: type, client id and project id, never
    the secret. It replaces the Python lines of the skill.
  - Chrome is checked before an agent starts (`ChromeCheck`), on the client
    step and the agent-access step, in both looks. Without it the button says
    **Get Google Chrome** and `a` opens its download page; coming back to the
    app looks again. Other browsers don't count. By hand, any browser works,
    and the guide says so.
- **Downloads from the setup browser**: before Chrome starts, the app sets the
  profile's download folder to `<data folder>/tmp/downloads` (0700,
  no prompt). `GoogleClientSetup` moves the newest Desktop-client JSON from
  there to `clients/<kind>.json` (0600) when that kind has none yet, so the
  agent never handles the file. agent-browser's own download path does
  nothing on a Chrome it attached to (tested 2026-12-10); the skill uses a
  plain click and never leaves the "client created" dialog early. It takes no
  snapshot of that dialog: the secret is in the page, also in a button's
  label (2026-12-29). For personal Gmail the person presses Download JSON.
- **Reuse before create**: the setup skill lists the account's projects,
  checks likely ones read-only (Gmail API, clients, audience, organization),
  and asks the person (wake-up) to reuse one or create "MOSS Mail" (workspace
  only; personal goes through Google's form). In a
  reused project it changes nothing existing without a yes. An existing
  client's secret can't be downloaded again, so it adds a new Desktop client
  unless the person still has the JSON (import with `i`).
- **Cost** (checked 2026-12-10 against Google's docs): free for workspace
  and personal accounts alike. Project, Gmail API, consent screen and
  clients need no billing account; Workspace APIs run on the Standard tier
  (no charge, never billed); Internal or Personal needs no verification. The
  skill must never add billing, start a trial, request quota, pick the Scaled
  tier or submit for verification.
- **The setup session ends at sign-in**: once the account is signed in (or
  already is at launch), the app deletes every Google setup session the
  normal way (agent, browser, folder, history). There is no Login screen
  afterwards to press `X` on.
- **Wake-up** (skill `mossmail-wake-up`, built into the app; no other app
  involved): every session folder gets `./wake-me
  [--browser] "message"`. The script only writes `work/.mossmail/wake/*.txt`
  (first line `open=app|browser`, then the message), which every agent's
  sandbox allows. `WakeCenter` reads the notes every second and shows a
  floating panel above all apps and Spaces. The panel is non-activating, so
  it doesn't take the keyboard until clicked. It beeps every 3 s until it is
  answered (at most 10 min). Buttons: Open Chrome (the session's browser) or
  Open MOSS Mail; a reply box whose text, or "done" when empty, is typed
  into the session's own pane as the next message; Dismiss. A new wake from
  the same session replaces the message. The agent ends its turn after
  waking. Never for passwords. The setup skill wakes at every sign-in,
  verification or terms stop, and at the end. Verified 2026-12-10 with all
  three agents: wake, panel, reply received.
- **No work outside the app**: every session's context and the setup skill
  say never to ask the person to run commands in Terminal or another app; on
  a tool failure the agent tries the skill's fallbacks, then stops and
  explains in the pane.
- **First kind: the Google setup agent** on the Login screen: `a` opens the
  picker, then the agent in a pane to the right of the steps; Claude may run
  `./agent-browser` without asking.
- Still to build in phase 6: thread sessions, the app agent, summaries, the
  Session Center list, Codex/Antigravity, limits.

## 26. Tracking status and summaries (user rules, 2026-12-10)

Replaces the state table of §8 (`received` / `awaiting` / `overdue` /
`deferred` / `idle`) and fills in §9 and §14.

### Status

Every tracked thread has exactly one status. Removing the tracking label (`L`)
removes the status: the thread is finished. The app works it out from the
messages (no AI), after every fetch and every minute:

| Status | Tag | When |
|---|---|---|
| Waiting for a reply | `WAITING FOR A REPLY` (dim) | Your email is the newest, and its follow-up time has not come. |
| No reply yet · needs follow-up | `NO REPLY · FOLLOW UP` (red) | Your email is the newest and its follow-up time has passed. |
| New response | `NEW RESPONSE` (yellow) | Someone wrote after your last email, and it is unread. |
| Needs a reply | `NEEDS A REPLY` (orange) | The same, after you read it (or pinned with `p`). Ends when you send an email in the thread (→ waiting) or defer (→ waiting). |

User rule 2026-12-10: one cycle, new response → needs a reply → (you reply or
defer) → waiting for a reply → (follow-up time passes) → no reply · follow up.
The earlier separate blue "Needs a reply" and hand-only "Reply owed" are one
status now (stored as `reply-owed`; old `needs-reply` records read as it).

- **Follow-up time** = your last email + the reply window (Settings →
  General; default the next business day, same time of day). Your next email
  restarts it.
- **Defer** (`d`, list and thread view) means "keep waiting": the status goes
  back to *Waiting for a reply* until the picked time. Presets: tomorrow 9:00,
  in 2 days, next Monday, in a week; or a typed date (`3d`, `2w`, `fri`,
  `dec 18`, `12/18`, with an optional `15:00`). Deferring a new response or
  needs-a-reply says the reply that came isn't what you wait for, so no answer
  is needed; only a newer message makes it a new response again. Deferring
  also clears a status set by hand.
- **Set by hand** (`t`): a picker with the four statuses and **Auto**. A
  status set by hand stays until you pick Auto (or defer); the row says "set
  by you". Auto shows what the rules would say.
- **Pin Needs a reply** (`p`, list and thread view): Needs a reply now,
  without reading the response, or on a waiting thread you mean to write to.
  The pin covers messages up to then (a newer response is a new response
  again) and ends when you send an email; `p` again unpins. A read response
  needs no pin. Stored as `replyOwedAt` in `tracking.json`.
- **Menu bar icon**: a yellow flap and the number of *New response* threads in
  its corner; with none, an orange flap and the number of *Needs a reply*;
  otherwise the plain icon (a red flap and dot still win: data folder missing
  or not fetching). Its look: "Menu bar icon" in the Mail look section. Its menu lists the count of every status and the threads that
  need you (new responses, then needs a reply); a click opens one. The counts
  come in two blocks (2026-12-22): **TRACKED · n** (the four open statuses,
  the threads with the tracking label) and **FINISHED · n** (Done and
  Cancelled, which carry MOSS/Done and MOSS/Cancelled instead). Each heading's
  number is the sum of its lines; a topic group counts once.
- **Notifications**: a thread turning *No reply yet · needs follow-up* (by
  the rules) posts one Mac notification per email; every reply from someone
  else on a tracked thread posts one too, whatever the status (§18).
  `tracking.json` keeps `notified` (follow-ups) and `notifiedIncoming`.
- Stored in `threads/<id>/tracking.json`:
  `{ manual, deferredAt, deferredUntil, notified, updatedAt, updatedBy }`.
  Untracking deletes it.
- **Waiting tab** (`3`): tracked threads with *needs follow-up* (oldest
  first) then *waiting* (soonest follow-up first).

### Where it shows

- **List row**: the STATE column holds the status tag; under it one line:
  "follow up Thu 11 Dec 09:00 · in 21 h", "sent 1 d 6 h ago · 6 h overdue",
  "June · 2 h ago", or "deferred to Mon 14 Dec". A status set by hand adds
  "· set by you".
- **Thread view**: under the subject, a status bar: the tag, the same line,
  and the keys `t status`, `d defer`, `⇧S summarize`.

### Summaries

- **A thread session**: one agent session per thread (§13), reused for every
  summary of that thread. A live session gets the next request typed into its
  pane; an ended one is started again in the same folder.
- **Automatic** for tracked threads that turn *New response* (Settings →
  Sessions → automatic summaries, on by default). A new session uses the
  **summary agent** set there: agent, model, effort (default Claude Code ·
  Sonnet · low).
- **By hand** on any thread, tracked or not: `⇧S` (list and thread view). With
  no session yet, the new-session picker opens, preset to the summary agent.
  `⇧S` does nothing (and says why) while a summary is being written or when
  the summary already covers the newest message.
- **How**: the app writes the whole thread as text to `thread.md` in the
  session's folder and asks the agent to follow skill `mossmail-summary`,
  which writes `.mossmail/summary.json` (`headline` ≤ 90 characters, `full`
  a short paragraph: who said what since your last email, and what is
  asked of you). The app reads the file within a second, checks it and saves
  `threads/<id>/summary.json` (with the newest message it covers and the
  session). No answer in 15 minutes: "summary failed · ⇧S to retry"; until
  then the row keeps its writing animation (a long agent turn is not a
  failure). A request typed into a live pane is sent with Enter 0.4 s after
  the text (Codex and Claude read keys arriving together as a paste and can
  drop an Enter inside it), and Enter is pressed again, up to 3 times, while
  the request still sits in the input box (2026-12-11: a topic summary sat
  unsent in a Codex pane and failed at 5 min).
  Claude sessions of this kind run with `--permission-mode acceptEdits`
  (they only write in their own folder); Codex with `--sandbox
  workspace-write`.
- **While writing**: the row's left mark becomes a spinner, line 2 says
  "reading the thread and writing a summary" with a moving bar, and the
  thread view shows the same in its summary block.
- **Shown**: line 2 of the row shows `✦ headline` (✦ = written by an agent);
  the selected row opens to the full summary (up to 4 lines). The thread view
  shows the full summary under the header with the agent and time. A summary
  older than the newest message says "before the latest message".
- **Session in the thread view**: a line with agent, model, effort and
  state; `⌘J` opens the session pane beside the messages and moves the
  keyboard into it (again: back to the app), `⇧X` twice deletes the session
  (§13).
  A topic without a session (2026-12-29): `⌘J` and Ask Agent ask for the agent and start it, also when the topic is
  already summarized; it begins with the summary and its pane opens.
- At most 3 summaries are written at once; more wait in a queue.

### Lists

- The FROM column cuts long names to 22 characters with `…`
  ("The Weekly Bean Newsle…"), so there is always a gap before the subject.

## 27. Search keys (user rules, 2026-12-10)

The keys are in §47 now, which replaced the ones that stood here. Still true:

- **This Mac first** (user rule, 2026-12-23): searching the mail on this Mac is the usual search (`↩`); all of Gmail is for
  what isn't here (`⇧↩`, and a "Not here? Search all of Gmail" row ending the local results). Gmail's results say "in all of
  Gmail" and split into All · Already on this Mac · Only in Gmail (`v`).
- **One search at a time**: `↩` or `⇧↩` stops a Gmail search still running at once.
- **Stop** (`.` on `8:search`): ends the running Gmail search; what was found so far stays, so a search can be cut short once
  the email is there.

## 28. Inline images and `o` (user rules, 2026-12-10)

- `m` in a thread toggles images inside the text view (remembered across
  threads and launches). Each image is drawn where it stood in the HTML, on a
  light card so dark logos made for a white page stay visible; small icons
  (48 px or less) next to each other share one row; tracking pixels are dropped.
- Images that travel with the email (`cid:` parts, `data:` URLs) load at
  once. Remote images stay blocked placeholders until `i`, since fetching
  them tells the sender the email was opened; they load without cookies.
- With `m` on, the short view shows the HTML part as text with its images,
  quoted history still hidden; `v` shows everything.
- Click an inline image to preview it. Pinch or use ⌘-scroll to zoom around
  the pointer, scroll or drag to pan, and twist to rotate. A two-finger
  double-tap toggles smart zoom. Right-click for zoom, fit, actual pixels
  and quarter turns. The same commands have shortcuts in `?`.
- `o` on the message that is already open closes it.

## 29. `gg` and `G` (2026-12-10)

Vim keys on every list (the mail tabs, drafts, Gmail search results): `gg`
selects the first row, `G` the last; the list scrolls to it.

## 30. Stop all thread sessions (2026-12-10)

Settings → Sessions → Thread sessions: `x` asks "Stop all N running thread
sessions?" in the row (orange); `y` stops them, any other key keeps them. It
says when summaries being written would fail. Stopping closes each agent's
tmux session only: records and agent history stay, and a thread's next
summary starts its session again in the same conversation (`⇧X` twice in a
thread is still how one is deleted).

## 31. Related topics: parent topics of linked threads (user rules, 2026-12-10)

A parent topic groups threads about one matter (e.g. the coffee list and the
water filter for the same café opening) so they share one status and one agent session.
The parent is not an email.

- **Link mode** (`l` in a list, changed 2026-12-31): a card on top names every
  topic that will become one, first the one `l` was pressed on ("started
  here", it can't link to itself); ✕ takes one out. Every other topic on the
  tab gets a box. `l` checks or unchecks (a parent brings all its threads),
  `j k` move, `o` looks inside one (`l` there checks it, `esc` is back), `⌘F`
  and `/` search (§47), `↩` links, `esc` cancels. Tabs 1–3, 5, 6 can be
  switched while linking: what was checked elsewhere is listed first, under
  "From other pages".
- **Editing**: `l` on a parent (or in its subtopic list) opens link mode with
  its threads listed under it as a tree, checked; uncheck to take one out,
  check others to add. A group left with one thread dissolves; a thread
  checked from another group leaves it (that group dissolves at one thread).
- **On `↩`**: the linked threads' own agent sessions, and the sessions of the
  edited or merged groups, are deleted. One new session (Settings → Sessions,
  summary agent) reads `threads.md` (every thread) and writes the parent's
  title (≤ 60 characters), headline and description
  (`skills/mossmail-group-summary`). The session is the group's from then on;
  a thread's `⌘J` and `⇧S` use it.
- **In the lists**: the threads are folded into one parent row where they
  would be (a tab shows the parent when any of its threads is in it), sorted
  by the newest thread. Title in blue with a blue left edge; FROM says "◆ N
  topics"; line 2 is the agent's headline (the full description when
  selected). Search results are not folded.
- **Subtopic list** (`o` on a parent): title, description, status and shared
  session on top; the threads below, newest activity first, each with its own
  status. `o`/`↩` opens a thread (`esc` comes back here), `L t p d e` act on the
  thread, `⇧S` rewrites the parent's title and description, `l` edits links,
  `esc` back to the tab.
- **Tracking stays per thread** (moss label). The parent's status comes only
  from its tracked threads (none tracked: no status). The counts, the menu bar
  and the Waiting tab count the parent once instead of its threads. So does
  the `1:inbox` tab count (2026-12-22: it counted threads, 16 against the 12
  rows the list shows), and the menu bar's "inbox N · moss N" line, which shows
  the same numbers as the 1:inbox and 2:tracked tabs.
  `L` on a parent: none tracked → track all; all tracked → untrack all; some →
  a yes/no question, then track all. `d` on a parent defers every open tracked
  thread to the same time. The parent's own status can't be set (§32).
- **Summaries**: a new response in any tracked thread of a group makes the
  group's session write the title and description again.
- Stored only on this Mac: `accounts/<account>/groups/<id>.json` (`g-…` ids).
  Losing it loses the links; linking again brings the parent back.

## 32. Done and Cancelled: finished topics kept as history (user rules, 2026-12-10)

- Two more statuses, **Done** (green) and **Cancelled** (grey outline). The
  rules never set or change them; only the person does. The thread keeps its
  moss label and the status, so a later search shows how it was dealt with.
- **Archiving a tracked thread** (`e`) no longer removes the moss label. If
  its status is still open it asks first: Done (`d`) or Cancelled (`c`),
  `↩` archives, `esc` leaves it unarchived. A finished or untracked thread is
  archived at once. `e` on a parent asks once for all its open threads.
  The inbox tab is Gmail's inbox plus *open* tracked topics: a Done or
  Cancelled thread is listed there only while Gmail still has it in the inbox
  (a tracked thread outside Gmail's inbox just leaves the tab when finished).
  (This replaces §23.2's "archive removes `moss` too" for tracked threads.
  `L` still untracks: label and status both go.)
- **Finished labels** (2026-12-11, user rules): Done and Cancelled swap the
  tracking label for `moss-done` / `moss-cancelled` in Gmail (created the
  first time a thread finishes); any other status, or `d`, puts `moss` back.
  So `label:moss` in Gmail and the inbox tab (Gmail's inbox + `moss`) hold
  only open threads; finished ones stay stored and listed in `9:finished`.
  A thread is tracked when it has any of the three; `L` on a finished thread
  removes its finished label. Done/Cancelled set in Gmail (another device, a
  session) becomes the status; a thread finished before these labels existed
  is relabelled on the next refresh. Sending in a finished thread keeps it
  finished (the "every sent email is tracked" rule skips it).
- **Tracking labels in Settings → Accounts**: the three names are editable
  (default `moss`, `moss-done`, `moss-cancelled`). After a change: `a` applies
  as is (labels with the new names are used; the old ones stay in Gmail and
  threads under only them stop counting as tracked), `m` migrates (each old
  label is renamed in Gmail when the new name is free, every email keeping
  it; otherwise every thread moves from the old label to the existing one),
  `esc` discards.
- **`t`** offers Auto, the four open statuses (`1`–`4`) and, on a separate
  FINISHED line, Done (`d`) and Cancelled (`c`). `d` (defer) and `p` refuse on
  a finished thread; `t` changes it back.
- **Tabs**: `2:tracked` lists open topics only (its count too). New
  **`9:finished`** (`g f`) lists Done or Cancelled; `v` switches.
- **Parent topics** (§31): while any tracked thread is open, the parent's
  status follows the open ones (new response, needs a reply, follow-up,
  waiting); when all are finished it is Cancelled if every one is cancelled,
  else Done. **The parent's status can't be set by hand**: `t` and `p` on a
  parent say to open it; `d` defers its open threads; `e` archives them all.
- Finished threads post no notifications and get no automatic summaries.

## 33. Formatted text view

The text view of an HTML email keeps its formatting instead of flattening it to plain lines (`RichText.parse` in Core, `RichBody` in the app):

- **Inline:** bold (also `font-weight` 600+ in a style), italic, underline (also `text-decoration: underline`), links. Bold text is drawn brighter.
- **Lists:** bullets (`•`, nested `◦`) and numbers, indented by level.
- **Headings, colour, buttons (2026-12-11):** `h1`–`h3` and text of 18 px (13.5 pt) or more are drawn larger and bright. Text the email coloured (not grey, black or white) is drawn in the accent colour, never in the email's own colour, so it stays readable on the dark page. A link with a background colour is a button: `[ View issue details ]`; so is a coloured box holding only one short link.
- **Tables:** a table with a `border` attribute is a data table and is drawn as a grid; a header row (all `<th>`) is raised. So is a table whose cells draw the grid themselves (Outlook and Word: `border=0` on the table, `border:solid …` on each cell) when it has two rows or more and every cell of its first row has its own border, with no picture or table in that row (bordered buttons and picture rows stay layout). A grid wider than the text column scrolls sideways inside it. Tables without one are layout (signatures, newsletters) and read as lines. A bordered table with one column, or a cell over 300 characters, is read as lines too.
- **Cards (2026-12-11):** a box the email draws with a background colour (not white or near-white) or a CSS border all round (`border: 1px solid …`; a top or left border alone is not one, so reply headers and quotes stay plain) becomes a panel: tinted for a background, outlined for a border, its lines centred when the email centred them. A box round all the content is the email's frame and is dropped; cards nest two deep at most; a box with no text (an image banner) stays flat; an empty 1–2 px tall coloured box is a rule. A card that holds quoted history stays flat, so the short view can cut there.
- **Rules** (`<hr>`) are a short hairline. Scripts, styles, comments and 1×1 tracking pixels are dropped.
- **Images** stand where they were when `m` is on. Sizes come from the tag's `width`/`height` (also `60px`) or its inline CSS; without one, `@2x`/`@3x` files show at half/a third of their pixels, at most 600 wide. Icons of 40 px or less that share a line with text are drawn in the line (on a light chip, like inline images): the logo beside the sender's name, the platform icon inside its line. A line of only icons is a row; icons of 48 px or less with only blank lines between them share one row. `inline-block` boxes don't break the line.
- **Quoted history:** cut at Gmail's `gmail_quote`, Outlook's `divRplyFwdMsg`/`appendonsend`, Thunderbird's `moz-cite-prefix`, a `<blockquote type=cite>`, or the text markers ("On … wrote:", "-----Original Message", "From:" followed by "Sent:"/"Date:", a line of underscores followed by "From:"). A signature's line of underscores is not a cut.
- **Spacing follows the email's CSS:** a `<p>` leaves a blank line after it unless the email turns paragraph margins off (Outlook desktop's `p.MsoNormal`, Outlook web's `P {margin-bottom:0}`, an inline `margin:0`); then each paragraph is one line and blank lines come only from paragraphs holding just a non-breaking space or a `<br>`. Leading indentation made of spaces is dropped. With images hidden, the blank lines around them fold into one.
- **Wrap guide (2026-12-11):** a dashed line just past the right edge of the text column (900 points, or the window's width when narrower) shows where the text view wraps.
- **Quoted styles stay in the quote:** a `p {margin:0}` rule that only appears inside the quoted history (an Outlook email quoted under a Gmail reply) keeps the quote's lines together but leaves the reply's own paragraphs spaced.
- **Paragraphs that wrap get air (2026-12-11):** the text runs at a fixed width (900 points, a card's inside narrower), so two lines with no blank between, either long enough to wrap there, would read as one block; a blank line goes between them. Short lines (signatures, addresses) stay together.
- **Hidden images are visible (2026-12-11):** with images off (`m`), an amber notice over the body says how many pictures the shown part holds ("▣ 3 IMAGES HIDDEN · … may carry part of the message · `m` show images"), and each picture leaves a dashed amber chip where it stood with its name and size. Icons (48 px or less by their tags) are left out quietly and don't raise the notice.
- Plain-text emails (no HTML part) keep the plain view. Parsed bodies are cached per message.

## 34. Message summaries and the session queue (user rules, 2026-12-10)

Two kinds of summary, both written by the topic's own agent session (one session per topic; a thread in a linked topic uses the topic's session):

- **Topic summary** (unchanged, §14): from the person's last email to everything the others sent since, across the topic's threads. Asked with `⇧S` **on the list** (or the group view); automatic when a tracked topic gets a new response (Settings → Sessions → Topic summaries).
- **Message summary**: one email only. `⇧S` **inside a thread** summarizes the selected message. With no session yet, the agent picker asks (preset to the summary agent).
  - **Automatic** for tracked, open topics: each new email from someone else gets one, in order (Settings → Sessions → Message summaries, on by default). "New" means arriving after the feature first ran; older messages and the person's own emails are summarized only by hand.
  - The agent reads `message.md` (the email's own words, headers, attachments) with `thread.md`/`threads.md` for context, follows `skills/mossmail-message-summary/SKILL.md`, and writes `.mossmail/message-summary.json` (`headline` ≤90, `full` 1–4 sentences). Stored in `threads/<id>/message-summaries.json` by message id.
- **Queue:** every job (topic or message) waits in its session's queue, oldest request first; a session runs one at a time, at most 3 sessions at once. Message summaries are queued before the topic summary that the same new response triggers.

**In the thread view (violet = written by an agent):**

- The marker column shows `⧗` while a message waits in the queue, a pulsing `✦` while it is written, `!` when it failed.
- A message with a summary has a second line: an `✦ AI` tag and its headline. On the selected row the line grows to the full summary with its byline (agent · model · automatic/asked · age).
- The open message starts with a violet **✦ AI SUMMARY** block (or where its summary is: queued with how many ahead, being written, failed).
- The briefing's topic summary points at the list for `⇧S`.

## 35. Batch selection with `x` (user rules, 2026-12-10)

On a list tab `x` marks the row under the cursor (again: unmarks); the cursor stays. Marked rows have an amber tint and an amber left bar (the `M` and status stay visible); the hint bar shows `N SELECTED`. A parent topic row stands for all its threads.

With rows marked:

- **`⇧S`** summarizes every marked topic, each in its own session (a thread inside a linked topic is summarized as the topic). Topics that already have a session queue at once. If any has none, the agent picker opens once; the agent, model and effort picked there start a new session for each of them. Already summarized or queued topics are skipped.
- **`l`** links all marked threads into one topic, no link mode. If a parent topic is marked, it keeps its id and takes the others in; otherwise a new topic. Their old sessions are removed and the topic's agent writes its title (as §31).
- **`e`** archives all marked threads together. If any tracked one is still open, the Done / Cancelled question comes first; the choice is set on every tracked thread marked (untracked ones are just archived). Tracked threads keep their moss label (§32).
- **`u`** after a batch archive brings every one of them back in one step.
- Every other key acts on the row under the cursor only: `o`/`↩` opens it (and clears the marks; so does changing tabs), `r`/`⇧R`/`⇧F` reply to it, `t`, `d`, `L`, `⇧U`/`⇧I` change it. `esc` clears the marks.

**`p` is removed** (user rule, 2026-12-10): `t` is the only way to set a status. Needs a reply picked with `t` holds until you reply, as the pin did.

## 36. `zz`, `zt`, `zb` (user rules, 2026-12-10)

As in Vim, on every list with a selection (mail tabs, topic view, link mode, drafts, Gmail search, a thread's messages):

- **`zz`** scrolls the selected row to the middle of the window; **`zt`** to the top. Any row can get there, the last one too: the list gets room under its last row (one window's height) so it can scroll that far.
- **`zb`** scrolls the selected row to the bottom of the window. Near the top of the list it scrolls as far as it can and stops; it never adds room above the first row.
- **The room goes away as you scroll back**, only the part that has gone below the window's bottom edge, so nothing on screen jumps; scrolling a little takes away a little. `j`/`k` keep working as before.
- Built with `ScrollTail` (`App/VimScroll.swift`): a spacer at the end of each list, and an AppKit observer on the scroll view's bounds that trims it.

## 37. Agent access: Google's Gmail MCP through the app (user rules, 2026-12-11)

Agents on this Mac (Claude Code, Codex, Antigravity) read Gmail through MOSS Mail. Google's Workspace AI Tools
Addendum (in effect 2027-02-01) requires AI agents to reach Workspace data through Google's MCP servers with an
OAuth client marked "for an AI-powered agent"; the app's own client (sync, sending) stays a normal client.

- **Two sign-ins, both files.** `accounts/<id>/auth/sync.json` (the app) and `auth/agent.json` (agents,
  `gmail.readonly` only), 0600 in a 0700 folder. Not the Keychain: it asks for the password whenever a differently
  signed copy of the app reads it. The old Keychain item moves into the file once and is deleted.
- **The agent client** is a second Desktop client in the same Cloud project (`clients/agent.json`). The Gmail MCP
  quota is per product, so the app's Gmail API traffic never uses it. Setup: the Gmail MCP API enabled (accepts
  Google's terms; asked first), `gmail.readonly` on the consent screen, the client created with the agent box
  ticked. The sign-in flow offers it as a step right after Google sign-in (skippable; Settings → Accounts → Agents → `g`
  later): `a` a setup agent (skill mossmail-google-setup part B), `i` import the JSON, or the steps by hand.
- **Relay.** The app is the only MCP client. `mossmail gmail search|thread|call|tools` sends one JSON line over a
  Unix socket (`<data>/tmp/relay.sock`, 0600); the app makes the call (stateless Streamable HTTP, protocol
  2026-07-28, `Mcp-Method`/`Mcp-Name` headers) and answers. Not running → exit 8; the skill asks the user, then
  `mossmail launch`. Calls are logged (`gmail.mcp` events) with the agent's `--by`.
- **Approvals.** Google may answer a call with a question (form elicitation), e.g. reading mail from outside the
  organization. The app comes forward with GOOGLE ASKS: `↩` allow once, `a` always allow this tool, `esc` don't
  allow (not sent to Google; the agent is told to stop). The CLI waits (`--wait`, default 300 s). Only the person
  answers; there is no CLI command that approves.
- **Quota.** 5,000 requests a day per project (Standard Tier, no billing), resetting at midnight Pacific; a search
  costs 10, most tools 1, failed calls count too. `accounts/<id>/agent-usage.json` counts what the app sent
  (file-locked, shared with the CLI); Google's daily-limit answer marks the day full. The top bar shows
  `agent ▬▬ 120 / 5k` (green, amber from 60 %, red from 90 %), "limit reached · local only until 3:00 AM", and
  "● asks you" while an approval waits. At the limit the relay refuses before calling Google.
- **Local copy first.** `mossmail search`, `mossmail thread`, `mossmail local <ids>` read the data folder
  directly (no app, no quota). The Gmail skill searches locally first, asks the user before an all-of-Gmail
  search, and reads found threads locally when they are stored (`localThreadIds` in search answers).
- **Gmail skill.** Ships in the app (`AgentSkills/gmail`), copied to `<data>/skills/gmail` when it changes.
  Settings → Integrations links each agent's `skills/gmail` to that copy (Claude Code `~/.claude/skills`, Codex
  `~/.codex/skills`, Antigravity `~/.gemini/config/skills`); a gmail skill already there moves to
  `<data>/skills/replaced/`. Also links the CLI into `~/.local/bin` when it isn't on the PATH.
- **For MOSS and other agents (no quota):** `mossmail threads --tracked [--finished] [--messages] [--text] --json`
  (local: the app's status, follow-up time, summary), `mossmail fetch` (the app fetches now and answers when done),
  `track` / `untrack` / `mark done|cancelled|auto` (through the app, with its own sign-in), `attachments`
  (saved files, the rest downloaded by the app), `writing` (the user's own `<data>/writing.md`: signature, tone).
  `contacts <name>` (people from the local copy's From/To/Cc, ranked by how often the user writes to them, then
  recency; for "add June to the Cc").
  Drafts stay in MOSS Mail (§Q2); sending always waits for the person in the app.

### 37.1 Several accounts

- Google runs the Gmail MCP server; nothing is set up per account except an **agent client in a Cloud project
  the account may use** and that account's read-only sign-in. Accounts of one Workspace can share one project and
  client; a personal Gmail or another company needs its own (the same rule as the app's own client).
- The approval panel names the account it is for. How agents choose an account: section 46.
- Not built: the 5,000 a day belongs to the **project**, but the app counts per account
  (`accounts/<id>/agent-usage.json`), so two accounts that share a project each show only their own part.

## 38. Signatures, account settings (user rules, 2026-12-11)

- Signatures belong to an account: Settings → Accounts → Signatures (section 46).
- `accounts/<id>/signatures.json`: a list of signatures (name, text), one default (the first when none is
  picked), and two switches:
  - **Insert in new drafts** (off by default): new email, reply and forward started in the app begin with two
    empty lines and the default signature. Drafts made by agents never get one from the app.
  - **Share with agents** (on by default): `mossmail signatures [--json]` lists them; off → exit 4,
    `shared: false`. The Gmail skill signs with the default, or another when the context calls for it (a short
    reply → the short one), under a sign-off line that fits the tone, and never adds a second signature.
- Keys: `j` `k` rows, `space` switch on/off or make the picked signature the default, `↩` edit its text (`esc`
  done; saved), `r` rename (`↩` goes on to the text), `a` add, `x` `x` remove.
- In an agent's send review, `s` swaps the signature the email ends with for the next one, then none, then the
  first (the draft is saved; what is sent is what is shown). The SIGNATURE line names the current one.
- `<data>/writing.md` keeps the person's other notes for agents (tone, sign-offs); the signatures moved out of it.

## 39. Drafts per topic, autosave and versions (user rules, 2026-12-12)

- **Tabs from a thread:** `1`–`9` switch tabs in a thread too; coming back to the tab shows its list.
- **Saved as you type.** No unsaved state: the draft is written about a second after typing stops, and on
  leaving. `esc` in the text leaves the text (`i` goes back to it); `esc` again closes the draft, kept. A draft
  started by this visit (`r`, `c`, `⌘N`) and left untouched is removed instead ("nothing written").
  Quitting with a draft open leaves it the same way first (2026-12-23): typing from the last second is saved,
  an untouched new draft is removed (it used to stay as an "Empty draft"). A draft that can't be read back in
  3 s (Vim not answering) doesn't hold the quit up.
- **Several drafts per topic.** Each key reopens only its own sort (changed 2026-12-12, same day): `r` your newest
  reply draft, `⇧R` your newest reply-all draft, `⇧F` your newest forward; when there is none of that sort a new
  one starts with the key's recipients (so `⇧R` after `r` no longer opens the reply with the wrong Cc). `⌘O`
  lists every sort, each tagged ↩ REPLY / ↩↩ REPLY ALL / → FORWARD / ✎ NEW in its own colour. `⌘⇧R` in a
  reply turns it into a reply all (adds the message's other To and Cc to what is there) and back (removes
  those); the draft's sort changes with it. The draft list moved off `⌘D` to `⌘O`. `c` anywhere is a new email (not on a topic): your newest new-email draft opens, or a new
  one. `⌘N` in any draft starts a new one of the same sort; the open one stays. "Newest" = the later of the last
  edit and the last time you had it open (`userOpenedAt`), so loading an older draft makes it the newest.
- **Agent drafts** never open by themselves: an agent's draft waits in the list until you load it; once you
  have opened it, it counts as yours for `r`. Tags: `AGENT · <name>` (made by an agent), `YOU EDITED` (you
  changed it after the agent's last edit; the agent's next edit clears it), `<NAME> EDITED` (an agent changed
  your draft last). `mossmail draft show` prints a NOTE and `youEdited: true` so the agent keeps your edits.
- **The header** says `N more drafts on this topic · M by an agent ⌘O` and the version (`v7 · editing v8 ⌘Y`).
- **`⌘O` draft list:** the topic's drafts (or the new emails), newest first, with tags and a preview of the one
  under the cursor; `↩` loads it (the open one is settled and kept), `c` new, `x x` delete (not the open one).
- **`4:drafts`** groups AGENT DRAFTS, then YOUR DRAFTS; inside each, one group per topic (◆ subject) and one for
  new emails (✎), newest first. Each row shows REPLY / REPLY ALL / FORWARD / NEW.
- **Versions** (`drafts/<id>/versions/v<n>.json`, full snapshots: recipients, subject, attachments, text):
  - Settled when you leave the draft, on `⌘S`, and on every `mossmail draft create` / `update` (the CLI first
    settles what is there, so the user's unsettled typing is kept as its own version). Nothing changed since the
    newest version → no new one.
  - `⌘Y`: a timeline, newest on top (NOW when the draft changed since the newest), who, when, words, and how the
    draft now differs (`now +3 −1 lines`, changed fields highlighted). Old versions are read only. `↩` on one
    asks, `↩` again rolls back: the draft now is settled, then a rollback version (`↺ rollback to v4`) with v4's
    content, and editing goes on as the next version.
  - Keep: Settings → Editor → Keep versions (default 50, 10–500, `-` `+`); past it the oldest goes, numbering
    goes on (v51 removes v1).
  - Only drafts have versions: sending or deleting the draft removes them all.
  - An agent's send review: `y` shows the versions, look only (rollback: `e` edit in draft, then `⌘Y`).
  - Agents: `mossmail draft versions | version <id> <n> | rollback <id> <n>`.
- **An agent edits the open draft:** nothing unsaved here → the app shows their text at once ("updated by
  claude · v9"); typing here not yet saved → yours is kept and saved over theirs, theirs stays as a version.

## 40. The help page: key lookup and search (user rules, 2026-12-18)

- **`?` opens it inside the window**: a panel with a margin all round, sections in up to three columns, scrolling
  inside the panel when they don't fit. The section of the screen it was opened from comes first, marked
  `HERE`, then Global, then the rest.
- **Every key is caught** while it is open; only `esc` closes it. `?`, `⌘W`, `⌘Q`, `⌘,`, `⌘R` do nothing but
  show what they do (`⌥⌘M` is a system-wide hotkey and may still reach the app).
- **Any key is looked up.** A card names the key (large keycaps that pop in) and each thing it does, on every
  screen, the screen you came from first (`HERE · THREAD`); in the sheet those rows light up (amber, left bar),
  the rest dim, and the sheet scrolls to the first. A key the app doesn't use anywhere: a red card, "not
  supported", with a shake.
- **Sequences go key by key**: `g` lists every shortcut that starts with g and how it goes on (`then i · go to
  1:inbox`); the next key within about a second narrows it; a key that is both a shortcut and the start of one
  (`x`, `xx`) shows both.
- **`/` searches the text**: the search box widens, typing filters the sheet to rows whose words or keys contain
  the text (a section whose title matches shows whole), matches are marked; `⌫` deletes, `⌘⌫` clears. The first
  `esc` ends the search (back to key lookup), the next closes the page.
- The list is `App/KeySheetData.swift`, audited against every key handler: a key not in it is a key the app
  doesn't use. Add a row there with every new key.

## 41. The Mail look (user rules, 2026-12-22)

A second look for people who aren't keyboard-first users. **Every feature and every key stays**; only the look
changes. The Terminal look stays as a choice (Settings → General, ⌘K, View → Look, and the Mail look's ⋯ menu), and
the first launch with looks asks which one to use. The design has 48 screens, light and dark.

- **A normal Mac mail app, mouse first.** Every action is a visible button, a menu item or a right-click item.
  Keys are learnt the Gmail way: in tooltips ("Archive (e)"), the app's menus and the `?` sheet, not as key
  labels on screen.
- **Tabs in the title bar**, no mailbox sidebar. The traffic lights sit in the tab bar (an empty unified toolbar
  makes the title bar 52 pt). Search box, "Updated just now" and a ⋯ menu at the right.
- **Split v2**: the topic list (380 pt) beside the open topic. **⌃⌘S** hides the list; then the list and the
  thread take turns like Gmail (click opens, Back / esc returns).
- **The selected row is shown in full beside the list** (user rule 2026-12-23): its whole thread (or linked
  topic), not a summary card, while the list keeps the keys. `o` / ↩ / a click moves the keys to it (same view,
  same place, no reload); esc gives them back and the thread stays. **The side without the keys fades a
  little** (`MS.dimmed`): the thread while the list has the keys, the list while a thread is open. It fades only
  while the keyboard is in use: a key the app uses turns it on, a click in the window turns it off, since with the
  mouse both sides take clicks (user 2026-12-23). Settings → General "Fade the side without the keys" (on by
  default; also in ⌘K) turns it off for good. A click in that side moves the keys there either way (after the
  clicked button's own action). The thread is read off the main
  thread: a move on its own loads at once; moves closer than 0.12 s (a held j/k) wait until the keys stop for
  0.12 s, so the list glides without drawing every thread it passes (2026-12-23: a hold at the default key repeat
  costs half the main-thread work it did with one load every 0.15 s). It reloads
  when new mail changes its row. Showing it doesn't mark it read; opening does (§23.5).
- **Narrow windows** (the minimum is 1100 × 640): a side pane beside a thread or draft (the agent session 480 pt,
  Help me write 360 pt) would leave the thread a column of single words, so while one is open and the thread would
  get under 560 pt, the list steps aside as with ⌃⌘S and comes back when the pane closes. Rows of fixed buttons
  that can't fit stack or shrink instead of widening the view (approval choices stack on the right; recipient,
  file and people chips end in "…" with the full text in a tooltip). Email tables scroll sideways inside the text
  column like code; pictures shrink to the column, keeping their shape. Notices sit above the bottom bars
  (selection bar, Send row, Sessions message field).
- **Inbox is always by time.** Grouping by status is only on 2:tracked, as a "By time / By status" switch;
  3:waiting is grouped by status. The keys follow the groups: `j` goes to the row below, whatever its time.
- **Thread**: an action row (Archive, Track, Status, Defer, Ask agent, ⋯), the info card (status, ✦ summary with
  Refresh on its "by" line, agent), messages as cards; the open message has Reply · Reply all · Forward under its
  time, which stays at the far right like every other message's time.
- **Colours "Indigo + pink AI"**: true-grey surfaces (no tint), indigo for actions, links and selection
  (#3e63dd buttons, #3a5bc7 / #9eb1ff text), pink for anything an agent wrote (#c2298a light, #ff8dcc dark),
  status colours (needs a reply amber, new response orange, follow-up red, done green; waiting for a reply a quiet
  solid grey so it doesn't stand out, cancelled an outlined grey: user 2026-12-23), avatar
  colours from the address. Every text pair at least 4.5:1. Light, Dark or Automatic.
- **Settings** is a Mac settings window with an icon toolbar (General, Accounts, Agents, Integrations, Editor,
  Diagnostics). What belongs to one account is on the Accounts page (section 46).
- **Light on the Mac**: native SwiftUI/AppKit, the Mac's font, lazy lists, WebKit only for the web view, agents
  in tmux outside the app, animations only on a change (no looping animation except while an agent writes).
- **Screenshots without the real app**: `scripts/preview-shot.sh` runs the debug build on a copy of the data
  folder (no sign-in files) with `-previewOnly` (nothing fetched, changed, sent or notified; the window is
  invisible) and writes the window to a PNG (`-shot`).
  A preview never starts, stops, types into or attaches to an agent session (the copy's records name the real
  app's live tmux sessions). Each area's screenshot arguments (`-ml…`) are listed at its `MailPreviewHooks`
  function.
- **Hands-on tests without the screen** (2026-12-23): `scripts/ui-test.sh <steps> <out>` runs a copy of the app
  with its own bundle id and settings (`com.bite.moss.email.uitest`, so the real app's settings are never
  written) on a copy of the data folder, read-only, and plays a step file (`App/Mail/UIScript.swift`, debug
  builds only): keys the way the key monitor sends them, clicks posted to that app only, shots, the model's
  state, CPU / instructions / memory, and main-thread stalls. `UITEST_RELEASE=1` measures an optimized build.
  A preview doesn't listen for `mossmail send` signals (they are for the real app).
- **Same behaviour in both looks.** Clicks, menu items and ⌘K commands send the same key through
  `AppModel.handle`. Example: ↩ in the 8:search field searches this Mac and ⇧↩ searches Gmail, in both looks.
- **Both looks have everything** (user rule 2026-12-30): what one look can do, the other can too, in its own style.
  The parts that came with the Mail look are in the Terminal look since then: the ⌘K command list (the current
  screen's actions, tabs, topics, look), the app menus Message / View / Go with the keys shown (items off when they
  don't apply or a field has the keys), 7:sessions, `v` in 8:search, and in Settings the look, the agent for new
  sessions, the line width, the Google client and today's agent requests. The lists, order and keys are shared
  (`MailPalette`, `MailSessionCenter`, `MailSearchPrefs`); only the drawing differs (`App/TerminalSessions.swift`,
  `App/TerminalPalette.swift`). A new feature is built in both looks, text only and without drawings in the
  Terminal look.
- **Only in the Mail look, on purpose**: the topic list beside the open thread (⌃⌘S, the fading side), light colours,
  the Settings window, the first-download card (the Terminal look shows the progress in the list), the look picker on
  the first launch. The Terminal look is always dark and shows one screen at a time.
- **Changing the look is never animated**: with an animation both looks are in the window for a moment and set its
  title bar against each other, until AppKit gives up on the layout and the app quits (found 2026-12-30, before it
  was released).
- **Left out on purpose**: bold / italic / link buttons when writing (the email text has paragraphs, lists,
  quotes and code only); a "reason" on a deferral (none is stored); Initialize on the missing-folder screen (an
  unplugged disk leaves an empty folder at the same path; a new folder is made in Settings → General).
- **Files**: `App/Mail/` — `MailStyle` (colours, fonts, buttons), `MailShell` (window, title bar, split),
  `MailList`, `MailThread*`, `MailCompose*`, `MailOverlays*` + `MailMenus` (pickers, help, ⌘K, menus, menu bar),
  `MailSettings*`, `MailSetup`, `MailSessions`, `MailSearch`, `LookPrefs`.
- **An agent's send request** (user rules 2026-12-23): the review sheet grows with the window up to 880 × 1000 pt
  and always keeps 32 pt clear around it (it fits the smallest window, 1100 × 640). The email's text takes the
  room that is left: as tall as the email, never under 100 pt, scrolling past that. A pink header band says who
  asks, the kind of email and where it comes from (no separate title row). The envelope rows and people chips
  have a little more room. Follow up stays on one line when it fits; otherwise its action goes under the
  sentence, never into the middle of it. Its scroll keys (j k scroll · ⌃D ⌃U half a page) moved from the
  sheet's corner to the key hint bar (§42); the buttons name their keys in tooltips only.
- **App icon** (user pick 2026-12-23, "C glass"): the back of an envelope made of frosted glass, its folds
  meeting under a pink flap, on a deep indigo body lit by indigo, violet and pink light that shows through the
  glass (the layered macOS 26 look), on the macOS 824 pt body with a soft shadow and a light rim on the glass.
  It replaced a white envelope with a pink AI spark the same day, which the user turned down. Drawn by
  `design/icon/variants.swift` (`v7c-glass-fold-on-glass`); the asset set is that 1024 px image scaled with
  `sips` to each size. The other directions (Glass, Key, Fold, Draft, Orbit, Stamp, and the Fold envelope on
  the Glass body as is and in white) are in `design/icon/variants/`. `scripts/generate-app-icon.swift` draws the
  Terminal look's old amber icon; running it would replace this one.
- **Menu bar icon** (user pick 2026-12-24, "2 · Faceted fold"): the app icon's folded envelope at 18 pt, its
  four folds in one ink at three strengths (flap full, pocket 68 %, sides 40 %) with thin cuts between them;
  the pocket's edges stop at the flap, which lies over it. With nothing waiting it is a template image, so
  macOS tints it like its own icons. A state colours only the flap and the count pill (yellow new responses,
  orange replies owed, red with a dot for data folder missing or fetching stalled), a shade deeper on a light
  menu bar; the rest is drawn in the menu bar's own ink. The image is drawn when shown
  (`NSImage(size:flipped:drawingHandler:)`), so it reads the status button's appearance; SwiftUI's
  `MenuBarExtra` hands the image to the button as is (checked 2026-12-24: it redraws when the bar turns
  light or dark). It replaced the first icon's outline envelope with a cursor bar, which turned all yellow,
  orange or red. Code: `MenuBarLabel` (`App/HelpAndMenuBar.swift`); the directions are drawn by
  `design/icon/menubar.swift` (`design/icon/menubar/`). Test switches:
  `-renderIcons <folder>` writes every state on a light and a dark bar; `-menuBarTestAlert clear | new3 |
  owed12 | problem` forces a state in the menu bar; `-menuBarDump <folder>` writes the status button's views,
  image and drawing (as is, light, dark) after 4 s and quits. A menu bar organiser can hide a new copy's item;
  then its appearance reads light whatever the bar shows, so check the real item with a screenshot.

## 42. The key hint bar (user rules, 2026-12-24)

The Mail look has a bar along the bottom of the window that shows the keys for what is in front of the user.

- **Always shown**, with no setting to hide it.
- **Mail look only.** The Terminal look shows its hints in its own bottom bar.
- **Hints only.** Status (fetching, counts, the agent) stays in the title bar.
- **Not in Settings** (user answer 2026-12-24): the Settings window has no bar, and neither does the in-window
  Settings screen.
- **One place to look.** Key hints that panels drew in their own corners moved into the bar: the agent's send
  request (j k scroll, ⌃D ⌃U half a page; `MailKeyHints` is gone), the draft's top row (esc close, ⌘↩ send),
  the Vim header (:wq, :q!) and the ⌘K commands' footer (↑↓ move, ↩ run, esc close). Caps that label one control
  stay where they are: the search field's `/`, the archive question's `d` and `c` cards, the agent picker's
  numbers, the status menu's rows.
- **The lists** are the reviewed draft (user 2026-12-24: "so far so good, implement it"; changes come from daily
  use). Every key in them is in KeySheetData. The code keeps them in `MailHints` (`App/Mail/MailHintBar.swift`).
- **Look** (approved with the draft): 30 pt, the title bar's colour with a line above. Keys are key caps like
  `Kbd`, labels 12 pt; most useful first; ⌘K Commands and ? Shortcuts at the right end after a divider (⌘K alone
  where `?` would type: a field, the draft's text; none in Vim, ⌘K, the help page and a yes/no question). A chip
  at the left names a mode (3 selected, Linking, Whole message, Vim, Agent has the keys); a grey note says what
  happens to other keys (Every key goes to Vim, Any other key: no).
- **Narrow windows**: hints drop from the end. Esc and moments are pinned and never drop. In the smallest window
  (1100 pt) a list loses only ⇧S Summarize; a thread keeps j k through esc Back to the list.
- **Which list**: the panel on top wins, in the order the panels stack (approval, yes/no question, image, help,
  ⌘K, agent picker, status / archive question, defer (typing a day: ↩ Defer, esc Stop typing), send
  review / send request, delete, versions, drafts list, Vim), then the agent pane when it has the keys, then setup
  (data folder, sign in, signing in, rules, agent access, first download), then the screen: draft (in the text or
  not), thread (whole message, an attachment picked, agent pane open), the tabs (Sessions, Search typing or
  results, Drafts, linking, subtopic list, typing in the list's search, selected rows, an empty list, Finished,
  a mail list; a list showing search results adds esc Clear the search).
- **Moments** (accent caps and label, at the front, pinned): u Undo archive (Bring them back after a batch, Undo
  untrack after L) from the archive until the next key or click; u Undo send · N s during the 10 s hold (not
  in a draft); ⌘R Retry now and esc Hide the banner while fetching is stalled (the list's own esc steps back);
  . Stop while a Gmail search runs.
- **Touches** (approved): after g or z the bar lists the second keys; holding ⌘ alone for half a second lists the
  ⌘ keys (a list's or a thread's), and a key, another modifier, letting go or leaving the app brings the hints
  back; a pressed key's cap lights and presses down for 150 ms.
- **Cost** (measured 2026-12-24, optimized test copy, 12 spaced j moves on All mail, main-thread instructions):
  the row is drawn by AppKit (`MailHintBarView`), not SwiftUI. A SwiftUI row was drawn again with every update of
  the window around it though nothing in it changed: 4.95 G against 4.58 G without the bar, about 8% more per
  move (30 j held: 2.1 G against 1.8 G). Caching it as one image or in an AppKit view both brought it back to
  the no-bar figure; the AppKit view was kept because a pressed key redraws only its own cap there. The view draws
  when its hints, its width or the appearance change; its drawing is clipped to its bounds (a window snapshot
  passes a dirty rect the size of the window). The bar's SwiftUI side reads the model, so it is evaluated when the
  model changes, as the window already is; the open thread's flags and a running search come from small readers.
  The keyboard's place (a field, the agent pane) is read once a moment after the last key or click, not watched.
  How it was found: with the bar compiled out the figure matched the build before the bar; a bar of one text
  cost nothing; plain-text caps cost a third as much as the drawn ones; clipping, accessibility, the layout and
  the press flash made no difference.
- **Tests**: `-previewSize 1100x640` draws a preview at another size; the UI script's `flags cmd` / `flags none`
  step sends a modifier change, and its keys go through the bar's hooks as the app's key monitor's do;
  `undomoment archive|batch|untrack` shows the undo moment (the test copy is read-only and can't archive); the
  preview's pretend send (`-mlSending`) shows its moment as the toast does.

## 43. Ready for the public (user decisions, 2026-12-28/29)

What makes the app usable for other people. Each part says whether it is built. What a part changes in an older
section wins over that section.

### 43.1 Bundle id (built)

- `com.bite.moss.email` (was `com.bite.ai.mossmail.mac`). A debug build is `com.bite.moss.email.debug` and the test
  copy `com.bite.moss.email.uitest`, so neither shares settings with the installed app.
- The first launch under the new id copies the old id's settings once (`SettingsCarryOver`). Sign-ins are files in
  the data folder and are not affected. macOS asks for notification permission once more.
- Apple Silicon only; macOS 26 or later. The first release is 1.0.0.

### 43.2 tmux inside the app (built)

- The app ships its own tmux (`Contents/Helpers/tmux`, built from source by `scripts/vendor.sh` with pinned
  checksums, only macOS libraries linked) and always uses it, also when Homebrew's is installed. Its socket is in
  the app's own folder (`~/Library/Application Support/<bundle id>/tmux.sock`), not in `/tmp/tmux-<uid>`, it reads
  only the app's config, and `TMUX` is cleared for it: the user's own tmux sessions and ours never see each other.
- `scripts/embed-tools.sh` (a build phase) copies tmux, Neovim and their licenses in and signs them with the app.
- The switch happened once, by hand on the user's Mac (user): every app session was stopped and deleted. Summaries
  are not in sessions (`threads/<id>/summary.json`) and stayed. The app has no code for it.
- An agent that is installed but not on a login shell's PATH (nvm and others write to `.zshrc`) is looked for once on
  the PATH of the person's terminal; its folder is remembered (`agentFolders`).

### 43.3 Sessions run only while they work (built)

- A session is in tmux only while its agent works or the user has its pane open. When a summary is saved, the
  session is stopped; its record and the agent's own history stay. The app looks at a session's screen every 1.5 s
  only while one runs without an open pane (`AgentScreen` reads working / needs you / idle for each agent), and stops
  it after two idle looks in a row.
- Leaving the pane stops the session. An agent that is still working finishes first. Leaving is closing the pane,
  opening another thread, or closing the window; switching to another app is not. Opening the pane again resumes the
  same conversation (`claude --resume`, `codex resume`, `agy --conversation`) behind `ResumingView`: a ring timed by
  the agent's last start and three steps (start, load, ready). The app saves each session's conversation id
  (`AgentConversation`). When the agent no longer has the conversation, a new one starts in the same folder and the
  view says so.
- A session that needs the user (a question, a permission prompt) says **Needs you** and stays up to 24 hours after
  its pane is left.
- Leaving a pane with unsent text in the agent's input asks first (`y` leaves and loses it, any other key stays);
  closing the window and quitting ask too.
- The Session Center shows a stopped session's record while the list is walked and resumes it only for `t` or a
  message.

### 43.4 Neovim inside the app (built)

- The app ships its own Neovim (`Contents/Resources/nvim`, the official build), started isolated as before (§12):
  the user's Neovim settings, plugins and parsers are not read. The Neovim path setting is gone.
- Settings → Editor → **Vim editing**, off by default, for both looks. While it is off, `⌘E`
  says "Vim editing is off · Settings → Editor", and the Vim button and hints are hidden.

### 43.5 Mail filters: the app follows Gmail (built 2026-12-29)

Replaces the app's own fetch rules (§23.12): the rules list, `mossmail rules` and the rules' setup step go away.

- The app reads the account's Gmail filters (`gmail.modify` allows it) and lists those that **skip the inbox**, each
  with a **Skip download** switch, plus one switch for all. They start on, later ones too. The filters are read again
  regularly.
- **Wording** (owner, 2026-12-29): the page is about one thing: these filters skip the inbox, and mail that
  skips the inbox needn't be downloaded.
  The name is "Skip download" everywhere (setup, Settings, hints, key sheet, guide); not "tick", not "leave robot mail
  in Gmail". In code the state is still called ticked.
- Mail matching a filter with skip download on is **filtered out**: not downloaded. It is still downloaded when its thread is
  tracked, when any message in the thread doesn't match, or when it is in the inbox.
- Turning it off downloads the filter's new mail from then on. Its older mail is not fetched.
- **Showing it**: a toggle in All Mail and in search results (`f`), off by default. When it is on, the rows already
  on this Mac show at once and Gmail is asked for the visible page only, live; a thin glowing line runs along the
  top of the list meanwhile. New rows slide in and never move the cursor or the scroll position.
- Opening one shows "not downloaded"; `↩` downloads it. A thread downloaded this way stays, and its later replies
  download too.
- **Clean up** (Settings, per filter and for all with skip download on): removes the matching mail already on this Mac, with a
  progress bar, only when asked. Tracked threads are never removed.
- Keys in Settings → Accounts → Mail filters: `␣` skip download on / off, `a` all, `c` clean up this one, `⇧C` clean up all, `o`
  Gmail's filters page. `E` on a mail opens Gmail's new-filter page with the sender filled in.
- The setup step also says that nothing changes in Gmail: the mail is still there and the filters keep working.

How it works:

- `Core/Rules/MailFilters.swift` keeps the filters in `accounts/<id>/mail-filters.json` (the filters as read, the
  unticked ids, the switch) and turns the ticked ones into Gmail searches: `-(…)` leaves their mail out of the first
  download and of keyword search, `{(…) (…)}` finds it. Filters are read at start, every 15 minutes with the fetch,
  when Settings → Accounts → Mail filters or the setup step opens, and when the app comes back after "Open in Gmail".
- A new thread is judged by a header check (`messages.get` metadata); size and attachment conditions, which headers
  can't answer, are asked with a search. A filter Gmail's search can't express is left alone: its mail downloads.
- The live rows (`f`) are asked for by the dates on screen plus some rows of look-ahead, 25 at a time, and are never
  written to disk (`ThreadOrigin.filtered`). Dates already asked aren't asked again until `⌘R` or a filter change.
  At the top of the list rows slide in; further down the first row on screen stays where it is.
- On a live row only looking, `↩` (download, then open), `L` (download and track), `E` and moving work.
- `mossmail filters [--json]` shows agents the filters and their ticks, read only.

### 43.6 Setup and the guide (built 2026-12-29)

- Steps: Look (with the data folder line: the default and **Change…**) → Google client → Sign in → Agent access →
  **Agent tools** → Mail filters → Download (with **Open at login**, on by default, also in Settings).
- **Agent tools** installs the `mossmail` command and the gmail skill for the agents found on the Mac. It says that
  no separate Gmail MCP server is needed, and whether agents can search all of Gmail or only the mail on this Mac.
- Every step has a short explanation, and opens the full guide (also in Help): installing, setup, agents and the
  gmail skill, tracking, filters, updates, exporting logs. It names no company.
- New accounts get the `tracked` label (§24). An account that has no record on this Mac but has the first version's
  `moss` and `moss-done` labels in Gmail, and no `tracked`, goes on with those, so its tracked topics are found.
- The data folder of a new Mac is made when the person leaves the first step, not at launch. A folder picked with
  **Change…** is used as it is when empty or already MOSS Mail's; otherwise a `MossEmail` folder is made inside it.
- The two client files are imported together: the one with "agent" in its name is the agents'. `h` opens the guide on
  every step, at its part. The guide is `Guide/guide.md` in the repo, shown by the app (`App/Guide.swift`).
- The command goes into the first folder on the PATH of the person's terminal that they can write to, else
  `~/.local/bin`; the skill names the full path too, so agents always find it.
- Open at login is asked of macOS once, when the first setup finishes. A Mac set up before it existed stays off.
- The setup agent's Chrome starts off the main thread; its pane shows the progress.

### 43.7 Agents and Google (built 2026-12-29)

- The agent meter shows only this Mac's use, and "team limit reached" once Google refuses: the 5,000 a day belong to
  the Cloud project, which a team may share, and no Mac can see the total.
- The gmail skill's order: the mail on this Mac → MOSS Mail's Gmail access → the agent's own Gmail tool, when MOSS
  Mail's is not set up or at its limit. The agent's own tool only searches and reads, and only when it is signed in
  to the same account (`mossmail status --json` names it; the tool's newest sent mail shows its own). It doesn't ask.
- Automatic summaries stay on by default, for tracked threads only. A linked topic's summary reads all its threads.
- Google's Workspace AI Tools Addendum (https://workspace.google.com/terms/ai-tools, from 2027-02-01) requires MCP
  for tools driven by an AI agent and for tools that collect user data for indexing or querying. It doesn't say
  whether a mail client whose local copy agents read counts. In a company's Workspace, a super admin can turn on the
  internal-use exception for the Cloud project. **Open for personal Gmail.**

- **Everyone brings their own Google client, for good** (user decision 2026-12-29). MOSS Mail won't become a public
  Google app with one shared sign-in. People make their own client in Google Cloud (setup agent or steps); a company's
  team can share the two client files.
- **The code is open source under the MIT license** (decided 2026-12-29). The download is signed with Bite Inc's Developer ID.

### 43.8 Updates and releases (built 2026-12-29)

- First install from a notarized DMG; updates through Sparkle from a feed on the web. Settings → General shows the
  version, "Check for updates" (`u`) and automatic updates on / off; the menu bar menu has the check too.
- An update installs at a quiet moment: no window open, no mail in the send hold, no agent working.
- A copy started from the DMG or Downloads offers to move itself to Applications.
- `scripts/release.sh` builds, signs, notarizes, packages, writes the feed, uploads, tags and makes the GitHub release
  with the disk image. **Every release needs the user's yes.** `scripts/install.sh` builds don't update themselves.
- Agents release with the skill `.claude/skills/deploy-moss-mail` (owner, 2026-12-29): they ask the owner for patch,
  minor or major, which is also the yes for that version. The version is in `project.yml`; `release.sh bump` raises it.
- After a release a copy of the version before updates itself from the web address (`scripts/try-update.swift`): a
  release counts as done when that worked.
- Sparkle's signing key is in the Keychain, never in git.
- The app draws its own update state (`App/Updates.swift`) instead of Sparkle's windows: Settings → General in both
  looks (`u` next step, `a` automatic), the menus, and a small "Update" in the title bar once one is ready.
- Quiet moment: asked once a minute, only while an update waits; twice in a row. No window or menu open, no draft, no
  send hold, no working agent. An agent that waits for the person lives on in tmux. The new copy then opens only in
  the menu bar, as it does when macOS opens it at login.
- The feed and the disk images are signed with our key and checked before anything is unpacked. A check every 6 hours.
- Without a feed address in Info.plist (every build but a release) the updater isn't started.
- One copy works on the mail at a time: a second one brings the first forward and quits.
- What changed is in `Guide/whats-new.md` (Help → What's New); a release takes its notes from there.
- Address (settled 2026-12-29): `https://jerryshan.com/moss-mail`, the page and the downloads in one folder. Page and
  README tell the same story in the same order: tracking, agents beside an email, every other session on the Mac, no
  server in between, then keys, search and the rest, with pictures instead of long text. No outlook on later features
  there.
- Steps for a release: `docs/releasing.md`.

### 43.9 Logs, diagnostics and signing out (built 2026-12-29)

- One log file per day in `<data folder>/logs`, kept for 7 days (`AppLog`, Core, off the main thread). Every line goes
  to the file at once, with milliseconds and the distance from UTC. A day stops at 10 MB (warnings and errors at 20),
  so a week fits into a file GitHub takes. The same line again only counts up.
- **What is in it:** start, quit and a run that didn't end normally; screens, keys, buttons, menu items and commands
  used; every request to Gmail that a person waits for, that changes something, that fails or takes 5 s; fetches that
  brought something; label changes, drafts, sends, tracking changes; agent sessions, summaries and `mossmail` commands
  with their times; network, sleep, updates, changed settings; moments when the window didn't react (0.4 s and up); once
  an hour memory, CPU and the sums of all requests.
- **What is never in it:** mail text, subjects, names, addresses, search words, typed text, file names, tokens. Callers
  pass ids, counts and times. A key is noted only while no text field, editor, search or agent has the keyboard, or
  with ⌘. `AppLog.clean` also takes addresses, tokens, the question part of links, home folders and names of files out of
  error messages. A new log line keeps to this; an error that a person sees goes through `MailController.failed`.
- While the data folder is away, nothing is written to it: up to 2,000 lines wait in memory.
- Settings → **Diagnostics** (both looks) has the two steps for a problem: `e` exports, `r` opens the form on GitHub with
  the version filled in; `o` shows the log files. Help menu and ⌘K lead there too.
- The zip: `logs/` (the last 7 days), `environment.txt` (version, Mac, macOS, displays, library and its disk, account
  kind, counts, agents and their versions, the settings in a fixed list) and `crash reports/` (macOS's, 30 days). All
  of it goes through `clean` once more. Nothing is ever sent by itself.
- GitHub: `.github/ISSUE_TEMPLATE/bug_report.yml` requires the zip, the time and the steps. The repo is public, so are
  the reports: the zip has to stay fit for that.
- Signing out removes the app's sign-in and the agents'. It asks whether to keep (default) or delete the mail on
  this Mac, and lists what exists only here: unsent drafts, tracking notes, summaries, linked topics, signatures,
  agent conversations. Gmail and the Google client files stay as they are.
- Deleting waits for a fetch under way, moves the account's folder to `tmp/` first and deletes it there (what an
  interruption leaves goes at the next start), then clears its rows from the index, its lines from `events.jsonl`,
  its sessions and the setup browser's profile.

### 43.10 Licenses (built 2026-12-29)

Help → Licenses (also Settings → General) shows what the app is made with and each project's license text:
`App/Licenses.swift`, texts from `scripts/vendor.sh` and `Licenses/`. A new library gets an entry there. Neovim's
official build contains unibilium (LGPL): the build stays unchanged and the page names its source. ncurses comes
from macOS.

## 44. Libraries (user decision, 2026-12-29)

The data folder is a **library**, as in Apple Music: one folder with everything, and the app can open another one. A
library is still a plain folder, so agents and `mossmail` work with the one that is open.

- **File menu**: New Library…, Open Library…, Open Recent, Show Library in Finder, Back Up Library…. The same in
  Settings → General (`n` `o` `b`) and ⌘K. ⌥ held while the app opens asks which library to use.
- **The app restarts to open another library.** Nothing of two libraries is ever in memory together. An open draft is
  saved first; a send in its hold has to be undone or finished; working agents are named and stop, because an agent's
  `mossmail` commands reach the library that is open.
- **Settings belong to the library** (`settings.json`): look, reading, fetching, editor, notifications, agents.
  They are copied into the app's preferences when it opens and written back a second after a change. A change made while
  the disk is away is kept on the Mac and saved when it is back. On the Mac stay: the library's place, the recent
  ones, window frames, open at login, updates. `LibrarySettings.names` is the list. A library from before this gets the
  settings of the Mac it was used on.
- **Back Up Library…** copies it to a new folder and compares every file with its original; nothing is fetched
  meanwhile. The index is copied by SQLite and checked. `tmp/` and the setup browser's profile are left out. The copy has
  its name only when it is complete; cancelled or failed, nothing stays. A backup holds the Gmail sign-in, and the
  panel says so. **To restore, open the backup.**
- **Sent after the backup**: such a draft is still a draft in the backup. After the first fetch, and again after the
  older mail is downloaded, a draft with the same recipients, subject, text and attachments as an email Gmail has as sent
  since is recorded as sent. The open draft is left alone.
- **Agent sessions** follow their library to its new place. Claude goes on with its conversation; Codex and
  Antigravity start a new one, with the session's files and summary.
- **Skill links** (`~/.claude/skills/gmail` and the others) that point to another library are pointed at the open one.
- `mossmail` still says `data folder not found: <path>`: agents know that message.
- Tests: a debug build with its own bundle id and `-previewOnly YES -testLibrary YES`; `-testPanelPath <folder>` answers
  the panels, `-testChooser YES` asks at launch.

## 45. Library updates (user decision, 2026-12-30)

When a new version of the app stores something differently, a **step** (migration) brings the library along. Code:
`LibraryMigrations` (the steps), `LibraryMigration` (what a step is), `LibraryUpdater` (runs them), in Core/Library;
`App/Accounts/LibraryUpdate.swift` and `LibraryUpdatePage.swift` (the pages).

- **The number belongs to the library**: `format` in its marker. A backup from years ago, opened later, gets every step
  it is missing, in order. A library with a higher number than the app's isn't opened. A library at the app's number
  costs one comparison at the start.
- **Two kinds.** A *background* step changes data by itself; the app, the agents' commands and the mail wait for it,
  usually a fraction of a second. A *page* asks for something only the person knows (the account names); behind
  it the mail is loaded and new mail keeps coming in.
- **Every step goes both ways.** `up` changes files only through `MigrationRun`, which keeps the old file first in
  `migrations/<n>/old`. Then the step's own check runs. Right: the number is raised, and the old files are deleted.
  Wrong: `down` puts them back, and the step is tried once more. After a crash or a power cut, the next start sees
  `run.json` and puts the old files back before anything else.
- **Old files exist only while a step is unfinished.** They are the values that the step changes, never copies of the
  mail. A step never deletes what can't be fetched from Gmail again.
- **Required or optional.** A required step that fails twice keeps the app on a page: what stopped, that everything is as
  before, **Ask Agent to Fix It**, **Try Again**, **Report a Problem…**; the app also looks for a newer version of itself.
  An optional one lets the app open with a line under the title bar (the same choices, and ✕); it is tried again by the
  next version of the app.
- **An agent's repair.** Each step has a guide that says what the data must look like, with an example. The agent looks,
  says what it found and asks before it changes anything; `mossmail repair keep <n> <path>` keeps a file before it is
  changed, so *Stop the Agent* undoes all of it; `mossmail repair check <n>` and the app use the step's own check. The
  session has them as `./library-repair`, the app's own `mossmail` for this library, so it works without the agent tools. The app
  goes on by itself when the check is right, optional steps that failed run again then too, and the agent's session
  stays in Sessions with what it did. A step that no agent can do by hand says so (`agentCanHelp: false`), and
  the page offers only the report.
- Meanwhile other `mossmail` commands say `the library has to be updated first: open MOSS Mail`.

**To add a step**

1. Take the next number and raise `DataFolderMarker.currentFormat` to it. Never change a step that was released: other
   libraries have run it. Correct it with a new one.
2. Write `missing` first: it says in words what isn't right yet, one line per file. It decides whether the step is
   needed, whether it worked, and whether a repair is right.
3. Write `up` with `run.editJSON`, `run.remove` and `run.copySecret`; for anything else call `run.keep(path)` first. It must also work on a library where a part is done
   already. Leave names that it doesn't know as they are. `down` is `run.putBack()` unless there is a reason.
4. Choose: background or page, required or optional (does the app work without it?), `agentCanHelp`.
5. Write the guide for somebody who has only the files: where, what right looks like, an example, what not to touch.
6. Test it in `LibraryUpdateTests` on a library as the older version left it: up, up on a half-done one, a failure in the
   middle and back, a missing or damaged file. Run the app on a made-up library with the old format
   (`-previewOnly YES -testLibrary YES`), in both looks.
7. Say here, below, what it does.

| Step | What it does | |
|---|---|---|
| 2 | notification settings from `settings.json` into every `account.json` | background, optional |
| 3 | the Google client file that an account signs in with into its own `auth/` | background, optional |
| 4 | asks for a name and a description of every account | page, required |

The page of step 4 takes the place of the mail until it is answered, in both looks (`onSetupPage`); the tabs, menus and
mail keys wait. An account that works already gets a setup page without the row of steps, and the text says why it asks.

Format 1 is the library before there were steps (1.0.0 to 1.0.2).

## 46. Several accounts (user decision, 2026-12-30)

Any number of Gmail and Google Workspace accounts in one library. On screen is **one of them, or all of them together**
(All Accounts, §48). With one: lists, search, sessions and drafts are about that one. The others go on in the background: they
fetch, their agents work, and each is as it was left when you come back. Not part of this: other mail services.

- **Name and description.** Every account has both, also a single one: the name for you (Work, Personal), the description
  for you and for agents ("Doctor, bank and family. No shopping."). They are asked right after the sign-in. A colour
  of six comes with it; it never stands alone, the name is always beside it.
- **Switcher**, at the left of the tabs: the account, and how many tracked topics in the *other* accounts need you
  (new response, reply owed). Its list has All Accounts first, then the accounts with their counts, Search All Accounts, Account Settings…,
  Add Account…. With one account it offers only Add Account; Settings → Accounts → "Show in switcher" hides that row,
  and with one account the whole switcher.
- **Keys**: ⌘0 all accounts, ⌘1 … ⌘9 one (also while a picture is open), ⌘⇧[ and ⌘⇧] around, with All Accounts before the
  first. In a picture ⌘0 switches between fitted and real size. The order is set in Settings by dragging (`J` `K`). The app opens with the account used
  last, or with All Accounts if it was left there. In the Terminal look's title bar, what doesn't fit beside the name and the
  tabs is left out in whole parts: first the account's address, then the folder, then the fetch.
- **Adding**: the setup without the steps that are once per Mac. It can be finished later; the account shows "Setup
  isn't finished", worked out from what is there. A new account goes to the end.
- **Google client**: a personal Gmail's file works only for that account, so it moves into the account's `auth/` after the
  sign-in. A Workspace's also stays in `clients/` for the next account of that organization.
- **Settings → Accounts**: the list, and for each account Account (name, description, colour, tracking labels, sign-in,
  mail on this Mac), Notifications, Signatures, Mail filters, Agents. Every other page is for all accounts.
- **Remove Account…** asks: keep the mail on this Mac (add the account again and everything is back) or delete it, with
  what exists only here (drafts, summaries). Kept mail is listed under the accounts with its size and Delete….
- **Sending.** A reply or a forward goes out from the account that has the mail; a new email from the one on screen.
  With several accounts, every question before sending has the account in a wide band in its colour ("Sending from Work"),
  the person's own emails and an agent's requests alike; with one account there is no band.
- **Changing the account** (user decisions, 2026-12-31). A new email can go out from any account until it is sent: a click on
  From, or `a` outside the text, lists the accounts (`j k`, `↩`, a number); Change Account in the question before sending has the
  same list. The draft moves to that account's Drafts with its text and attachments, takes that account's signature, and
  stays open with the cursor where it was: the app goes along to the account, on the same tab, and says nothing. Closing or
  sending it stays there; the account left behind is as if the draft had been closed. An agent's request changes its account
  without the app going anywhere. Replies and forwards say that they stay in their account. A draft that was open in the
  other account is closed and kept.
- **The seconds after Send** survive a switch: "Sending from Work" stays, `u` takes it back from any account, and the draft
  opens in its own. Every other undo belongs to the account on screen.
- **Searching all accounts, ⌘⇧F**: the search of All Accounts (§48). With one account ⌘⇧F is the search page.
- **Notifications** start with the account's name ("Work: New reply · Priya Raman") and open the topic in its account. **The menu bar
  icon** counts all accounts; its list has a heading per account and leaves out those that don't need you.
- **When Google ends a sign-in**, a line under the title bar says so with Sign In Again; stored mail stays readable, and
  the other accounts go on.
- **Agents**: `mossmail accounts --json` lists address, name and description. A command takes the account from
  `--account <name>`, or from the topic or draft it is about, or from the session (`MOSSMAIL_ACCOUNT`), or it is the only
  one; else it fails and lists them. The Gmail skill starts with the account that fits best and goes on to others only
  when it found nothing. Agents on this Mac can read the stored mail of every account; the setup says so.
- **In the code**: `AccountHub` has one `AppModel` with its `MailController` per account; the root view belongs to the
  one on screen (`.id`), so nothing of two accounts is drawn or mixed (All Accounts: §48). Panels about another account lie over it with
  that account's model (`hub.asking`). Files: `App/Accounts/`. A made-up library with two accounts:
  `demo-mailbox <folder> --two [--asks]`.

## 47. Finding: this page and all mail (user decisions, 2026-12-31)

**One box, two searches.** `⌘F` and `/` do the same everywhere: they open a panel at the top right of the window, below the
title bar, over the page (no extra bar). It always starts with **This page**. `Tab`, or a click, switches to **All mail** and
back; the words stay. This replaces §27, the search of §23.1 and the global search of §46.

- **This page only marks, it never filters.** Matches are pale yellow, the current one orange, with "2 of 4 in Tracked" and
  arrows for previous and next.
  - *A list*: the rows whose subject, sender, second line or emails have the words. The current one is the selected row. Matches
    inside the emails give the row an extra line, "5 matches inside the email", also when the row itself shows one.
  - *An open email*: every match of the whole thread, top to bottom: subject, summary, senders, texts. A closed email shows
    its matches in its line, or a "1 match" tag when the line doesn't have them; going there opens it. The email beside the list
    shows its matches too.
  - *A draft*: the matches in the text. *The question before sending*: the matches in the email about to go out; the box is at the
    top right of the question and has no All mail. `esc` closes the box first, and `⌘↩` sends also from it.
- **Quoted text counts once.** A repeat of an email that is in the thread isn't counted. A match only in quoted text is, and
  going there opens the quoted part. (Two thirds of all stored text is such a repeat.)
- **`n` and `N` go to the next and previous match, but only after `↩`**, which leaves the box. Before that every letter goes into
  the box, and only the arrow buttons move. There is no `⌘G`. `n` no longer means "new" anywhere: `c` does.
- **Opening a row keeps the search**: its matches are marked inside, `n` and `N` go through them, `esc` is back at the list with
  the search.
- **All mail** shows its results in the Search tab, behind the panel, while typing. `↩` keeps them (this Mac), `⇧↩` asks Gmail,
  opening a result keeps them too; `esc` before that brings back the search that was there. Results stay in the tab until
  it is closed (✕, `X`) or another search is made; the last ten are kept, `[` `]`. The tab's number or a click shows the
  results without the cursor in the box; without a search the box gets it.
- **On the Search tab** `⌘F` and `/` start with All mail, the old words selected, so typing replaces them; `Tab` finds inside the
  results. The only exception to "starts with This page". Sessions aren't searched: there the panel is All mail only.
- **`esc` goes back one step and never closes a search of all mail**: out of the box, out of the panel, back to where the person
  came from.
- **Drafts**: the cursor decides, as before. In the text everything is typed. `↩` in the box leaves the text for `n` and `N`; `i`
  puts the cursor at the match; the marks stay while writing. `esc` from the box without `↩` goes back to the text, at the old
  cursor, when the search began while writing. A draft opened from the marked list of drafts takes the search along, any other
  draft begins without one. Vim keeps its own `⌘F` and `/`. The marks are drawn over the text (the layout manager's temporary
  attributes), so they are never part of the draft.
- **Enter never sends.** `⌘↩` opens the question before sending and `⌘↩` sends from it, also an agent's request; a held key can't do
  both. A plain `↩` there says "⌘Enter sends".
- **Linking** has the same panel. A card on top of its list names every topic that will become one, first the one where `l` was
  pressed; ✕ takes one out, and it stays while searching. Results of all mail come into the same list with check boxes; the
  Search tab isn't touched, and `esc` goes from the results back to the list with every check kept. `l` on an email that is only in
  Gmail checks and downloads it (not to the inbox, not tracked); linking waits for that, and a download that failed says so: nothing
  is linked until it is unchecked or tried again. Email beside the list is only read here: Look Inside, or Check and Download.
- **A held `↩` does one thing**, everywhere outside text: it can't search and link, or link and open, in one go.
- **Settings and the guide** have no search. The shortcuts page keeps its own, and `⌘F` opens it like `/`.
- **What a match is.** *This page*: the typed text as one piece, anywhere, like a browser. *All mail*: every word where a word
  begins with it, which is what the index and Gmail find; the results mark exactly that. Case, accents, curly quotes and
  the kind of dash or space don't matter. One matcher (`TextFinder`) counts in the stored text and marks on screen, so the
  number is always what is marked.
- **Speed.** Looking inside the emails reads the index with a connection of its own, off the main thread (a word in 2,500 emails:
  0.03 to 0.05 s), and a newer key stops an older look. The web page view of an email is marked by the app's own script with
  CSS highlights in a separate world; the page isn't changed, and its scripts stay off.
- **Switching an email between text and web page** keeps the person at the match, or, without a search, goes back to the top of that
  email when they were further down (the shorter text has nothing at the old place, and the page stayed empty).
- **Testing**: `demo-mailbox <folder> --long` adds a topic of nine long emails with tables, code and quoted history (`counter`).

## 48. All Accounts (user decisions, 2026-12-31)

The mail of every account in one list, newest first. It is a page of its own, before the first account in the switcher, on
`⌘0`; the single accounts stay as they are. It is there with two accounts or more. With one, `⌘0` says "You have only one account.
All Accounts is there once you add a second one."

- **All tabs are mixed**: Inbox, Tracked, Waiting, Drafts, Sent, All mail, Sessions and Finished, with the counts of all accounts
  together. Every account is in it, there is no switch to leave one out; one whose setup isn't finished is not.
- **Whose mail it is** stands at the right end of a row's third line, tile and name in the account's colour, and under the title of
  the open email with the address. Terminal look: the name in front of the number of messages.
- **Everything works as in one account.** A reply goes out from the account the email came to. Closing an email, a draft or a
  search result comes back to the same place in the mixed list. Marked rows may be of several accounts: archive, track and
  summarize do each in its own account, and `u` brings all of them back at once.
- **Linking stays inside one account**: `l` lists and searches only that account's topics; marks of several accounts link
  nothing, and the message says why.
- **A new email** goes out from the first account (`⌘1`), and From changes that without leaving All Accounts.
- **Searching** (`⌘⇧F` from anywhere, or All mail here): results per account in the usual order, five each, then "Show N
  more"; `v` or a click shows one account; `↩` this Mac, `⇧↩` Gmail. Opening one stays here. `esc` goes back to where `⌘⇧F` was
  pressed. The results stay in this page's Search tab, never in the one of an account.
- **Sessions**: those of every account. One started here belongs to no account: it looks first in the account whose
  description fits best, then in the others. Its record has the account id `all`; the first account keeps it.
- **Signed out by Google**: a line with the account's name and Sign In Again; its mail stays in the list. `esc` hides it. The fetch
  status names the account that needs a look; when all are in the same state it has no name.
- **Left and found again**: the app starts here when it was left here. `⌘1` … `⌘9` go to one account as it was left there. A
  notification opens here when this page is on screen.
- **The same email in two accounts is two rows** (decision: not looked for).
- **In the code** (`App/Accounts/All*.swift`): there is no model of all accounts. Each account keeps its `AppModel`, all on the same
  tab, and one of them is the *owner*: the account of the row under the cursor, or of what is open. It is `hub.current`, so
  everything about one email works unchanged. `AllAccounts` merges the lists (`rows`), holds the shared cursor, marks and search,
  and hands the ownership over. While `j` is held the cursor runs ahead and the owner follows when the email is there or at
  the next other key (`settle`). An account has two places, alone and here (`changePlace`), so neither disturbs the other.
  Rows are named `account/thread`. Views read `model.listed`, `model.shownNotice`, `model.tabCount`, which are this account's own or
  everybody's. Speed: `demo-mailbox --two --many` makes 3,000 threads; holding `j` costs about the same as in one account.
