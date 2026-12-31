#!/bin/sh
# Inferno64 monorepo integrity & smoke healthcheck
set -eu

INF="${INFERNO_ROOT:-/home/caerwyn/inferno64}"
EMU="$INF/Linux/arm64/bin/emu"

echo "=== 1. /Apps/!*/!Run target check ==="
python3 - "$INF" <<'PY'
import glob, os, sys
root = sys.argv[1]
runs = sorted(glob.glob(os.path.join(root, "Apps", "!*", "!Run")))
missing = []
for run in runs:
    app = os.path.basename(os.path.dirname(run))
    lines = [l.strip() for l in open(run) if l.strip() and not l.startswith("#")]
    if not lines:
        missing.append((app, "(empty !Run)"))
        continue
    # Find the main command (skip `load std` / setup lines ending in `;`)
    cmd = lines[-1].split()[0]
    for l in lines:
        if l.startswith(("wm/", "grid/", "ebook/", "spree/", "owen/", "charon", "tkpaint", "tk-midiplay", "du ")):
            cmd = l.split()[0]
            break
    if cmd == "du":
        cmd = "tmap"
    c1 = os.path.join(root, "dis", cmd + ".dis")
    c2 = os.path.join(root, "dis", cmd)
    c3 = os.path.join(root, cmd.lstrip("/"))
    if not (os.path.exists(c1) or os.path.exists(c2) or os.path.exists(c3)):
        missing.append((app, cmd))
print(f"Checked {len(runs)} /Apps bundles; missing targets: {len(missing)}")
for a, c in missing:
    print(f"  MISSING: {a} -> {c}")
sys.exit(1 if missing else 0)
PY

echo "=== 2. Stale .dis check ==="
python3 - "$INF" <<'PY'
import os, sys
root = sys.argv[1]
stale = []
for dp, _, files in os.walk(os.path.join(root, "appl")):
    if "/icons" in dp:
        continue
    for f in files:
        if not f.endswith(".b"):
            continue
        src = os.path.join(dp, f)
        rel = os.path.relpath(src, os.path.join(root, "appl"))
        cands = []
        if rel.startswith("cmd/"):
            cands.append(os.path.join(root, "dis", rel[4:-2] + ".dis"))
        cands.append(os.path.join(root, "dis", rel[:-2] + ".dis"))
        for d in cands:
            if os.path.exists(d):
                if os.path.getmtime(src) > os.path.getmtime(d) + 2:
                    stale.append((rel, os.path.relpath(d, root)))
                break
print(f"Stale .dis files: {len(stale)}")
for s, d in sorted(stale):
    print(f"  STALE: {s} -> {d}")
sys.exit(1 if stale else 0)
PY

echo "=== 3. Headless emu + consolidated CLI smoke checks ==="
"$EMU" -I -r"$INF" /dis/sh.dis -c "
load std
echo 'emu sh OK'
ftest -f /dis/lib/util0.dis && ftest -f /dis/hget.dis && ftest -f /dis/ssh.dis && ftest -f /dis/sftpfs.dis
ftest -f /dis/wm/brutus.dis && ftest -f /dis/wm/tkcalc.dis && ftest -f /dis/tkpaint.dis && ftest -f /dis/tk-midiplay.dis
ftest -f /dis/wm/novt.dis && ftest -f /dis/wm/vixen.dis && ftest -f /dis/ircfs.dis && ftest -f /dis/wm/irc.dis
ftest -f /dis/wm/torrent.dis && ftest -f /dis/tmap.dis && ftest -f /dis/lfmt.dis && ftest -f /dis/debug.dis
ftest -f /dis/llmfs.dis && ftest -f /dis/clawfs.dis && ftest -f /dis/agent.dis && ftest -f /dis/hbmenu.dis
ftest -f /dis/wm/sqlite.dis && ftest -f /dis/spree/engines/agentlobby.dis && ftest -f /dis/spree/clients/agentlobby.dis
echo 'All consolidated .dis binaries present.'
"
echo "=== HEALTHCHECK PASSED ==="
