---
name: home
description: Discover Pico W #S home sensor nodes in /mnt/registry, inspect live temp/door/motion/button readings, and query or collect time-series history in /usr/inferno/home.db.
trigger: user asks about home sensors, room temperature, door open/closed, motion events, Pico W sensor nodes, or home.db history
user-invocable: true
---

# Skill: home — Home Sense Fabric (`#S` Sensor Driver, `sensorfs`, `sensecollect`, `home.db`)

Each Raspberry Pi Pico W flashed with `inferno-pico/os/picow/picow-sensor` (or hosted `sensorfs`) exports a `#S` Styx filesystem with `temp`, `door`, `motion`, `button`, `sensorevent`, and `sensorctl`, registered in `/mnt/registry` with `resource sensor`.

## Discovering & Reading Live Sensor Nodes

```sh
# List all registered home sensor nodes:
ndb/regquery resource sensor

# Mount a specific sensor node and read its snapshot:
mount -A tcp!<ip>!6680 /n/sensor
cat /n/sensor/sensorevent
cat /n/sensor/temp
cat /n/sensor/door
cat /n/sensor/motion
cat /n/sensor/button
```

## Collecting & Querying `/usr/inferno/home.db`

```sh
# One-shot collection from all registered `resource sensor` nodes:
sensecollect -1 -d /usr/inferno/home.db

# Query registered nodes and recent readings:
sensecollect query -d /usr/inferno/home.db -n 20

# Custom SQL query on home.db (e.g. average temperature per room):
sql /usr/inferno/home.db 'SELECT node, round(avg(val), 2) AS avg_c, count(*) AS samples FROM readings WHERE sensor = ''temp'' GROUP BY node;'
```

## Scheduled Polling (Zero-LLM Shell Job in Claw)

Create a `mode shell` job in `/n/claw/jobs/` running `sensecollect -1 -d /usr/inferno/home.db` every `60` seconds for continuous background logging with zero LLM token cost.
