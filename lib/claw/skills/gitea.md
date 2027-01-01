---
name: gitea
description: Mirror local Inferno repositories (inferno64, inferno-pico, Obsidian) to a self-hosted LAN Gitea instance via utils/gitea-sync.sh.
trigger: user asks to sync or mirror repos to local Gitea or run de-google backup
user-invocable: true
---

# Skill: gitea — Self-Hosted LAN Gitea Sync (`de-google`)

`utils/gitea-sync.sh` mirrors `/home/caerwyn/inferno64`, `/home/caerwyn/github/inferno-pico`, and `/home/caerwyn/Obsidian` (if a git repo) to your local Gitea server without hardcoding credentials.

## Usage

```sh
# Dry-run check of configured repos and target URLs:
GITEA_URL=http://192.168.0.201:3000 /home/caerwyn/inferno64/utils/gitea-sync.sh --dry-run --init-remotes

# Add 'gitea' remotes and push active branches + tags:
GITEA_URL=http://192.168.0.201:3000 GITEA_TOKEN_FILE=/usr/inferno/gitea_token \
  /home/caerwyn/inferno64/utils/gitea-sync.sh --init-remotes
```

Can also be scheduled as a zero-LLM `mode shell` nightly job in `/n/claw/jobs/`.
