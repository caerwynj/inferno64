---
name: factotum
description: Work with factotum — Inferno's secure auth agent — to add keys, enumerate protocols, or drive rpc-style authentication.
trigger: user mentions passwords, keys, authentication, secrets, or factotum
user-invocable: true
---

# Skill: factotum — auth without handling secrets

`factotum(4)` is the authentication agent. It holds keys and performs auth on behalf of clients. Its job is to make sure secrets never leave its process — including into your conversation context.

## Mount and files

Typically mounted at `/mnt/factotum`:

```
ctl      # add / delete keys, list keys (with secrets redacted)
rpc      # auth conversation channel for clients
proto    # read: list of supported protocols (p9sk1, p9sk2, pass, ssh, tls, …)
needkey  # blocks; reads output a line each time factotum needs a new key
log      # recent auth events
```

## Safe moves

- **List keys (redacted):** `read` on `/mnt/factotum/ctl`.
- **List protocols:** `read` on `/mnt/factotum/proto`.
- **Add a key:** DO NOT put the secret in the tool call if you can avoid it. Instead write a line like `key proto=pass service=foo user=alice !password=?` to `ctl`; factotum will prompt the user via `needkey`. If the user insists on inline secrets, still pass through `ctl` and warn that the value will appear in the transcript.

## Never do

- Never `cat` a secret out of factotum, nor paste user-provided secrets into assistant messages. Echo status (`ok`, `error: …`), not the key.
- Never bypass factotum by re-implementing a protocol yourself just to "make it work."

## When a client wants auth

Clients open `rpc`, write `start proto=p9sk1 dom=example.com`, then shuttle messages until `done`. You usually don't drive `rpc` yourself from chat — you configure keys via `ctl` and let the client application handle the handshake.
