---
name: sinan-run
description: "Drive a task to high quality through a bounded adversarial loop: implement on a branch, gate it with sinan-branch-review, have independent reviewers try to refute the diff, apply the findings that survive, repeat until a clean pass or the round cap (default soft cap 3, hard cap 6; configurable via Rounds in .sinan/bindings.md). Sources: a tracker entry, or a free-text task. Local-only clean passes follow Auto-land in .sinan/bindings.md (default on; --land / --no-land override); PR merges stay user-approved. Triggers: '/sinan-run', 'loop on this until it is solid', 'adversarial review loop', 'review-fix until clean'."
---

# Bounded adversarial iteration on a branch

Drive one piece of work to a defensible "no known issues" state through repeated
adversarial review, without looping forever.

Sections: §1 resolve work and branch (triage, hybrid preflight, publication
preflight) · §2 branch setup · §3 the loop (3.1 implement, 3.2 objective gate,
3.3 adversarial review, 3.4 human findings, 3.5 adjudicate, 3.6 exit check) ·
§4 end states · §5 roles, effort, and provenance · §6 lessons · §7 run report ·
Gotchas.

Conditional resources beside this file (read when their condition holds; none
alter §3–§4's gates): `runtime-boundaries.md` (dispatch), `differential-harness.md`
(binding-class change), `review-angles.md` (§3.3), `run-report.md` (§7),
`publication-pr.md` (`pr` publication), `landing-squash.md` (squash `Landing`).

Arguments: `[N] [lessons=off] <task | entry-id> [--pr | --no-pr] [--land | --no-land]`

Publication is a layer on top of the loop, not a mode of it: the loop is always
local, and publishing is an extra step that never alters what the loop does.

**Round budget: soft cap 3, hard cap 6** by default (design decision 26). When
`.sinan/bindings.md` binds `Rounds: <soft>/<hard>` (`1 <= soft <= hard`,
validated and surfaced by `sinan-preflight`), use the bound `<soft>` and
`<hard>` instead of `3` and `6`. An explicit `N` argument still overrides the
resolved soft cap (and raises the resolved hard cap to `N` when `N > hard`).
Exit early on any clean pass.
Rounds up to the soft cap run freely, including §3.6's **closing verification
round** — automatic protocol whenever the last build round made fixes, never
needing separate user approval, and counted against the resolved hard cap. Past
the soft cap up to the resolved hard cap, the orchestrator autonomously
continues one round at a time when §3.6 authorizes continuation (either §3.6
item 2's single automatic defense-only test-fix pass, or §3.6 item 4's
convergence criteria — recording that continuation basis and evidence in the
committed run report checkpoint and raising `Sinan-Iteration`'s denominator as
it goes). Past the resolved hard cap — or whenever §3.6 escalates — stop and
hand off to the user. A
**binding-class** task (decides which retained artifact something binds to —
provenance, caching, resume/reuse, dependency identity) additionally uses
`differential-harness.md` (§3.1).

**Under `sinan-run-batch`** — child launched by a supervisor with its handoff:
before §1, check the handoff's runtime and model against this session's
metadata (mismatch or missing model stops before branch creation). The
handoff's effort is §1's explicit setting; a succeeding by-name role launch is
registration evidence when this session lists no loop roles; stay within the
handoff's capacity. Always pass `--no-pr --land` (when the handoff grants active
local-only merge authority, including legacy `default local-only
(sinan-run-batch)`) or `--no-pr --no-land` (when opted out) to `sinan-preflight`
(so the run report's `**Landing authority:**` always matches the supervisor's
effective grant even if `.sinan/bindings.md` changed mid-batch), work only in a
§2 worktree (never the primary
checkout), and follow `run-report.md` for range selection. Round grants: the
handoff's resolved soft cap (default `3`, or bound `Rounds` `<soft>`; closing
round included, automatic protocol) is granted at launch; for rounds past the
resolved soft cap up to the resolved hard cap (default `6`, or bound `Rounds`
`<hard>`), return and ask the supervisor one round at a time at §3.6 / §4; past
the resolved hard cap only the user grants. Under the handoff's recorded
merge authority, the supervisor stands in at landing. Finish §6 and §7 on the
branch (carrying §3.5-worthy tracker candidates as deferred entries in the
report), return
the verdict, and stop — never land, close/file entries, or touch the default
branch.

## Two rules keep the loop honest

- **Findings need evidence.** Only concrete failure scenarios ("with input or
  state X, Y goes wrong") or violated repository rules count. Style preferences
  and invented nitpicks do not extend the loop. "No actionable findings" is an
  honest review result.
- **The exit is evidence-based, not enthusiasm-based.** End on a clean pass —
  `sinan-branch-review` MERGEABLE **and** zero actionable adversarial findings —
  never on praise or grades.

Use the explicitly bound native agent or cross-runtime adapter for every role
(§5). Missing, unregistered, or unavailable roles are hard failures; never
collapse builder, reviewer, and orchestrator onto the main thread.

**Chat stays in plain English.** Keep internal protocol terms (such as
`defense-of-deliverable`, `branch-side surgical closeout`, `delta-focused
closing reviewer`, `new binding epoch`, `local-only merge authority`, or
`publication: none`) inside committed run reports, handoffs, and records — not
in user-facing chat unless strictly necessary. In chat, describe remaining
issues plainly (for example, code bug / contract gap vs. missing tests / test
gaps), name the branch and `<default-branch>` directly, and state the resolved
landing rule plainly rather than using internal authority labels (active
local-only auto-land: "merge locally into `<default-branch>` without pushing";
opted-out local-only: "leave on the branch without merging"; `pr (user-approved)`:
"push/update the PR and await approval before merging").

## 1. Resolve the work and the branch

Ask the tracker to classify and gate the argument:

```bash
.sinan/bin/sinan-todo resolve "<arg>"
```

Quote `<arg>` (a free-text task is one argument). Exit 1 is triage gate 1:
report the message and stop. Any other failure is a broken call — repair it
rather than reporting on the work.

- **Tracker entry** (`state=open`): its **What** + **Plan** is the task
  statement; its **Done when** is the acceptance contract. Branch
  `<type>/todo-<id>` (`fix`, `feat`, or `chore`).
- **Free-text task** (`state=free-text`): restate as explicit acceptance
  criteria *before starting* so reviewers check a contract. Branch
  `<type>/<slug>`.

### Triage — HARD GATE, stop if it fails

**If any gate fails, stop immediately, state the specific reason, and do
nothing else — no worktree, no branch, no attempt to fix it yourself.** Before
sending that stop message, read the discoverable preflight inputs below
(orchestrator triple, `.sinan/bindings.md`, and publication) with zero repo
mutation so any missing items go in one consolidated upfront prompt.

1. **Open?** Answered by `sinan-todo resolve` above — exit 1 means the argument
   is not an open entry (closed, withdrawn, parked, duplicate-state, mistyped
   ID, or bare slug). Report its message and stop; re-invoking with an ID is
   always the user's call.
2. **Intended change stated?** Must specify *what* to change and *where*, or
   executable acceptance criteria. On a bare symptom, stop: *"this describes a
   problem but does not specify the change — add it to the entry
   (`sinan-todo-plan`) or tell me directly."*
3. **Valid and actionable?** Coherent, doable here, real files/behaviour, not
   self-contradictory or out of scope. If ambiguous or stale, name the specific
   problem and stop rather than guessing. For a free-text task, if the user
   already approved an explicit design or plan in the preceding turn (e.g.,
   "get it done"), write the acceptance criteria into the run report and
   proceed without pausing for a second confirmation; only pause to confirm
   restated criteria when the request is genuinely ambiguous or underspecified.

### Hybrid preflight — HARD GATE, before branch or worktree creation

Resolve and report the orchestrator's own runtime, exact model id, and effort
before dispatch. Use host-provided session metadata first. If explicit
top-level invocation settings disagree, report the mismatch and record the
session values. Under Antigravity, an effort-suffixed corroborated model id
such as `gemini-4-neon-high` resolves effort directly per
`runtime-boundaries.md`. Fill gaps only from compatible invocation settings.
Ask the user for missing fields. Never guess from defaults or self-description.
Read `.sinan/bindings.md` if present (consulted before discovery) to resolve
Builder and Reviewer triples (runtime / exact model id / effort). If absent
or incomplete, ask the user — never infer a role
from the orchestrator, silently substitute a model, or accept a family alias.
Across vendors, the exact pair requires explicit approval once — a pair already
recorded in `.sinan/bindings.md` or explicitly named by the user in the
invocation is approved; do not pause to re-approve it. If the user explicitly
named a Builder/Reviewer pair in the invocation that differs from (or is absent
from) `.sinan/bindings.md`, first check and refuse contradictory publication and
landing requests (`--pr --land`, or `--land` with bound `Publication: pr` when
`--no-pr` was not passed) before running `.sinan/bin/sinan-config set` or
committing role updates on the default branch; once clear, write the pair via
`.sinan/bin/sinan-config set` and commit `.sinan/bindings.md` (plus any Claude
frontmatter update) on the default branch before branching, since
`sinan-preflight` reads both roles from `.sinan/bindings.md`.

**One consolidated prompt if anything is missing:** whenever triage or preflight
genuinely needs user input (missing bindings, unsuffixed Antigravity effort,
ambiguous criteria), collect and ask every missing item in one upfront message —
never drip-feed one confirmation per turn.

Choose launch mode per role: native when Codex or Claude matches the
orchestrator, `.sinan/bin/sinan-agent-run` when the runtime differs or the
role is Antigravity (`agy`) (§5).

Record the primary checkout's default-branch SHA for §3.5
(`git -C <primary-checkout> rev-parse <default-branch>`), then run mechanical
preflight from the primary checkout:

```bash
.sinan/bin/sinan-preflight \
  --orchestrator-runtime <agy|codex|claude> \
  --orchestrator-model <exact model id> \
  --orchestrator-effort <effort> \
  --branch <branch> \
  [--pr | --no-pr] [--land | --no-land] [--sandbox <mode>]
```

It reads `.sinan/bindings.md`, runs both hybrid and publication checks, and
stops on the first failure naming the fix (hard gate: stop with the branch
untouched). Before branch mutation it proves each distinct unproven
`(runtime, model, effort)` selection with one minimal, read-only availability
probe.
Probe once only: quota, entitlement, auth, or unavailable-model errors are hard
failures — never retry. Save stdout verbatim as the run report skeleton (§7);
never retype a model id.

Two checks stay with you: confirm native roles are registered in the current
session (unregistered requires restart — never inline or fall back to the
adapter), and respect session concurrency limits. Read `runtime-boundaries.md`
once runtimes are resolved and apply it at each dispatch.

### Publication preflight — HARD GATE, before branch or worktree creation

Precedence: `--pr`/`--no-pr` flag > `Publication` in `.sinan/bindings.md` >
`none`. Valid values: `none`, `pr` (`--gh` / `Publication: gh` is reserved and
a hard preflight failure). With `none`, `gh` is not required.

Pass `--pr`/`--no-pr` and any `--land`/`--no-land` flag to `sinan-preflight`
(normalize an explicit plain-English request to leave work unmerged on the
branch to `--no-land`, which on local-only runs persists `**Landing authority:**
opted out (--no-land)` in the run report header across resume, while under
`Publication: pr` preflight still emits `pr (user-approved)`); with `pr` it
verifies remote, `gh` auth, push permission, and default upstream before
mutation. For local-only runs, landing authority follows precedence `--land` /
`--no-land` > `Auto-land` (`on` | `off`) in `.sinan/bindings.md` > `on`; under
`Publication: pr`, PR merges stay user-approved regardless of `Auto-land`, and
`--pr --land` is refused by `sinan-preflight`.
Never run the loop unpublished and report it as done. When `pr`, read
`publication-pr.md` before exit.

## 2. Set up the branch

Name the session window from the item address in your first message if the
harness titles windows from it. Branch off the §1 skeleton's `Base:` line
(never a name you invent). Use a worktree for parallel safety (a lone loop may
use the primary checkout):

```bash
git fetch origin        # skip gracefully if the remote is unreachable
git worktree add -b <branch> ../<repo-name>-worktrees/<slug> <base>
cd ../<repo-name>-worktrees/<slug>
```

A refused `git worktree add -b` after preflight means state changed in the
window — stop and report what git said, never rename and continue. Worktrees
live in `../<repo-name>-worktrees/` unless `Worktrees` in `.sinan/bindings.md`
or host convention binds elsewhere. **Record the primary checkout's absolute
path before `cd`** (§4 lands from there). From then on, anchor every read,
command, and launch to the worktree.

If `refs/remotes/origin/<default-branch>` moves mid-run with intersecting
changes (or local default has unpushed commits while origin moved), merge
`refs/remotes/origin/<default-branch>` into the loop branch and use that merge
as the new review base — never touch the default branch before landing (§4).

Read `run-report.md` and commit the §7 skeleton before dispatching the Builder.

Unless `lessons=off`, run `.sinan/bin/sinan-preflight --check-lessons`
in the resulting worktree before iteration 1. Only on exit 0 with `empty`,
record `Nothing recorded bears on this.` and skip the lookup. Otherwise call
`sinan-lessons-recall` in a read-only subagent. Pass returned entries
verbatim into §3.1's Builder brief only.

**Dependencies (if the repo has an install step):** symlink or reuse the
primary checkout's dependency directory where supported, falling back to a real
install when missing or changed. Give each worktree's dev server a distinct
port.

## 3. The loop (at most N iterations)

Each iteration:

### 3.1 Implement

Launch the bound builder (`sinan-agent-builder` on Antigravity and Claude,
`sinan_agent_builder` on Codex) via the preflight mode. Pass a self-contained prompt containing only:
task statement (`What`/`Plan`/`cost:`, plus any user-approved continuation scope or
mechanism recorded in the run report), acceptance contract, iteration number and cap,
findings to apply, any verbatim entries `sinan-lessons-recall` returned, working
directory, verification gate (or scoped round gate below), and exact provenance trailers — never restate standing
role rules or include orchestrator reasoning.

For a **binding-class** change (defined at the top of this file), brief the builder from
`differential-harness.md`. When an iteration alters a previously documented
design, say so in the brief so the builder's re-read rule fires. The builder's
claim-verification and claim-narrowing rules in its role definition are
unconditional — no brief may weaken them.

**Verification gate:** the repository's own build/test command. Find it in
`CLAUDE.md` or `AGENTS.md`; failing that, in package scripts, a `Makefile`, or
CI config — when several exist, prefer the one CI runs. It must pass; if none
exists, report not run — never invent one. The orchestrator may explicitly
supply a **scoped round gate** in the builder brief on intermediate
`worker`/`fixer` rounds, §3.6 item 2's single automatic defense-only test-fix
pass, and §4's user-granted branch-side surgical closeout — naming every test
suite (and any touched mutant targets) covering the changed modules or
restricted findings — when the full repository verification gate is slow and
the diff stays within verified module boundaries; otherwise pass the
repository's full verification gate. A scoped round gate never substitutes for
`sinan-branch-review`'s independent full gate before landing (§3.2).

**Never amend earlier iterations' commits** (audit trail). The current
iteration's commits are amendable until its gate certifies them (e.g., commit,
demonstrate from a `sinan-clone` copy, then amend). An iteration may have
several commits; `Sinan-Iteration` identifies the iteration, not commit count.

### 3.2 Objective gate

Intermediate iterations run merge checks plus tests targeted at changed modules
(including all added tests); escalate to the full suite when the diff crosses a
module boundary. When test gating or skip conditions change, diff skip
*reasons* against parent via `.sinan/bin/sinan-verify skip-diff --base
<parent-skips> --head <branch-skips>` — never just counts.

The **full `sinan-branch-review`** runs on the final candidate iteration; its
full-suite result goes in the merge commit. Only an orchestrator-executed
`sinan-branch-review` full-gate verdict (never a builder self-report) qualifies
for reuse. Keep the verdict's three tree IDs separate. The task input is
`branch_tree`, the default input is `default_tree`, and the certified tree for
landing and closure is `gate_tree` (design decision 31).

Before landing, including after finalizing the report, when `<default-branch>`
tracks a remote upstream, refresh that tracked remote (`git fetch <remote>`
for `branch.<default-branch>.remote`) first. Resolve its full ref with
`git for-each-ref --format='%(upstream)' refs/heads/<default-branch>`.
Reuse the verdict only if both inputs still match:

```bash
.sinan/bin/sinan-verify tree-match --repo <worktree-path> --expected-tree <branch_tree> --ignore-dir <run-reports-dir>
.sinan/bin/sinan-verify tree-match --repo <primary-checkout> --expected-tree <default_tree> --rev <landing-target> --ignore-dir <run-reports-dir>
```

Use the actual landing target from `sinan-branch-review` §2 and the bound
`Run reports` directory (default `.sinan/runs`). Missing evidence or a
change outside that directory requires a full `sinan-branch-review` re-run.
Blockers are mandatory findings; a failing final gate prevents ending.

After §3.1, dispatch reviewers first. Overlap the gate only when the host
allows it. Adjudicate both at §3.5.

### 3.3 Adversarial review

Spawn fresh, non-fork reviewers **concurrently, one per angle**
(`sinan-agent-reviewer` on Antigravity and Claude, `sinan_agent_reviewer` on
Codex; never resume an earlier reviewer), each receiving ONLY the task
statement / acceptance criteria and the review diff — `git diff
<merge-base>..<branch> -- . ':!<run-report-path>'` on standard rounds (resolve
`<merge-base>` per `run-report.md`, excluding the committed run report so
reviewers stay blind to recalled lessons and orchestrator checkpoints), or the
last build iteration's delta per `review-angles.md` on closing, localized fixer,
automatic defense-only test-fix, surgical closeout, and late low-churn rounds
(expanding to cumulative review whenever the build widens scope or changes a
cross-module invariant). Read `review-angles.md` each round before
dispatch. Reviewers stay read-only in the shared worktree and use
`.sinan/bin/sinan-clone` for any mutable copy.

**Orchestrator owns liveness** (separate silent from killed by the runtime's
error surface, never by an empty return):
- **Silent** (no error, no work): prod once naming what is owed; still silent
  means `not run`, never "no findings".
- **Killed** (quota, session limit, API error, reset time, or nonzero exit):
  mark `not run`, relaunched fresh with its partial output discarded unread. On
  a stated reset time, hold the branch until reset, then stagger relaunches.
- **Builder kill** (asymmetry — work sits in the worktree, so a kill — the
  adapter's timeout included — discards none of it): zero work (clean tree, no
  commits) -> re-dispatch with original brief; commits or dirty tree ->
  re-dispatch **once** to continue the same iteration, instructing it to read
  those commits/diff first and verify everything it keeps (material, never a
  result). A second kill stops and reports to the user.
- **Malformed output:** treat any result referring to
  omitted finding details as malformed output and fail that reviewer boundary;
  never reconstruct or count as complete.
- **Capacity refusal** (fresh spawn rejected for no slot/thread): preserve
  branch, exact diagnostic, and completed results; mark `not run` and stop with
  `native agent capacity unavailable` unless reset or live capacity changed.
  Never reuse reviewers, waive freshness, swap bindings, or declare clean pass.

### 3.4 Human findings

Fold human review comments into each iteration's start. **Human findings are
never adjudicated away by a subagent:** implement them or surface disagreement
to the user. Pull unresolved comments from any PR/review mirror; if
unreachable, note it and continue with adversarial reviewers.

### 3.5 Adjudicate

First verify the workspace is still yours (tip, cleanliness, git identity, and
primary default-branch drift):

```bash
.sinan/bin/sinan-verify workspace --repo <worktree-path> --expected-tip <last-sha> \
  --primary <primary-checkout> --default-branch <default-branch> --expected-default <preflight-default-sha>
```

On a worktree tip/identity mismatch, stop, restore tip and identity, and
re-derive what the round reviewed before adjudicating. On primary default
movement, inspect new commits: legitimate concurrent landings follow §3.2's
re-run rule; unexplained movement stops adjudication and landing until
resolved. Never reset another session's work automatically.

Merge and dedup findings. Dismiss wrong/non-actionable findings **with reason
recorded** — including findings violating the host threat-model and proportion
bound in `review-angles.md` (out-of-contract flags/configs, hostile environment
traps the host does not target, or synthetic inputs that demand building a
general-purpose parser inside a test guard); accept the rest (fix here, file
or decline as an accepted bound below, or put to user). A recorded lesson is
citable evidence, never a verdict — follow the run's evidence and amend any
contradicted lesson at §6.

A `target: defense-of-deliverable` finding must name a failure the **existing**
defense admits (judged per finding, never per round). A `route:
tracker-candidate` finding leaves without a commit on this branch (filed from
primary checkout or §7's deferred-entries step — never via `sinan-todo add` or
other `.sinan/todo/` mutations in this worktree — or declined as an accepted
bound under the tracker-worthiness bar below); once filed it is not open at
§3.6. Tags are input to the sort below and authorize nothing alone.

**Disposition is decided here and nowhere else** (apply in order, first fit
wins; `reach` criteria in `review-angles.md`):

1. **Regression** (branch introduced a failure where parent was clean —
   `unchecked` is not `no`, settle it first — in deliverable behaviour or a
   pre-existing test/guard, never in a newly added `target:
   defense-of-deliverable` harness that did not exist on the parent): `fix-here`
   at every reach in every round and stays open at §3.6, never filed. A defect
   solely in a newly added `defense-of-deliverable` harness (`new-defense`) falls
   through to Rules 2–4 so `peripheral` and closing-round `adjacent` findings
   file rather than blocking. Closing rounds fix regressions only by reverting
   or narrowing overbroad claims — and simplifying or reverting an overbuilt
   test guard — never extending behaviour or parser complexity; if unresolvable
   in budget, take §4's cap-exhausted exit. An `unchecked` that cannot be settled
   (attempts recorded) goes to the user as a decision; no rule below ever sorts it.
2. **From round 2 on**, a `reach: peripheral` finding defaults to `route: tracker-candidate`,
   and a `target: defense-of-deliverable` finding tagged
   `new-defense` — an extra test or guard assertion that does not directly
   verify a deliverable fix applied in that round and does not block a failing
   `Done when` command — likewise defaults to `route: tracker-candidate`,
   keeping fixer rounds focused on closing deliverable defects (design decision 27).
   **Exception (carried defense-only pass findings):** neither default applies to
   an unresolved `target: defense-of-deliverable` finding already carried into
   §3.6's single automatic defense-only test-fix pass — keep it open for §3.6
   item 2's post-pass persistence escalation (newly raised findings in that pass
   still follow Rules 1–4).
3. **In the closing round**, a `reach: adjacent` finding in the closing round is filed.
4. **Everything else carries no default** — adjudicate on the merits.

Promoting a `tracker-candidate` to `fix-here` names the contract case the finding blocks
(quoted from the acceptance contract) — rule 1 is the only other ground.

**Tracker-worthiness bar (design decision 27, amended):** routing a finding to
`route: tracker-candidate` or filing under Rules 2–4 does not mechanically file
a tracker entry — apply this bar before filing or carrying it as a deferred
entry (Rule 1 regressions stay unconditionally `fix-here` and are never filed
or declined; findings whose content falls inside the active task statement —
`What`, `Plan`, or `Done when`, including explicitly requested tests or guards,
whether `reach: contract-case` or `reach: adjacent` — are never declined as
accepted bounds and remain governed by `review-angles.md`'s in-scope-deferral
check):

- **File or carry as a deferred tracker entry** only concrete pre-existing
  bugs, behavioral or contract defects, or meaningful missing guards worth a
  future loop: when this run is permitted to write the tracker directly (from
  the primary checkout on `<default-branch>`), file via `sinan-todo-add`; when
  deferred (for example, under `sinan-run-batch` or a concurrent loop), carry
  the accepted candidate in the committed run report per `run-report.md`
  without mutating `.sinan/todo/` or running `sinan-todo-add`.
- **Decline as an accepted bound** (not filed, not carried as a deferred
  tracker entry, and not open at §3.6) trivial out-of-scope prose, comment, or
  documentation nits (such as stale index bounds, comment counts, or redundant
  one-line pins) and unrequested marginal late `new-defense` test-pin
  refinements once the deliverable invariant is already covered. Record every
  declined finding with its concrete reason in the committed run report's
  `## Findings history` (preserving the audit trail).

**Fix false categorical claims in branch prose by narrowing to the contract**,
not extending code — unless the contract requires the claimed behaviour. State
accepted fixes as **invariants to satisfy** (not mechanisms, unless the
mechanism is the finding), carrying the verification surface of any restated
reviewer claim. Escalate any finding surviving two iterations without a viable
fix to the user.

**Mechanism/trust-boundary stop-loss (design decision 29):** on **any** round
(including rounds within the resolved soft cap, default 1–3), if implementing
the task or resolving an accepted
finding pivots into a mechanism not contemplated by the task's
`What`/`Plan`/`cost:` plus any user-approved scope or mechanism recorded in the
run report on continuation (an already-approved mechanism does not re-trigger
this stop-loss, while any further unapproved pivot still triggers it, and
reviewers/adjudication evaluate against that updated active contract) — a
native/FFI/unsafe boundary, a new runtime or third-party dependency, a new
failure class on an unrelated or happy path (crash, signal/memory hazard, data
loss), or replacing the planned mechanism with materially heavier or
disproportionate deliverable machinery — **stop and escalate to the user** with
the branch intact instead of dispatching another fixer round (never a hard
line-count veto; read `sinan-report round --base`'s per-file and cumulative
deltas as diagnostic signals). When a builder stops and reports such a pivot
before implementing it, skip adversarial review, ensure the worktree is clean,
finalize and commit the run report recording the reported pivot (and any partial
commits or reverted edits), and escalate per §4. Under `sinan-run-batch`, on
any stop-loss escalation return `blocked` with the stop-loss reason and pivot
summary.

When §3.6 returns to §3.1 for another round, checkpoint the adjudicated round
into the committed run report (`run-report.md`, `Sinan-Role: orchestrator`)
before dispatching the next Builder so settled findings, open findings, and
remaining `N` survive context compaction or session exit.

### 3.6 Exit check

Evaluate in order (first fit wins; if §3.5's mechanism/trust-boundary stop-loss
triggered on this round, stop immediately and take §4's stop-loss escalation
instead of continuing or landing; after any user-granted continuation round
under `run-report.md`'s **Continuation on an existing branch** step 3, never
auto-chain another round — proceed to §4's Clean pass only on a verified clean
pass, and otherwise re-finalize and take §4's cap-exhausted exit):

1. **Clean pass:** `MERGEABLE` and zero actionable findings → done (§4),
   provided the final round either made no fixes or **the final iteration's
   fixes were small and individually verified** (fixes introduce fresh defects
   at ~half rate, and no later round re-verifies the final one). If the final
   build round applied non-trivial fixes that still need review verification,
   take the automatic closing verification round below when within the resolved
   hard cap; if already at the resolved hard cap, stop and take §4's
   cap-exhausted exit.
2. **Defense-only pass persistence and `MERGEABLE` stop (any autonomous
   round):**
   - **Post-pass persistence escalation (evaluated regardless of `MERGEABLE`
     status or open `target: deliverable` findings):** if the round that just
     finished was this branch's single automatic defense-only test-fix pass and
     any `target: defense-of-deliverable` finding still persists — even if that
     pass also broke the gate (`NOT MERGEABLE`) or introduced a new `target:
     deliverable` finding — stop and escalate immediately to the user with the
     branch intact without falling through to items 3–4 (using §4's two
     plain-English choices, accurately describing any gate or deliverable issues
     alongside test gaps). (If that pass cleared all `target:
     defense-of-deliverable` findings and instead left `NOT MERGEABLE` or a new
     `target: deliverable` finding, fall through to items 3–5 with the single
     automatic defense-only pass remaining marked used.)
   - **Defense-only `MERGEABLE` stop:** if the branch is `MERGEABLE` with zero
     open `target: deliverable` findings and only `target:
     defense-of-deliverable` findings remain:
     - **First occurrence, below the resolved hard cap, outside a user-granted
       continuation round** (no automatic defense-only test-fix pass has run yet
       on this branch): allow **at most one** automatic focused test-fix pass
       per branch — under `sinan-run-batch` at or past the resolved soft cap
       (default `3`), first return to the supervisor to grant this pass under
       the resolved hard cap (default `6`); before
       dispatching the fixer, checkpoint the round in the committed run report
       recording that this single pass is now used (advancing `Sinan-Iteration`
       sequentially to `(i+1)/N` when `i < N`, or raising `N` to `(N+1)/(N+1)`
       when `i == N`), return to §3.1 with the fixer scoped strictly to those
       surviving `target: defense-of-deliverable` findings, run the verification
       gate (§3.2), and verify with **1 single delta-focused closing reviewer**
       (`review-angles.md`). Passing `MERGEABLE` with zero actionable findings
       satisfies item 1's Clean pass without a separate closing verification
       round.
     - **Otherwise** (already at the resolved hard cap, or a second
       defense-only stop occurs after the branch's single pass was already
       used, or inside a user-granted continuation round per `run-report.md`
       step 3): stop and escalate immediately to the user with the branch intact
       rather than spending further rounds extending test harnesses (using §4's
       two plain-English choices).
3. **Within the resolved soft cap:** when §3.5's mechanism/trust-boundary
   stop-loss has not triggered, return to §3.1 for the next round.
4. **Autonomous continuation past the soft cap (up to the resolved hard cap —
   bound `Rounds` `<hard>`, default `6`, raised to `N` when explicit
   `N > hard`):** continue one round at a time **without interrupting the user**
   whenever convergence holds (under `sinan-run-batch`, return to the supervisor
   to grant each round past the resolved soft cap up to the resolved hard cap on
   the same rule):
   - **Converging:** **§3.5's mechanism/trust-boundary stop-loss has not
     triggered**, accepted `target: deliverable` findings strictly decreased
     from the prior round (or only a closing verification round is owed on the
     prior round's fixes), **and** scope is not thrashing into unrelated areas
     (`sinan-report round --base`'s `net diff delta`, per-file and cumulative
     deltas, and file-set widening are logged in the checkpoint as diagnostic
     signals, never a hard line-count veto — adding tests that increase line
     count does not halt a converging run).
   - **Stalled, thrashing, or stop-loss triggered:** if §3.5's stop-loss
     triggered, or accepted deliverable findings stayed flat, rose, or thrashed,
     stop and take §4's cap-exhausted or stop-loss exit.
5. **Resolved hard cap exhausted:** stop and take §4's cap-exhausted exit.

**The closing round is automatic protocol, not an overrun.** Scoped strictly to
re-verifying the last build round's fixes and closing what they broke (no new
work); **disposition stays §3.5's** —
the round bounds which findings it is about, not how they are sorted.
Skip it when no verification is owed; otherwise take it automatically within
the resolved hard cap without asking the user. Taking it past the current `N`
raises `N` by one (§5). Never pad cosmetically (§4).

Record each autonomous round grant past the soft cap and the continuation basis
that authorized it (convergence evidence under §3.6 item 4, or the single
automatic defense-only test-fix pass under §3.6 item 2) in the committed
run-report checkpoint (§3.5 / `run-report.md`) and raise `N` in
`Sinan-Iteration` (`4/4`, `5/5`, `6/6`).

## 4. End states — the loop never ends silently

### Clean pass

If publication resolved to `pr`, publish ready-for-review per `publication-pr.md`
insertion (a) before presenting the verdict.

Report iteration count, per-iteration changes, and findings history (found →
fixed or dismissed with reasons). Run three orchestrator-owned checks first:

- **Trailers:** `.sinan/bin/sinan-report provenance` validates `Sinan-*`
  trailers and renders the roll-up.
- **Citations:** `.sinan/bin/sinan-verify citations --repo <worktree-path>
  --range <merge-base>..<branch>` verifies added/moved `file:line` citations.
- **Workspace:** re-run §3.5's `.sinan/bin/sinan-verify workspace`.

**Landing authority splits by blast radius (design decisions 26 and 30):**
- **Local-only (`Publication: none`, including `--no-pr`):** follows
  `sinan-preflight`'s resolved `**Landing authority:**` (§1): when active
  (`local-only (...)`), locally land the clean pass onto the default branch
  (`sinan-land`) and close any tracker entry (`sinan-todo-close`) — **never push**;
  when opted out (`opted out (...)`), leave the ready branch intact without merging.
- **Published (`Publication: pr`, `pr (user-approved)`):** pushing and opening
  the PR happen above, but **merging/landing stays user-approved** regardless of
  `Auto-land`. Run `publication-pr.md`
  insertion (b)'s pre-landing PR CI check read before `sinan-land`: landing
  approval must name the PR's check state, and a failing check lands only on
  approval naming the failure with the PR body explaining it.

Finalize and commit the run report on the branch
first (§7, provenance roll-up included, `**Status:**` no longer `in progress`).
Verify pre-landing verdict reuse under §3.2 (`tree-match --ignore-dir
<run-reports-dir>`); only when §3.2 requires a pre-landing
`sinan-branch-review` re-run, invoke it **naming `<branch>`** (a report-only
commit under `<run-reports-dir>` reuses the orchestrator-certified verdict
verbatim). Write the final `sinan-branch-review` verdict to
`--message-file <verdict>` outside the repo or at an ignored path (never inside
the worktree — `sinan-land` refuses it). From the primary checkout recorded in
§2:

```bash
cd <primary-checkout>
.sinan/bin/sinan-land <branch> --worktree <worktree-path> \
  --report <report-path> \
  --expected-default-tree <default_tree> \
  --expected-merge-tree <gate_tree> \
  --ignore-dir <run-reports-dir> \
  --message-file <verdict>   # final sinan-branch-review verdict -> merge body
```

`sinan-land` mechanically enforces a `MERGEABLE` verdict on `--message-file` and
(via `--report`) the committed finalized report (`sinan-report check`), `Sinan-*`
trailers (`sinan-report provenance`), and added prose citations
(`sinan-verify citations`) before touching the default branch, and appends the
validated `Sinan-{Orchestrator,Builder,Reviewer}-*` actor trailers onto the
bottom of the merge commit. Every refusal from
`sinan-land` is final: quote it verbatim, resolve with the user, never
stash/reset past it, never re-run by hand, and never force-delete the branch. It
runs `.sinan/bin/sinan-todo check` last against the merged default — resolve
any duplicate ID before pushing. Preserve commit identity — never squash or
rebase into the default where the host's landing rules require history to
survive (`sinan-land`'s `--no-ff` merge is that path); on a squash `Landing`
binding, use `landing-squash.md` instead.

Record any post-landing merge SHA or PR URL under `## Landing` in the run
report (§7), and close any tracker entry with `sinan-todo-close` (reusing the
orchestrator-executed `sinan-branch-review` full-gate result under
`sinan-todo-close` step 1 when `tree-match --ignore-dir <run-reports-dir>`
passes on the landed default commit). On a
local-only landing, state plainly in the final report that the landed commit
sits unpushed on the local default branch.

### Cap exhausted or convergence stalled

If `pr`, publish as a draft per `publication-pr.md` insertion (a). Record any
surviving findings verbatim inside a fenced block in the committed run report
(and in the draft PR body when `Publication: pr`) — redacting any host-local
absolute paths and local session UUIDs per `run-report.md` and keeping the outer
fence free of unprefixed inner fence lines (for example, prefixing quoted lines
with `>` inside the outer fence whenever a finding itself contains fenced
blocks) so `sinan-verify citations` keeps the block fenced across continuation
edits — **do not merge**, and leave the branch intact (this is a valid end
state). In
chat, summarize the surviving issues (or, when no findings remain open, note
whether the pause is for final verification of the last round's fixes or for a
§3.5 stop-loss decision) concisely in plain English (per **Chat stays in plain
English** above) and point to the committed run report for verbatim details. On
stalled, cap-exhausted, or stop-loss escalations, also summarize
cumulative deliverable growth (from `sinan-report round --base`) and any
newly introduced failure class in plain English when relevant, and note when
the machinery's cost exceeds the task's value so abandoning the branch and
withdrawing the todo stays clearly available.
Never pad a final round to dodge an open-findings exit (§3.6's closing round
verifies, it does not close). **"Close enough" is never an allowed end state.**
Never recommend landing a cap-exhausted branch and patching surviving fixes
directly on the default branch (that lands open defects unreviewed and bypasses
`Sinan-*` trailers).

In chat, present a paused or cap-exhausted escalation briefly with **two
plain-English choices** tailored to the branch's state, verdict, and active
permissions (keep internal mode names out of chat unless asked; a full extra
round or plan change stays available on user request):

- **When findings remain open:**
  1. **Fix the remaining gaps on the branch** — match both scope and clean-pass
     outcome to this branch:
     - *Scope:* when the branch qualifies for the narrow closeout rule below,
       say it will apply and verify only the listed items; otherwise say it
       will run another full review-fix pass to resolve the remaining issues.
     - *Clean-pass outcome:* state the resolved landing rule per **Chat stays in
       plain English** above (active local-only auto-land, opted-out local-only,
       or `pr (user-approved)`).
  2. **Merge as-is and file follow-ups, or leave paused** — when the branch
     qualifies for the as-is landing rule below, offer an unpushed local merge
     into `<default-branch>` as-is and file the remaining non-regression
     findings as follow-up todos; otherwise, offer to leave the branch (or
     draft PR) paused without merging, keeping open defects on the paused
     branch.
- **When verification-only cap exhaustion holds** (§3.6 item 1: `MERGEABLE`
  with zero actionable findings, but the final round's non-trivial fixes still
  need review verification — distinct from a verified clean pass):
  1. **Run one final verification pass on the last round's fixes** — state the
     same clean-pass outcome per **Chat stays in plain English** above.
  2. **Leave the branch (or draft PR) paused without merging.**

**When §3.5's mechanism/trust-boundary stop-loss triggers (or cumulative
machinery exceeds the task's value):** instead of the standard two-choice
cap-exhausted prompt above, summarize the mechanism pivot, cumulative
deliverable growth (from `sinan-report round --base`), and any newly introduced
failure class in plain English, and ask the user whether to:
1. **Abandon the branch and withdraw the todo** (when the machinery's cost
   exceeds the task's value; for free-text tasks, abandon the branch without
   invoking `sinan-todo-close`).
2. **Narrow scope or revert to a simpler mechanism** on the branch.
3. **Approve the heavier mechanism** and continue on the branch.

Internally, map the user's choice to the matching protocol path:
- **Branch-side surgical closeout** (open-findings choice 1 when the branch is
  `MERGEABLE` with a small, localized tail — for example, at most 5 concrete
  findings — and zero recent regressions): follow `run-report.md`'s
  **Continuation on an existing branch** procedure (validating actors,
  advancing sequentially to `(i+1)/N` when `i < N` or raising the cap to
  `(N+1)/(N+1)` only when `i == N`, and reopening/committing the report to `in
  progress` before dispatch), run a restricted surgical fixer iteration in the
  existing worktree applying only those surviving open findings, run the
  verification gate plus **1 delta-focused closing reviewer**
  (`review-angles.md`), and proceed to **Clean pass** above (following its
  resolved landing authority — `sinan-land`, `landing-squash.md`,
  `Publication: pr`, `Auto-land`, `--land`, and `--no-land`) only on a clean
  pass — returning to this cap-exhausted exit if actionable findings
  still survive.
- **Closing verification round** (verification-only choice 1): execute a
  closing verification round via `run-report.md`'s **Continuation on an
  existing branch** procedure (advancing to `(i+1)/N` when `i < N`, or raising
  the cap to `(N+1)/(N+1)` only when `i == N`) plus **1 delta-focused closing
  reviewer** (`review-angles.md`), proceeding to **Clean pass** above only on a
  clean pass.
- **Full extra round** (open-findings choice 1 otherwise — e.g., a larger,
  dispersed, regressed, or `NOT MERGEABLE` tail — or on user request;
  `run-report.md`, **Continuation on an existing branch**): unrestricted fixer
  scope plus standard cumulative review (`review-angles.md`), with the same
  clean-pass landing bar.
- **Plan change** (on user request) or **stop-loss resolution** (to abandon:
  retain the abandoned branch unmerged and intact with its finalized report
  committed at tip so §7's `sinan-report check` verifies it, and — **for tracker
  entries only**, as free-text tasks simply retain the abandoned branch unmerged
  without invoking `sinan-todo-close` — run `sinan-todo-close` (`withdraw`) from
  the **primary checkout** on `<default-branch>` so the withdrawal is committed
  on `<default-branch>`; to continue under a user-approved narrowed scope or
  heavier mechanism, run `full extra round` via `run-report.md`'s
  **Continuation on an existing branch** procedure (reconciling any dropped or
  split tracker `Done when` criterion per `run-report.md` step 2), passing that
  persisted
  authorization in the builder brief and active review/adjudication contract so
  it does not re-trigger the same stop-loss), or **choice 2** (for open
  findings: local
  as-is landing plus filing eligible surviving non-regression findings is
  allowed **only** when the branch is `MERGEABLE`, has active local-only landing
  authority (`local-only (...)`), **and has no open regressions**; whenever any
  open regression exists — or when resolved landing authority is opted out
  (`opted out (...)`) or `pr (user-approved)`, or the branch is `NOT MERGEABLE`,
  and always on verification-only choice 2 — leave the branch or draft PR paused
  without merging, keeping open defects on the paused branch and never filing
  regressions per §3.5 Rule 1).

## 5. Roles, effort, and provenance

**Selection is explicit, never inherited.** Use `sinan-agent-builder` /
`sinan-agent-reviewer` on Antigravity (`agy`) and Claude, and
`sinan_agent_builder` / `sinan_agent_reviewer` on Codex:
- **Same runtime (Codex or Claude):** launch the registered native agent.
- **Cross runtime or Antigravity (`agy`):** pass the self-contained role prompt only on stdin to
  `.sinan/bin/sinan-agent-run` with exact runtime, role, model, effort, cwd,
  timeout, and (for Codex) sandbox, invoked so the host's foreground cap cannot
  cut it short (the adapter's `--timeout-seconds` is the only timeout that may
  fire). Let the host capture stdout/stderr, issue independent review angles
  concurrently, and never write prompt, stdout, stderr, temp-dir, or handoff
  files in the orchestrator.
- Never run a role in the main thread, inline a definition, or use the adapter
  as a same-runtime fallback for Codex or Claude.

Read `runtime-boundaries.md` at each dispatch for per-runtime spawn arguments
and corroboration rules. Missing definitions/runtimes/models/auth/effort,
timeouts, malformed output, and nonzero exits are hard failures: preserve
diagnostics and branch, never treat partial output as a verdict.

Within a maintained same-vendor ordering, **reviewer is never weaker than
builder in model or effort**; across vendors, require explicit pair approval
once (recorded in `.sinan/bindings.md` or explicitly named in the invocation —
never re-ask on every run).

Every iteration commit carries the `Sinan-*` block printed by `sinan-preflight`
(set only `Sinan-Iteration` and `Sinan-Role`; corroborated per
`runtime-boundaries.md`, never from free-text self-description):

```
Sinan-Iteration: <i>/<N>
Sinan-Role: worker | fixer
Sinan-Orchestrator-Runtime: Antigravity | Codex | Claude Code
Sinan-Orchestrator-Model: <exact model id>
Sinan-Orchestrator-Effort: <resolved effort>
Sinan-Builder-Runtime: Antigravity | Codex | Claude Code
Sinan-Builder-Launch: native | adapter
Sinan-Builder-Model: <exact model id>
Sinan-Builder-Effort: <resolved effort>
Sinan-Reviewer-Runtime: Antigravity | Codex | Claude Code
Sinan-Reviewer-Launch: native | adapter
Sinan-Reviewer-Model: <exact model id>
Sinan-Reviewer-Effort: <resolved effort>
```

`.sinan/bin/sinan-report provenance` validates and reconstructs this record
(squash landings roll the same fields into the landed commit and report).
`Sinan-Iteration`'s denominator is `N` as it stood at that commit (append-only:
`1/1` → `2/2` on a raise, `4/4` on a closing round after 3 — never `4/3`).

## 6. Lessons

At exit, review findings history and hand qualifying items — plus any recalled
lesson contradicted by run evidence (for in-place `**Falsified**` annotation
per `sinan-lessons` §4) — to `sinan-lessons`. Three capture signals: survived a
round, dismissed then re-raised from another angle, or cost an iteration to
reproduce. Nothing qualifying is normal; report it. `lessons=off` suppresses
both `sinan-lessons-recall` and `sinan-lessons`.

## 7. Run report

Immediately after branch creation and before Builder dispatch, create and
commit the run report skeleton printed by `sinan-preflight` unchanged to its
`Run report:` path. Never name the file yourself. Checkpoint each adjudicated
round when another round follows (§3.5), and end every loop by finalizing and
committing that same file (default `.sinan/runs/`).

Read `run-report.md` at §2 and exit for lifecycle, stubs, convergence metrics,
and deferred entries. Run `.sinan/bin/sinan-report` after any branch mutation
and before the final response to verify the expected report file exists, that
the branch tip contains it, and that the tree is clean — never end with only an
in-chat summary.

## Gotchas

- **Keep reviewers blind to worker reasoning, plans, and self-assessment.**
  Diff + contract + loop briefings (§3.3) only.
- **The loop is insurance, not primary verification.** Builders must trace call
  sites and caller states up front; `review-angles.md` names the two degenerate
  reviewers to watch for.
- **One loop per branch; distinct files for parallel loops.** Run `git worktree
  add/remove` from a checkout sharing `.git`; never commit the worktree dir.
- **Never `cp -a` a worktree for a mutable copy** (copied `.git` pointer
  detaches the shared worktree). Use `.sinan/bin/sinan-clone <worktree>
  <copy>`.
- **Edits to skills or agent definitions do not take effect mid-session.**
  Finish on the registered contract or restart; never inline or swap to adapter.
- **Edits to `.sinan/bin/` scripts apply to the next call in the same run.**
  Name which later steps execute an edited script and gate its commit before
  those steps run.
- Standalone `sinan-branch-review` always runs the full suite.
