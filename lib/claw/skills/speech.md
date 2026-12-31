---
name: speech
description: Speak through registered Inferno audio nodes via ttsfs and transcribe audio via sttfs.
trigger: user asks to speak, play sound, adjust speaker volume or mic gain, or use ttsfs/sttfs/audio services
user-invocable: true
---

# Skill: speech — Audio (`#A`), `ttsfs`, and `sttfs` over 9P

Audio hardware, Text-to-Speech (`ttsfs`), and Speech-to-Text (`sttfs`) are Styx services discoverable in `/mnt/registry/index`.

## Services

- **Speaker + Mic (Pico W audioboard):** `resource audio` with `speaker max98357a` (e.g. `tcp!192.168.0.24!6666`).
  - Avoid mic-only audio entries (e.g. `mic c930e` without `speaker`) when playing audio.
  - Exported files: `audio` (R/W PCM stream) and `audioctl` (read status; write `rate 22050`, `chans 1`, `vol 80`, `inrate 16000`, `inchans 1`, `micgain 48`, `tone 440 200`, `melody`).
- **Text-to-Speech (`ttsfs`):** `resource tts` (default port `6670`), mounted at `/n/tts`.
  - Files: `ctl`, `clone`, `text`, `audio`, and `<N>/{ctl,text,audio}`.
  - Outputs 22050 Hz 16-bit mono signed little-endian PCM.
- **Speech-to-Text (`sttfs`):** `resource stt` (default port `6671`), mounted at `/n/stt`.
  - Files: `ctl`, `clone`, `audio`, `text`, and `<N>/{ctl,audio,text}`.
  - Accepts 16 kHz (or `rate <hz>` via `ctl`) 16-bit mono s16le PCM or WAV files.

## Examples

```sh
# Speak through a registered Pico W speaker using ttsfs:
echo 'rate 22050' > /n/audio/audioctl
echo 'chans 1' > /n/audio/audioctl
echo 'vol 80' > /n/audio/audioctl
echo 'Hello from Claw.' > /n/tts/text
cat /n/tts/audio > /n/audio/audio

# Play a quick chime on the Pico W speaker:
echo 'melody' > /n/audio/audioctl

# Transcribe 3 seconds from the Pico W mic (16 kHz * 2 B/s * 3s = 96 KB):
dd -if /n/audio/audio -of /n/stt/audio -bs 1024 -count 96
cat /n/stt/text
```

See `man 4 ttsfs`, `man 4 sttfs`, and `man 1 voice`.
