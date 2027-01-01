#!/bin/sh
# gitea-sync.sh — Local Gitea mirror & backup script (de-google).
#
# Mirrors Inferno monorepo (inferno64), firmware (inferno-pico), and optional
# Obsidian vault git repo to a self-hosted Gitea instance on your LAN.
#
# Configuration via environment variables (no secrets hardcoded):
#   GITEA_URL     Base URL of local Gitea (default: http://gitea.local:3000)
#   GITEA_USER    Gitea username/org (default: caerwyn)
#   GITEA_TOKEN   Optional personal access token (or file path in GITEA_TOKEN_FILE)
#
# Usage:
#   gitea-sync.sh [--dry-run] [--init-remotes] [repo ...]
#

set -eu

GITEA_URL="${GITEA_URL:-http://gitea.local:3000}"
GITEA_USER="${GITEA_USER:-caerwyn}"
GITEA_TOKEN="${GITEA_TOKEN:-}"
if [ -z "$GITEA_TOKEN" ] && [ -n "${GITEA_TOKEN_FILE:-}" ] && [ -f "$GITEA_TOKEN_FILE" ]; then
	GITEA_TOKEN="$(cat "$GITEA_TOKEN_FILE" | tr -d ' \t\r\n')"
fi

DRY_RUN=0
INIT_REMOTES=0
REPOS=""

while [ $# -gt 0 ]; do
	case "$1" in
		--dry-run|-n)      DRY_RUN=1; shift ;;
		--init-remotes)    INIT_REMOTES=1; shift ;;
		-h|--help)
			sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
			exit 0
			;;
		*)
			REPOS="$REPOS $1"; shift ;;
	esac
done

if [ -z "$REPOS" ]; then
	REPOS="/home/caerwyn/inferno64 /home/caerwyn/github/inferno-pico"
	if [ -d "/home/caerwyn/Obsidian/.git" ]; then
		REPOS="$REPOS /home/caerwyn/Obsidian"
	fi
fi

make_remote_url() {
	name="$1"
	proto="${GITEA_URL%%://*}"
	rest="${GITEA_URL#*://}"
	if [ -n "$GITEA_TOKEN" ]; then
		printf '%s://%s:%s@%s/%s/%s.git' "$proto" "$GITEA_USER" "$GITEA_TOKEN" "$rest" "$GITEA_USER" "$name"
	else
		printf '%s/%s/%s.git' "$GITEA_URL" "$GITEA_USER" "$name"
	fi
}

export GIT_TERMINAL_PROMPT=0

for dir in $REPOS; do
	if [ ! -d "$dir/.git" ]; then
		echo "[skip] $dir (not a git repository)"
		continue
	fi
	name="$(basename "$dir")"
	branch="$(git -C "$dir" rev-parse --abbrev-ref HEAD)"
	url="$(make_remote_url "$name")"
	safe_url="${GITEA_URL}/${GITEA_USER}/${name}.git"

	if ! git -C "$dir" remote get-url gitea >/dev/null 2>&1; then
		if [ "$INIT_REMOTES" -eq 1 ]; then
			echo "[init] $name -> remote 'gitea' = $safe_url"
			if [ "$DRY_RUN" -eq 0 ]; then
				git -C "$dir" remote add gitea "$url"
			fi
		else
			echo "[warn] $name has no 'gitea' remote (re-run with --init-remotes to add $safe_url)"
			continue
		fi
	fi

	echo "[sync] $name (branch $branch) -> $safe_url"
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "  (dry-run) git -C $dir push gitea $branch --tags"
	else
		git -C "$dir" push gitea "$branch" --tags
	fi
done
echo "gitea-sync: done."
