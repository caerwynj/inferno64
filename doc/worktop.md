# Worktop Projector, Camera, and Audio Services (Inferno Styx Guide)

This guide is for AI agents and operators interacting with the camera, microphone, and worktop/wall projector exported as Inferno (`9P2000` / Styx) file services from node `camera`.

Because everything is exposed over Styx and registered in the Inferno registry, any agent on the Inferno network can **see** the physical surface (by reading a JPEG file), **project** retained-mode graphic overlays onto it (by writing plain-text commands to a `ctl` file), and **verify** the result visually in a closed loop.

---

## 1. Network Topology & Exported Services

- **Inferno Registry:** `tcp!192.168.0.201!6675` (auth: `none`)
- **Camera / Projector Node:** `camera` (`192.168.0.25`, Raspberry Pi 4, `Linux/arm64`, `inferno64`)

| Service | Address | Registry Attributes | Served Files |
| :--- | :--- | :--- | :--- |
| **Camera** (`camfs`) | `tcp!192.168.0.25!6666` | `resource camera proto styx auth none sysname camera model c930e file image.jpg` | `image.jpg`, `ctl` |
| **Microphone** (`#A`) | `tcp!192.168.0.25!6667` | `resource audio proto styx auth none sysname camera mic c930e` | `audio`, `audioctl` |
| **Projector** (`worktopfs`) | `tcp!192.168.0.25!6668` | `resource projector service worktop size 1360x768 proto styx auth none sysname camera` | `ctl`, `info`, `img` |

### Discovering Services From Any Inferno Node

```sh
mount -A tcp!192.168.0.201!6675 /mnt/registry
cat /mnt/registry/index

# Or query by resource type:
ndb/regquery resource camera
ndb/regquery resource projector
ndb/regquery resource audio
```

### Mounting Camera and Projector

```sh
mount -A tcp!192.168.0.25!6666 /n/remote    # camera (image.jpg, ctl)
mount -A tcp!192.168.0.25!6668 /n/worktop   # projector (ctl, info)
```

> **Inferno `sh` syntax reminders:**
> - Use single quotes `'...'` around strings containing spaces, `=`, `#`, or `"..."`. (Unquoted `=` is treated as assignment and `#` starts a comment.)
> - `&&` and `||` require `load std`; otherwise separate commands with `;` or newlines.
> - Inside `emu`, `/tmp` maps to `$ROOT/tmp` on the host, while host paths can be accessed via `#U*`.

---

## 2. Camera Service (`camfs`)

- **Source:** `appl/cmd/camfs.b` → `/dis/camfs.dis`
- **Hardware:** Logitech Webcam C930e (`/dev/video0`, `MJPG` up to `2048x1536`, default `1920x1080`)

### Files

- **`image.jpg`** (`-r--r--r--`):
  - Every `open()` triggers a fresh JPEG capture from `/dev/video0` (via `#C/cmd` + `v4l2-ctl`), trims trailing zero-padding, and ensures a standard JFIF 1.01 APP0 header (compatible with Inferno `wm/view`/`readjpg`, browsers, PIL, and vision models).
  - Concurrent opens are serialized automatically so multiple clients never hit `EBUSY`.
  - Capture latency is ~2 s warm (~7.5 s on the first capture after USB idle).
- **`ctl`** (`-rw-rw-r--`):
  - Read to inspect current settings:
    ```
    device /dev/video0
    size 1920x1080
    skip 5
    ```
  - Write to change settings on the fly:
    ```sh
    echo 'size 1280x720' > /n/remote/ctl
    echo 'skip 10' > /n/remote/ctl
    echo 'device /dev/video0' > /n/remote/ctl
    ```

### Capturing a Photo

```sh
# Use cat > (or rm -f before cp, because image.jpg has mode 0444)
cat /n/remote/image.jpg > /tmp/snap.jpg
```

---

## 3. Worktop / Wall Projector Service (`worktopfs`)

- **Source:** `appl/cmd/worktopfs.b` → `/dis/worktopfs.dis`
- **Display:** Runs directly against local `/dev/draw` (`1360x768`, double-buffered, pure `#000000` black background, borderless fullscreen when launched with `EMU_FULLSCREEN=1`).

### Files

- **`info`** (`-r--r--r--`): Inspect canvas size, background color, active 3×3 homography, and all active objects before drawing:
  ```sh
  cat /n/worktop/info
  ```
  Example output:
  ```
  size 1360 768
  bg #000000
  homography 2614.76 -24.107 -1003.37 1.35659 1291.98 43.5373 -0.023707 -0.075725 1
  objects 2
  star1 arrow x1=0.49 y1=0.175 x2=0.443 y2=0.02 color=#ffdd00 width=6 pulse=1 norm=1
  star1_lbl text x=0.498 y=0.165 str='Star' color=#ffdd00 pulse=0 norm=1
  ```
- **`ctl`** (`-rw-rw-rw-`):
  - **Write:** Plain-text retained-mode scene commands (one or more newline-separated lines per write; blank lines and `#` comments ignored).
  - **Read:** Returns a concise command syntax reference.
  - **Idempotent updates:** Re-writing an existing `id=<name>` updates that object in place without creating duplicates.
  - **Hallucination-safe validation:** Unknown commands, unknown keys, missing required fields, malformed numbers, bad `#RRGGBB` colors, or unterminated quotes fail the Styx `write()` with a clear error string without corrupting `/dev/draw`.
- **`img`** (`-rw-rw-rw-`):
  - **Write:** Stream a raw `.jpg`, `.png`, or `.gif` image (up to 16 MB) from any node on the Inferno network (e.g. `cat /n/remote/image.jpg > /n/worktop/img`). Committed atomically on close; then place and scale it with `image id=<id> [x=...] [y=...] [w=...] [h=...]`. If only `w` or `h` is given, aspect ratio is preserved; if both are omitted, the image is scaled to fit the canvas if larger. Rendered in true 24-bit color (`RGB24`).
  - **Read:** Returns the last uploaded raw image bytes.

### `ctl` Command Reference

| Command | Syntax & Options |
| :--- | :--- |
| Clear all overlays | `clear` |
| Delete one object | `del <id>` *(aliases: `delete`, `rm`)* |
| Background color | `bg #RRGGBB` *(default `#000000` — keep pure black for projectors)* |
| Circle / Ring | `circle id=<id> x=<n> y=<n> r=<n> [color=#RRGGBB] [fill=#RRGGBB\|none] [width=3] [pulse=0\|1] [norm=0\|1\|1000]` |
| Arrow | `arrow id=<id> x1=<n> y1=<n> x2=<n> y2=<n> [color=#RRGGBB] [width=4] [pulse=0\|1] [norm=0\|1\|1000]` |
| Line | `line id=<id> x1=<n> y1=<n> x2=<n> y2=<n> [color=#RRGGBB] [width=3] [pulse=0\|1] [norm=0\|1\|1000]` |
| Rectangle / Box | `rect id=<id> x=<n> y=<n> w=<n> h=<n> [color=#RRGGBB] [fill=#RRGGBB\|none] [width=3] [pulse=0\|1] [norm=0\|1\|1000]` *(also accepts `x1= y1= x2= y2=`)* |
| Text label | `text id=<id> x=<n> y=<n> str="..." [color=#RRGGBB] [bg=#RRGGBB\|none] [font=/fonts/...] [pulse=0\|1] [norm=0\|1\|1000]` |
| Image (JPEG/PNG/GIF) | `image id=<id> [x=<n>] [y=<n>] [w=<n>] [h=<n>] [path=<file>\|src=upload] [norm=0\|1\|1000]` |
| Calibration matrix | `homography h00 h01 h02 h10 h11 h12 h20 h21 h22` or `homography reset` |
| Corner targets | `calibrate show` or `calibrate clear` |

### Coordinate Modes (`norm`)

- **`norm=0`** *(default)*: Direct projector pixels (`0..W`, `0..H`, currently `1360x768`).
- **`norm=1`**: Normalized `0.0..1.0` coordinates mapped through the active 3×3 `homography` matrix `H`. Once calibrated, pass `(cx / cam_width, cy / cam_height)` directly from camera observations.
- **`norm=1000`**: Normalized `0..1000` coordinates (convenient for vision models returning `[0..1000]` coordinates), divided by `1000.0` before applying `H`.

### Projector Visual Best Practices

- Keep `bg #000000` so unlit pixels emit minimal light and graphics float cleanly on the wall/tabletop.
- Use bright, saturated colors: `#00ff88` (neon green), `#ffdd00` / `#ffcc00` (amber/yellow), `#00e5ff` (cyan), `#ff44aa` (magenta), `#ffffff` (white).
- Use `width=4` to `width=6` for lines/arrows/circles so strokes read clearly under ambient room light.
- Use `pulse=1` sparingly on the primary target of interest (animates smoothly at ~20 FPS; when no object has `pulse=1`, CPU usage drops to ~0%).
- Available crisp bold fonts include `/fonts/vera/verabd/verabd.20.font` (default), `verabd.16.font`, `verabd.14.font`, and `/fonts/lucidasans/boldlatin1.13.font`.

---

## 4. Camera-to-Projector Calibration (3×3 Homography)

Whenever the camera or projector has been moved (or switching between wall and tabletop), recalibrate the 3×3 homography so `norm=1` / `norm=1000` camera coordinates map accurately onto projector pixels.

### Step 1: Capture Baseline + Calibration Target Photos

```sh
mount -A tcp!192.168.0.25!6668 /n/worktop
mount -A tcp!192.168.0.25!6666 /n/remote

echo clear > /n/worktop/ctl
sleep 1
cat /n/remote/image.jpg > /tmp/cal_clean.jpg

echo 'calibrate show' > /n/worktop/ctl
sleep 1
cat /n/remote/image.jpg > /tmp/cal_targets.jpg

echo 'calibrate clear' > /n/worktop/ctl
```

`calibrate show` projects 4 labeled green circles + white crosshairs at exact projector pixel coordinates:
- `C0`: `(80, 80)`
- `C1`: `(W - 80, 80)` (e.g., `1280, 80`)
- `C2`: `(W - 80, H - 80)` (e.g., `1280, 688`)
- `C3`: `(80, H - 80)` (e.g., `80, 688`)

### Step 2: Solve the 3×3 Homography Matrix

Using the **blue channel difference** (`cal[:,:,2] - clean[:,:,2]`) isolates the pure white crosshairs cleanly even under warm desk-lamp lighting (which saturates red/green) and automatically ignores the yellow coordinate labels and green rings:

```python
import numpy as np
from PIL import Image

cal = np.array(Image.open("/tmp/cal_targets.jpg"), dtype=np.float32)
cln = np.array(Image.open("/tmp/cal_clean.jpg"), dtype=np.float32)
H_img, W_img, _ = cal.shape
PW, PH = 1360.0, 768.0  # read from /n/worktop/info

# Difference in blue channel, ignoring non-wall clutter if needed
diff_b = cal[:, :, 2] - cln[:, :, 2]
diff_b -= np.median(diff_b)

# Locate the 4 crosshair centers (adjust search windows if camera framing changes)
# Tip: inspect cal_targets.jpg first if unsure where the projected rectangle sits.
# Once you have approximate (x0, y0, x1, y1) windows around C0..C3:
def centroid_in_box(img, box):
    x0, y0, x1, y1 = box
    p = img[y0:y1, x0:x1].copy()
    p -= np.median(p)
    thr = max(12.0, p.max() * 0.45)
    ys, xs = np.where(p > thr)
    w = p[ys, xs]
    return x0 + float(np.sum(xs * w) / np.sum(w)), y0 + float(np.sum(ys * w) / np.sum(w))

# Example given 4 detected camera pixel centers [(cx0,cy0), (cx1,cy1), (cx2,cy2), (cx3,cy3)]:
def solve_homography(cam_px_pts, W_img=1920.0, H_img=1080.0, PW=1360.0, PH=768.0):
    proj_pts = [(80.0, 80.0), (PW - 80.0, 80.0), (PW - 80.0, PH - 80.0), (80.0, PH - 80.0)]
    A = []
    for (cx, cy), (px, py) in zip(cam_px_pts, proj_pts):
        u, v = cx / W_img, cy / H_img
        A.append([u, v, 1, 0, 0, 0, -px*u, -px*v, -px])
        A.append([0, 0, 0, u, v, 1, -py*u, -py*v, -py])
    _, _, Vt = np.linalg.svd(np.array(A, dtype=np.float64))
    H = Vt[-1].reshape(3, 3)
    H /= H[2, 2]
    print("homography " + " ".join(f"{val:.6f}" for val in H.flatten()))
    return H
```

### Step 3: Load the Matrix Into `worktopfs`

```sh
echo 'homography 2614.761641 -24.107016 -1003.365017 1.356589 1291.979887 43.537341 -0.023707 -0.075725 1.000000' > /n/worktop/ctl
```

*(The numbers above were calibrated for the Dec 2026 wall setup; always recalibrate if the camera or projector has moved.)*

---

## 5. Closed-Loop Agent Workflow (See → Project → Verify)

Follow this loop whenever asked to point out, label, or illustrate physical objects on the wall or tabletop:

1. **Inspect projector state:**
   Read `/n/worktop/info` to check canvas `size`, active `homography`, and existing object IDs.
2. **Capture & inspect the scene:**
   Read `/n/remote/image.jpg` to see the current physical scene.
3. **Ensure calibration:**
   If `/n/worktop/info` shows the uncalibrated default matrix (`1360 0 0 0 768 0 0 0 1`) or if the hardware moved, run Section 4 first.
4. **Locate targets in camera coordinates:**
   Identify the target object's pixel coordinates `(cx, cy)` in the `1920x1080` camera image and normalize to `u = cx / 1920`, `v = cy / 1080`.
   - Check whether `H @ [u, v, 1]` falls inside `[0..W, 0..H]`.
   - If a target lies outside the projector's throw boundary, place an arrow near the nearest in-bounds edge pointing toward it.
5. **Project semantic overlays:**
   Write named `circle`, `arrow`, `rect`, and `text` commands with `norm=1` to `/n/worktop/ctl`:
   ```sh
   echo 'clear' > /n/worktop/ctl
   echo 'circle id=target x=0.520 y=0.310 r=0.035 color=#00ff88 width=4 pulse=1 norm=1' > /n/worktop/ctl
   echo 'arrow id=ptr x1=0.610 y1=0.420 x2=0.550 y2=0.340 color=#ffdd00 width=5 norm=1' > /n/worktop/ctl
   echo 'text id=lbl x=0.615 y=0.415 str="Pick up here" color=#ffffff norm=1' > /n/worktop/ctl
   ```
6. **Verify visually:**
   Wait ~1 s, capture another `/n/remote/image.jpg`, and inspect it. Confirm:
   - Arrowheads and rings hit the intended physical objects accurately.
   - Labels do not overlap arrows, rings, or each other.
   - If adjustments are needed, re-write the same `id=...` with tweaked coordinates (updates are idempotent) and verify again.

---

## 6. Microphone Service (`#A`)

The Logitech C930e built-in stereo microphone is exported via Inferno's `#A` audio device (`emu/Linux/audio-pulse.c` → PipeWire):

```sh
mount -A tcp!192.168.0.25!6667 /n/audio
cat /n/audio/audioctl
# Supported: enc pcm|ulaw|alaw, rate 8000|11025|22050|44100, bits 16|8, chans 2|1

# Configure 22050 Hz, 16-bit mono PCM and capture 1 second (44100 bytes):
echo 'in rate 22050 chans 1 bits 16 enc pcm' > /n/audio/audioctl
read 44100 < /n/audio/audio > /tmp/mic.pcm
```

*(Note: each `read` count on `/n/audio/audio` must be an exact multiple of frame size `chans * bits / 8`.)*

---

## 7. Running / Restarting Services on Node `camera` (`192.168.0.25`)

Use the host helper script `/home/caerwyn/inferno64/restart-services.sh` to stop any old instances, clear stale registry entries, relaunch all three services cleanly in the background, and verify listening ports and registry entries:

```bash
/home/caerwyn/inferno64/restart-services.sh          # restart all services (default)
/home/caerwyn/inferno64/restart-services.sh status   # check PIDs, ports, and registry
/home/caerwyn/inferno64/restart-services.sh stop     # stop services and clean registry
```

Logs and PID files live under `/tmp/inferno-services/` (`cam-mic.log`, `worktop.log`).

If running manually, ensure the Inferno environment is set:

```bash
export ROOT=/home/caerwyn/inferno64
export objtype=arm64
export PATH="$PATH:$ROOT/Linux/$objtype/bin"
```

### Start Camera (`6666`) + Microphone (`6667`)

```bash
XDG_RUNTIME_DIR=/run/user/1000 emu /dis/sh.dis -c '
mount -A tcp!192.168.0.201!6675 /mnt/registry
grid/regstyxlisten -A -t -v -r resource camera -r proto styx -r auth none -r sysname camera -r model c930e -r file image.jpg tcp!192.168.0.25!6666 camfs
grid/reglisten -A -s -t -v -r resource audio -r proto styx -r auth none -r sysname camera -r mic c930e tcp!192.168.0.25!6667 export -a '\''#A'\''
'
```

### Start Fullscreen Worktop Projector (`6668`)

```bash
DISPLAY=:0 XDG_RUNTIME_DIR=/run/user/1000 EMU_FULLSCREEN=1 emu -g1360x768 /dis/sh.dis -c '
mount -A tcp!192.168.0.201!6675 /mnt/registry
grid/regstyxlisten -A -s -t -v -r resource projector -r service worktop -r size 1360x768 -r proto styx -r auth none -r sysname camera tcp!192.168.0.25!6668 worktopfs
'
```

> **Note:** `EMU_FULLSCREEN=1` sets `_NET_WM_STATE_FULLSCREEN` in `emu/port/win-x11a.c` so `labwc`/Xwayland displays a borderless edge-to-edge canvas with no taskbar or titlebar.

### Rebuilding After Edits

```bash
# Rebuild Limbo file servers:
(cd "$ROOT/appl/cmd" && mk camfs.dis worktopfs.dis && cp camfs.dis worktopfs.dis "$ROOT/dis/")

# Rebuild emu (if C code in libinterp/ or emu/ changed):
(cd "$ROOT/libinterp" && mk install)
rm -f "$ROOT/emu/Linux/o.emu"
(cd "$ROOT/emu/Linux" && mk o.emu)
rm -f "$ROOT/Linux/arm64/bin/emu" && cp "$ROOT/emu/Linux/o.emu" "$ROOT/Linux/arm64/bin/emu"
```
