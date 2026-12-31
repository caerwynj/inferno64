---
name: vault
description: Search, inspect, incrementally re-index, and auto-categorize the user's Obsidian Memory Palace (/usr/inferno/obsidian.db) using SQLite3 FTS5, wikilinks, and local Spree subordinates.
trigger: user asks to search Obsidian notes, browse topics, check wikilinks/backlinks, re-index the vault, or categorize new notes
user-invocable: true
---

# Skill: vault — Obsidian Memory Palace (`obsidian.db`, `mdindex`, `wm/vault`)

The user's Obsidian vault is indexed in `/usr/inferno/obsidian.db` (SQLite3 + FTS5) and browsable graphically via `/Apps/!Vault` (`wm/vault /usr/inferno/obsidian.db`).

## Database Schema

- `notes(id, path, title, folder, tags, body, mtime, size)` — full markdown note metadata and content.
- `notes_fts(title, tags, body)` — FTS5 index linked to `notes.id`.
- `wikilinks(src_id, dst_title)` — outgoing `[[Title]]` and `[[Title|Alias]]` references from `src_id`.
- `topics(id, name, description)` — canonical topic taxonomy (16 topics).
- `note_topics(note_id, topic_id, is_primary, confidence, rationale, model, run_id, categorized_at)` — topic assignments.
- Views: `v_topic_summary` (`topic`, `primary_notes`, `secondary_notes`, `total_notes`) and `v_note_topics` (`note_id`, `title`, `folder`, `topic`, `is_primary`, `confidence`, `rationale`).

## Querying Notes & Topics

Use `sql /usr/inferno/obsidian.db` (or `sqlite3`):

```sh
# Full-text FTS5 search with snippets:
sql /usr/inferno/obsidian.db 'SELECT n.id, n.title, snippet(notes_fts, 2, "[", "]", "...", 18) FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid WHERE notes_fts MATCH ''inferno OR plan9'' ORDER BY bm25(notes_fts) LIMIT 15;'

# Topic summary counts:
sql /usr/inferno/obsidian.db 'SELECT topic, primary_notes, total_notes FROM v_topic_summary;'

# Notes in a specific topic:
sql /usr/inferno/obsidian.db 'SELECT note_id, title, rationale FROM v_note_topics WHERE topic = ''Inferno & Plan 9'' AND is_primary = 1 LIMIT 20;'

# Outgoing wikilinks and incoming backlinks for a note title:
sql /usr/inferno/obsidian.db 'SELECT dst_title FROM wikilinks WHERE src_id = 42;'
sql /usr/inferno/obsidian.db 'SELECT n.id, n.title FROM wikilinks w JOIN notes n ON n.id = w.src_id WHERE lower(w.dst_title) = lower(''Plan 9'');'

# Read a specific note body:
sql /usr/inferno/obsidian.db 'SELECT title, path, body FROM notes WHERE id = 42;'
```

## Incremental Re-indexing (`mdindex`)

When new or edited `.md` files appear in the Obsidian folder, run `mdindex` in incremental mode (`-i`) so all existing `topics` and `note_topics` classifications are preserved:

```sh
# Incrementally index new/modified notes & refresh wikilinks (preserves topics):
mdindex -i -o /usr/inferno/obsidian.db /n/local/home/caerwyn/Obsidian

# Rebuild only the wikilinks table in-place from notes already in obsidian.db:
mdindex -w -o /usr/inferno/obsidian.db
```

## Auto-Categorizing New Notes via Local Spree Subordinates

1. Find uncategorized notes:
```sh
sql /usr/inferno/obsidian.db 'SELECT n.id, n.title, substr(n.body, 1, 400) FROM notes n LEFT JOIN note_topics nt ON nt.note_id = n.id WHERE nt.note_id IS NULL LIMIT 20;'
```
2. Check canonical topic IDs:
```sh
sql /usr/inferno/obsidian.db 'SELECT id, name FROM topics ORDER BY id;'
```
3. Fan out classification to zero-cost local subordinates (`qwen` / `nemotron`) via `spree/delegate`:
```sh
spree/delegate -c classify 'Assign primary topic_id (1..16) and short rationale as JSON for these notes: ...'
```
4. Insert validated assignments into `note_topics` using `sql /usr/inferno/obsidian.db`.

## Opening a Note Visually

- Launch the Memory Palace browser: `wm/vault /usr/inferno/obsidian.db &`
- Open a markdown file directly in Brutus (supports markdown rendering): `wm/brutus /path/to/note.md &`
