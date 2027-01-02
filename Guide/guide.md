# MOSS Mail Guide

## Install

MOSS Mail runs on a Mac with Apple silicon and macOS 26 or later. You need a Gmail or Google Workspace account.

1. Open the `MOSS-Mail.dmg` file you downloaded.
2. Drag **MOSS Mail** onto the **Applications** folder.
3. Open MOSS Mail from Applications. The first time, macOS asks whether you want to open an app from the internet: click **Open**.

![Drag MOSS Mail to Applications](images/dmg.png)

Everything MOSS Mail needs is inside the app. It does not change your own tmux, Neovim or shell settings. Two things are up to you: **Claude Code, Codex or Antigravity**, if you want to work with agents, and **Google Chrome**, if an agent should do the Google setup for you.

> The first time you open it, MOSS Mail walks you through the setup. It takes about five minutes, and every step has a **Guide** button that opens the matching part of this page.

## Set up

### Look and library

Pick how MOSS Mail looks. **Mail** is a normal Mac mail app with buttons and menus. **Terminal** is dense and driven by the keyboard. Both do the same things, and you can switch any time.

![The first step: pick a look](images/setup-look.png)

Your *library* is one folder on this Mac, `~/MossEmail`, with your mail, drafts, settings and sign-in. Leave it there unless you want it somewhere else, for example on a bigger disk. **Change…** picks another place, or opens a library you already have.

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

- **Let an agent set it up**: Claude Code, Codex or Antigravity opens Google Cloud in its own Chrome window and makes the client. It stops whenever Google needs you. This works for personal Gmail as well.
- **Show me the steps**: the same steps to do by hand, in about five minutes.

**What the agent needs:** Google Chrome, and one of the three agents, installed and signed in. If Chrome isn't on your Mac, MOSS Mail says so and opens its download page. The agent gets a Chrome window of its own, so your usual browser, its tabs and its sign-ins stay as they are. You sign in to Google in that window yourself. By hand you need neither: any browser works.

### Sign in

Your browser opens Google's sign-in page. Pick your account and allow MOSS Mail to read, label and send your mail. The sign-in is stored in your library and only your Mac user can read it.

With personal Gmail, use the account that made the client. Google calls the app `personal-mode-app` on that page: tick **Select all**, then **Continue**.

If MOSS Mail says the Gmail API is off, press **Turn On the Gmail API**, press **Enable** on Google's page, wait a minute and sign in again.

If Google says the app is blocked, a Workspace admin has to allow the client: Admin console → Security → API controls.

### Name and description

Give the account a short **name**, such as Work or Personal, and a **description** of what it is for: "Doctor, bank and family. No shopping and no newsletters." The name is how you tell your accounts apart. Agents read both to pick the right account, so say what belongs there and what doesn't. You can change them any time in Settings → Accounts.

### Agent access

This step is optional. It lets AI agents on your Mac search **all** of your Gmail through MOSS Mail, read-only. Without it, agents can still read the mail that is on this Mac, in every account.

It is a second sign-in, with the second client file. With personal Gmail you make that file with the same Google form, this time with "Use this client for an AI-powered agent" ticked. An agent can make it for you here too, with Google Chrome as above. Agents never see the sign-in itself: they ask MOSS Mail, and MOSS Mail asks Google. When Google wants your approval, the question shows up in the app.

### Agent tools

Agents use MOSS Mail through two small things, and this step installs both:

- the **`mossmail` command**, so an agent can search, read and draft;
- the **Gmail skill**, which teaches the agent how to use it.

There is one line for each agent on your Mac. You don't need a separate Gmail MCP server.

![Install the tools for your agents](images/setup-tools.png)

### Mail filters

This page lists your Gmail filters that skip the inbox. With **Skip download** on, MOSS Mail doesn't download the filter's mail to this Mac. It is on for all of them at first; turn it off for mail you want here.

![Each filter that skips the inbox has a Skip download switch](images/setup-filters.png)

Nothing changes in Gmail: the mail is still there, and your filters keep working.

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
| `⌘F` or `/` | find on this page; `tab` searches all your mail |
| `1` to `9` | go to a tab |
| `⌘0` | all accounts in one list |
| `⌘1` to `⌘9` | go to one account |
| `⌘⇧F` | search all accounts |
| `⌘K` | find any command by name |
| `?` | all keys, with a search and a key look-up |

**Finding** works the same everywhere. `⌘F` or `/` opens a small panel at the top right.

- **This page** marks every match in the list, in the open email or in your draft. In a list it also looks inside the emails. `↩` goes to the first match, then `n` and `N` go to the next and the one before.
- **All mail** (press `tab`) searches everything. `↩` looks at the mail on this Mac, `⇧↩` asks Gmail. The results stay in the **Search** tab until you close them with ✕ or search for something else.

**Sending** always shows the whole email once more, and `⌘↩` sends it. A plain `↩` never does. After that there are a few seconds to take it back.

**Drafts** save themselves, and each keeps its earlier versions (`⌘Y`).

## Accounts

MOSS Mail can hold as many Gmail and Google Workspace accounts as you like. You see one at a time, or all of them in one list. The others keep getting their mail, and their agents keep working.

**Add one**: click the account's name at the top left and choose **Add Account…**, or go to Settings → Accounts. The setup is shorter than the first time. You can finish it later and keep using your other accounts. With personal Gmail, every account needs its own Google client, made while you are signed in to that account.

**Switch**: click the account's name, or press `⌘1` to `⌘9`, or `⌘⇧[` and `⌘⇧]` for the one before and after. The number beside the name is how many tracked topics in your *other* accounts need you.

**All Accounts** (`⌘0`, or the first row under the account's name) mixes the mail of all your accounts, newest first. Every row shows its account, and everything works as in one account: a reply goes out from the account the mail came to, and you can select mail of several accounts and archive it together. Only linking topics stays inside one account.

**Search all accounts** with `⌘⇧F` from anywhere. `↩` looks at the mail on this Mac, `⇧↩` asks Gmail. The results are listed by account, and `v` shows one account only. They stay in the **Search** tab of All Accounts, and `esc` takes you back to where you were.

**Sending**: a reply goes out from the account the mail came to. A new email starts in the account on screen, in All Accounts in your first one. To send it from another one, click **From**, or press `a` when the cursor isn't in the text, and pick the account. The draft moves there with its text and attachments, takes that account's signature, and the app follows it. The question before sending has the account in a wide colored band at the top, also when an agent asks, and you can still change it there.

**Settings → Accounts** has the order (drag them), and for each account its name, description, color, notifications, signatures, mail filters and agent access. Notifications start with the account's name.

**Remove Account…** asks whether to keep the account's mail on this Mac. If you keep it, everything is back when you add the account again. Nothing changes in Gmail.

## Tracking

Track a topic with `L` when you need an answer, or owe one. MOSS Mail then works out where it stands:

- **New response**: a new email you haven't read.
- **Needs a reply**: they wrote, and you haven't answered.
- **Waiting for a reply**: you wrote last.
- **No reply**: you have waited longer than your reply window. It shows for how long.

![Tracked topics and where each one stands](images/tracking.png)

Tracked topics have their own tabs: **Tracked**, **Waiting** and **Finished**. `t` changes a status by hand, `d` puts a topic off until a day you choose, and `e` asks whether it ended as done or cancelled.

In Gmail, tracked topics wear a label (`tracked`). You can rename it in Settings → Accounts.

**Linked topics**: emails about the same matter can become one row with one summary, one status and one agent session. Mark them with `x` and press `l`. Or press `l` on one of them: the list gets check boxes, and a card on top shows what will be linked. Check the others with `l`, also on other tabs, and press `↩`. If one isn't in the list, press `⌘F` and then `tab` to find it in all your mail. An email that is only in Gmail is downloaded when you check it. Press `l` on a linked topic to add an email or take one out.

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

Settings → Accounts → **Mail filters** lists the account's Gmail filters that skip the inbox.

![Mail filters in Settings](images/filters.png)

- **Skip download on**: the filter's mail is not downloaded to this Mac. A new filter starts this way.
- **Skip download off**: its new mail downloads from then on.
- **Always downloaded**: tracked topics, mail in your inbox, and topics where any message matches no filter.

To see the mail that wasn't downloaded, press `f` in **All mail** or in a search. It shows up between your other mail, marked *Only in Gmail*. `↩` downloads a topic; it then stays on your Mac, and so do later replies.

**Clean up** removes mail that a filter already brought to this Mac. It stays in Gmail.

`E` on an email opens Gmail's new-filter page with the sender filled in. Choose **Skip the Inbox** there, and MOSS Mail skips the download too.

## Updates

MOSS Mail checks for a new version by itself and installs it at a quiet moment: when its window is closed, nothing is being sent and no agent is working.

A new version sometimes has to change how your library is stored. It does that when it opens, usually too fast to see. If it doesn't work, MOSS Mail puts everything back as it was and tells you what stopped. You can try again, let one of your agents repair it, or report it. Your mail is safe either way. An older version can't open a library that a newer one has updated.

Settings → General shows your version, has the switch for automatic updates, and a **Check for Updates** button (`u`). The menu bar icon has it too.

## Problems and logs

**No new mail?** The top bar shows when MOSS Mail last heard from Gmail, and `⌘R` checks at once. If Google ended a sign-in, a line at the top says so: press **Sign In Again**. Until then you can read everything that is on this Mac.

**Your library is missing?** If it is on an external disk, plug the disk in. MOSS Mail waits and never writes your mail anywhere else.

**Something is wrong?** Report it on GitHub, soon after it happened, so that the logs still have it:

1. Settings → **Diagnostics** → **Export Diagnostics…** (`e`) saves one zip in a folder you choose. It holds the logs of the last 7 days, the version of MOSS Mail, your Mac and your settings, and macOS's crash reports.
2. **Report a Problem…** (`r`) opens the form on GitHub. Drop the zip there, and write **when it happened** (date and time on your Mac's clock) and **the steps that make it happen again**. All three are needed to find the cause.

![Diagnostics in Settings](images/diagnostics.png)

The zip never holds mail, subjects, names, addresses, what you searched for, names of files, or your sign-in. Everyone can read the form, so leave those out of what you write, and cover them in screenshots.

## Libraries and backups

Everything MOSS Mail keeps is in your *library*: one folder with your mail, drafts, follow-ups, agent sessions, settings and Gmail sign-in. You can have more than one, as in Apple Music. One is open at a time, and each has its own sign-in and settings.

- **Open another library**: File → **Open Library…** or **Open Recent**. MOSS Mail restarts with it. Agents still working stop first; MOSS Mail asks you before that.
- **Start with an empty one**: File → **New Library…**. The library you use now stays as it is.
- **Choose at the start**: hold `⌥` while MOSS Mail opens.
- **Move it**: quit MOSS Mail, move the folder in the Finder, then hold `⌥` while MOSS Mail opens and choose it.

### Back up

File → **Back Up Library…** copies the library to a new folder and compares every file with its original. You can't use MOSS Mail while it copies. Copying the folder yourself works too, if you quit MOSS Mail first.

> A backup has your Gmail sign-in in it. Keep it as safe as a password.

### Go back to a backup

File → **Open Library…** and pick the backup. MOSS Mail then works in that folder and gets the newer mail from Gmail. If you want to keep the backup unchanged, copy it in the Finder first and open the copy.

Drafts you sent after the backup are recognized and taken off the drafts, so you don't send them twice. Follow-up dates, summaries and notes are as they were on the day of the backup.

Don't keep the library you work in inside iCloud Drive, Dropbox or a similar folder: they change files while MOSS Mail uses them.

## Your data

- Your mail, drafts and notes are in your library on this Mac. Nothing goes to a server of ours: there is none.
- MOSS Mail talks to Google. The agents you use talk to their own services, as they do without MOSS Mail.
- **Removing an account** (Settings → Accounts) asks whether to keep its mail on this Mac or delete it. Either way nothing changes in Gmail.
- To remove MOSS Mail: remove your accounts and delete their mail, then drag the app from Applications to the Trash.
