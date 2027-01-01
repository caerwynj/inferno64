#!/usr/bin/env bash
#
# Restart Inferno camera (6666), microphone #A (6667), and fullscreen worktop
# projector (6668) services on this host and register them with the Inferno
# registry.
#
# Usage:
#   ./restart-services.sh [restart|start|stop|status]
#
# Optional environment overrides:
#   ROOT            Inferno root directory (default: script directory)
#   REGISTRY        Registry address (default: tcp!192.168.0.201!6675)
#   HOST_IP         Advertised LAN IPv4 address (default: auto-detected)
#   SYSNAME         Inferno sysname attribute (default: hostname -s)
#   DISPLAY         X11 display for worktopfs (default: :0)
#   WORKTOP_GEOM    Projector canvas geometry (default: 1360x768)
#   CAM_PORT        Camera Styx port (default: 6666)
#   MIC_PORT        Microphone #A Styx port (default: 6667)
#   PROJ_PORT       Projector worktopfs Styx port (default: 6668)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ROOT="${ROOT:-$SCRIPT_DIR}"
export objtype="${objtype:-arm64}"
export PATH="$ROOT/Linux/$objtype/bin:$PATH"

REGISTRY="${REGISTRY:-tcp!192.168.0.201!6675}"
SYSNAME="${SYSNAME:-$(hostname -s)}"
DISPLAY_VAL="${DISPLAY:-:0}"
XDG_RUNTIME_VAL="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
WORKTOP_GEOM="${WORKTOP_GEOM:-1360x768}"
CAM_PORT="${CAM_PORT:-6666}"
MIC_PORT="${MIC_PORT:-6667}"
PROJ_PORT="${PROJ_PORT:-6668}"

if [[ -z "${HOST_IP:-}" ]]; then
    HOST_IP="$(ip -4 route get 192.168.0.201 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
fi
if [[ -z "${HOST_IP:-}" ]]; then
    HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
fi
if [[ -z "${HOST_IP:-}" ]]; then
    echo "error: could not determine HOST_IP; set HOST_IP=<ipv4> and retry" >&2
    exit 1
fi

STATE_DIR="/tmp/inferno-services"
mkdir -p "$STATE_DIR"
CAM_MIC_PIDFILE="$STATE_DIR/cam-mic.pid"
WORKTOP_PIDFILE="$STATE_DIR/worktop.pid"
CAM_MIC_LOG="$STATE_DIR/cam-mic.log"
WORKTOP_LOG="$STATE_DIR/worktop.log"

EMU_BIN="$ROOT/Linux/$objtype/bin/emu"
if [[ ! -x "$EMU_BIN" ]]; then
    echo "error: emu binary not found at $EMU_BIN" >&2
    exit 1
fi

kill_pidfile() {
    local pf="$1"
    if [[ -f "$pf" ]]; then
        local pid
        pid="$(cat "$pf" 2>/dev/null || true)"
        if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            for _ in 1 2 3 4 5; do
                kill -0 "$pid" 2>/dev/null || break
                sleep 0.2
            done
            kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$pf"
    fi
}

stop_services() {
    echo "Stopping Inferno services on $SYSNAME ($HOST_IP)..."
    kill_pidfile "$CAM_MIC_PIDFILE"
    kill_pidfile "$WORKTOP_PIDFILE"

    # Also stop any stray emu instances running camfs/worktopfs/#A from earlier runs
    pkill -f "emu .*camfs" 2>/dev/null || true
    pkill -f "emu .*worktopfs" 2>/dev/null || true
    sleep 0.5
}

clear_stale_registry() {
    # Remove any stale/persisted registry entries for our endpoints so registration succeeds cleanly
    "$EMU_BIN" /dis/sh.dis -c "
        mount -A $REGISTRY /mnt/registry
        rm -f /mnt/registry/tcp!$HOST_IP!$CAM_PORT
        rm -f /mnt/registry/tcp!$HOST_IP!$MIC_PORT
        rm -f /mnt/registry/tcp!$HOST_IP!$PROJ_PORT
        unmount /mnt/registry
    " >/dev/null 2>&1 || true
}

start_services() {
    clear_stale_registry

    echo "Starting camera (:$CAM_PORT) and #A mic (:$MIC_PORT) on $HOST_IP..."
    XDG_RUNTIME_DIR="$XDG_RUNTIME_VAL" \
    nohup "$EMU_BIN" /dis/sh.dis -c "
        mount -A $REGISTRY /mnt/registry
        grid/regstyxlisten -A -t -v -r resource camera -r proto styx -r auth none -r sysname $SYSNAME -r model c930e -r file image.jpg tcp!$HOST_IP!$CAM_PORT camfs
        grid/reglisten -A -s -t -v -r resource audio -r proto styx -r auth none -r sysname $SYSNAME -r mic c930e tcp!$HOST_IP!$MIC_PORT export -a '#A'
    " </dev/null >>"$CAM_MIC_LOG" 2>&1 &
    echo $! >"$CAM_MIC_PIDFILE"

    echo "Starting fullscreen worktopfs projector (:$PROJ_PORT, $WORKTOP_GEOM on DISPLAY=$DISPLAY_VAL)..."
    DISPLAY="$DISPLAY_VAL" \
    XDG_RUNTIME_DIR="$XDG_RUNTIME_VAL" \
    EMU_FULLSCREEN=1 \
    nohup "$EMU_BIN" "-g$WORKTOP_GEOM" /dis/sh.dis -c "
        mount -A $REGISTRY /mnt/registry
        grid/regstyxlisten -A -s -t -v -r resource projector -r service worktop -r size $WORKTOP_GEOM -r proto styx -r auth none -r sysname $SYSNAME tcp!$HOST_IP!$PROJ_PORT worktopfs
    " </dev/null >>"$WORKTOP_LOG" 2>&1 &
    echo $! >"$WORKTOP_PIDFILE"

    sleep 2
    status_services
}

status_services() {
    local ok=0
    for entry in "cam-mic:$CAM_MIC_PIDFILE:$CAM_MIC_LOG" "worktop:$WORKTOP_PIDFILE:$WORKTOP_LOG"; do
        IFS=: read -r name pf log <<<"$entry"
        if [[ -f "$pf" ]] && kill -0 "$(cat "$pf")" 2>/dev/null; then
            echo "  [UP]   $name (pid $(cat "$pf"), log $log)"
        else
            echo "  [DOWN] $name (log $log)"
            ok=1
        fi
    done

    echo "Listening TCP ports:"
    ss -tln 2>/dev/null | grep -E ":(${CAM_PORT}|${MIC_PORT}|${PROJ_PORT})\b" || echo "  (none)"

    echo "Registry entries at $REGISTRY for $HOST_IP:"
    "$EMU_BIN" /dis/sh.dis -c "
        mount -A $REGISTRY /mnt/registry
        grep 'tcp!$HOST_IP!' /mnt/registry/index
        unmount /mnt/registry
    " 2>/dev/null || echo "  (could not query registry)"

    return "$ok"
}

case "${1:-restart}" in
    restart)
        stop_services
        start_services
        ;;
    start)
        start_services
        ;;
    stop)
        stop_services
        clear_stale_registry
        ;;
    status)
        status_services
        ;;
    *)
        echo "Usage: $0 [restart|start|stop|status]" >&2
        exit 2
        ;;
esac
