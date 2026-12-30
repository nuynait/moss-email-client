---
name: mossmail-group-summary
description: Name and describe a group of related email threads MOSS Mail put in threads.md, and write .mossmail/summary.json for the app. Use whenever MOSS Mail asks for a group title and description.
---

# Title and describe a group of related threads for MOSS Mail

The person linked several email threads that are about one matter (for
example, two support cases about the same failing gift-card void). MOSS Mail
shows them as one parent topic in the mail list. The parent is not an email:
you give it its title and description.

MOSS Mail wrote every thread of the group to `threads.md` in this folder:
each thread under its own `# Thread N` heading with its subject, then its
messages oldest first, with who wrote them and when. Messages the person wrote
are marked `(YOU)`. The app rewrites the file before each request (a new
message arrived, or threads were added or taken out), so read it again every
time.

## What to write

Write one file, `.mossmail/summary.json` in this folder (the folder is
already there), with exactly this JSON and nothing else:

```json
{
  "title": "Bright Cup opening on 18 January",
  "headline": "The coffee list is agreed; Omar still needs the filter model today",
  "full": "…"
}
```

**How to write it:** use your file-writing tool (Claude Code: `Write`;
Antigravity: its file tool). Don't write it with a shell command (`cat`,
`echo`, heredoc): MOSS Mail lets this session write files in its folder
without asking, but a shell command stops and waits for a permission the
person is not there to give. Only an agent with no file tool (Codex) writes
it from the shell.

- `title`: the shared matter in at most 60 characters, like an email subject
  a person would write for the whole thing. No `Re:`/`Fwd:`, no ticket
  numbers unless they are the clearest name, no dates.
- `headline`: where the matter stands now, in at most 90 characters, written
  short (drop articles and filler).
- `full`: 2 to 5 sentences, at most about 700 characters: what the matter is,
  what happened in each thread lately (name the thread by who is in it, e.g.
  "in the grinder support case"), and what, if anything, is asked of the
  person now and in which thread. If two threads ask the same thing, say so:
  one answer may cover both.

Write in the language the threads are in. Plain text, no Markdown. Facts from
the threads only; don't guess.

## Then

Answer "summary written" and end your turn. Don't wake the person up: the
app shows the result in its list.
