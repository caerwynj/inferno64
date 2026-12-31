---
name: camera
description: Capture live JPEG snapshots and configure the networked V4L2 camera (camfs) registered in /mnt/registry.
trigger: user asks to take a photo, look at the room/wall/worktop, inspect the camera, or change camera resolution/settings
user-invocable: true
---

# Skill: camera — Styx Camera Service (`camfs(4)`)

The camera node (`camfs`) exports a V4L2 webcam (e.g. Logitech C930e) as a Styx/9P filesystem registered in `/mnt/registry/index` with `resource camera`.

## Discovery & Mounting

```sh
# Ensure registry is mounted and find the camera address:
or {ftest -e /mnt/registry/index} {mount -A tcp!192.168.0.201!6675 /mnt/registry}
grep 'resource camera' /mnt/registry/index

# Mount the camera (example address tcp!192.168.0.25!6666):
mkdir -p /n/camera
mount -A tcp!192.168.0.25!6666 /n/camera
ls -l /n/camera
```

## Served Files (`/n/camera`)

- `image.jpg` (`-r--r--r--`):
  - Every `open()` triggers a fresh JPEG capture from `/dev/video0`, trims trailing zero padding, and normalizes a standard JFIF 1.01 APP0 header.
  - Concurrent opens are serialized automatically so clients never hit `EBUSY`.
  - Capture takes ~2 s warm (~7.5 s on first capture after USB idle).
- `ctl` (`-rw-rw-r--`):
  - Read to inspect current settings (`device`, `size`, `skip`).
  - Write to change settings on the fly:
    - `device /dev/video0` — V4L2 video device path
    - `size 1920x1080` — capture resolution (`1280x720`, `1920x1080`, `2048x1536`, etc.)
    - `skip 5` — warm-up frames skipped before capture for auto-exposure/white-balance

## Examples

```sh
# Inspect current camera settings:
cat /n/camera/ctl

# Capture a fresh snapshot (use cat > rather than cp, since image.jpg is mode 0444):
cat /n/camera/image.jpg > /tmp/snap.jpg
ls -l /tmp/snap.jpg

# Change resolution to 1280x720 and take a faster snapshot:
echo 'size 1280x720' > /n/camera/ctl
cat /n/camera/image.jpg > /tmp/snap720.jpg
```

## Notes

- The same host (`sysname camera`, e.g. `192.168.0.25`) also typically exports:
  - `resource projector` (`worktopfs(4)` on port `6668`) — use `/n/camera/image.jpg` after writing to `/n/worktop/ctl` to visually verify projected overlays.
  - `resource audio` (`mic c930e` on port `6667`) — **microphone only, no speaker**; do not route TTS playback there.
- Full man page: `man 4 camfs`. Extended calibration guide: `/lib/agent/worktop.md`.
