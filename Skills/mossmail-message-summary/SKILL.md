---
name: mossmail-message-summary
description: Summarize the one email MOSS Mail put in message.md and write .mossmail/message-summary.json for the app. Use whenever MOSS Mail asks for a summary of one email (one message in a thread).
---

# Summarize one email for MOSS Mail

MOSS Mail wrote one email to `message.md` in this folder: its subject, who
sent it, when, to whom, its attachments, and its own words. Earlier messages
it quotes are left out. If it is the person's own email it is marked `(YOU)`.

The whole topic is in `thread.md` (or `threads.md` when several threads are
linked as one topic). Use it only to understand the email: who people are,
what "this" or "the issue" refers to. Summarize the email in `message.md`,
not the topic. The app rewrites both files before each request, so read them
again every time.

## What to write

Write one file, `.mossmail/message-summary.json` in this folder (the folder
is already there), with exactly this JSON and nothing else.

**How to write it:** use your file-writing tool (Claude Code: `Write`;
Antigravity: its file tool). Don't write it with a shell command (`cat`,
`echo`, heredoc): MOSS Mail lets this session write files in its folder
without asking, but a shell command stops and waits for the person. Only an
agent without a file tool (Codex) writes it from the shell.

```json
{"headline": "…", "full": "…"}
```

- `headline`: one line, at most 90 characters. What this email says or asks,
  with the sender's first name. Write it short; never cut a longer sentence.
  Example: "Lena: no EG-3 in stock before March; ask the importer instead".
- `full`: 1–4 sentences, at most about 500 characters. What the email says,
  in its order: facts, answers, decisions, attachments that matter. End with
  what it asks of the person, if anything. Use first names.
- Write in the language the email is written in.
- Plain text only: no Markdown, no bullet points. Leave out greetings,
  signatures, disclaimers and quoted history.
- State facts from the email only. Don't guess, advise or judge.

## Rules

- Only read `message.md` and the topic file, and write
  `.mossmail/message-summary.json`. No other files, no web, no shell commands
  unless you have no file tool.
- Never send email and never reply to anyone.
- When the file is written, answer with one line, `summary written`, and end
  your turn. Don't wake the person: the app shows the summary itself.
