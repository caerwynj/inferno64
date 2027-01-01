# Skill: Smol-Web RSS/Atom Aggregator (`rssfs`)

`rssfs` aggregates subscribed RSS 2.0 and Atom feeds into a Styx filesystem at `/n/rss`.

## Usage
- Start/mount locally:
  ```sh
  mkdir -p /n/rss
  rssfs -m /n/rss
  ```
- Subscribe to a feed:
  ```sh
  echo 'add hn https://hnrss.org/frontpage' > /n/rss/ctl
  ```
- Refresh all feeds:
  ```sh
  echo refresh > /n/rss/ctl
  ```
- Read the aggregated Markdown digest (pairs directly with the `newspaper` skill):
  ```sh
  cat /n/rss/latest
  ```
- Inspect a single feed or article:
  ```sh
  cat /n/rss/hn/index.txt
  cat /n/rss/hn/1.md
  ```
