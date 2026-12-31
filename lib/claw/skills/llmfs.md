---
name: llmfs
description: Open an additional LLM connection via llmfs — useful for spawning a sub-query without disturbing the main session.
trigger: user asks for a second opinion, a sub-agent call, or a one-shot LLM query
user-invocable: true
---

# Skill: llmfs — talk to another LLM from within this one

You are already driven by `llmfs` on one connection (see `/n/llm/<your-conn>`). You can open a **second** connection for a one-shot query — useful for background research, translation, or asking a different model.

## Files

```
/n/llm/clone                 # read returns a new connection id
/n/llm/info                  # model metadata (context_length, etc.)
/n/llm/<N>/ctl               # write: reset, temp N, model name, max_tokens N
/n/llm/<N>/data              # write prompt; close to submit; read to receive
/n/llm/<N>/status            # read: Idle | Prompting | Generating | Done
```

## One-shot query pattern

From `shell`:

```
# 1. get a fresh connection id
conn=`{cat /n/llm/clone}
# 2. reset it
echo reset > /n/llm/$conn/ctl
# 3. send a prompt
echo 'Translate to Welsh: Hello, world.' > /n/llm/$conn/data
# 4. read the reply (blocks until done)
cat /n/llm/$conn/data
```

See `man 4 llmfs` for the multi-turn `messages/` and `tools` interface.

## Notes

- Don't reuse the main session's `llmconn` id — that's the one driving _you_. Always `clone` for sub-queries.
- Set `max_tokens` low via `ctl` when you just want a short answer.
- If `/n/llm/info` reports a large `context_length`, you can pass long context in the sub-query without worrying about the main session's limit.
- Close out by forgetting the conn id; there is no explicit "close" file on most llmfs builds.
