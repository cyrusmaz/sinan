# Runtime boundaries — per-runtime verification and launch detail

Read once a role's runtime and launch mode are resolved at preflight (§1),
and again at each dispatch (§5). This is the mechanism behind a selection the
loop has already made: the checks and spawn arguments each runtime needs. It
changes nothing about role selection, the never-weaker-than-worker rule, the
launch-mode table, the hard-failure conditions, or the `Sinan-*` trailers.

## Preflight — verify the selected boundary

`sinan-preflight` (§1) makes these checks; they are listed so the dispatch
detail below has its premises. In addition to the checks every role gets
(definition exists, model and effort available, authentication usable):

- an Antigravity (`agy`) role Markdown under `.agents/agents/<role>/agent.md`
  defines `name`, `description`, and role instructions, but not `model`,
  `effort`, or `commandExecutionPolicy`;
- a Codex role TOML defines `name`, `description`, and
  `developer_instructions`, but not `model`, `model_reasoning_effort`, or
  `sandbox_mode`;
- a Claude role's exact `model:` fallback and `effort:` match its binding —
  the script stamps them from the binding and stops when they do not — and,
  on the native path, no conflicting `CLAUDE_CODE_SUBAGENT_MODEL` or
  `CLAUDE_CODE_EFFORT_LEVEL` overrides them;
- an adapter launch (any cross-runtime launch, and every Antigravity role) has
  the target CLI, Python 3.11+, and an executable `.sinan/bin/sinan-agent-run`
  (Codex adapter roles auto-default their sandbox in `sinan-preflight` and
  `sinan-agent-run` unless overridden with `--sandbox`; `--sandbox` is refused
  when no role is a Codex adapter launch).

Registration in the current session is the one check no script can make:
confirm it yourself for every native role.

## Native capacity and completed threads

At each native dispatch, respect the session's advertised concurrency limit,
including the primary agent if it counts toward that limit. Admit fresh
agents in groups that fit the available active slots. A completed thread
remaining in the listing does not establish that it consumes a slot; neither
its presence nor the absence of cleanup controls requires room for every
future identity. Honor a separate total-thread limit only when the runtime
explicitly exposes one.

Save completed returns and model/effort evidence in the durable run report.
Cleanup is not a prerequisite for later launches. If used, it must be a
runtime-exposed operation performed after preserving those results; an
interrupt alone does not prove that capacity was freed.

On an actual capacity refusal, stop with the named blocker
`native agent capacity unavailable` and follow §3.3's refusal handling. Do not
invent a lifecycle tool or use the adapter for a same-runtime role to get
around the boundary. Fresh reviewer identities and configured role bindings
remain required.

## Dispatch

### Native Codex

Pass the exact `model` and `reasoning_effort`, `fork_turns="none"`, and a
unique lowercase `task_name` identifying the iteration and role or review
angle whenever spawning the custom agent. `model_reasoning_effort` is the
Codex configuration key, not the spawn-tool argument. Its TOML supplies only
the role contract.

### Native Claude

Omit the Agent tool's family-only `model` selector and use the
preflight-validated definition-pinned exact model and effort; the native tool
accepts no exact model id. It does take a per-call `effort`, but a role launch
leaves it unset, so the definition's preflight-validated effort governs.

### Adapter — `.sinan/bin/sinan-agent-run`

The Antigravity (`agy`) adapter invokes `agy --agent <role> --model <id>
--effort <effort> --mode accept-edits --settings
'{"permissions":{"allow":["command(*)"]}}' --input-format stream-json
--output-format stream-json`, sending the role prompt as one NDJSON `user`
event on stdin; Antigravity roles always launch through the adapter because
Antigravity's native subagent tool exposes only coarse model tiers (`inherit`,
`flash_lite`, `flash`, `pro`) and no effort override. The Codex adapter passes
model, effort, and resolved sandbox (defaulting by role to `workspace-write`
unless overridden with `--sandbox`) to `codex exec`, loads
`developer_instructions` from the installed TOML, and for a `workspace-write`
builder inside a Git checkout adds `--add-dir` for its Git common dir and Git
dir so linked-worktree commits succeed. The Claude adapter enforces both
selections with child-scoped `CLAUDE_CODE_SUBAGENT_MODEL` and
`CLAUDE_CODE_EFFORT_LEVEL` values and grants headless execution with
`acceptEdits` plus explicit `Bash(*)`, `Edit`, and `Write` tools.

The adapter call must outlive the host's foreground command cap, and the
adapter's `--timeout-seconds` — printed on the paste block's launch line —
must be the only timeout that fires: it terminates the child's whole process
group, where a host cap returns without stopping the child. Under Antigravity,
let `run_command` background the call (e.g. `WaitMsBeforeAsync: 500`) and wait
for the system's task-completion notification rather than polling; the harness
captures stdout, stderr, and exit status directly. Under Codex, confirm the
shell tool's per-command cap exceeds the resolved timeout before dispatch; if
it does not, surface the mismatch to the user (raise the host cap or lower
`Timeout` explicitly) rather than silently shortening a bound `Timeout`. Under
Claude Code that cap is the Bash tool's `timeout` (2 minutes unless asked, 10
at most unless `BASH_MAX_TIMEOUT_MS` raises it), so launch the adapter with
`run_in_background` and collect that task's result before anything that
depends on it — the harness captures stdout, stderr and the exit status
itself, so no file is written. The Claude adapter forwards the same
budget into the child as `BASH_DEFAULT_TIMEOUT_MS` and `BASH_MAX_TIMEOUT_MS`,
so a long gate inside the child is not cut at that tool's default either.

## Corroborating model and effort for the trailers

The Antigravity adapter itself fails closed unless the `stream-json` `init`
event reports the exact requested `model` and `agent` and the terminal `result`
event reports `status: "SUCCESS"`; Antigravity effort is resolved from the
launch `--effort` flag (result JSON does not echo it separately). For an
Antigravity orchestrator (including a `sinan-run-batch` child checking its
handoff), environment variables do not carry the exact model id; corroborate it
from the `"model"` field of a `PLANNER_RESPONSE` entry in this conversation's
`transcript.jsonl`. When that corroborated model id ends with a valid
Antigravity effort suffix (`-low`, `-medium`, `-high`, `-xhigh`, `-max` — e.g.
`gemini-4-neon-high`), that suffix resolves the effort directly
(`sinan_defs.validate_selection` refuses any conflicting value); only fall back
to the handoff or user confirmation when the corroborated model id is
unsuffixed. Corroborate Codex model and effort from native/adapter event
metadata when exposed. The Claude adapter itself fails closed unless
`modelUsage` contains the exact requested model. For native Claude, the
preflight-validated definition-pinned model is the record: Claude Code 2.1.319
results observed on 2026-11-09 exposed no model field. A child's free-text
self-report is not trailer provenance. Claude effort is resolved from validated
frontmatter for native launches or the child-scoped environment value for
adapter launches; Claude result JSON does not echo it.
