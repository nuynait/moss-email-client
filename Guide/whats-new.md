# What's New in MOSS Mail

## 1.0.3

The first time you open this version, it asks for a short name and a description of your account, such as Work. That is how you and your agents tell accounts apart.

- **Several accounts.** Add more Gmail and Google Workspace accounts: click the account's name at the top left, then **Add Account…**. `⌘1` to `⌘9` switch between them. The others keep getting their mail, and a reply goes out from the account the mail came to.
- **All Accounts.** With two accounts or more, `⌘0` shows the mail of all of them in one list.
- **One search for everything.** `⌘F` or `/` opens a small panel. **This page** marks every match in the list, the email or your draft. Press `tab` for **All mail**: `↩` searches this Mac, `⇧↩` all of Gmail. `⌘⇧F` searches all your accounts.
- **`⌘↩` sends.** A plain `↩` no longer sends an email, so you can't send one by accident.
- **Linking topics is easier.** Press `l`, check the emails that belong together, and a card shows what they will become. You can find the others in all your mail.
- **An agent can set up Google with less.** It needs Google Chrome and Claude Code, Codex or Antigravity. Everything else is inside the app, and MOSS Mail tells you if Chrome is missing.
- **The Terminal look can do everything the Mail look can**, with agent sessions, `⌘K` commands and all settings.
- **Fixed:** an email on its way could be sent twice by pressing "send now" again, and quitting could hang while an email was waiting to go out.

MOSS Mail updates your library when it opens. Older versions can't open that library afterwards.

## 1.0.2

- **Diagnostics.** When something doesn't work, open Settings → Diagnostics. **Export Diagnostics…** makes one zip with the logs of the last 7 days, the version, your Mac and settings, and crash reports. **Report a Problem…** opens a form on GitHub: add the zip, the time it happened, and the steps that make it happen again.
- **Logs that say more.** MOSS Mail now writes down what it did, how long it took and what failed. Your mail, subjects, names, addresses and searches stay out of it.

## 1.0.1

- **Mail filters say what they do.** The page lists your Gmail filters that skip the inbox, each with a **Skip download** switch. With it on, the filter's mail isn't downloaded to this Mac. You find it in the setup and in Settings → Mail filters.

## 1.0.0

The first version for people other than its maker.

- **Your Gmail on this Mac.** Mail is stored here, so lists, threads and search open at once. Archiving, labels and sending go to Gmail.
- **Tracked topics.** Track a thread and MOSS Mail keeps its status: a new response, a reply you owe, waiting, or a follow-up date.
- **Agents on your mail.** Ask Claude Code, Codex or Antigravity about a thread, let them draft a reply, and send it yourself.
- **Two looks.** Mail, with buttons and menus, and Terminal, for the keyboard. Both do the same.
- **Your Gmail filters count.** Mail your filters keep out of the inbox can stay in Gmail instead of on this Mac.
- **Libraries.** Everything is in one folder. Back it up, open the backup, or start an empty one next to it, from the File menu.
- **A guide.** Help → MOSS Mail Guide explains the setup and every part of the app.
