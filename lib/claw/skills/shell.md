---
name: shell
description: Inferno sh(1) idioms — pipelines, redirection, namespace commands, and common utilities.
trigger: user asks to run a command, build something, or compose a pipeline
user-invocable: true
---

# Skill: shell — Inferno sh idioms

You already have a `shell` tool that runs an Inferno `sh(1)` command and captures stdout+stderr. Use these conventions:

## Pipelines and redirection

- `{ cmd1; cmd2 }` groups commands.
- `cmd > file` overwrites; `cmd >> file` appends; `cmd >[2=1]` merges stderr into stdout.
- `a | b` pipes; in Inferno sh, pipelines use `{…}` braces for grouped stages: `{ls /n} | {grep irc}`.
- Backtick substitution is `` `{cmd} `` (with braces), not POSIX-style.

## Namespace

- `bind /old /new` — overlay a directory at a mount point.
- `mount {service} /mnt/name` — attach a 9P server (usually via `srv` or a listener).
- `ns` — print the current namespace (very useful for debugging "why can't I see /mnt/foo").
- `unmount /mnt/name` — detach.

## Common utilities

- `cat`, `ls`, `grep`, `wc`, `tr`, `sort`, `uniq` — available, but POSIX-flagged behavior can differ. `ls -l` works.
- `limbo foo.b` — compile a Limbo module to `foo.dis`.
- `emu foo.dis` — run a dis file.
- `mk` — build via `mkfile`.
- `sys` — run `sys(1)` syscalls from the shell.

## When the user says "run X"

1. If the command is safe and well-scoped, invoke `shell` with it directly.
2. If it may loop or block, pass a `timeout` (seconds).
3. Report back what came on stdout/stderr plus the exit status the tool returned.
