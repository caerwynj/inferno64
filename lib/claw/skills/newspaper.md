---
name: newspaper
description: Fetch RSS feeds or web articles over HTTPS (hget), fan out summarization to local Spree subordinates, and generate a daily Markdown newspaper viewable in Brutus or projected onto /n/worktop.
trigger: user asks for a daily briefing, news digest, RSS summary, or morning newspaper
user-invocable: true
---

# Skill: newspaper — Daily Markdown Newspaper & Briefing

Build a clean, readable daily Markdown newspaper by fetching live RSS/Atom/web sources with Inferno's TLS 1.3 `hget`, offloading article summarization in parallel to zero-cost local Spree subordinates (`qwen` / `nemotron`), synthesizing a structured Markdown edition, and opening it in `wm/brutus` (or projecting it onto `/n/worktop`).

## Step 1: Fetch Feeds over HTTPS (`hget`)

`hget` uses Inferno's TLS 1.3 `mhttp` library and works on modern HTTPS endpoints:

```sh
# Fetch RSS/Atom feeds into /tmp/news:
mkdir -p /tmp/news
hget -o /tmp/news/hn.xml 'https://hnrss.org/frontpage?count=10'
hget -o /tmp/news/lwn.xml 'https://lwn.net/headlines/rss'
hget -o /tmp/news/lobsters.xml 'https://lobste.rs/rss'
```

Extract titles, links, and descriptions cleanly with `sed` / `grep` / `awk` (or a small Limbo/sh filter), keeping the raw snippets compact before delegating.

## Step 2: Parallel Summarization via Local Spree Subordinates

Check which zero-cost local subordinates are online (`spree/delegate -l`), then fan out summarization of batches in parallel (`-p` flags run concurrently across all idle subordinates):

```sh
spree/delegate -c summarize \
  -p 'Summarize these Hacker News headlines into 3 crisp bullet points with key themes: ...' \
  -p 'Summarize these LWN Linux/systems items into 3 crisp bullet points: ...' \
  -p 'Summarize these Lobsters systems/PL items into 3 crisp bullet points: ...'
```

## Step 3: Write the Daily Markdown Edition

Compose a well-structured Markdown file at `/usr/inferno/newspaper-YYYY-MM-DD.md` (use `date` for today's date):

```markdown
# The Inferno Daily — YYYY-MM-DD

## Top Stories
- **Headline** — 1–2 sentence takeaway ([link](https://...))

## Systems & Computing
...

## Notes from the Vault (Optional)
Cross-link relevant notes found via `sql /usr/inferno/obsidian.db` FTS5 search.
```

## Step 4: Present or Schedule

- **Open on desktop in Brutus** (renders Markdown headings, lists, links, and code blocks):
  ```sh
  wm/brutus /usr/inferno/newspaper-YYYY-MM-DD.md &
  ```
- **Project onto `/n/worktop`** (if a projector/worktop is mounted; see `/lib/claw/skills/worktop.md`):
  Render a summary card or open on the worktop display.
- **Schedule a daily job in `/n/claw/jobs/`**:
  Clone a job slot in `/n/claw/jobs/clone`, configure `name newspaper`, `mode llm`, `every 86400`, write the prompt to `prompt`, and `echo enable > ctl`.
