---
name: owen
description: Discover the Owen distributed compute grid in /mnt/registry, submit parallel jobs (filesplitgen, scriptgen, xccgen, mlgen), start workers, and monitor/collect results.
trigger: user asks to run a distributed compute job, Owen scheduler, worker farm, parallel XCC/SAT search, or ML hyperparameter sweep
user-invocable: true
---

# Skill: owen — Owen Distributed Compute Grid (`owen-scheduler(4)`)

Inferno's **Owen** compute grid distributes independent compute tasks across all Inferno nodes on the LAN (Pi, Dell, ThinkPad, iMac, Android Termux) over Styx. The scheduler mounts at `/n/owen` and registers in `/mnt/registry` with `resource owen proto styx auth none`.

## Discovering & Mounting Owen

```sh
# Query registry for the Owen scheduler:
ndb/regquery resource owen

# Mount the Owen scheduler namespace (if not already at /n/owen):
addr=`{ndb/regquery resource owen | sed 's/ .*//; 1q'}
mount -A $addr /n/owen
ls /n/owen/admin
```

## Submitting Jobs (`/n/owen/admin/clone`)

Write a `load <taskgen> [args...]` command to `/n/owen/admin/clone` (or use `lib/sh/owen`):

```sh
# Parallel XCC exact-cover search split at depth 2:
echo 'load xccgen -d 2 -o /tmp/nqueens.sol /appl/taocp/ex1.dlx' > /n/owen/admin/clone

# Parallel inferno-ml hyperparameter sweep (one experiment per line in sweep.txt):
echo 'load mlgen -o /tmp/sweep.res /tmp/sweep.txt' > /n/owen/admin/clone

# Generic line-by-line file-splitting job:
echo 'load filesplitgen -l -o /tmp/out.res /tmp/inputs.txt count' > /n/owen/admin/clone
```

## Starting Workers & Graphical Monitors

```sh
# Start a local or remote worker pointing at the scheduler:
owen/worker -A $addr /grid/slave/config &

# Open the Tk Job Monitor or Node Monitor (also /Apps/!OwenMon and /Apps/!OwenSched):
owen/jobmonitor -A $addr &
owen/nodemonitor -A $addr &
```

## Monitoring Jobs

```sh
# List active job directories and status:
ls /n/owen/admin
cat /n/owen/admin/0/status
cat /n/owen/admin/nodes
```
