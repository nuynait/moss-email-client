---
name: mossmail-wake-up
description: Wake the person when a MOSS Mail agent session needs them (sign in, verify, accept terms, answer a question, or the task is done) by running ./wake-me from the session's working folder. MOSS Mail shows a native popup above every app that beeps until they answer; their reply comes back into this session. Use whenever you would otherwise stop and wait for the person.
allowed-tools: Bash(./wake-me:*)
---

# Wake the person (MOSS Mail)

You run inside MOSS Mail, in a pane the person may not be looking at. When you need them, wake them: MOSS Mail
shows a popup above every app on their Mac and beeps until they answer. This is built into MOSS Mail; it does not
need any other app.

## How

Run from your working folder (the folder with AGENTS.md / CLAUDE.md):

```bash
./wake-me "Google wants you to sign in. Type your Workspace email in the Chrome window MOSS Mail opened."
./wake-me --browser "Sign in with your Workspace account in the setup Chrome window, then press Send done."
```

- `--browser`: the popup's main button brings up this session's Chrome window (use it whenever the person has to
  do something in that window: sign in, 2-step verification, accept terms).
- Without it, the button brings up MOSS Mail, where this pane is.
- The message: one or two short sentences, saying exactly what to do and where. Never put secrets in it.

The popup has a reply box. What the person types (or `done` when they leave it empty) arrives in this session as
their next message. So after `./wake-me`, **end your turn and wait**: do not poll, sleep or continue.

## When

- A website wants the person to sign in, verify, choose an account or accept terms (use `--browser`).
- You need a decision or a fact only they have.
- The task is finished, or failed and needs them.

Do not wake for progress updates. One wake per need; if a new need comes up before they answer, the next
`./wake-me` replaces the popup's message.

## Rules

- Never ask for a password, code or secret through the reply box; those are typed only on the website itself.
- If `./wake-me` is missing (the session was not started by MOSS Mail), say what you need in the pane and wait.
