---
name: mossmail-summary
description: Summarize the email thread MOSS Mail put in thread.md and write .mossmail/summary.json for the app. Use whenever MOSS Mail asks for a summary of a thread.
---

# Summarize a thread for MOSS Mail

MOSS Mail wrote the whole thread to `thread.md` in this folder: every message,
oldest first, with who wrote it and when. Messages the person wrote are marked
`(YOU)`. The app rewrites the file before each request, so read it again
every time.

## What to write

Write one file, `.mossmail/summary.json` in this folder (the folder is
already there), with exactly this JSON and nothing else.

**How to write it:** use your file-writing tool (Claude Code: `Write`;
Antigravity: its file tool). Don't write it with a shell command (`cat`,
`echo`, heredoc): MOSS Mail lets this session write files in its folder
without asking, but a shell command stops and waits for the person. Only an
agent without a file tool (Codex) writes it from the shell.

```json
{"headline": "…", "full": "…"}
```

- `headline`: one line, at most 90 characters. What happened most recently
  and what it means for the person. Write it short; never cut a longer
  sentence. Example: "Lena has no EG-3 before March; says ask the importer".
- `full`: a short paragraph (2–5 sentences, at most about 600 characters):
  who said what since the person's last email, in order, using first names,
  then what is asked of the person, if anything. If the person never wrote in
  the thread, summarize the whole thread.
- Write in the language the thread is written in.
- Plain text only: no Markdown, no bullet points, no quotes from signatures,
  disclaimers or quoted history that repeats earlier messages.
- State facts from the messages only. Don't guess, advise or judge.

## Rules

- Only read `thread.md` and write `.mossmail/summary.json`. No other
  files, no web, no shell commands unless you have no file tool.
- Never send email and never reply to anyone.
- When the file is written, answer with one line, `summary written`, and end
  your turn. Don't wake the person: the app shows the summary itself.
