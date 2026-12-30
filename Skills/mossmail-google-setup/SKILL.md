---
name: mossmail-google-setup
description: Set up the Google OAuth clients MOSS Mail (a native Mac Gmail app) signs in with, by driving Google Cloud Console in a browser with agent-browser. Part A is the app's own client (Workspace or personal Gmail account); part B is the AI-agent client for Google's Gmail MCP server (agent access). Stops and asks the user whenever Google wants them to sign in, verify or accept terms. Use when MOSS Mail's Login screen or its Agent access step started this session, or when someone asks to set up MOSS Mail's Google client or agent access.
allowed-tools: Bash(agent-browser:*), Bash(npx agent-browser:*)
---

# MOSS Mail · Google client setup

Two parts. The session prompt says which one:

- **A. The app's own client** (the Login screen): everything from "Cost" to "Finish" below.
- **B. Agent access** (the Agent access step, after sign-in): the section "B. Agent access" at the end. It reuses
  the project from part A and adds a second client, so agents can read Gmail through Google's Gmail MCP server.

## A. The app's own client

MOSS Mail is a native Mac mail app. It talks to Gmail through the Gmail REST API with its **own** OAuth client.
This skill creates that client in Google Cloud Console and saves its JSON where the app looks for it. The app's
Login screen watches for the file and offers sign-in as soon as it is there.

The session prompt says which kind of account this is: **workspace** or **personal**. If it doesn't, ask.

| | workspace (company Google Workspace, e.g. name@company.com) | personal (name@gmail.com) |
|---|---|---|
| Follow | "Steps for a workspace account" | "Steps for personal Gmail" (one Google form) |
| Project lives | under the company's organization | under the personal account; the form makes it |
| Google's user type | **Internal** | **Personal** |
| Who can sign in | anyone in the organization | only the Google account that made the client |
| Sign-in lifetime | does not expire | does not expire |
| Client file | `<data folder>/clients/workspace.json` | `<data folder>/clients/personal.json` |

## Cost: free for both kinds, and keep it that way

Checked against Google's docs on 2026-12-10, Personal mode on 2026-12-29:

- A Google Cloud project, the Gmail API, the consent screen and OAuth clients cost nothing and need **no billing
  account**, for a Workspace account and for a personal Gmail account alike.
- Google Workspace APIs (Gmail included) run on the **Standard tier** by default: no charge and no billing
  account, and usage on it never appears on a bill. Its per-minute quotas are far above what one mail client uses.
  Charges exist only on the opt-in **Scaled tier** (billing account plus a quota request).
- No Google verification (and no paid security assessment) is needed: a workspace client is **Internal**, a
  personal client is in **Personal mode**. Verification is only for public apps.

So, whatever a page offers, never: add or link a billing account, start the "free trial" or any trial credit,
request a quota increase, choose the Scaled tier, enable APIs other than the ones named here, or click **Prepare for
verification** / **Submit for verification**. If a step seems to require billing or payment details, stop and
wake the user (rule 1): something is wrong.

## Rules

1. **Stop for the user** whenever Google asks them to sign in, pick an account, pass 2-step verification,
   confirm their password, or accept terms of service. Wake them (skill mossmail-wake-up, `./wake-me --browser
   "<what is on screen and exactly what to do>"`), then end your turn and wait for their reply (often "done"). Never type a password or a code, never read one out of the page, and never
   ask the user to paste one into the chat.
2. Never print, paste, log or commit the client secret. Do not `cat` the downloaded JSON; check it with the
   Python one-liner below, which prints only the client type and id. While Google's **OAuth client created** dialog
   is open, take **no snapshot, screenshot or page text**: the secret is on the page, also in a button's label.
3. Change nothing else in the user's Google Cloud: no deleting, no IAM changes, no other APIs, no other
   projects. Create one project at most, and none when the user names one to use.
4. Take a snapshot before every click (`agent-browser snapshot -i`) and click by ref. Console pages change;
   read labels rather than trusting the paths below word for word.
5. Ask before installing anything.
6. Everything happens inside MOSS Mail's agent pane. Never ask the user to run a command, open Terminal or start
   anything themselves: run it yourself. When something fails, try the fallbacks below; if none works, stop and
   say what failed (with the error) and what the user can do in the pane.

## Browser

**Started by MOSS Mail** (an `agent-browser.json` is in your working folder): the app has already opened a
Google Chrome window for this session, with its own profile (never the user's everyday Chrome). That file
connects every `agent-browser` command to that window. Run plain commands from the working folder:

```bash
agent-browser open https://console.cloud.google.com/
agent-browser snapshot -i
```

- Never pass `--headed`, `--profile`, `--session`, `--cdp` or `--auto-connect`; never start Chrome or another
  browser yourself; never run `agent-browser close` (the user signs in in that window).
- If agent-browser cannot connect, the user closed the window: ask them to press `b` in MOSS Mail to open it
  again, then retry.

**Run outside MOSS Mail** (no `agent-browser.json`): use a headed browser with a persistent profile,
`agent-browser --headed --profile <data folder>/browser/setup open https://console.cloud.google.com/`.
If `agent-browser` is missing, ask the user, then install it (`brew install agent-browser` or
`npm i -g agent-browser`).

The first page will be Google's sign-in. **Stop (rule 1)**: wake the user with the mossmail-wake-up skill,
`./wake-me --browser "Sign in to Google in the setup Chrome window with your <kind> account, then press Send done."`,
then end your turn and wait. The window is a normal Chrome window: they click and type there. Do the same for
every later stop (verification, terms, the admin step), and wake them once more when the client file is saved.
(Personal Gmail: open the form from "Steps for personal Gmail" first, so the sign-in leads straight to it.)

**If agent-browser fails** (a socket, connection or permission error): report the exact error and stop. Do not
work around it outside the app.

**If Google refuses the sign-in** ("This browser or app may not be secure", or a loop back to sign-in): guide the
user through the steps below in that same window, one step at a time, and check each result with a snapshot.

## Steps for personal Gmail

Google's **Personal mode** page makes the project, turns on the Workspace APIs (Gmail is one of them) and creates the
client in one form. There is no consent screen to fill in, no scopes page, no list of test users, no "unverified app"
warning, and the sign-in doesn't end after 7 days. Tested with MOSS Mail's scopes on 2026-12-29.

1. Open the form, with Google's own parameters that fill it in:

   ```bash
   agent-browser open "https://console.cloud.google.com/auth/overview/personal?apis=ws&clientType=desktop"
   ```

   Google asks for the sign-in first (rule 1). It must be **the Gmail account MOSS Mail will read**: no other account
   can use the client afterwards. A new Cloud user also gets a terms dialog: that is the user's to accept.
2. Snapshot the form and set it up:
   - **Select Project**: "Create a new project" (Google names it `personal-mode-app`). If the menu lists a Personal
     project from an earlier MOSS Mail setup, ask the user which one to use.
   - **Application type**: Desktop app.
   - **Name**: **MOSS Mail Mac**. Only the console shows it.
   - **Use this client for an AI-powered agent**: **off**. It can't be changed later.
   - Do not tick the policy box and do not press Continue: agreeing to Google's policy is the user's step.
3. Wake the user for the last three clicks:

   `./wake-me --browser "In the setup Chrome window: read Google's data policy, tick 'I agree', press Continue, then press Download JSON in the window that opens. Google shows it only once. Then press Send done."`

   End your turn and wait. Do not look at the page until they reply (rule 2).
4. Check the file as in "Check the file" below. The download goes the same way as for a workspace client: MOSS Mail
   moves it to `<data folder>/clients/personal.json` by itself. No file means the window was closed before the
   download: open the form again, pick the same project, make one more client (**MOSS Mail Mac 2**), delete nothing.
5. Check that the Gmail API is on: https://console.cloud.google.com/apis/library/gmail.googleapis.com?project=<id>
   (`project_id` from the client file, read with Python, never by printing the file). **Manage** means it is on.
   **Enable** means the form didn't turn it on: pressing it accepts Google's API terms, so wake the user to press it.

Then go to "Finish".

An older personal project with the user type **External** can't be switched to Personal, and its sign-in ends every 7
days while it is in Testing. Make a new one with the form; leave the old one alone.

## Steps for a workspace account

### 0. Look for a project to reuse (always, before creating anything)

The user may already have a project for this (an earlier MOSS Mail setup, or their own Gmail tool). Ask before
creating a second one.

1. Open https://console.cloud.google.com/cloud-resource-manager (all projects the account can see, with their
   organization). Snapshot it and list the projects.
2. Candidates: projects whose name or id mentions mail, gmail or moss, plus any the user named. For each (at most
   about 6, the most likely first), check without changing anything:
   - Gmail API: https://console.cloud.google.com/apis/api/gmail.googleapis.com/overview?project=<id> (enabled
     shows metrics; not enabled shows an **Enable** button: do not press it here).
   - Clients: https://console.cloud.google.com/auth/clients?project=<id> (names and types; Desktop is the one
     that matters).
   - Audience: https://console.cloud.google.com/auth/audience?project=<id> (it must be Internal).
   - Location: under the company organization, not "No organization".
3. If there is at least one candidate, wake the user (`./wake-me "<short list>"`) with one line per candidate:
   name (id) · organization · Gmail API on/off · Desktop clients · audience. End with: "Reply with a project id
   to reuse it, or new to create a MOSS Mail project." Then end your turn and wait.
4. No candidate, or the reply is `new`: go to step 1 and create one. A project id: use it as **the project** from
   step 2 on, and follow the "reusing" notes in each step.

A reused project must sit under the company organization: the Internal audience is only offered there. If the picked
one doesn't fit, say why and ask again.

### 1. Project (new)

- Open https://console.cloud.google.com/projectcreate . Name **MOSS Mail**. Under **Location** pick
  the company organization (not "No organization"). If creating a project is not allowed, stop: the user needs
  a Workspace admin to grant "Project Creator" or to create the project for them.
- Wait for the project to finish creating and make sure it is the selected project (top bar).
- An account can own only a limited number of projects. If creation fails with a project quota
  message, do not request more: wake the user and offer to reuse one of their projects (step 0) instead.

### 2. Gmail API

https://console.cloud.google.com/apis/library/gmail.googleapis.com → **Enable** (check the project picker shows
the project first). Reusing: skip if it is already enabled.

### 3. Consent screen (Google Auth Platform)

Reusing a project whose consent screen is already set up: other apps in that project use it too. Do not rename
it or change its audience. If the scopes in step 4 are missing, say exactly what you would add and wait for the
user's yes. If its audience isn't Internal, go back to step 0.

https://console.cloud.google.com/auth/overview → **Get started** if offered.

- App name **MOSS Mail**; user support email: the signed-in account.
- Audience: **Internal**. (If Internal is missing, the project is not under the organization: go back to step 1.)
- Contact email: the signed-in account. Agree to the user data policy only after the user says yes (rule 1).

### 4. Scopes

https://console.cloud.google.com/auth/scopes → **Add or remove scopes** → add:

- `https://www.googleapis.com/auth/gmail.modify`
- `https://www.googleapis.com/auth/gmail.send`

Save. A warning that these are sensitive/restricted is expected; nothing needs submitting for verification.

### 5. Client

Reusing a project with an existing Desktop client: Google shows a client secret only once, when the client is
created, so an existing client's JSON can't be downloaded again. If the user still has that JSON file, stop
here: they import it in MOSS Mail with `i`. Otherwise create a new client as below (adding a client changes
nothing for the existing ones).

https://console.cloud.google.com/auth/clients → **Create client**:

- Application type **Desktop app**, name **MOSS Mail Mac**.
- If asked whether the client is for an AI agent ("Use this client for an AI-powered agent" / agentic), leave it
  **off**: MOSS Mail is a mail app using the REST API. Agentic clients are only for Google's Workspace MCP
  servers, and the choice cannot be changed later.
- Create. Google now shows the **OAuth client created** dialog. The client secret is shown only in this dialog,
  never again: **do not navigate away, reload or close it** until the JSON is saved.
- Click **Download JSON** by its name, without a snapshot (rule 2):
  `agent-browser find role button click --name "Download JSON"`. Never use `agent-browser download`: on MOSS Mail's
  browser it saves nowhere.
- Started by MOSS Mail: the browser saves the file in the data folder's `tmp/downloads/`, and MOSS Mail moves it
  to `<data folder>/clients/<kind>.json` within a few seconds by itself (exact paths: your AGENTS.md). Do not
  move, open or `cat` it.
- Outside MOSS Mail: it lands in `~/Downloads/client_secret_….json`; move it as in step 6.
- If the dialog was lost before the download: create one more Desktop client (**MOSS Mail Mac 2**), delete
  nothing, and tell the user the unused one can be deleted later.

### 6. Check the file

Wait up to 15 seconds for the file, then check it (prints only the type and the client id):

```bash
f="<client file path from your AGENTS.md or prompt>"
for i in $(seq 1 15); do [ -f "$f" ] && break; sleep 1; done
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); k="installed" if "installed" in d else "web"; print(k, d[k]["client_id"])' "$f"
```

The check must print `installed <id>.apps.googleusercontent.com`. `web` means the wrong application type:
create a Desktop app client instead. If the file never appears, wake the user: the download did not happen.

Outside MOSS Mail only, first move the download into place:

```bash
kind=workspace   # or personal
d=~/MossEmail     # MOSS Mail's data folder (Settings shows it)
mkdir -p "$d/clients" && chmod 700 "$d/clients"
src=$(ls -t ~/Downloads/client_secret_*.json | head -1)
mv "$src" "$d/clients/$kind.json" && chmod 600 "$d/clients/$kind.json"
```

### 7. Workspace admin (only if sign-in is refused)

If MOSS Mail's sign-in later shows "access blocked" or "admin approval required", a Workspace admin must allow
the app: Admin console → Security → Access and data control → API controls → Manage third-party app access →
add the client id from step 6 as **Trusted**. Tell the user; you can't do this unless they are the admin.

## Finish

Leave the browser open (MOSS Mail closes it when the session is deleted). Tell the user:

- the file is at `<data folder>/clients/<kind>.json`;
- go back to MOSS Mail: the Login screen has noticed it, and `↩` opens Google's sign-in;
- teammates in the same organization (workspace) can use the same file: MOSS Mail imports it with `i`. The file
  is not a password, but keep it inside the organization. A personal client works only for the account that made it:
  pick that account when Google asks. Google's page calls the app `personal-mode-app` (the project's name) and shows
  two boxes: **Select all**, then Continue.


## B. Agent access (Google's Gmail MCP server)

MOSS Mail lets agents on the Mac (Claude Code, Codex, Antigravity) read Gmail through Google's Gmail MCP server:
agents run `mossmail gmail …`, the app makes the MCP call. Google's Workspace AI Tools Addendum (in effect
2027-02-01) requires AI agents to use Google's MCP servers through a client marked for AI agents, so this is a
**second** OAuth client, separate from the app's own client in part A. Done live on 2026-12-11.

Facts, checked against Google's docs on 2026-12-11:

- Same project as part A. The Gmail MCP quota (Standard Tier, 5,000 requests a day per project, no billing) is
  per product, so the app's own Gmail API traffic never uses it up. No new project.
- Read-only: the agent client asks only for `gmail.readonly`. Drafts, labels and sending go through the app.
- "Use this client for an AI-powered agent" is permanent per client. Never tick it on the app's own client
  (part A), and never untick it here.
- Enabling the Gmail MCP API accepts Google's terms for it (Google APIs Terms of Service, the Workspace user data
  and developer policy, the Workspace AI Tools Addendum). **Stop and ask the user before pressing Enable**
  (rule 1), quoting that list. On a Workspace account the project belongs to the company organization: say so.

### Personal Gmail

The same form as in part A makes the second client, this time marked for agents. It turns on Google's MCP services
too, so there is no API page and no scope to add.

1. Open `https://console.cloud.google.com/auth/overview/personal?apis=ws,wsmcp&clientType=desktop&isAgent=true`,
   signed in with the same Google account as in part A.
2. **Select Project**: the project of the app's own client (match `project_id` from
   `<data folder>/clients/personal.json`, read with Python). Application type **Desktop app**, name **MOSS Mail
   Agent**, **Use this client for an AI-powered agent** ticked. Leave the policy box and Continue to the user.
3. Wake the user for the same three clicks as in part A (agree, Continue, Download JSON), and quote the terms above.
4. Go on with steps 5 and 6 below: check `agent.json`, then the read-only sign-in.

If the test after the sign-in says the Gmail MCP API is off, wake the user to press **Enable** at
https://console.cloud.google.com/apis/library/gmailmcp.googleapis.com?project=<id>.

### Workspace account

Find the project id in `<data folder>/clients/workspace.json`: `project_id`, read with Python, never by printing the
file.

1. **Gmail MCP API**: https://console.cloud.google.com/apis/library/gmailmcp.googleapis.com?project=<id>. If it
   shows **Manage** / **Disable API**, it is already on: skip. Otherwise stop and ask (terms above), then
   **Enable**.
2. **Scope**: https://console.cloud.google.com/auth/scopes?project=<id> → **Add or remove scopes** → under
   **Manually add scopes** paste `https://www.googleapis.com/auth/gmail.readonly` → **Add to table** → check it
   is ticked → **Update** → **Save** at the bottom of the page. The existing scopes stay.
3. **Client**: https://console.cloud.google.com/auth/clients/create?project=<id> → Application type **Desktop
   app** → name **MOSS Mail Agent** → tick **Use this client for an AI-powered agent** (zoom in to check the box
   is ticked before creating) → **Create**.
4. The **OAuth client created** dialog shows the secret once: click **Download JSON** right away, by its name and
   without a snapshot (part A step 5). Started by MOSS Mail: the download lands in the data folder's `tmp/downloads/` and MOSS Mail
   moves it to `<data folder>/clients/agent.json` by itself, because its client id differs from the app's own.
   Outside MOSS Mail: `mossmail gmail signin --client ~/Downloads/client_secret_<id>.json`, then delete the
   download (the copy in the data folder is the one used).
5. Check `<data folder>/clients/agent.json` with the Python line from part A step 6 (`installed <id>`).
6. Tell the user to press `↩` in MOSS Mail's Agent access step: Google's consent page opens (read-only, the
   user clicks Allow themselves), then MOSS Mail tests the connection.

Problems seen:

- `Header mismatch` (-32020) from the MCP server: the request lacked the `Mcp-Method` header (and `Mcp-Name` for
  a tool call). Fixed in the app; only matters for a hand-made client.
- The first search returns "needs permission to read N external items": Google's approval for mail from
  outside a Workspace organization (admin default). MOSS Mail shows it; nothing to set up.
- A Workspace admin can block agents (Admin console → Agents → Agent access management). Then calls fail with
  "your administrator has blocked third-party agents": tell the user it needs their admin.
