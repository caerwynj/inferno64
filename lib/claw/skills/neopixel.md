---
name: neopixel
description: Control the networked 8x8 SK6812/WS2812B NeoPixel RGBW LED matrix on the Pico W via Styx (/n/neopixel/neopixel and /n/neopixel/neopixelctl).
trigger: user asks to light up, draw on, animate, clear, or control the NeoPixel 8x8 LED matrix
user-invocable: true
---

# Skill: neopixel — 8x8 NeoPixel LED Matrix (`#N`)

The Pico W NeoPixel node exports its `#N` kernel device over Styx (`auth none`) and registers itself dynamically in `/mnt/registry` with `resource neopixel`, `size 8x8`, `leds 64`, `pin gp2`.

## Discovering & Mounting

Always look up the current IP in `/mnt/registry/index` (the Pico W uses DHCP and registers ephemerally without `persist 1`):

```sh
or {ftest -e /mnt/registry/index} {mount -A tcp!192.168.0.201!6675 /mnt/registry}
line = `{grep 'resource neopixel' /mnt/registry/index}
addr = ${hd $line}
mkdir -p /n/neopixel
mount -A $addr /n/neopixel
cat /n/neopixel/neopixelctl
```

## Files in `/n/neopixel`

- **`/n/neopixel/neopixelctl`** (text control & status, `0666`):
  - Reading returns current settings:
    ```
    pin 2
    size 8 8
    leds 64
    brightness 32
    order grbw
    layout progressive
    ready 1
    ```
  - Writing executes one or more newline-separated commands and immediately latches the LEDs:
    - `clear` — turn all 64 LEDs off
    - `fill r g b` or `fill '#rrggbb'` — fill the whole 8x8 matrix with one color
    - `pixel x y r g b` or `pixel x y '#rrggbb'` — set pixel `(x, y)` (`0..7`, `0..7`)
    - `index i r g b` or `index i '#rrggbb'` — set LED by linear index `0..63`
    - `row y r g b` or `row y '#rrggbb'` — fill row `y` (`0..7`)
    - `col x r g b` or `col x '#rrggbb'` — fill column `x` (`0..7`)
    - `brightness N` — global brightness cap `0..255` (default `32`; use `10..32` when viewing on camera so colors don't overexpose, higher up to `128+` on external 5 V power)
    - `order grbw|rgbw|grb|rgb|bgr` — wire byte order (default `grbw` for the 32-bit SK6812 RGBW matrix; automatically switches PIO pull threshold between 32-bit RGBW and 24-bit RGB)
    - `layout progressive|serpentine` — matrix scan wiring (default `progressive`)
    - `test` — built-in 8x8 rainbow gradient with corner markers (`(0,0)` red, `(7,0)` green, `(0,7)` blue, `(7,7)` white)
    - `show` — force re-latch current framebuffer

- **`/n/neopixel/neopixel`** (raw binary framebuffer, `192` bytes, `0666`):
  - 64 pixels × 3 bytes (`R, G, B` in row-major order, offset `(y * 8 + x) * 3`).
  - Reading returns the current 192-byte RGB framebuffer.
  - Writing raw RGB bytes from any offset updates the framebuffer and latches immediately — ideal for drawing full 8x8 sprites, icons, or animations from a Limbo program or file (`cp frame.rgb /n/neopixel/neopixel`).

## Inferno `sh` Examples

Remember: in Inferno `sh`, `#` starts a comment, so **single-quote** `#rrggbb` strings (or pass decimal `r g b` triples without quotes)!

```sh
# Safe brightness and rainbow test pattern:
echo brightness 16 > /n/neopixel/neopixelctl
echo test > /n/neopixel/neopixelctl

# Clear all LEDs:
echo clear > /n/neopixel/neopixelctl

# Fill solid cyan:
echo fill 0 255 255 > /n/neopixel/neopixelctl

# Draw a simple 8x8 smiley in a single multi-line write (fast — one Styx write):
{
	echo clear
	echo pixel 2 2 255 200 0
	echo pixel 5 2 255 200 0
	echo pixel 1 4 255 200 0
	echo pixel 6 4 255 200 0
	echo pixel 2 5 255 200 0
	echo pixel 3 5 255 200 0
	echo pixel 4 5 255 200 0
	echo pixel 5 5 255 200 0
} > /n/neopixel/neopixelctl
```

## Notes

- Prefer batching multiple `pixel`/`row`/`col` commands inside a single `{ ... } > /n/neopixel/neopixelctl` redirect (or writing a 192-byte binary frame to `/n/neopixel/neopixel`) for crisp, flicker-free updates.
- You can visually inspect what you drew by capturing `/n/camera/image.jpg` (see `/lib/claw/skills/camera.md`); keep `brightness` around `10..20` when photographing so the LEDs don't saturate the webcam sensor.
