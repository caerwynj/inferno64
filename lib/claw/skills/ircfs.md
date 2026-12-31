---
name: ircfs
description: Talk to IRC networks via ircfs — connect, join channels, read messages, send messages.
trigger: user wants to join IRC, send an IRC message, read a channel, or manage an IRC session
user-invocable: true
---

# Skill: ircfs — IRC as a filesystem

`ircfs(4)` exposes an IRC connection as a tree of files under a mount point (typically `/mnt/irc` or `/chat/irc`). Always `ls` the mount point first to discover the current layout — numbered subdirectories may represent networks or channels depending on how the server was started.

## Typical layout

```
/mnt/irc/
    ctl              # top-level control: connect, disconnect, server-wide commands
    event            # blocking read: one line per namespace event (new/del channel)
    0/               # a connection or channel (numbered slots)
        ctl          # per-channel: join, part, msg, nick
        data         # read = messages arriving; write not usually supported here
        users        # list of nicks currently in-channel
        event        # per-channel events
```

## Common moves

- **Connect:** `shell` with `echo 'connect irc.libera.chat' > /mnt/irc/ctl`.
- **Join a channel:** `shell` with `echo 'join #inferno' > /mnt/irc/0/ctl` (adjust the slot number).
- **Send a message:** `shell` with `echo 'msg #inferno hello' > /mnt/irc/0/ctl`.
- **Read recent messages:** `read` on `/mnt/irc/0/data` with a small `limit` (10–50 lines). Reads block — use a `timeout` if you shell this out.
- **List users:** `read` on `/mnt/irc/0/users`.
- **Watch for new channels/DMs:** `read` one line from `/mnt/irc/event`.

## Guardrails

- Confirm with the user before sending a message to any channel or user they didn't explicitly name.
- Don't flood. One message per turn unless the user asked for a batch.
- If you don't see `/mnt/irc`, check `ns` output — the user may have mounted it elsewhere, or ircfs may not be running yet.
