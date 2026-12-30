# MOSS Mail Guide

## Install

MOSS Mail runs on a Mac with Apple silicon and macOS 26 or later. You need a Gmail or Google Workspace account.

1. Open the `MOSS-Mail.dmg` file you downloaded.
2. Drag **MOSS Mail** onto the **Applications** folder.
3. Open MOSS Mail from Applications. The first time, macOS asks whether you want to open an app from the internet: click **Open**.

![Drag MOSS Mail to Applications](images/dmg.png)

Everything MOSS Mail needs is inside the app. It does not change your own tmux, Neovim or shell settings.

> The first time you open it, MOSS Mail walks you through the setup. It takes about five minutes, and every step has a **Guide** button that opens the matching part of this page.

## Set up

### Look and data folder

Pick how MOSS Mail looks. **Mail** is a normal Mac mail app with buttons and menus. **Terminal** is dense and driven by the keyboard. Both do the same things, and you can switch any time.

![The first step: pick a look](images/setup-look.png)

Your mail is kept in a folder on this Mac, `~/MossEmail`. Leave it there unless you want it somewhere else, for example on a bigger disk. **Change…** picks another place.

### Google client

MOSS Mail talks to Gmail directly, with a *Google client*: a small file that tells Google which app is asking. There is no server in between.

**Someone gave you MOSS Mail?** Ask the person who gave you MOSS Mail for the two client files, then import them here. Choose both at once: MOSS Mail puts each one in its place.

- `workspace.json` is for the app itself.
- `agent.json` is for AI agents (the *Agent access* step).

![Import the two client files](images/setup-client.png)

**Personal Gmail?** Google makes the client with one short form. It is free and needs no billing account.

1. Pick **Personal Gmail**, then press **Open Google's Page**. Sign in with the Gmail account you want to read in MOSS Mail.
2. The form is filled in already. Leave "Use this client for an AI-powered agent" off, tick Google's data policy and press **Continue**.
3. Press **Download JSON**. Google shows that window only once.
4. Back in MOSS Mail, press **Choose File…** and pick the file from your Downloads folder.

The client works only for the Gmail account that made it, so nobody else can use the file.

**A company account and no files?** Make a client for your organization. It is free too.

- **Let an agent set it up**: Claude Code, Codex or Antigravity opens Google Cloud in its own browser window and makes the client. It stops whenever Google needs you. This works for personal Gmail as well.
- **Show me the steps**: the same steps to do by hand, in about five minutes.

### Sign in

Your browser opens Google's sign-in page. Pick your account and allow MOSS Mail to read, label and send your mail. The sign-in is stored in your data folder and only your Mac user can read it.

With personal Gmail, use the account that made the client. Google calls the app `personal-mode-app` on that page: tick **Select all**, then **Continue**.

If MOSS Mail says the Gmail API is off, press **Turn On the Gmail API**, press **Enable** on Google's page, wait a minute and sign in again.

If Google says the app is blocked, a Workspace admin has to allow the client: Admin console → Security → API controls.

### Agent access

This step is optional. It lets AI agents on your Mac search **all** of your Gmail through MOSS Mail, read-only. Without it, agents can still read the mail that is on this Mac.

It is a second sign-in, with the second client file. With personal Gmail you make that file with the same Google form, this time with "Use this client for an AI-powered agent" ticked. Agents never see the sign-in itself: they ask MOSS Mail, and MOSS Mail asks Google. When Google wants your approval, the question shows up in the app.

### Agent tools

Agents use MOSS Mail through two small things, and this step installs both:

- the **`mossmail` command**, so an agent can search, read and draft;
- the **Gmail skill**, which teaches the agent how to use it.

There is one line for each agent on your Mac. You don't need a separate Gmail MCP server.

![Install the tools for your agents](images/setup-tools.png)

### Mail filters

Some Gmail filters skip the inbox: alerts, build reports, newsletters. Mail from a ticked filter stays in Gmail and is not downloaded, so your Mac isn't filled with it.

![Tick the filters whose mail stays in Gmail](images/setup-filters.png)

Your Gmail filters keep working, as in any mail app. A tick only decides what MOSS Mail downloads.

### First download

MOSS Mail downloads your inbox and tracked topics first, then the last 90 days in the background. You can use the app while it works.

**Open at login** starts MOSS Mail with your Mac, so new mail is already there. It sits in the menu bar and uses very little.

## Everyday mail

![The inbox with a topic open](images/inbox.png)

The tabs across the top are your mailboxes. Everything works with the mouse, and every action has a key. The bar at the bottom shows the keys that work right now.

| Key | What it does |
|---|---|
| `j` `k` | move down and up |
| `↩` | open the topic |
| `r` `R` `F` | reply, reply to all, forward |
| `c` | write a new email |
| `e` | archive |
| `u` | undo |
| `/` | search the mail on this Mac |
| `⇧↩` | in the search field: search all of Gmail |
| `1` to `9` | go to a tab |
| `⌘K` | find any command by name |
| `?` | all keys, with a search and a key look-up |

**Sending** always shows the whole email once more. After you press send there are a few seconds to take it back.

**Drafts** save themselves, and each keeps its earlier versions (`⌘Y`).

## Tracking

Track a topic with `L` when you need an answer, or owe one. MOSS Mail then works out where it stands:

- **New response**: a new email you haven't read.
- **Needs a reply**: they wrote, and you haven't answered.
- **Waiting for a reply**: you wrote last.
- **No reply**: you have waited longer than your reply window. It shows for how long.

![Tracked topics and where each one stands](images/tracking.png)

Tracked topics have their own tabs: **Tracked**, **Waiting** and **Finished**. `t` changes a status by hand, `d` puts a topic off until a day you choose, and `e` asks whether it ended as done or cancelled.

In Gmail, tracked topics wear a label (`tracked`). You can rename it in Settings → Accounts.

**Linked topics**: mark related topics with `x` and link them with `l`. They become one row with one summary.

## Agents

MOSS Mail works with Claude Code, Codex and Antigravity: the agents you already have on your Mac, with the plan you already pay for.

![A topic with its summary and agent](images/agent.png)

**Summaries.** A tracked topic gets a short summary, kept up to date as new mail comes in. Other topics get one when you ask (`⇧S`).

**An agent for a topic.** **Ask Agent** (`⌘J`) opens the agent beside a topic. Ask about the topic, or ask for a reply. The agent writes a draft; you review it and press send. An agent can never send mail by itself.

**From your own terminal.** With the tools from the setup, any agent on your Mac can use your mail. Just ask:

- "Find the email where Priya sent the arrival date, and tell me what she needs from me."
- "Draft a reply to the last email from Omar: Tuesday works, ten o'clock."
- "Which of my tracked topics are waiting for an answer for more than a week?"

An agent looks at the mail on this Mac first. If that isn't enough, it asks you before it searches all of Gmail. Google limits how many of these searches a team can make in a day; when the limit is reached, agents use the mail on this Mac until the next day.

To add or remove the tools later: Settings → Integrations.

## Mail filters

Settings → Mail filters lists your Gmail filters that skip the inbox.

![Mail filters in Settings](images/filters.png)

- **Ticked**: the filter's mail stays in Gmail and is not downloaded.
- **Not ticked**: its new mail downloads from then on.
- **Always downloaded**: tracked topics, mail in your inbox, and topics where any message matches no filter.

To see the mail that stayed in Gmail, press `f` in **All mail** or in a search. It shows up between your other mail, marked *Only in Gmail*. `↩` downloads a topic; it then stays on your Mac, and so do later replies.

**Clean up** removes mail that a filter already brought to this Mac. It stays in Gmail.

`E` on an email opens Gmail's new-filter page with the sender filled in. Choose **Skip the Inbox** there, and MOSS Mail follows it.

## Updates

MOSS Mail checks for a new version by itself and installs it at a quiet moment: when its window is closed, nothing is being sent and no agent is working.

Settings → General shows your version, has the switch for automatic updates, and a **Check for Updates** button (`u`). The menu bar icon has it too.

## Problems and logs

**No new mail?** The top bar shows when MOSS Mail last heard from Gmail, and `⌘R` checks at once. If a sign-in ran out, the app says so and opens the sign-in again.

**The data folder is missing?** If it is on an external disk, plug the disk in. MOSS Mail waits and never writes your mail anywhere else.

**Something is wrong?** Settings → General → **Export Logs…** (`e`) puts the logs of the last week into a zip file in a folder you choose. Send that file to the person who gave you MOSS Mail. The logs hold no mail text, no subjects, no addresses of other people and no sign-ins.

## Your data

- Your mail, drafts and notes are in the data folder on this Mac. Nothing goes to a server of ours: there is none.
- MOSS Mail talks to Google. The agents you use talk to their own services, as they do without MOSS Mail.
- **Signing out** asks whether to keep the mail on this Mac or delete it. Either way nothing changes in Gmail.
- To remove MOSS Mail: sign out and delete the mail, then drag the app from Applications to the Trash.
