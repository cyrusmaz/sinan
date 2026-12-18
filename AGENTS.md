# sinan — working in this repository

Instructions for agents working on sinan itself. The product is what
`install.sh` ships into host repositories: `skills/`, `agents/`, and `bin/`
(installed into hosts as `.sinan/bin/`).

## Verification gate

```bash
tests/gate.sh HEAD
```

Before declaring a change done, require the full gate to pass, with one
exception for ordinary documentation and tracker edits (design decision 28).
For changes limited to `README.md`, Markdown directly in `docs/` or
`docs/lessons/`, and Markdown under `.sinan/todo/`, you may instead require
a successful quick check:

```bash
tests/gate.sh --quick <base> HEAD
```

Which `<base>` applies depends on the change:

- **Standalone direct commit on `master`** (a single non-merge commit outside
  `sinan-run`, including `sinan-todo add`/`close`/`withdraw`/`promote` or an
  ordinary docs edit): use `HEAD~1` (`tests/gate.sh --quick HEAD~1 HEAD`)
  without re-certifying prior sessions' commits on `master`. If the same
  session made multiple direct commits on `master` before verifying, pass the
  `master` SHA from before this session's commits instead of `HEAD~1`.
- **Multi-commit branches, pull requests, and merge commits**: pass a
  `<verified-base>` known to have passed the full gate (covering the entire
  range so a final docs commit cannot hide earlier edits).

The quick check runs static portability checks, including tracker ID
integrity, on the committed snapshot. It reports `quick-stamp: OK` with
both SHAs. If unsure of the base (for branches, pull requests, or merges),
if the check refuses the range, or if full verification is requested,
run the full gate. Skills, agents, design records, repository instructions
(including `AGENTS.md` or `CLAUDE.md` at any path), code and tests always
require full verification. `sinan-run` and CI continue to run `tests/gate.sh HEAD`.

`tests/gate.sh <ref>` snapshots that commit into a throwaway local clone, runs
every offline suite inside the snapshot (driven by the snapshot's own script),
and stamps the verdict with the tested SHA. The working tree is never an input
to the verdict — it is read once without `.git/index.lock` solely to annotate
`tree:clean` or `tree:dirty:N`. So
**it certifies commits, not dirty working trees — commit before gating**: a
`tree:dirty` stamp is a verdict on the parent, not on uncommitted edits.

The snapshot isolates inputs (`tests/gate-driver.sh` tests the gate and its
snapshot isolation; there is no live-tree flag), not machine load.
**Never launch it beside a builder or reviewer**:
`tests/mutation.sh` runs 310 mutants across `JOBS` concurrent child processes,
and a suite killed under contention stamps `ABORTED`, never `FAIL`.

Budget several minutes for the full gate (mostly `tests/mutation.sh`) and
read your own run's `elapsed` summary, since wall time depends on machine load
and `JOBS`. Re-derive the mutant count after changing the set:

```bash
grep -cE '(^|[[:space:]])expect_fail "' tests/mutation.sh
```

The harness's `killed` count is one higher (non-mutant baseline). Keep the
`[[:space:]]` branch unanchored (not `^[[:space:]]*`) so space-separated
continuation `&& expect_fail` calls are counted.

The mutation suite checks its unmodified copy once with portability and the
four original sibling suites. This copy omits the self-host installation
and history. A fixture failure there could otherwise pass for a kill.

To audit mutation scopes, run `DIFFERENTIAL=1 tests/mutation.sh` separately.
It compares named failures with portability, runner, preflight, clone and
todo together on every mutated copy. This much slower audit checks containment.
Inspect the reported checks to verify which behavior killed a mutant.

One script under `tests/` is outside the offline gate: `tests/scenario.sh`
(live-loop fixture). `tests/portability.sh` enforces that `tests/gate.sh`'s
`SUITES` list matches every other script in `tests/` (excluding `tests/gate.sh`
itself).

Gate environment knobs (full rationale in `tests/gate.sh`'s comment block):
- `PORTABILITY_STATIC_ONLY=1` stops `tests/portability.sh` after Layer 1 (for
  mutation scopes and quick checks only).
- `tests/gate.sh` unsets `PORTABILITY_STATIC_ONLY`, `DIFFERENTIAL`,
  `SINAN_FAKE_ROOT_IS_MOUNT`, and `SINAN_FAIL_FAST` (guarded by
  `tests/gate-driver.sh`'s `envclean` fixture; a four-name guard, not a clean
  environment). Any new suite knob that can decide a verdict must join that
  `unset` line; any unlisted knob must argue why in `tests/gate.sh`.
- `JOBS=<n>` caps `tests/mutation.sh`'s concurrency (defaults to online cores,
  fallback 1; explicit non-positive values are refused). Unlisted because it
  cannot change a completed verdict and lets callers bound host load; killing a
  slot exits 143 and stamps `ABORTED`.

## Scripts under bin/

`bin/` ships into hosts as `.sinan/bin/`. Deterministic steps belong in
scripts, not LLM prose (design decision 9). Language rules, enforced by
`tests/portability.sh`:

- **Python is standard library only** — no packages, no venv, ever.
  `#!/usr/bin/env python3`, system interpreter ≥ 3.11 (`tomllib`). Use it
  wherever JSON, TOML, markdown, or `.sinan/bindings.md` is parsed
  (`sinan-agent-run`, `sinan-preflight`, `sinan-config`, `sinan-report`,
  `sinan-todo`, `sinan-verify`, `sinan-land`, `sinan-land-squash`). Shared
  vocabularies, definition validation, the `.sinan/bindings.md` grammar, and
  shared git/status/markdown primitives live once in `bin/sinan_defs.py`,
  imported from the script's own directory (the sole non-stdlib import; set
  `sys.dont_write_bytecode = True` before importing).
- **Bash for simple git and shell sequences** (`sinan-clone`) — no JSON, TOML,
  or bindings parsing in bash. (Design decision 12's 2026-12-08 amendment
  retired the `bash -> python3 -c` bridge by porting `sinan-land` to Python;
  decision 17's 2026-12-03 amendment retired the second Bash parser by moving
  `sinan-todo` to Python.)
- **Not TypeScript, Node, or Deno**: avoids adding a non-standard runtime.

Cost of the rule: a system `python3` ≥ 3.11 on every host that runs a loop.

## Authoring skills and agents

Skill and agent files load into context on every invocation, so length is a
runtime cost. State each rule once, cut restatement, keep citations and
decision points, and point at the script, test, or template that carries a
deterministic rule rather than repeating it in prose.

## Prose anchors in the harness

Pin cited headings and each load-bearing instruction once, in the file that
owns it. Apply this to existing checks as they change. Prefer short operative
phrases that tolerate rewrapping, exact commands where syntax matters, and
structural checks for references and parity. Test deterministic behavior
through the script. A second assertion or mutant needs a distinct failure
mode beyond changing the words the first one matches.

Anchors prove presence only. Review the meaning and look for contradictory
instructions in context.

Existence checks on files this document names are pointer checks, not prose
anchors (`models.md` precedent): every script named in **Verification gate** is
defended (`SUITES` check, Layer 3 `tests/scenario.sh`, and the existence check
for `tests/gate.sh`). Scripts named elsewhere are outside that claim.

## Instruction files

`AGENTS.md` is canonical. `CLAUDE.md` only imports it — do not duplicate
content there, and never let the two conflict.

## Direct (non-loop) commits

Commits made by an agent directly on `master` outside `sinan-run` carry the
session's own actor trailers at the bottom of the commit message (never fake
`Builder` or `Reviewer` lines when those roles did not run):

```text
Sinan-Role: orchestrator
Sinan-Orchestrator-Runtime: Antigravity | Codex | Claude Code
Sinan-Orchestrator-Model: <exact model id>
Sinan-Orchestrator-Effort: <resolved effort>
```

## Making design decisions

Ask "what would Ousterhout do?" — read `docs/design/principles.md` when
weighing a design trade-off or smelling one of its red flags, and state the
trade-off before deciding.

sinan's binding rules live in `docs/design/decisions.md` in two append-only
series: founding constraints (`D9`) and dated design decisions (`design
decision 9`). Always cite by number alone, never by file path — `bin/sinan-todo`
ships bare-number citations into hosts, and omitting paths keeps moves free.
The live specification is `docs/design/architecture.md`.
