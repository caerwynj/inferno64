---
name: hget
description: Fetch web pages via HTTP/HTTPS using hget(1).
trigger: user asks to fetch a web page, download a URL, or make an HTTP request
user-invocable: true
---

# Skill: hget  fetch web pages

You have `hget(1)`, an Inferno HTTP client. It writes the response body to stdout.

## Basic usage

- `hget http://example.com`  fetch a page and print it.
- `hget http://example.com > /tmp/page.html`  save to a file.
- `hget http://example.com | { grep -n 'foo' }`  pipe into a pipeline.

## Tips

- `hget` follows redirects and handles HTTPS if the needed root certificates are in the namespace.
- If the request might hang, wrap it with a timeout via the `shell` tool: `hget http://example.com` with `timeout` set appropriately.
- For headers or POST data, `hget` supports `-h` and `-p` flags; check `hget` usage if the user needs non-GET methods.
- Always verify the URL scheme (`http://` or `https://`) is present.

## When the user says "get this URL"

1. Form a safe `hget` command.
2. Run it via `shell`, capturing stdout.
3. If the output is large, consider writing to a temp file and reading a portion, or piping through `head`/`tail`.
4. Report back status and a snippet of the result.
