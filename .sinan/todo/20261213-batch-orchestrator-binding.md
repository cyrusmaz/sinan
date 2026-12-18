---
added: 2026-12-13
found-during: README recommendations for launching single runs and batches
owner: skills/sinan-run-batch and the shared bindings parser
cost: binding and dispatch edits, offline tests, install sync and the gate
blocks: nothing — deferred by choice
tags: skills, design
---

**What.** Add an optional `Batch orchestrator` binding in `.sinan/bindings.md` for the fresh child that runs each todo. Support native launches on the supervisor's runtime only.

**Why.** The 2 saved roles are builder and reviewer (`bin/sinan_defs.py:41`). Today `skills/sinan-run-batch/SKILL.md:80` takes the child's runtime and exact model from the supervisor and defaults to its effort. A team that wants `codex` · `gpt-6.3-astra` · `high` for every task has to start each batch in that model even when Codex can launch it directly.

**Gotchas.** The supervisor and a standalone `sinan-run` get their identity from the active session. A saved preference cannot prove which model ran. Preserve the child identity check and the actor checks when resuming. Keep cross-runtime child adapters out of scope. Builder and reviewer may still use different runtimes.

**Done when.**
- prose: Setup documents and preserves the optional runtime, exact model ID and effort. Omitting the binding keeps current inheritance and per-task effort behavior. Standalone runs and the supervisor remain session-driven.
- prose: Batch instructions record the resolved child settings in the batch record and handoff. Codex can select model and effort, Claude inherits the model and can set effort, and Antigravity inherits both. Unsupported or cross-runtime requests stop before dispatch with a specific reason and no silent fallback.
- prose: Offline tests cover missing, valid and malformed bindings, native overrides and unsupported requests. Installed copies match the shipped files.
- command: `tests/gate.sh HEAD`

**Files.**
`skills/sinan-run-batch/SKILL.md:80` — child settings
`skills/sinan-run-batch/SKILL.md:111` — native launch capabilities
`skills/sinan-run-batch/handoff.md:14` — child identity
`skills/sinan-run/SKILL.md:44` — handoff verification
`bin/sinan_defs.py:216` — model and effort validation
