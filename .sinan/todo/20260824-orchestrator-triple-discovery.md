---
added: 2026-08-24
found-during: hybrid preflight during the first self-hosted run
owner: bin/sinan-preflight — a script, per design decision 9
cost: none
blocks: nothing — deferred by choice
tags: bin, design
---

**What.** Add an orchestrator self-discovery step to `.sinan/bin/sinan-preflight`
(e.g. `--detect-orchestrator`) that resolves the orchestrator's runtime, exact
model id, and effort from host state, instead of leaving that lookup in prose.

**Why.** `sinan-run` §1 requires the orchestrator triple to be resolved "from
host-provided session metadata or explicit top-level invocation settings" and
forbids guessing: "never guess from defaults or self-description". It never says **where that metadata lives**. On the first
self-hosted run the orchestrator found effort only by guessing at locations —
`CLAUDE_EFFORT=xhigh` in the environment and `"effortLevel": "xhigh"` in
`~/.claude/settings.json`. Neither is named anywhere in sinan.

A less thorough orchestrator has two options, and the skill forbids one of
them: ask the user (friction on every run) or guess (forbidden). This is a
deterministic lookup left in prose, which is the exact shape design decision 9
exists to prevent — and `sinan-preflight` already takes the three values as
flags, so it is the natural owner.

**Gotchas.** The value is host-specific and Claude-specific; do not hard-code a
single path. `CLAUDE_CODE_SUBAGENT_MODEL` / `CLAUDE_CODE_EFFORT_LEVEL` already
have precedence rules in `sinan-preflight`, and any detection must not conflict
with them. Codex orchestrators need their own resolution and may have none —
returning "not determined" must stay a supported answer, since §1's fallback is
to ask the user. Under Antigravity, effort-suffixed corroborated model IDs
already resolve effort directly per `skills/sinan-run/runtime-boundaries.md`.

**Done when.** `sinan-preflight` can report the orchestrator triple (or labelled
candidates) it detects, or say it could not; `sinan-run` §1 cites the script
instead of describing the lookup; `tests/gate.sh HEAD` passes.

**Files.**
`bin/sinan-preflight:1`
`skills/sinan-run/SKILL.md:1`

**Observed 2026-08-27**, in a Claude Code (VS Code) session on this host:
`CLAUDE_EFFORT` is set in the environment, and no environment variable names
the model at all. `~/.claude/settings.json` carried `model:
claude-fable-5[1m]` — but that is the host's *default*, not the session's
selection: neither `--model` nor `/model` writes there, and the value is
legally an alias or a suffixed id. So a detector cannot assert the
orchestrator's model from host state. That revises this entry's shape rather
than closing it: report **candidates with their sources** — the env var, the
settings default, each labelled — and `not determined` when nothing resolves,
never a single asserted triple. §1's fallback of asking the user stays the
answer for the model half; effort is the half host state does answer.

**Observed 2026-12-04**, in a live Antigravity (`agy`) `/loop-run-batch` run on
a host repository, Antigravity exposed neither model nor effort in environment
variables, and `invoke_subagent(TypeName="self", Model="inherit")` children
receive no exact model id in their prompt either (top-level sessions see only a
human-readable display name in `<USER_SETTINGS_CHANGE>`). However, the
conversation's own `transcript.jsonl`
(`<appDataDir>/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`)
records the exact CLI model id in the `"model"` field of each `PLANNER_RESPONSE`
entry once turn 1 starts (effort is not echoed separately). So for `agy`,
`transcript.jsonl` can corroborate the exact model id while effort still comes
from the handoff or user confirmation.
