#!/bin/sh
# Snapshot a directory inside Inferno64 to a running ventisrv using vacput.
# Usage: vac-snapshot.sh <inferno-dir> [venti-addr]
set -eu
ROOT="${INFERNO_ROOT:-/home/caerwyn/inferno64}"
EMU="$ROOT/Linux/arm64/bin/emu"
TARGET="${1:-/usr/inferno/wiki}"
VENTI="${2:-tcp!127.0.0.1!17034}"

exec "$EMU" -I -c1 -r"$ROOT" /dis/sh.dis -c "
venti='$VENTI'
vacput '$TARGET'
"
