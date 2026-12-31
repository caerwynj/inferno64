---
name: registry
description: Discover, mount, and register Inferno network services via /mnt/registry (fs, llm, tts, stt, audio, camera, projector/worktop, neopixel, rcpu, hbmenu).
trigger: user asks what services exist, wants to find/mount/register a service, or needs a network device address
user-invocable: true
---

# Skill: registry — Inferno Service Discovery (`registry(4)`)

The Inferno registry (`ndb/registry`) is a Styx key-value directory of all active services and hardware nodes on the LAN. It is normally mounted at `/mnt/registry` (default address `tcp!192.168.0.201!6675`, `auth none`).

## Mounting & Inspecting

```sh
# Mount registry if /mnt/registry/index is not already present:
or {ftest -e /mnt/registry/index} {mount -A tcp!192.168.0.201!6675 /mnt/registry}

# List all registered services (first token is the dial address, followed by key value pairs):
cat /mnt/registry/index

# Query by attribute using ndb/regquery:
ndb/regquery resource projector
ndb/regquery resource camera
ndb/regquery resource audio
```

## Registry Files (`/mnt/registry`)

- `index` (read): snapshot of all current services, one per line (`<dialaddr> <k1> <v1> <k2> <v2> ...`).
- `find` (write query, read matches on same fd): server-side filtered lookup (`ndb/regquery` wraps this).
- `new` (write): announce a service; include `persist 1` to keep the entry registered after closing the fd.
- `event` (read): blocks until a service is added or removed.

## Known LAN Services & Resource Types

Each line in `/mnt/registry/index` starts with a dial string `tcp!<ip>!<port>` and space-separated `key value` attributes (NOT `key=val`).

| `resource` | Typical Role | Attributes to Check | Typical Mount / Protocol |
| :--- | :--- | :--- | :--- |
| `projector` | Retained-mode wall/worktop projector (`worktopfs(4)`) | `service worktop`, `size 1360x768`, `proto styx` | `mount -A <addr> /n/worktop` (see `worktop.md`) |
| `neopixel` | Pico W 8x8 SK6812/WS2812B LED matrix (`#N`) | `size 8x8`, `leds 64`, `pin gp2`, `proto styx` | `mount -A <addr> /n/neopixel` (see `neopixel.md`) |
| `camera` | Live V4L2 JPEG camera (`camfs(4)`) | `model c930e`, `file image.jpg`, `proto styx` | `mount -A <addr> /n/camera` (see `camera.md`) |
| `audio` | Audio hardware (`#A`) | **Check `speaker` vs `mic`!** Pico W audioboard has `speaker max98357a mic inmp441`; webcam node has `mic c930e` only (no speaker). | `mount -A <addr> /n/audio` (see `speech.md`) |
| `tts` | Piper text-to-speech (`ttsfs(4)`) | `engine piper`, `rate 22050`, `proto styx` | `mount -A <addr> /n/tts` (see `speech.md`) |
| `stt` | Whisper speech-to-text (`sttfs(4)`) | `engine whisper`, `rate 16000`, `proto styx` | `mount -A <addr> /n/stt` (see `speech.md`) |
| `llm` | OpenRouter LLM filesystem (`llmfs(4)`) | `provider openrouter`, `proto styx` | `mount -A <addr> /n/llm` (see `llmfs.md`) |
| `claw` | Persistent Claw agent daemon (`clawfs(4)`) | `description 'persistent clawfs agent'`, `proto styx` | `mount -A <addr> /n/claw` (`man 4 clawfs`) |
| `spree` | Multi-agent collaboration lobby (`agentlobby(4)`) | `engine agentlobby`, `proto styx` | `mount -A <addr> /n/spree` (`spree/delegate`, `spree/subagent`) |
| `fs` | Noauth Inferno fileservice | `export /`, `proto styx` | `mount -A <addr> /n/fs` |
| `rcpu` | Unauthenticated remote Inferno shell | `proto rstyxd` | `rcpu` / `rstyx` |
| `hbmenu` | Houseboy interactive menu | `proto rstyxd` | Houseboy client |

## Mounting & Announcing Examples

```sh
# Mount any Styx service discovered from /mnt/registry/index:
mkdir -p /n/worktop
mount -A tcp!192.168.0.25!6668 /n/worktop

# Announce a new persistent Styx service:
echo 'tcp!192.168.0.201!6690 resource demo proto styx auth none description ''example service'' persist 1' > /mnt/registry/new
```

## Notes

- Always check `/mnt/registry/index` rather than hardcoding IPs — nodes like the Pico W (`sysname ipico`) come and go dynamically.
- For `resource audio`, verify the entry has a `speaker` attribute before writing TTS/PCM audio to it; mic-only nodes (`mic c930e` without `speaker`) have no speaker output.
- See `man 4 registry` for full specification.
