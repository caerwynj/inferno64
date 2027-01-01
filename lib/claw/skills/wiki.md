# Skill: Inferno Markdown Wiki (`wikifs`)

`wikifs` serves a Markdown-native Family & Homelab Wiki over Styx at `/n/wiki` (also published in `/mnt/registry` as `resource wiki`, default port `6679`), backed by standard `.md` files in `/usr/inferno/wiki` (editable by Obsidian, Brutus, Acme `Wiki`, and Claw).

## Mounting / Checking
- If `/n/wiki/map` is not present, look up `resource wiki` in `/mnt/registry/index` and mount it:
  ```sh
  mount -A tcp!<host>!6679 /n/wiki
  ```

## Reading Pages
- List all pages (`num slug title`):
  ```sh
  cat /n/wiki/map
  ```
- Read a page's raw Markdown:
  ```sh
  cat /n/wiki/Home/index.md
  ```
- Read a page's revision history:
  ```sh
  cat /n/wiki/Home/history.txt
  ```

## Creating or Updating Pages
- **Update an existing page** by writing Markdown to `index.md` (automatically archives the previous version to `.history/<Slug>/<timestamp>.md`):
  ```sh
  cat << 'EOF' > /n/wiki/Home/index.md
  # Home
  Updated content with [[Other Page]] wikilinks.
  EOF
  ```
- **Create a brand-new page** by writing Title + blank line + Markdown body to `/n/wiki/new`:
  ```sh
  { echo 'Homelab Network'; echo ''; echo '# Homelab Network'; echo '- Host: 192.168.0.201'; } > /n/wiki/new
  ```

## Conventions
- Use standard Markdown (`#` headings, `-` lists, fenced code blocks) and `[[Page Name]]` wikilinks.
- Every edit preserves revision history automatically — never delete files directly under `.history/`.
