---
name: gmail
description: Read and search the user's Gmail through MOSS Mail (the Mac mail app) with the `mossmail` CLI — the local copy first, Google's Gmail MCP server (through the app) only when needed — list and change tracked threads (the user's tracking label), save attachments, and draft replies or new emails that the user reviews and sends in the app. Use for any task that reads, searches, summarizes or answers from email, finds a thread, tracks or finishes a thread, downloads attachments, or drafts/sends an email or reply.
---

# Gmail through MOSS Mail

MOSS Mail is the user's Mac mail app. It keeps a **local copy** of their mail and holds the only Gmail sign-ins.
You never talk to Google yourself and never see a token: every Gmail action is a `mossmail` command.

- **Local copy** (`mossmail search`, `mossmail thread`): free, instant, works even when the app is closed. It has
  the inbox, everything tracked, and older mail as far back as the app has synced (often more than a year), plus
  threads downloaded earlier. Mail that the user's Gmail filters keep out of the inbox can be missing: it stays in
  Gmail (`mossmail filters` lists those filters).
- **All of Gmail** (`mossmail gmail search`, `mossmail gmail thread`): goes through the running app to Google's
  Gmail MCP server. Google allows **5,000 requests a day for each Google Cloud project**, and a whole team can share
  one: a search costs **10**, reading a thread **1**. Use it only when the local copy is not enough.
- **Changing mail** (drafts, sending): only through `mossmail draft` and `mossmail send`. Sending always waits for
  the user to review the whole email in the app and press send. Never use any other way to send.

`mossmail` is on the PATH (MOSS Mail installs it). If the shell can't find it, run
`"/Applications/MOSS Mail.app/Contents/Helpers/mossmail"` instead. `mossmail` alone prints the full command list;
`mossmail status --json` names the accounts and their tracking labels.

## Which account

The user can have several accounts in MOSS Mail, each with a name and a description that they wrote for you:

```bash
mossmail accounts --json     # {accounts: [{id, name, description, email, trackingLabel}]}
```

- **One account:** nothing to choose, leave `--account` out.
- **Several:** run this first. Take the account whose name and description fit the request, and pass
  `--account <name>` with every command (`mossmail search 'invoice' --account Work --json`). The user names one ("in my
  personal email") → that one.
- **Start with the account that fits best, and go on to the next one only when it has nothing relevant.** Don't
  search all of them at once. If you can't tell where to start, ask.
- **Say which account** an answer comes from: "In Personal, the clinic wrote on 30 December …".
- Commands with a topic or draft id find the account by themselves. A session that MOSS Mail started already has one:
  other commands use it unless you pass `--account`.
- `several accounts; pass --account <name>` with a list means that you have to choose.
- **Replies** go out from the account that the mail came to; that can't be changed. **A new email**: choose by the
  description and say which account it is from; when it isn't clear, ask before you create the draft. The user sees
  the account in the send window and can change it there.

## 1. Look in the local copy first (always)

```bash
mossmail search 'northwind invoice' --json          # newest first; add --max N (default 25)
mossmail search 'from:northwind subject:invoice after:2026/06/01' --json
mossmail thread <threadId> --json                   # every message's text, From/To/Cc, attachments
```

Search syntax: free words, `from:` `to:` `subject:` `label:` (the tracking label = tracked) `has:attachment`
`is:unread` `before:YYYY/MM/DD` `after:YYYY/MM/DD`.

- Every word must appear somewhere in the thread, and each word matches as a prefix: `self` also finds
  "self-order" and "selfie". Read the hits before trusting them.
- `from:` / `to:` match words in the name or address, not the exact address: use one distinctive word
  (`from:northwind`, `from:rivera`). Ticket systems often send from another domain
  (`noreply@northwind.atlassian.net`), so `from:northwind.com` can miss them.
- Try two or three phrasings (product names, ticket numbers, sender words) before deciding the local copy has
  nothing.

### What the JSON looks like

Use these field names as they are; don't guess others (`body`, `id`, `thread.messages` don't exist). Every
address (`from`, each entry of `to` / `cc` / `bcc`) is one string like `"Jane Doe <jane@x.com>"`, and
`attachments` is always a list of **filename strings**, never objects (`a.get("filename")` fails).

```text
search --json  → {query, source, count, threads: [{threadId, subject, snippet, lastFrom, lastFromEmail,
                  lastDate, messages (a count), unread, hasAttachment, tracked, local}]}
thread --json  → {threadId, subject, source, tracked,
                  messages: [{messageId, date, from, to: [str], cc: [str], subject, text, attachments: [str]}]}
threads --tracked --messages --json
               → {source, count, lastFetchAt, threads: [{threadId, subject, messages (a count!), status, …,
                  messageList: [{messageId, date, from, to, cc, fromMe, unread, snippet, attachments: [str],
                  text (with --text)}]}]}
draft show --json → {draftId, kind, mode, from, to: [str], cc: [str], bcc: [str], subject, body, rev, status,
                  createdBy, lastEditedBy, byAgent, youEdited, attachments: [str], updatedAt, threadId?, …}
```

Note `messages`: a list in `thread`, a number in `search` and `threads` (whose list is `messageList`). Dates are
ISO 8601 (UTC). `mossmail gmail …` commands return Google's own format instead: look at its keys before parsing.

Read the whole thread (`mossmail thread`) before answering from it. Message text can be long (quoted history,
ticket-system footers, tracking links): summarize, don't paste. Answer with the subject, date and sender of
the emails you used.

## 2. Decide whether to search all of Gmail

Go to Google only when the answer is not in the local copy. Examples:

- "We just got an email about X, read the thread": the local copy has it. Never go to Google.
- "Find the ticket from two years ago where we asked Northwind which version to install": search the local copy
  first; if nothing fits, the mail is probably older than the copy.

When the local copy has nothing useful, **ask the user before searching all of Gmail**, unless their request
already said so ("search my whole Gmail"). Say what you found locally, then for example:

> Nothing about that in MOSS Mail's local copy. Search your whole Gmail?

`mossmail gmail usage` (free; works without the app) shows what agents on this Mac used today and whether Google has
refused because the team's limit is reached. How much the rest of the team used is not known. The limit resets at
midnight Pacific time; `usage` shows that moment in local time.

## 3. Search all of Gmail (through the app)

```bash
mossmail gmail search 'northwind version package' --max 10 --json --by "<your name, e.g. claude>"
mossmail local <threadId> <threadId> …                # which results are already in the local copy (free)
mossmail thread <threadId> --json                      # read those locally (free)
mossmail gmail thread <threadId> --json --by "<you>"   # only the ones that are missing (1 each)
```

- Gmail query syntax works (`from:` `subject:` `after:` `older_than:1y` `has:attachment` …). Keep `--max` small.
- One good query beats several vague ones: each search costs 10.
- Pass `--by <your agent name>`: the user sees it in the app.

**Google may ask the user first.** Reading mail from outside the user's organization can need their approval:
the app comes forward with "GOOGLE ASKS" and the command waits (up to `--wait` seconds, default 300). Tell the
user to look at MOSS Mail if you expect it. Outcomes:

| exit | meaning | what to do |
|---|---|---|
| 0 | done | use the result |
| 6 | the user declined | stop; don't retry, don't try another way unless they ask |
| 8 | MOSS Mail is not running | ask the user whether to start it; if yes, `mossmail launch`, then retry |
| 9 | the user did not answer in time | tell them it is waiting in MOSS Mail; retry only if they ask |
| 10 | the team's limit for today is reached | your own Gmail tool (below), else the local copy; say so and give the reset time |
| 4 | agent access not set up | your own Gmail tool (below), else say it can be set up in MOSS Mail → Settings → Accounts |
| 11 | Google error | report the message |

### Your own Gmail tool, only as a stand-in

You may have a Gmail tool of your own (a Gmail MCP server or connector). Use it **only** after exit 4 or 10, and
**only to search and read**. The user has agreed to this: don't ask again, just say which one you used.

1. It must be signed in to the account you are searching (`email` in `mossmail accounts --json`).
   With your tool, find the newest **sent** mail (`in:sent`, one result) and compare the address it is from.
   Different, or you can't tell: don't use the tool.
2. Drafts, sending, labels, archiving and tracking still go through `mossmail`, never through that tool.
3. Threads you find there may already be on this Mac: `mossmail local <threadId>` says so, and the local copy has
   the tracking status too.

Never retry a failed search in a loop. Other read tools: `mossmail gmail tools` (free) lists them;
`mossmail gmail call <tool> --args '<json>'` runs one. The agent sign-in is read-only: tools that change Gmail fail.

## 4. Tracked threads

The user tracks threads in MOSS Mail (`L`); every agent reads the same set. In Gmail they wear the user's tracking
label (`trackingLabel` in `mossmail status --json`; it differs per person). Status is worked out by the
app: `waiting` (the user wrote last), `follow-up` (waiting past the reply window), `new-response` (unread reply),
`reply-owed` (read, not answered), `done` / `cancelled` (finished by hand).

```bash
mossmail threads --tracked --json                    # local copy: status, followUpAt, summary
mossmail threads --tracked --messages --json         # + every message (From/To/Cc/date/snippet)
mossmail threads --tracked --messages --text --json  # + full text of each message
mossmail threads --tracked --finished --json         # include done / cancelled
mossmail fetch                                        # the app fetches from Gmail now; waits until done
mossmail track <threadId>                             # start tracking (downloads the thread if needed)
mossmail mark <threadId> done|cancelled               # finish it (kept as history, under its own label)
mossmail mark <threadId> auto                         # reopen a finished thread
mossmail untrack <threadId>                           # stop tracking altogether (removes the label)
```

- Reading the list needs no app and no quota. Run `mossmail fetch` first when the answer must be current (exit 8:
  the app is not running; read the local copy and say how old it is from `lastFetchAt`).
- `track`, `mark`, `untrack` and `fetch` go through the app (they change Gmail labels with the app's sign-in).
  None of them use the 5,000-a-day quota.
- The answer is `{"source":"local","count":N,"lastFetchAt":"…","threads":[…]}`. Each thread has `threadId`,
  `subject`, `messages` (a count), `lastDate`, `lastFrom`, `unread`, `status`, `setByHand`, and when they apply
  `followUpAt`, `deferredUntil`, `summary` (`headline`, `full`, `current: false` = newer mail since it was
  written) and, with `--messages`, `messageList` (`messageId`, `date`, `from`, `to`, `cc`, `fromMe`, `unread`,
  `snippet`, `attachments`, and `text` with `--text`).

## 5. Attachments

```bash
mossmail attachments <threadId> --out /tmp/gmail-attachments/<threadId> [--message <messageId>]
```

Saved attachments come from the data folder; the rest the app downloads (needs the app). Attachments may hold
sensitive data: save only to a task-specific folder and report the paths.

## 6. Finding people ("add Sam to the Cc")

```bash
mossmail contacts sam --json             # [{name, email, address, sentTo, received, threads, lastDate}, …]
mossmail contacts 'sam r' --json         # every word must match: name word starts, or any part of the address
mossmail contacts northwind.com --max 20   # everyone at a domain
```

- Built from the local copy's From / To / Cc, best first: people the user writes to rank above people who only
  wrote to them, recent above old. Free, no app needed.
- One clear match (or the first far ahead, e.g. written to 55 times vs 2) → use its `address`. Several plausible
  people (two Sams the user writes to) → ask which one, showing name and address. No match → ask for the address;
  never guess one.
- Prefer the address already used in the thread when the person appears there.

## 7. Drafts and sending (through the app)

```bash
mossmail draft create --thread <threadId> --body-file reply.md --by claude     # reply-all (default)
mossmail draft create --thread <threadId> --reply --body-file reply.md          # reply to the sender only
mossmail draft create --to a@x.com --subject 'Subject' --body-file mail.md       # new email
mossmail draft show <draftId>
mossmail draft update <draftId> --rev <n> --body-file reply.md
mossmail send <draftId>          # the app shows the whole email; the user presses send or declines
mossmail draft list [--thread <threadId>] | status <draftId> | delete <draftId>
mossmail draft versions <draftId>              # every kept version, newest first
mossmail draft version <draftId> <n>           # one version's recipients, subject and text
mossmail draft rollback <draftId> <n> --by claude   # back to v<n>; the text before is kept as a version
```

`mossmail` alone prints every command and flag (`--forward`, `--attach <file>`, `send --no-wait`,
`fetch --wait <s>` …).

- The body is Markdown-lite (paragraphs, lists, `code`, and fenced code blocks: a line with ``` above and below;
  the app shows them as code boxes and sends them as preformatted blocks). Check the recipients with `mossmail draft show` first.
- A reply needs the thread in the local copy. If it isn't, it can't be drafted here: tell the user.
- `mossmail send` waits for the user: `sent <id>` (0), `declined` (6), `deleted` (4), still `waiting` (7).
  If the user takes the email back from the review to edit it, it prints `returned for editing` and keeps
  waiting: then `sent <id> · the user edited it before sending` with what they changed and the text that went
  out (0), `deleted` (4), or `still a draft …` (7) with what they changed so far.
- Never send without the user asking for it, and never to anyone the user did not name. Creating and
  updating drafts needs no asking.
- Drafts live in MOSS Mail (its Drafts tab), not in Gmail's Drafts folder.
- A topic (thread) can hold several drafts: the user's and agents'. Your drafts are listed in the app as AGENT
  drafts; the user's `r` never opens one by itself, they pick it from the topic's draft list.

### Drafting: save to MOSS Mail at once, change the same draft

A draft is safe: it stays in MOSS Mail until the user sends it. No approval is needed to create or change one.

1. When the user asks to draft, write or prepare an email or reply, write the body to a task file (e.g.
   `/tmp/gmail-draft-<thread-or-slug>.md`) and **save it straight away** with `mossmail draft create`
   (reply-all unless asked otherwise). Before creating a reply, check `mossmail draft list --thread <threadId>`:
   if you already made a draft for this request there, update it instead of making a second one. Leave the
   user's own drafts on the thread alone unless they ask you to change one.
2. Tell the user it is in MOSS Mail's Drafts and show the To / Cc / Subject and the body, so they can review it
   in the conversation or in the app.
3. Every change they ask for goes into **the same draft**: edit the file, then
   `mossmail draft update <draftId> --rev <rev> --body-file <file>` (also `--to` / `--cc` / `--subject` when those
   change). `--to`, `--cc` and `--bcc` **replace** the whole list: to add someone, take the current list from
   `mossmail draft show <draftId> --json`, add the new address, and pass them all (`--cc 'a@x.com,B Name <b@y.com>'`). Take `rev` from the last `draft create` / `draft show --json`. Exit 5 means the user edited it in the
   app since: run `mossmail draft show <draftId> --json`, apply the requested change to *their* text, and update
   again with the new `rev`. Never overwrite their edits.
4. **"the user edited"**: `draft show` / `draft list` say `made by claude · the user edited` (JSON `youEdited: true`) when
   the user changed your draft in the app after your last change; `draft show` also prints a NOTE. Read their
   text first (`mossmail draft versions <draftId>` and `draft version <draftId> <n>` show what they changed:
   compare their version with your last one). Keep their edits and build on them; if a requested change
   conflicts with what they wrote, say so and ask. Your next `draft update` clears the mark.
5. **Versions**: every `draft create` / `draft update` you make is one version (v1, v2, …), and each time the
   user leaves the draft in the app is one too, so nothing is lost: to undo a change, `mossmail draft rollback
   <draftId> <n> --by claude` (the draft takes v`n`; what it had before stays as a version, so a rollback can
   itself be undone). The newest 50 are kept (a setting); sending or deleting the draft removes them all.
6. Sending is separate and needs the user's word ("send it"): `mossmail send <draftId>`. The app shows the whole
   email and the user presses send (or declines).
7. **Never guess what happened to a draft.** After `declined`, `still a draft` or `waiting`, and whenever the user
   says they changed or sent something themselves, run `mossmail draft status <draftId>` (and `draft show` while
   it is a draft) and report what it says: whether it was sent, taken back to edit, or declined, who saved it
   last and when. Never call a draft "unchanged" or "not sent" without having just read it. After `still a draft`,
   ask the app to send it again only when the user says so.

### Write like a person

- **Sign every email.** Before writing, run `mossmail signatures --json` and `mossmail writing`:
  - `signatures`: the user's signatures (`name`, `text`, `default`). Use the default unless the context or the
    writing notes call for another (e.g. a short, casual reply → a shorter one; the user named one). End the body
    with a sign-off line that fits the tone (`Thanks,`, `Best,` …), then the signature text exactly as stored.
  - Exit 4 (`shared: false`): the user keeps signatures private; end with the sign-off line only.
  - A draft that already ends with one of the signatures (the app can start drafts with it): keep it, never add
    a second.
  - `writing`: the user's own notes on tone and sign-offs; follow them.
- One paragraph = one line in the file; a blank line between paragraphs. Never hard-wrap prose at 72/80 columns
  (no `fold`, `fmt`); lists, quotes, code and the signature keep their own lines. Before `draft create` /
  `draft update`, check for lines that end mid-sentence and join them.
- No AI footers, "Generated with…" lines or tags in the subject.

## Rules

- Local copy first; Google only when needed, and ask before an all-of-Gmail search.
- Several accounts: the best-fitting one first, and say which one you used.
- Never read or print MOSS Mail's token files (`accounts/*/auth/`) or client files (`clients/`).
- Never call Gmail's REST API yourself. Google's MCP server: through `mossmail`, or your own Gmail tool as section 3
  allows.
- Quote at most a short line from an email; summarize the rest.
