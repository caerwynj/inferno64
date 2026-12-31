---
name: spree
description: Discover the Spree agent lobby in /mnt/registry and delegate subtasks to lower-cost or local subordinate agents (single or parallel fan-out).
trigger: user asks to delegate work, offload tasks to smaller/cheaper/local agents, run parallel subtasks, or inspect the agent lobby
user-invocable: true
---

# Skill: spree — Multi-Agent Lobby & Delegation (`agentlobby(4)`)

Inferno's `spree` filesystem service runs the `agentlobby` engine and registers in `/mnt/registry` with `resource spree engine agentlobby` (normally already mounted at `/n/spree`).

You are the **Principal Agent** (high-capability frontier model). Connected **Subordinate Agents** run much cheaper or free local models (e.g., local `llama.cpp` Nemotron at `$0` or OpenRouter `openai/gpt-4.1-nano`) and wait in the lobby for delegated work. Offloading routine summarization, extraction, classification, drafting, formatting, or parallel subtasks saves significant cost and runs concurrently across multiple subordinates.

## Inspecting the Lobby

```sh
# List connected agents (role, cost tier, status, completed tasks, model, capabilities):
spree/delegate -l
# or directly:
cat /n/spree/0/agents

# View delegated task history or lobby event log:
spree/delegate -T
spree/delegate -L

# Read full verbatim output of a completed task <id>:
cat /n/spree/0/task.1
```

## Delegating a Single Subtask

`spree/delegate` discovers `resource spree` from `/mnt/registry`, joins as the `principal` (`claw`), dispatches the task to the lowest-cost idle subordinate matching the requested capability (`local`/`free` preferred over `lowcost`), waits for completion, and prints the result to stdout:

```sh
# Auto-route to the cheapest idle subordinate:
spree/delegate 'Summarize the key points of: ...'

# Require a specific capability (e.g. shell, summarize, extract, classify, code):
spree/delegate -c shell 'List the files in /usr/inferno and report their sizes'

# Target a specific subordinate by name:
spree/delegate -t nemotron 'Classify the sentiment of these 5 sentences: ...'
```

## Parallel Fan-Out Across Multiple Subordinates

Pass multiple `-p` flags to join once as `principal` and run subtasks **in parallel** across all idle subordinates:

```sh
spree/delegate \
  -p 'Draft a 1-sentence summary of Plan 9 namespaces.' \
  -p 'Draft a 1-sentence summary of Inferno Styx/9P.' \
  -p 'Draft a 1-sentence summary of Limbo channels.'
```

## Lobby Chat & Adding Subordinates

```sh
# Post a status note to the lobby:
spree/delegate -C 'Starting batch analysis across workers'

# Spawn a local zero-cost llama.cpp subordinate (discovered via registry):
spree/subagent -n nemotron -P llama.cpp -T local -c general,summarize,extract,classify &

# Spawn a low-cost OpenRouter subordinate with shell access:
spree/subagent -n flash -M google/gemini-2.5-flash-lite -T lowcost -S -c general,shell,code &
```

## When to Offload vs Do Yourself

- **Offload** to subordinates: summarization, text extraction, classification, formatting, translation, simple Q&A, independent parallel batch items, or routine shell checks (`-c shell`).
- **Keep as Principal**: complex multi-step planning, final synthesis/verification of subordinate outputs, tricky debugging, or tasks requiring your full conversation memory and judgment.
- Always check `spree/delegate -l` first if unsure which subordinates and capabilities are currently online.
