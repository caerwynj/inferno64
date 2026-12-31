---
name: worktop
description: Project retained-mode graphics, text, highlights, and calibrated overlays onto the physical wall/worktop projector (worktopfs).
trigger: user asks to draw, project, highlight, label, clear, calibrate, or display something on the worktop, wall, or projector
user-invocable: true
---

# Skill: worktop — Styx Projector Overlay Service (`worktopfs(4)`)

`worktopfs` is a retained-mode 2D graphics overlay server driving the physical wall/worktop projector (`#i` / `/dev/draw`, pure `#000000` black background). It is registered in `/mnt/registry/index` with `resource projector` and `service worktop`.

## Discovery & Mounting

```sh
# Ensure registry is mounted and find the projector address:
or {ftest -e /mnt/registry/index} {mount -A tcp!192.168.0.201!6675 /mnt/registry}
grep 'resource projector' /mnt/registry/index

# Mount projector (example address tcp!192.168.0.25!6668):
mkdir -p /n/worktop
mount -A tcp!192.168.0.25!6668 /n/worktop
cat /n/worktop/info
```

## Served Files (`/n/worktop`)

- `info` (read): canvas pixel `size` (e.g. `1360 768`), `bg` color, active 3x3 `homography` matrix, object count, and every active object.
- `ctl` (read/write):
  - **Read** returns the built-in command syntax reference.
  - **Write** applies one or more newline-separated scene commands (blank lines and `#` comments ignored).
  - Re-writing an existing `id=<name>` updates that object **idempotently in place**.
  - Invalid commands, unknown keys, or bad `#RRGGBB` colors fail the write with an explicit error without corrupting the display.

## `ctl` Commands

- `clear` — remove all objects
- `del <id>` (aliases: `delete`, `rm`) — remove one object
- `bg #RRGGBB` — set background (keep `#000000` black for projectors)
- `circle id=<id> x=<n> y=<n> r=<n> [color=#RRGGBB] [fill=#RRGGBB|none] [width=4] [pulse=0|1] [norm=0|1|1000]`
- `arrow id=<id> x1=<n> y1=<n> x2=<n> y2=<n> [color=#RRGGBB] [width=5] [pulse=0|1] [norm=0|1|1000]`
- `line id=<id> x1=<n> y1=<n> x2=<n> y2=<n> [color=#RRGGBB] [width=4] [pulse=0|1] [norm=0|1|1000]`
- `rect id=<id> x=<n> y=<n> w=<n> h=<n> [color=#RRGGBB] [fill=#RRGGBB|none] [width=4] [pulse=0|1] [norm=0|1|1000]` *(also accepts `x1= y1= x2= y2=`)*
- `text id=<id> x=<n> y=<n> str="..." [color=#RRGGBB] [bg=#RRGGBB|none] [font=/fonts/vera/verabd/verabd.20.font] [pulse=0|1] [norm=0|1|1000]`
- `homography h00 h01 h02 h10 h11 h12 h20 h21 h22` | `homography reset` — set/reset 3x3 camera-to-projector homography
- `calibrate show` | `calibrate clear` — display or hide 4 corner targets (`C0`–`C3` at 80 px margins)

## Coordinate Modes (`norm`)

- `norm=0` (default): direct projector pixels (`0..W`, `0..H`, e.g. `1360x768`).
- `norm=1`: normalized `0.0..1.0` camera coordinates mapped through the active 3x3 `homography` matrix.
- `norm=1000`: normalized `0..1000` coordinates divided by `1000.0` before applying `homography`.

## Visual & Inferno `sh` Guidelines

- Always single-quote `'...'` commands containing `=`, `#`, or `"..."` in Inferno `sh` (unquoted `=` is assignment and `#` starts a comment):
  ```sh
  echo 'clear' > /n/worktop/ctl
  echo 'circle id=c1 x=680 y=384 r=120 color=#00ff88 width=5 pulse=1' > /n/worktop/ctl
  echo 'text id=t1 x=540 y=150 str="CLAW ONLINE" color=#00ff88 bg=none font=/fonts/vera/verabd/verabd.20.font' > /n/worktop/ctl
  ```
- Use bright saturated colors on `#000000`: `#00ff88`, `#ffdd00`, `#00e5ff`, `#ff44aa`, `#ffffff`, `#ff3333`.
- Use `width=4` to `width=6` so strokes read cleanly under room lighting; use `pulse=1` sparingly on the primary highlight.
- Available bold fonts: `/fonts/vera/verabd/verabd.20.font` (default), `verabd.16.font`, `verabd.14.font`, `/fonts/lucidasans/boldlatin1.13.font`.

## Closed-Loop Workflow (With `camera`)

1. Inspect `/n/worktop/info` for canvas size, homography, and existing object IDs.
2. Capture `/n/camera/image.jpg` (see `/lib/claw/skills/camera.md`) to observe the scene.
3. Write overlays (`norm=1` if calibrated, or `norm=0` for direct canvas layout) to `/n/worktop/ctl`.
4. Sleep ~1 s and capture `/n/camera/image.jpg` again to verify alignment.

Full man page: `man 4 worktopfs`. Extended homography calibration guide: `/lib/agent/worktop.md`.
