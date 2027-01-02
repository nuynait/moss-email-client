<p align="center">
  <img src="docs/images/icon.png" width="128" alt="The MOSS Mail icon">
</p>

<h1 align="center">MOSS Mail</h1>

<p align="center">
  <b>Email that thinks ahead.</b><br>
  A Gmail app for the Mac that works like your assistant. It tracks the emails that matter,<br>
  tells you when to reply and when to follow up, sums up each thread,<br>
  and has your AI agents draft the answers.
</p>

<p align="center">
  <a href="Guide/guide.md#install"><b>Install</b></a> ·
  <a href="Guide/guide.md"><b>Guide</b></a> ·
  <a href="Guide/whats-new.md"><b>What's new</b></a>
</p>

<p align="center">
  <img src="docs/images/tracking.webp" alt="Tracked emails with their statuses, and one open with its summary">
</p>

## Every important email has a status

| Status | Meaning |
|---|---|
| **New response** | They answered. You haven't read it. |
| **Needs a reply** | Your turn. |
| **Waiting for a reply** | Their turn. Nothing to do. |
| **No reply** | The answer is late. Time to follow up. |

Track an email with `L`, or switch on tracking for every email you send. When an answer is late, MOSS Mail tells you:
defer it with `d` until Monday, or have an agent draft the follow-up.

## Your agents write. You press send.

<p align="center">
  <img src="docs/images/agent.webp" alt="Claude Code beside an email, with the reply it drafted">
</p>

Open **Claude Code, Codex or Antigravity** beside any email. It reads the thread first, then does what you ask, on the
plan you already have. Tracked emails get a new summary with every message; for any other email, press `⇧S`.

## All your other sessions know your email too

An agent doesn't have to run inside MOSS Mail. Every session on your Mac can search your mail, read it and draft an
answer, whatever it is working on, even while the app is closed:

| Session | You ask | It does |
|---|---|---|
| Claude Code in `web-shop` | *Add Bright Cup to the stockists page. Anna emailed me when they open.* | Finds the date in Anna's email and changes the page |
| Codex in `warehouse` | *Lena still hasn't answered about the grinders. Draft a short follow-up.* | Reads the thread and saves a draft in MOSS Mail |
| Antigravity in `events` | *Who is waiting for an answer from me by email?* | Lists the four people and what each one needs |

One button installs the skill for all of them. You don't need to set up a Gmail MCP server in any agent.

**Nothing leaves without you.** When a session wants to send, MOSS Mail shows you the whole email. Press `⌘↩` to send
it, and you still have ten seconds to undo. A plain `↩` never sends.

<p align="center">
  <img src="docs/images/send.webp" width="640" alt="Codex asks to send an email from the Work account: recipient, subject and full text, with Don't Send, Edit First and Send from Work">
</p>

## All your accounts, one list

Add as many Gmail and Google Workspace accounts as you like. `⌘1` to `⌘9` switch between them, and `⌘0` shows the mail of
all of them in one list. A reply always goes out from the account the mail came to, and agents know what each account is
for.

<p align="center">
  <img src="docs/images/accounts.webp" alt="All Accounts: work and personal email in one list, each with the name of its account">
</p>

## No server in between

- The app signs in to Google directly, and only your Mac holds the sign-in.
- Mail, drafts and notes stay in one folder on your Mac. Nothing is collected.
- What an agent reads goes to its own service, as it does today.

## Everything has a key

`j` and `k` move, `r` replies, `e` archives. The bar at the bottom shows the keys that work right now, `⌘K` finds any
command by name, and `?` shows them all:

<p align="center">
  <img src="docs/images/keys.webp" width="860" alt="The shortcut page with every key">
</p>

## Search is instant

`⌘F` or `/` opens the same small panel everywhere:

- **This page:** marks every match in the list, in the open email or in your draft.
- **All mail:** press `tab`. `↩` searches the mail on this Mac, also offline, and `⇧↩` all of Gmail.
- **All accounts:** `⌘⇧F`, from anywhere.
- **An agent:** for when you only remember what it was about.

## One look at the menu bar

<p align="center">
  <img src="docs/images/menu.webp" width="330" alt="The menu bar menu: 3 new responses, 2 need a reply, 1 to follow up, 1 waiting, for a work and a personal account">
</p>

The icon shows when somebody answered or you owe a reply. Click it to see who.

## And everything a mail app should do

Reply, reply all and forward · attachments and inline images · archive with undo · drafts that keep their earlier
versions · signatures · notifications · related threads joined into one topic · no download for mail that your Gmail
filters keep out of the inbox · Vim for the text · light, dark and Terminal looks · updates that install themselves

<p align="center">
  <img src="docs/images/terminal.webp" width="860" alt="Tracked emails in the Terminal look">
</p>

## Get started

You need a Mac with Apple silicon, macOS 26 or later, and a Gmail or Google Workspace account. The setup takes about
five minutes: the **[guide](Guide/guide.md)** has every step with pictures, and the app opens the same guide at the
step you are on. Claude Code, Codex or Antigravity can do the Google part for you, if you have Google Chrome.

## Report a problem

[Open an issue](https://github.com/nuynait/moss-email-client/issues/new/choose). These three have to be in it, because
without them the cause usually can't be found:

1. **The diagnostic zip.** Settings → Diagnostics → **Export Diagnostics…** (`e`), soon after it happened.
2. **When it happened**, with date and time.
3. **The steps** that make it happen again.

The zip holds the app's logs of the last 7 days, the version, your Mac and your settings, and crash reports. It never
holds mail, subjects, names, addresses or your sign-in.

---

**Working on the code?** [AGENTS.md](AGENTS.md) has the build, test and install commands, [DESIGN.md](DESIGN.md) is the
full specification, and [docs/releasing.md](docs/releasing.md) describes a release. The people and emails in the pictures
are made up.

MOSS Mail is open source under the [MIT license](LICENSE). The licenses of the software inside it are in
[Licenses](Licenses) and in the app, under Help → Licenses.
