# Skill: HyperCard Micro-App Deck (`wm/deck`)

`wm/deck` (`/Apps/!Deck`) runs interactive HyperCard-style procedural cards stored as YAML files in `/lib/deck/<cardname>.yaml`, with persistent state in `/lib/deck/state.kv`.

## Creating a New Card
Write a YAML file to `/lib/deck/<name>.yaml`:
```yaml
title: My Card Title
bg: #101820
draw:
  - rect 20 20 440 100 #182838 #66e0a0
  - text 230 60 #ffffff Hello $(user_name)
  - oval 180 120 280 220 #d9534f #ffffff
  - line 20 240 440 240 #3a7ca5
buttons:
  - Go Home | goto home
  - Run Command | sh date
  - Save State | set visited=yes
text:
  - Status text lines shown below the canvas.
```

## Action Types
- `goto <card>` — navigate to `/lib/deck/<card>.yaml` (supports `< Back` history)
- `sh <cmd>` — execute an Inferno shell command and display stdout in the card output pane
- `set <key>=<val>` — persist state to `/lib/deck/state.kv` and re-render (`$(key)` expands automatically)
