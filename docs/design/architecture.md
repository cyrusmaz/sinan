# sinan architecture

What sinan is, what it promises, and how a role gets launched. Present tense:
every rule here describes the product as it stands.

This file states rules. It does not record why they were chosen — that is
`decisions.md`, whose numbered series wins over anything here if the two
disagree. Ousterhout's general design principles are in `principles.md`.

---

## Scope: git yes, forge no

**Retained: git.** Branches, merge-base, diffs, worktree isolation, and
OID-preserving merges are the substrate the loop runs on.

**Dropped: the forge layer.** No issues, no mirrors, no per-iteration
mirroring. The loop itself is forge-free and the harness is offline.

Publication is the one exception, and it is a layer *on* the loop rather than a
mode *of* it: `--pr` pushes the finished branch and opens a pull request as a
review surface, changing nothing about the evidence bar, adjudication, the
clean-pass rule, reviewer isolation, or the `Sinan-*` trailers (landing
authority splits by blast radius: local-only clean passes follow `Auto-land` in
`.sinan/bindings.md` (default `on`, overridden by `--land` / `--no-land`), while
PR merges stay user-approved — design decisions 26 and 30). The procedure is
`skills/sinan-run/publication-pr.md`, read only
when publishing is on.

**Nothing in the canonical flow waits on the network.** That property is what
makes the offline acceptance harness possible, and it is asserted rather than
left to accident.

What survives the forge drop deliberately is the **human findings** rule:
human findings are not adjudicated away by a subagent. The transport went; the
rule stayed, and it ships in `skills/sinan-run/SKILL.md` §3.4. A loop that only
ever adjudicates machine findings is a worse loop.

## The acceptance gate is the project

For a loop's final gate, `sinan-branch-review` tests the prospective merge
using `sinan-verify merge-candidate` (design decision 31). A temporary gate
commit never becomes a parent of the landing. `sinan-land` compares the
post-fetch prediction with the certified tree before merging the validated
task commit. Reviewed merges use Git's ort strategy and refuse custom
`branch.<default>.mergeOptions`. If the landed tree differs from the
prediction, the lander stops before cleanup and leaves the merge intact
for inspection. Forge-squash retains its separate cleanup checks.

`tests/gate.sh <ref>` runs the complete offline suite in a clean snapshot of
the named commit. The snapshot owns the suite list and stamps the verdict
with the commit SHA. Design decision 28 (amended 2026-12-18) defines the
separate quick check for ordinary documentation and tracker changes
(`HEAD~1` for standalone direct commits on `master`, a verified base for
multi-commit branches and PRs), while `sinan-run` and CI run the full gate.

`tests/portability.sh` checks structure, instructions, tracker IDs and
installation in throwaway hosts. Its `LEAK` variable defines the provenance
tokens scanned across tracked files. Independent suites exercise the tracker,
adapters and other script contracts. The mutation suite injects defects into
disposable copies to check those defenses.

The offline gate builds the `tests/scenario.sh` fixture. Completing the loop
end to end requires a live agent.

## The bindings model

Three tiers, checked in order:

1. **Discover it.** Default branch, remote, test command — all obtainable at
   runtime. A skill that can discover a fact never asks for it to be
   configured.
2. **Read the host's `CLAUDE.md` / `AGENTS.md`.** Already in context, zero read
   cost. This is where a host states conventions that cannot be discovered —
   landing rules, boundary rules, where artifacts go.
3. **Fall back and say so.** With neither, proceed on the documented default
   and state the assumption in the report.

Sinan's own settings are separate from the host's repository facts and live
in `.sinan/bindings.md`, a file sinan owns and `sinan-setup` writes.
`sinan-config` patches only the requested role fields (and their Claude
projections) or optional settings (`Auto-land`, `Timeout`, `Rounds`); setup,
config, and preflight share validation and projection code. A saved change
reaches future worktrees through
their committed base,
and changed native Claude definitions require a session restart. Sinan
never writes to a host instruction file. See the D3 amendment in
`decisions.md` for the ownership rule and its error states.

A host that skips `sinan-setup` still works: every skill falls back to
discovery.

## Roles are a binding

`sinan-run` needs a builder and a reviewer. The skill states the **role
contract** — what each receives, what provenance each records, and that the
reviewer is never weaker than the builder. It names the role definitions as a
binding, exactly the way it names a test command.

Naming roles rather than agent types is what makes the runtime independent: a
skill that names roles can be pointed at a Codex worker without touching the
skill.

The reviewer-not-weaker check is enforced mechanically for effort always, and
for model **within a runtime and known family**, where sinan maintains an
ordering. Across vendors there is no honest ordering to check, so the rule
changes shape rather than relaxing — see *Do not fake a cross-vendor strength
ordering* below.

## The loop and one-shot fixing are siblings, not caller and callee

Never let `sinan-run` delegate to a one-shot fix skill. Both own the triage
gate, the workspace, landing, and cleanup, so delegation means creating a
workspace inside a workspace and landing while the loop is still iterating —
fixable only by flags that switch off most of the callee, which is the tell
that the delegation is inverted.

Every fix goes through the loop. There is no cheap non-loop path.

## Orchestration: multi-runtime matrix

Allow Antigravity (`agy`), Codex, or Claude Code to orchestrate `sinan-run`,
while independently selecting Antigravity, Codex, or Claude Code for the
builder and reviewer (design decision 23). Every combination of the three
runtimes is a supported mechanism across the same role contracts and provenance
trailers.

The original two-runtime eight-cell matrix (Codex × Claude Code) remains the
live baseline: live acceptance verified four representative cells (Codex /
Codex / Codex, Codex / Claude Code / Claude Code, Claude Code / Codex / Claude
Code, and Claude Code / Claude Code / Codex; the all-Claude cell has since been
measured live as well).

A mixed binding looks like this:

```text
orchestrator  whichever runtime invoked sinan-run
builder       Codex / gpt-5.6-sol / high
reviewer      Antigravity / gemini-4-neon-xhigh / xhigh
```

That is one binding, not a hard-coded architecture.

## Non-negotiable design rule

Build the smallest correct mechanism. Do not cut corners to make it smaller.

This means:

- conventional native agent definitions for each runtime;
- native subagent spawning when Codex or Claude orchestrator and role runtimes
  match;
- three CLI adapter branches (`agy`, `codex`, `claude`) for cross-runtime
  launches and all Antigravity roles (design decision 23);
- explicit runtime, exact model, and effort selection for every role;
- no silent runtime, model, effort, or agent fallback;
- no inherited reviewer conversation;
- no unverified provenance;
- no simulated test standing in for the real boundary;
- no daemon, provider gateway, SDK, plugin, or framework unless the CLI boundary
  proves insufficient.

The Codex and Claude role definitions intentionally duplicate the role contract
in each runtime's native format. That is a small maintenance cost in exchange
for conventional installation and execution. Parsimony does not remove
validation, failure handling, isolation, or matrix coverage.

## Minimal design

### 1. Install runtime-native definitions

Use an explicit source layout:

```text
agents/
├── agy/
│   ├── sinan-agent-builder/
│   │   └── agent.md
│   └── sinan-agent-reviewer/
│       └── agent.md
├── claude/
│   ├── sinan-agent-builder.md
│   └── sinan-agent-reviewer.md
└── codex/
    ├── sinan_agent_builder.toml
    └── sinan_agent_reviewer.toml
```

Codex native agent identifiers use lowercase letters, digits, and underscores;
Antigravity and Claude conventional named agents retain their hyphenated names.

The installer copies these to the host repository's conventional locations:

```text
agents/agy/*/agent.md -> .agents/agents/*/agent.md
agents/claude/*.md    -> .claude/agents/*.md
agents/codex/*.toml   -> .codex/agents/*.toml
```

Antigravity Markdown definitions define `name`, `description`, explicit
`tools` (`read_file`, `edit_file`, `write_file`, `run_command` — omitting
`tools` leaves `agy` custom agents read-only), and the shared
role contract body, and omit `model`, `effort`, and `commandExecutionPolicy` so
launch-time CLI flags govern (design decision 23).

The Codex TOMLs define `name`, `description`, and `developer_instructions`.
They deliberately omit `model`, `model_reasoning_effort`, and `sandbox_mode`.
Official OpenAI documentation makes custom-file model and effort values higher
precedence than explicit spawn values; omitting them lets `sinan-run` choose both
at launch. Sandbox policy is resolved at launch rather than pinned in the TOML.

The Claude Markdown definitions retain exact `model` and `effort` frontmatter.
Claude's ordinary native `Agent` tool offers a family selector (`fable`,
`opus`, `sonnet`, or `haiku`) rather than an exact model-id input. Its
per-call `effort` (design decision 5's 2026-11-09 amendment) is left unset on
role launches. Consequently:

- `sinan-run` omits the family selector on native Claude spawns;
- the installed Claude agent's exact model and effort are authoritative;
- preflight requires both frontmatter values to match the host binding;
- `sinan-setup` updates those frontmatter values, with approval, when a Claude
  binding changes;
- on the native Claude path, a conflicting `CLAUDE_CODE_SUBAGENT_MODEL` or
  `CLAUDE_CODE_EFFORT_LEVEL` is a hard preflight failure; the adapter replaces
  both values in its child environment.

Before branch mutation, `sinan-preflight` runs one minimal read-only CLI
availability probe (`agy --mode plan`, `codex exec --sandbox read-only`, or
`claude --print --tools ""`) for every distinct `(runtime, model, effort)`
selection not already proven by the active orchestrator session. Do not retry
failed probes (including deterministic quota, entitlement, authentication,
unsupported-effort, or model-unavailable responses); fail preflight
immediately. A role matching the active orchestrator's `(runtime, model,
effort)` selection needs no duplicate probe.

References:

- [OpenAI Docs: Codex subagents and custom agents](https://learn.chatgpt.com/docs/agent-configuration/subagents)
- [Claude Code Docs: custom subagents](https://code.claude.com/docs/en/sub-agents)
- [Claude Code Docs: model and effort configuration](https://code.claude.com/docs/en/model-config)

### 2. Dispatch native when the runtime matches

Choose the launch mechanism independently for every builder and reviewer:

| Orchestrator | Selected role runtime | Launch mechanism |
| :--- | :--- | :--- |
| Any (`agy`, `codex`, `claude`) | Antigravity | `sinan-agent-run` -> `agy --agent` |
| Codex | Codex | native `.codex/agents/*.toml` custom agent |
| Antigravity or Claude Code | Codex | `sinan-agent-run` -> `codex exec` |
| Claude Code | Claude Code | native `.claude/agents/*.md` named agent |
| Antigravity or Codex | Claude Code | `sinan-agent-run` -> `claude --agent` |

Before dispatch, resolve the orchestrator's runtime, exact model id, and effort
from host-provided session metadata or explicit top-level invocation settings
(under Antigravity, an effort-suffixed corroborated model id such as
`gemini-4-neon-high` resolves effort directly — design decision 26). If the
host exposes none, ask the user; do not infer these provenance fields from
defaults or the orchestrator's free-text self-description.

Native spawning is the normal same-runtime path. Each call starts a fresh,
non-fork subagent thread; never resume a prior reviewer. If an installed agent
is not registered in the current session, stop and tell the user to restart the
runtime. Do not silently inline it into a generic agent or switch to the CLI
adapter.

For native Codex agents, pass the resolved `model`, `reasoning_effort`,
`fork_turns="none"`, and a unique lowercase `task_name` identifying the
iteration and role or review angle. (`model_reasoning_effort` is the Codex
configuration key, not the spawn-tool argument.) If model or effort is
omitted, Codex can inherit a parent value or use the selected model's default
effort. For native Claude
agents, omit the family-only model selector and verify both definition-pinned
values as described above.

### 3. Add one small cross-runtime runner

Add one executable, `bin/sinan-agent-run`:

```text
sinan-agent-run \
  --runtime agy|codex|claude \
  --role builder|reviewer \
  --model <runtime model id> \
  --effort <level> \
  --cwd <worktree-or-clone> \
  [--sandbox read-only|workspace-write|danger-full-access] \
  [--timeout-seconds <seconds>] < <self-contained-role-prompt>
```

`--sandbox` is optional for Codex (defaults by role via
`sinan_defs.resolve_codex_sandbox`, currently `workspace-write` for both
builder and reviewer; an explicit value overrides the role default in
`sinan-agent-run` and overrides every Codex adapter role in `sinan-preflight`)
and rejected for Antigravity and Claude (and by `sinan-preflight` when no role
is a Codex adapter launch). The timeout defaults to 1800 seconds — `ADAPTER_TIMEOUT_SECONDS` in
`sinan_defs.py` (overridable via `Timeout` in `.sinan/bindings.md`, bounded by
`ADAPTER_MAX_TIMEOUT_SECONDS` = `2147483` seconds for portable `poll(2)` /
`_PyTime_t` / millisecond env-var safety) — and `sinan-preflight` prints the resolved value on the launch line, so the
orchestrator passes the budget explicitly rather than inheriting it.

Its contract is deliberately narrow:

- validate the arguments and selected executable;
- load the target runtime's installed role definition when the CLI cannot
  select it directly;
- start one fresh, non-persistent child process;
- set the selected model, effort, working directory, and permissions;
- read the complete role prompt from stdin;
- write the agent's final response to stdout;
- write progress and diagnostics to stderr;
- return the child's failure as a nonzero exit;
- capture enough raw runtime output to recover usage and verify provenance.

The orchestrator passes the prompt on stdin in a host tool call that the
host's foreground command cap cannot cut short, and lets the host tool capture
stdout/stderr directly; the adapter's own timeout is the only one that fires,
and it terminates the child's whole process group (design decision 18).
Independent reviewer tool calls may be issued concurrently. The orchestrator never creates prompt, capture,
temporary-directory, or handoff files; this removes the collision class rather
than relying on every parent to name and clean files correctly.

It does not know loop iterations, findings history, landing rules, tracker
entries, or adjudication. Those remain `sinan-run` concerns.

Use the runner whenever the selected role runtime differs from the orchestrator,
or whenever the selected role runtime is Antigravity (`agy`, which always runs
through `sinan-agent-run` even under an Antigravity orchestrator — design
decision 23). Implement it in Python 3.11+ so its standard-library `tomllib` and
`json` modules parse Codex TOML and runtime output without regular expressions
or third-party dependencies. Python 3.11+ becomes an explicit preflight
requirement for cross-runtime launches, not for native-only loops. *(Since
2026-08-21 the preflight is itself a Python 3.11+ script, `sinan-preflight`,
so every loop requires it — design decision 9.)*

### 4. Implement three adapter branches

#### Antigravity (`agy`)

The Antigravity branch validates the installed `.agents/agents/<role>/agent.md`
definition and invokes `agy` in NDJSON stream mode so the prompt travels on
stdin and the `init` event corroborates both the active model and active agent:

```bash
agy \
  --agent sinan-agent-reviewer \
  --model gemini-4-neon-xhigh \
  --effort xhigh \
  --mode accept-edits \
  --settings '{"permissions":{"allow":["command(*)"]}}' \
  --input-format stream-json \
  --output-format stream-json
```

The runner encodes stdin as one `{"event":"user","message":{"content": ...}}`
NDJSON line and fails closed unless `result.status == "SUCCESS"`, `init.model`
matches `--model`, and `init.agent` matches the role name. `--mode accept-edits`
plus `--settings '{"permissions":{"allow":["command(*)"]}}'` grants workspace
edits and shell commands without `--dangerously-skip-permissions`.

#### Codex

`codex exec` has no top-level custom-agent selector. The Codex branch parses the
installed `.codex/agents/<role>.toml`, extracts `developer_instructions`, and
supplies them as a Codex configuration override:

```bash
codex exec \
  --ephemeral \
  --model gpt-5.6-sol \
  --sandbox workspace-write \
  -C <worktree-or-clone> \
  --json \
  --output-last-message <file> \
  '<prompt>'
```

It sets both `model_reasoning_effort` and the extracted
`developer_instructions` through Codex configuration overrides. Construct the
child argument vector directly; do not interpolate instructions through a
shell command string. Do not place credentials in arguments or repository
files.

When `--sandbox` is omitted, the Codex adapter defaults to `workspace-write`
for both builder and reviewer (`sinan_defs.resolve_codex_sandbox`); an explicit
`--sandbox` overrides that default (for example `danger-full-access` inside a
sanctioned container). For a `workspace-write` builder inside a Git checkout,
`sinan-agent-run` also passes `--add-dir` for `--git-common-dir` and `--git-dir`
(deduplicated in a primary checkout) so linked-worktree commits succeed without
loosening the rest of the host; reviewers omit `--add-dir` and run
`.sinan/bin/sinan-clone` plus tests in `/tmp` — see **Execution environments**
and **Preflight verification**.

Official OpenAI documentation defines `codex exec` as the non-interactive
interface for scripts. It supports ephemeral sessions, model and sandbox
selection, an explicit working directory, JSONL events, and final-message
output.

References:

- [OpenAI Docs: Non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode)
- [OpenAI Docs: Advanced configuration](https://learn.chatgpt.com/docs/config-file/config-advanced)

#### Claude Code

The Claude branch invokes the installed named agent with an explicit model. It
also sets child-scoped model and effort environment variables, because ambient
values outrank CLI flags and agent frontmatter, and forwards its own budget as
the child's Bash tool timeouts, so a long gate inside the child is bounded by
the run rather than by that tool's two-minute default:

```bash
env CLAUDE_CODE_SUBAGENT_MODEL=claude-opus-5 \
  CLAUDE_CODE_EFFORT_LEVEL=high \
  BASH_DEFAULT_TIMEOUT_MS=1800000 BASH_MAX_TIMEOUT_MS=1800000 claude \
  --print \
  --agent sinan-agent-reviewer \
  --model claude-opus-5 \
  --effort high \
  --permission-mode acceptEdits \
  --allowedTools 'Bash(*)' Edit Write \
  --no-session-persistence \
  --output-format json \
  '<prompt>'
```

Keep `--model` and `--effort` as explicit, human-readable declarations. Treat
the child-scoped environment values as the pre-launch enforcement mechanism,
then require the exact requested model in the result JSON's `modelUsage`
object before accepting the child result.
`acceptEdits` plus the explicit tool allowlist prevents headless sessions from
silently degrading into read-only design output while avoiding unrestricted
permission bypass. The builder uses `sinan-agent-builder` instead. The runner
executes in the loop worktree for builders and in a disposable clone for
reviewers that need to mutate, check out another revision, or build an
independent harness.

### 5. Keep the handoff human-readable

Do not invent a general job protocol. The orchestrator passes one human-readable
prompt on stdin containing only what the role already expects.

Builder prompt:

```text
task statement and acceptance criteria
iteration number and cap
findings to fix, when any
required Sinan-* trailers
```

Reviewer prompt:

```text
task statement and acceptance criteria
base and branch refs, or the diff
settled findings from earlier rounds
whether this is the final round
```

The reviewer prompt contains no builder reasoning, plan, self-assessment, or
orchestrator conversation. A fresh native agent thread or cross-runtime process
provides the context-isolation boundary.

The final response remains Markdown because `sinan-run` already adjudicates
human-readable findings. Runtime JSON output may be retained as a raw transcript
for token counts and diagnostics; do not add a new result schema until a real
consumer needs one.

The runner uses Python's standard JSON parser for usage and event extraction.
Do not parse JSON with regular expressions and do not quietly omit
measurements.

### 6. Add only two host bindings

Add two lines to the bindings `sinan-setup` writes, in `.sinan/bindings.md`
(the D3 amendment in `decisions.md` records why they live there):

```markdown
- **Builder:** `codex` · `gpt-5.6-sol` · `high`
- **Reviewer:** `claude` · `claude-opus-5` · `high`
```

Bindings name **exact model ids only**. A visually ambiguous alias (`gpt-5.6`
where `gpt-5.6-sol` / `-terra` / `-luna` exist; a bare Claude alias) is
refused at preflight, the same way an agent's free-text self-description is
refused as provenance. Cross-vendor pairs disable the strength ordering (*Do not fake a
cross-vendor strength ordering* below),
so exact ids are the only thing keeping the recorded pair meaningful.

The orchestrator is the runtime executing `sinan-run`; no binding is needed for
it.

`sinan-run` reads `.sinan/bindings.md`. One file, one source: there is no
second copy to compare and nothing to reconcile, whichever runtime
orchestrates. Discovery of repository facts still reads `CLAUDE.md` and
`AGENTS.md`; sinan never writes to either.

Codex agent TOMLs must continue to omit model and effort settings. When a
binding selects Claude, `sinan-setup` also verifies that the installed Claude
definition's exact fallback model and effort match it. Changing the binding
includes an approved update to that frontmatter.

`sinan-setup` checks which CLIs exist and asks the user to confirm each binding.
If bindings are absent, `sinan-run` asks before starting. It never chooses or
falls back silently.

### 7. Record all three actors

A cross-runtime run is fully identified only by trailers naming all three
actors. Record:

```text
Sinan-Iteration: <i>/<N>
Sinan-Orchestrator-Runtime: Antigravity | Codex | Claude Code
Sinan-Orchestrator-Model: <configured model id>
Sinan-Orchestrator-Effort: <resolved effort>
Sinan-Builder-Runtime: Antigravity | Codex | Claude Code
Sinan-Builder-Launch: native | adapter
Sinan-Builder-Model: <configured model id>
Sinan-Builder-Effort: <resolved effort>
Sinan-Reviewer-Runtime: Antigravity | Codex | Claude Code
Sinan-Reviewer-Launch: native | adapter
Sinan-Reviewer-Model: <configured model id>
Sinan-Reviewer-Effort: <resolved effort>
```

Use values resolved before launch and corroborated by runtime output or native
agent metadata where the runtime exposes them. Never accept an agent's
free-text self-description as provenance. Claude does not echo effective effort
in its result JSON, so its effort provenance is the preflight-validated native
definition or the adapter's child-scoped environment value, recorded as
resolved rather than runtime-corroborated.

When squash landing discards iteration commits, preserve the same roll-up in
the landed commit and run report.

### 8. Do not fake a cross-vendor strength ordering

Within a runtime and known model family, retain the reviewer-not-weaker check
when sinan has a maintained ordering.

Across vendors, require the user to approve the exact pair once (recorded in
`.sinan/bindings.md` or explicitly named in the invocation — never re-asked on
every run, design decision 26). There is no honest universal numeric proof that
Claude Opus 5 is above or below GPT-5.6. Record the pair as policy instead:

```text
builder   codex / gpt-5.6-sol / high
reviewer  claude / claude-opus-5 / high
```

## Execution environments

Two sanctioned environments. The role contracts and loop semantics are
identical in both; the selected runtimes decide the launch mechanism, and the
environment decides how permissions are granted and what the blast radius is.

### Container — sanctioned for live runs and the matrix

The `banteg/agents` devcontainer (Anthropic's Claude Code devcontainer, plus
the Codex CLI, minus the firewall): both CLIs preinstalled at **pinned
versions** via build args, auth persisted in named volumes, tmux, passwordless
sudo, and yolo defaults written *inside the container only* — Codex
`config.toml` `sandbox_mode = "danger-full-access"` with
`approval_policy = "never"`, and Claude `bypassPermissions` for top-level and
native CLI runs. The container is the host-isolation boundary: top-level and
native CLIs run without per-process sandboxes (native Codex builders commit
freely from any git topology, and headless Claude children never prompt).
Cross-runtime Codex adapter launches (`sinan-agent-run`) still pass `--sandbox
workspace-write` by default (plus `--add-dir` for a builder's Git directories),
and the CLI `--sandbox` flag overrides `config.toml`'s `sandbox_mode`; pass
`--sandbox danger-full-access` explicitly when an adapter launch should disable
the per-process Codex sandbox inside the container.

- **Accepted trade (decided 2026-08-19):** the container isolates the *host*,
  not the credentials — full network egress with `gh`, Codex, and Claude auth
  mounted in. Acceptable for loops on our own repositories with our own
  prompts. Looping over untrusted content (third-party PRs, external diffs)
  requires restoring the base template's firewall first; that is a different
  template variant, not a config toggle.
- **Worktrees bind inside the workspace** (e.g. `.worktrees/`, git-ignored):
  only the repository is bind-mounted, so the default sibling location falls
  outside the mount. This is the host's existing `Worktrees` binding doing
  its job, not a skill change — and the image already sets
  `worktree.useRelativePaths` system-wide, so in-workspace worktrees survive
  path remapping. Mounting the repository's *parent* instead is the
  alternative when host-visible worktrees matter.
- **Template modifications ride a vendored copy** pointed at by
  `DEVC_TEMPLATE_DIR`; never fork the `devc` tool itself. The expected first
  modification — Python 3.11+ on PATH for cross-runtime adapters — measured
  unnecessary in the container shakedown: `/usr/bin/python3` is already 3.13.7
  in a non-interactive shell, beside uv's managed interpreter. What rides the
  vendored copy is whatever toolchain a host repository's verification gate
  needs.
- **Dependency environments never cross the mount boundary.** A host venv is
  welded to its interpreter path, `pyvenv.cfg`, shebangs, and host ABI — it
  is a machine artifact, like a worktree's untracked state. The template
  mounts one named volume per workspace at `.devc/` inside the bind mount
  (external devcontainer template, 2026-08-26): container-private state,
  invisible to the host, surviving `devc rebuild`, named by
  `${devcontainerId}` so two workspaces never share one. What goes there is
  the repository's decision, not the template's — a Python host builds its
  environments under `.devc/` and makes `.venv` a *relative* symlink into it,
  byte-identical on both sides while resolving to a different directory on
  each. The repository's documented `.venv/bin/...` command shapes keep
  working verbatim because the path is identical on both sides, and the
  host's own build sits under the same `.devc/` on the host's side of the
  mount, never touched from inside. Worktrees inside the container reuse the
  primary's environment by absolute path, as sinan-run §2 already sanctions.

The container's own `settings.json` defaults to `auto` with a Fable model, so
an acceptance orchestrator must be launched with explicit `--model` and
`--permission-mode` rather than relying on the container default; the binding
is otherwise silently wrong.

### Isolation model — what each boundary is for

One container serves one repository, however many loops run in it. The layers
divide as follows, and the division is a decision:

- the **container** isolates the host from the agents — never one loop from
  another;
- **worktrees plus git structure** contain *accidents* between loops:
  separate indexes and HEADs, atomic refs, immutable objects, reflog. This is
  cooperative, not enforced container-wide — unrestricted processes in the
  container (top-level and native CLIs, plus adapter launches running without
  a per-process filesystem sandbox) can write across worktrees — and it is the
  layer the measured `cp -a` incident tested from both sides: the line was
  crossed despite instructions, and recovery was total because refs never
  moved;
- a **fresh non-fork native subagent thread or cross-runtime process per role**
  is for context isolation, not a loop-to-loop filesystem boundary (a Codex
  adapter adds a per-process sandbox by default — `workspace-write`, disabled
  by explicit `--sandbox danger-full-access` — whereas top-level and native
  CLIs and the other adapters run without one).

Concurrent loops in one container therefore share a trust domain. That is
deliberate: they run our repo, our prompts, agents we chose — and against a
genuinely hostile agent, per-loop boundaries inside the container would
protect nothing anyway, since credentials and egress are shared
container-wide. If mutual distrust between loops is ever required, the shape
changes rather than tightens: one container per loop, each on a **full
clone** in its own mount, with a canonical repository outside that no agent
container can write, and branches fetched back at land time (fetch preserves
OIDs). Heavier in every dimension; adopt it only when loops must not trust
each other.

### Bare host — explicit grants, documented

No yolo defaults ever land on a real machine. Each runtime needs an explicit,
stated grant:

- **Antigravity adapter:** pass `--mode accept-edits` with session-scoped
  `--settings '{"permissions":{"allow":["command(*)"]}}'` (never
  `--dangerously-skip-permissions` on a bare host). This grants workspace edits
  and shell commands for tests, git, and `sinan-clone` without unrestricted
  bypass.
- **Codex adapter:** defaults to `--sandbox workspace-write` for both builder
  and reviewer (an explicit `--sandbox` overrides every Codex adapter role in
  `sinan-preflight`, or one role in `sinan-agent-run`). Under Codex's
  `workspace-write` sandbox, `.git` and a linked worktree's `gitdir` are
  mounted read-only; `sinan-agent-run` automatically passes `--add-dir` for
  both `--git-common-dir` and `--git-dir` (deduplicated in a primary checkout)
  for a `workspace-write` builder so `git add` and `git commit` succeed from
  linked worktrees without opening the rest of the host. Reviewers omit
  `--add-dir` and run `.sinan/bin/sinan-clone` and tests under `/tmp`
  (`read-only` blocks `/tmp` writes even with `--add-dir /tmp`, making
  `workspace-write` the narrowest working reviewer mode).
- **Claude adapter:** pass `--permission-mode acceptEdits` with the explicit
  `Bash(*)`, `Edit`, and `Write` allowlist. This is sufficient for a headless
  builder to edit, run the gate, and commit without using unrestricted
  `bypassPermissions`; reviewers need Bash for mechanical checks and isolated
  clones. Use this only for repositories and prompts the user trusts.
- **Native Claude:** the top-level Claude process must provide an equivalent
  permission mode/allowlist because native agents inherit that session's
  permission boundary; `sinan-preflight` does not inspect the parent session's
  live permission mode, allowlist, or `.claude/settings.json`. For native
  Claude roles, `sinan-preflight` validates each bound role's
  `.claude/agents/sinan-agent-<role>.md` definition (`name` must match the
  role, and `model`/`effort` drift is stamped in place before stopping for a
  commit and session restart), rejects conflicting ambient
  `CLAUDE_CODE_SUBAGENT_MODEL` or `CLAUDE_CODE_EFFORT_LEVEL` overrides, and
  probes each distinct Claude `(runtime, model, effort)` selection that differs
  from the orchestrator's own through a read-only `claude --print` call.

Native Codex subagents inherit the parent turn's live sandbox and approval
overrides; a custom-agent TOML is not an isolation boundary against a parent
started with `--yolo`. That inheritance is intentional inside the sanctioned
container. On a bare host, the parent Codex session's own sandbox and approval
settings govern native subagents directly: `sinan-preflight` does not inspect
the parent session's live sandbox or approval mode. For native Codex roles,
`sinan-preflight` validates each bound role's
`.codex/agents/sinan_agent_<role>.toml` definition (including forbidding
`model`, `model_reasoning_effort`, and `sandbox_mode`), refuses `--sandbox`
when no role is a Codex adapter launch, and probes each distinct Codex
selection that differs from the orchestrator's own through a read-only
`codex exec` call.

## Failure rules

- Missing executable, authentication, requested model, unsupported effort, or
  role definition is a hard preflight failure.
- Python 3.11+ is required for every loop since `sinan-preflight` (2026-08-21);
  before that, only a cross-runtime cell needed it.
- An installed but unregistered native agent requires a runtime restart. Do not
  replace it with a generic agent or silently route it through the adapter.
- Model/effort fields in a Codex role TOML, Claude binding/frontmatter
  mismatch, or conflicting native-Claude environment overrides are hard
  preflight failures.
- Never substitute a runtime, model, or effort without user approval.
- A successful cross-runtime Claude response whose `modelUsage` omits the
  exact requested model is malformed output and fails closed.
- Never expose CLI credentials to repository-controlled build steps.
- Builders work only in the loop worktree.
- Reviewers use a disposable clone for mutating verification.
- Preserve partial diagnostics from native agents and child processes, but
  never treat partial output as a verdict.
- Keep the branch intact after any native-agent or child-process failure.
- Never clean up until landing is independently confirmed.

## Completion criteria

Hybrid orchestration is complete only when:

- Antigravity, Codex, and Claude skills are installed in their conventional
  destinations;
- Antigravity Markdown, Codex TOML, and Claude Markdown agents are installed in
  their conventional destinations;
- same-runtime Codex and Claude roles use native agents, while cross-runtime
  roles and all Antigravity (`agy`) roles use the runner (design decision 23);
- the runner has Antigravity, Codex, and Claude branches;
- Codex agent TOMLs omit model, effort, and sandbox policy;
- native Codex launches pass model and effort explicitly;
- native Codex launches pass `fork_turns="none"` and a unique `task_name`;
- cross-runtime prompts use stdin and the orchestrator creates no prompt,
  capture, temporary-directory, or handoff artifacts;
- reviewer results contain every finding and its evidence inline; references
  to an omitted findings payload fail closed;
- headless Claude adapter launches explicitly grant `acceptEdits`, `Bash(*)`,
  `Edit`, and `Write`;
- native Claude launches omit the family selector and use binding-matched,
  definition-pinned exact model and effort values;
- Claude adapter results corroborate the exact requested model through
  `modelUsage` or fail closed;
- both role bindings are explicit before work starts;
- all four representative live combinations pass (relaxation from eight cells
  approved 2026-08-20);
- static, native, adapter, and mutation tests cover every failure guard;
- reviewer isolation is demonstrated rather than asserted;
- provenance identifies orchestrator, builder, reviewer, and each launch mode;
- orchestrator provenance comes from host metadata or explicit launch settings,
  never a guessed self-description;
- unavailable selections fail rather than fall back;
- every distinct `(runtime, model, effort)` selection not proven by the active
  orchestrator session gets one pre-mutation read-only CLI availability probe,
  with no retries on failure (including deterministic quota or entitlement
  failures);
- every mutated run verifies that its report exists in the branch tip and the
  tree it was read from is clean before the final response;
- every mutated run commits an in-progress report skeleton before Builder
  dispatch and revises that same file at the final end state;
- no runtime-specific branch leaks into review, adjudication, landing, or report
  semantics.

## Preflight verification

Measured against the installed CLIs: `agy` 1.5.23, `codex-cli` 0.148.0,
`claude` 2.1.237.

**Antigravity (`agy`) adapter — verified 2026-12-03 against `agy` 1.5.23:**
`--agent`, `--model`, `--effort` (`low|medium|high|xhigh|max`), `--mode`
(`accept-edits|auto|plan`), `--settings`, `--input-format stream-json`, and
`--output-format stream-json` exist as written. Workspace definitions under
`.agents/agents/<name>/agent.md` are discovered by `--agent <name>` and echoed
in `init.agent`. `--output-format json` omits both model and agent;
`--output-format stream-json` reports `init.model`, `init.agent`,
`result.status`, `result.response`, and `result.usage`. `--mode accept-edits`
with `--settings '{"permissions":{"allow":["command(*)"]}}'` executed a live
headless `run_command` (`echo AGY_PERM_OK`) without
`--dangerously-skip-permissions`, whereas `--mode auto` failed on this host due
to AppArmor userns restrictions. Conflicting effort suffixes
(`--model gemini-4-neon-low --effort high`) fail fast; both matching slugs
(`gemini-4-neon-low` + `low`) and unsuffixed versioned ids (`gemini-4-neon` +
`low`) succeed and echo verbatim in `init.model`. Native `invoke_subagent`
accepts only coarse tiers (`inherit`, `flash_lite`, `flash`, `pro`) and no
effort override, so `agy` roles always launch through `sinan-agent-run`.
These are the pinned minimum versions until the container build args say
otherwise.

**Codex native agents — verified from current OpenAI documentation.**
Project-scoped definitions live under `.codex/agents/*.toml`. A file's model
or `model_reasoning_effort` outranks explicit spawn values; without those file
keys, explicit spawn values outrank `[agents]` defaults and parent values.
Native subagents inherit the parent turn's live sandbox and approval
overrides.

**Codex adapter — verified:** `codex exec`, `--ephemeral`, `-m/--model`,
`-s/--sandbox` (read-only|workspace-write|danger-full-access), `--add-dir`,
`-C/--cd`, `-c key=value`, `--json`, and `-o/--output-last-message` exist as
written. There is no `codex exec --agent` selector, so the adapter must parse
the role TOML and forward its developer instructions. `model_reasoning_effort`
applies and is echoed in the transcript header; `developer_instructions` was
proven behaviorally. `--strict-config` validates only `config.toml`, not `-c`
overrides, so preflight verifies override keys by echo or behavior rather than
relying on strict-config. Live sandbox checks on `codex-cli 0.178.0` with
`--ignore-user-config` (2026-12-16) confirmed: `workspace-write` alone blocks
`git add`/`git commit` in both primary checkouts and linked worktrees
(`index.lock` read-only); passing `--add-dir <git-common-dir>` alone still
leaves a linked worktree's `<git-dir>` read-only; passing both
`--add-dir <git-common-dir>` and `--add-dir <git-dir>` (deduplicated in primary
checkouts) lets a defaulted Codex builder commit from a linked worktree via
`bin/sinan-agent-run`; `read-only` (with or without `--add-dir /tmp`) blocks
writes under `/tmp` and `.sinan/bin/sinan-clone`; and `workspace-write` without
`--add-dir` lets a defaulted Codex reviewer run `.sinan/bin/sinan-clone` to
`/tmp` and execute tests inside the copy while leaving the shared worktree
clean.

**Claude native model — definition-based, corrected after live verification.**
The installed Agent-tool schema accepts only `sonnet`, `opus`, `haiku`, or
`fable` as its per-invocation model value; it rejects exact ids. An initial live
Fable probe proved that omitting the selector resolves to the definition's
exact frontmatter value. Native launches therefore omit that input and rely on
the preflight-validated definition. The final acceptance binding was changed
to `claude-opus-5` / `high` on 2026-08-20 after explicit user approval; exact
resolved model, usage, and cost remain available in the result JSON.

**Claude native effort — definition-based, corrected after verification.**
The native Agent tool takes a per-call `effort` (in its schema under Claude
Code 2.1.319, 2026-11-09; it had none when this was first verified), but a
role launch leaves it unset, so the pinned definition governs. Only the model
family is selectable for one call. Official documentation
likewise says agent frontmatter effort overrides session effort. Therefore a
top-level `--effort` flag does not prove it displaced a named agent's pinned
effort. The cross-runtime adapter sets `CLAUDE_CODE_SUBAGENT_MODEL` and
`CLAUDE_CODE_EFFORT_LEVEL` for the child because those environment variables
have higher precedence than CLI flags and frontmatter. Claude result JSON does
not echo effective effort, so record the preflight-validated definition or
child environment value as resolved, not corroborated.

**Claude adapter flags — verified:** `-p/--print`, `--agent`, `--model`,
`--effort` (low|medium|high|xhigh|max), `--permission-mode acceptEdits`,
`--allowedTools`, `--no-session-persistence`, and `--output-format
json|text|stream-json` exist as written. The child-scoped environment values
are the pre-launch enforcement mechanism for adapter model and effort; the
adapter then requires the exact requested model in `modelUsage` before
accepting the result. A live Opus/high builder used the explicit permission
grant to edit, test, and commit from a headless adapter process. After removing
orchestrator prompt/capture files, a live stdin-only Opus/high probe returned
`STDIN_PROBE_OK` with matching model, effort, and permission metadata.

