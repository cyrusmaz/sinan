---
name: sinan-run-batch
description: "Supervise one or more explicitly named tracker todos, one at a time, each run by a newly launched child orchestrator under sinan-run: validate the whole selection first, commit a batch record, grant rounds past the soft cap up to the hard cap autonomously on convergence or at most one defense-only test-fix pass (default soft cap 3, hard cap 6; configurable via Rounds in .sinan/bindings.md), locally land and close each clean pass when Auto-land is on (default on in .sinan/bindings.md; --land / --no-land override), and hand everything else to the user. Never infers or auto-dispatches the roster (bare /sinan-run-batch lists open todos as a numbered picker without dispatching). Triggers: '/sinan-run-batch', '/sinan-run-batch <id>...', 'run these todos', 'an orchestrator per todo'."
---

# Supervise a named set of sinan-run tasks

This session is the supervisor. Each todo runs in its own newly launched child
orchestrator running `sinan-run` on that one ID. The supervisor never runs a
task's loop itself and never gives a child a second todo; it owns only what
crosses tasks — the selection, the user's grants, and landing and closure, one
task at a time. Everything inside a task stays `sinan-run`'s. `handoff.md`,
beside this file, is the child's whole context. **Chat stays in plain English**
(same rule as `sinan-run`): keep internal protocol terms inside batch records,
handoffs, and run reports, not in user-facing chat unless strictly necessary.

Arguments: `[--land | --no-land] [<todo-id | path>...]` — one or more (one is a valid
batch); omit todo arguments to list open todos as a numbered picker without
dispatching.

## 1. Validate the whole selection before any dispatch

Ask the tracker about every argument before the first launch:

```bash
.sinan/bin/sinan-todo resolve "<arg>"
```

- `state=open` — a candidate; §6 checks for prior work before dispatch.
- `state=closed` — already complete: report it and skip it.
- `state=withdrawn` — allowed **only** when resuming a saved batch record
  committed in the default branch's validated `Run reports` directory (§3, §6)
  whose recorded selection matches the resolved IDs (with no other argument
  refused); see §6 for the per-task skip/report action and grant preservation.
- Anything else refuses the **whole** set: `state=free-text`, every other exit 1
  (including `state=parked`, multi-state conflicts, mistyped or missing IDs, and
  `state=withdrawn` without a matching saved batch record) — the script's
  message names the cause — and an argument whose `path=` another argument
  already named.

On a refusal, quote each bad argument with what `resolve` said, dispatch
nothing, and ask for a concrete selection. With no todo arguments at all — or a
vague request like "the roster", "everything open", or "the next one" —
dispatch nothing. Run `.sinan/bin/sinan-todo list` and `git branch --list
'*/todo-*'`, then show the open todos as a numbered picker (id, short summary,
and a plain note marking any existing `*/todo-<id>` branch as a paused branch).
Ask the user to pick by number (e.g., `1, 2, 3`), ID, or `.sinan/todo/` path in
the order they want them run, and note that nothing was dispatched yet (if no
open todos exist, say so). When the user replies with numbers, map them to the
listed IDs in that order (preserving `--land` or `--no-land` if given) and run `resolve`
above before dispatching. Never auto-dispatch the open set, choose the next
task, or drop a bad argument and run the rest.

## 2. Order and prerequisites

The order is the user's. Read each selected entry for prerequisites — an ID it
says must land first, its `blocks:` line, an owner decision it calls
unresolved. One inside the set that comes later: propose the reorder and let
the user confirm it. One inside the set skipped as `state=withdrawn` did not
land — any task needing it is **blocked** (report both; independent tasks
proceed). One outside the set: `resolve` it to learn whether it is already
closed, and never run it. If it is not, the task needing it is **blocked** —
report both and ask whether to expand the scope; independent tasks proceed. The
set is frozen at launch: a todo filed during the batch is backlog, never added.

## 3. The batch record

Compose one batch record. If every item below is resolved (valid selection,
ordered prerequisites, role bindings persisted in `.sinan/bindings.md`, and
orchestrator triple resolved including suffixed Antigravity effort), **write,
commit, and dispatch child #1 without pausing for confirmation**. Pause — in
**one single consolidated message** — only when something is genuinely missing,
blocked, or ambiguous (a reorder confirmation, a blocked external prerequisite,
missing role bindings, or an unsuffixed Antigravity orchestrator model whose
effort is unknown):

- **Selection and order.**
- **Merge authority** — local-only landing (`sinan-land`) and todo closure
  (`sinan-todo-close`) for clean passes are **granted by default** when
  invoking `sinan-run-batch` (never a push, publication, deployment, or live
  adoption), following `.sinan/bindings.md`'s `Auto-land` binding read via
  `.sinan/bin/sinan-config get auto-land` (`on (default)` or `on` grants it;
  `off` opts out; exit 1 refuses before dispatch) with `--land` / `--no-land`
  taking precedence (or explicit instruction not to merge). Record the resolved
  authority (`"local-only (default)"`, `"local-only (Auto-land: on)"`,
  `"local-only (--land)"`, `"opted out (Auto-land: off)"`, or
  `"opted out (--no-land)"`); without merge authority every terminal verdict
  goes to the user.
- **Publication** — stated, not asked: `none` for every child (children pass
  the matching `sinan-preflight` flags per `sinan-run`'s "Under
  `sinan-run-batch`" note regardless of `.sinan/bindings.md`'s `Publication` or
  current `Auto-land` binding), and the supervisor never pushes.
- **Round limits** — read `.sinan/bindings.md`'s `Rounds` binding via
  `.sinan/bin/sinan-config get rounds` (`3/6 (default)` when omitted, or bound
  `<soft>/<hard>`; exit 1 refuses before dispatch). The resolved soft cap
  (default soft cap `3`, closing round included, automatic protocol) is granted
  to each child at launch; rounds past the resolved soft cap up to the resolved
  hard cap (default hard cap `6`) are the supervisor's to grant autonomously,
  one at a time, on §5's continuation rules and evidence, whether the child asks
  for a fixer round (`sinan-run` §4), a closing verification round (§3.6), or
  §3.6's single automatic defense-only test-fix pass; past the resolved hard cap
  only the user grants.
- **Child orchestrator** — the supervisor's own runtime and exact model id,
  resolved as `sinan-run` §1 resolves an orchestrator's (deriving effort from
  an effort-suffixed Antigravity model id), and an effort that defaults to the
  supervisor's own; a per-task change carries its reason.
- **Roles** — the Builder and Reviewer bindings from `.sinan/bindings.md` (or
  explicitly named in the invocation; an already-bound or user-named
  cross-vendor pair is approved and never re-asked). If the invocation named a
  pair absent from or differing from `.sinan/bindings.md`, apply it via
  `.sinan/bin/sinan-config set` and commit `.sinan/bindings.md` (plus any
  Claude frontmatter update) on the default branch before dispatching child #1
  so `sinan-preflight` reads the approved pair. Codex adapter sandboxes default
  automatically by role (`sinan-preflight` / `sinan-agent-run`); in the handoff
  record an explicit `--sandbox` override only when the user requested one
  (`default` when a Codex adapter role is bound, or `none` otherwise).

Before writing, validate the `Run reports` binding against
`.sinan/bin/sinan-preflight`'s `report_directory` contract before writing
(refuse any invalid or legacy value rather than writing outside the validator),
then write the batch record to the resolved directory (`.sinan/runs/` by
default) as `<UTC yyyymmddThhmmZ>-batch.md` and commit that one file before the
first launch; append each task's outcome, and each round granted with its
evidence, and commit as it happens. Keep the committed batch record
repo-portable — omit host-local absolute paths (`$HOME`, primary checkout,
worktree, and scratch verdict file paths) and local session or conversation
UUIDs, which belong only in ephemeral handoffs and child returns — and run
`.sinan/bin/sinan-report hygiene --repo <checkout> --file <batch-record-path>`
before committing each revision. Every commit lands on the default branch:
first confirm the primary checkout is on it and clean, or stop for the user. It
is where the grants survive this conversation.

## 4. One task at a time

Apply §6 to each open candidate, including on the first invocation. Only an
untouched task — or an existing branch carrying §6's explicit user-granted
continuation — reaches dispatch. Launch one fresh child per task — never a
fork of this conversation, never a child kept from an earlier task:

- **Antigravity (`agy`):** `invoke_subagent` with `TypeName: "self"`,
  `Model: "inherit"`, and `Workspace: "inherit"` when the child shares the
  supervisor's exact model and effort (`invoke_subagent` accepts no exact
  model id or effort override, so a per-task model or effort change under
  Antigravity is a named capability blocker).
- **Codex:** the spawn arguments `sinan-run`'s `runtime-boundaries.md` gives a
  Native Codex role launch, with the child's model and effort, and a
  `task_name` naming the task.
- **Claude Code:** `general-purpose`, `model` omitted — the child checks the
  model it inherits — and `effort` set per call to the task's child effort.

Fill `handoff.md` for it and launch nothing beside it. A refused child
launch, or a child reporting a refused by-name role launch, is a named
capability blocker for that task; a child on another runtime than the
supervisor's is out of scope and is that blocker too. Never run the loop
inline instead.

## 5. The child's verdict

The child stops at `sinan-run` §4 and returns its verdict with the fields
`handoff.md` asks for.

- **Clean pass** — MERGEABLE and zero actionable findings — with merge
  authority recorded: confirm the branch tip is the SHA the child returned and
  apply `sinan-run` §3.2's `tree-match --ignore-dir <run-reports-dir>` reuse
  and re-run rule (a default-branch move or batch-record commit touching only
  the bound `Run reports` directory reuses the child orchestrator's certified
  `sinan-branch-review` full-gate verdict; any change outside `<run-reports-dir>`
  requires a full re-run). The run report
  path is the skeleton's repository-relative `Run report:` line, and `git
  ls-tree --name-only <tip> -- <report>` must print it; a miss is a malformed
  verdict — to the user, nothing lands. Commit the verdict outcome, branch, and
  run report path (never the worktree or verdict file path) to the batch record
  before landing — a resume finds the landing by that report and resolves any
  live worktree locally, and `sinan-land` refuses the uncommitted edit. Then,
  from the primary
  checkout, land as `sinan-run` §4 lands — `sinan-land`'s merge with §4's tree guards,
  `--report <report>` and the current `--message-file <verdict>`, or `landing-squash.md` on
  a squash `Landing` binding — under
  its refusal rule; then `sinan-todo-close` on the entry (reusing the child
  orchestrator's certified `sinan-branch-review` full-gate result under
  `sinan-todo-close` step 1 when `tree-match --ignore-dir <run-reports-dir>`
  passes on the landed default commit), process only the
  accepted deferred tracker entries its run report carries (never findings
  declined as accepted bounds in `## Findings history`) — backlog, not the
  batch — following `sinan-todo-add` §1 first (run `.sinan/bin/sinan-todo
  search` to extend an existing open entry covering the same failure class
  rather than filing a duplicate) and grouping closely related findings from the
  same run into one loop-sized entry before calling `sinan-todo add`, and run
  `sinan-report check` against the default branch for the run report (exact
  flags in `sinan-run`'s `run-report.md`).
- **Clean pass without merge authority (resolved `opted out (...)`)** —
  MERGEABLE and zero actionable findings: commit the verdict outcome, branch,
  and run report path (never the worktree or verdict file path) to the batch
  record, and hand the ready branch plainly to the user unmerged (not an
  open-findings escalation; it blocks only tasks that depend on it landing).
- **A round asked for below the resolved hard cap (default `6`)** — a fixer
  round at `sinan-run` §4, a closing verification round at §3.6, or `sinan-run`
  §3.6's single automatic defense-only test-fix pass — evaluated in order (first
  fit wins):
  - *User-granted continuation boundary (`run-report.md` step 3):* if the round
    that just finished was a user-granted continuation round (`branch-side
    surgical closeout`, `full extra round`, or `closing verification round`),
    never auto-grant another round (even below the resolved hard cap); escalate
    directly to the user with the branch intact.
  - *Post-pass defense persistence (`sinan-run` §3.6):* independently of
    `MERGEABLE` status or open `target: deliverable` findings, if the round that
    just finished was this branch's single automatic defense-only test-fix pass
    and any `target: defense-of-deliverable` finding still persists — even if
    that pass also broke the gate (`NOT MERGEABLE`) or introduced a new `target:
    deliverable` finding — escalate directly to the user with the branch intact
    rather than evaluating convergence or granting further rounds (describing
    any gate or deliverable issues accurately in plain English alongside the
    remaining test gaps). (If that pass cleared all `target:
    defense-of-deliverable` findings and instead left `NOT MERGEABLE` or a new
    `target: deliverable` finding, continue below with the single automatic pass
    remaining marked used.)
  - *Mechanism/trust-boundary stop-loss (`sinan-run` §3.5):* hard precondition
    before granting any automatic pass or evaluating deliverable convergence
    for any round past the resolved soft cap up to the resolved hard cap
    (default rounds 4–6) — if a mechanism or trust-boundary pivot
    per `sinan-run` §3.5 occurred, escalate directly to the user with the branch
    intact rather than granting another round.
  - *Defense-only `MERGEABLE` stop (`sinan-run` §3.6):* if the branch is
    `MERGEABLE` with zero open `target: deliverable` findings and only `target:
    defense-of-deliverable` findings remain, grant **at most one** focused
    test-fix pass per branch when below the resolved hard cap (default `6`) and
    no automatic defense-only test-fix pass has run yet on this branch (fixer
    scoped strictly to those surviving `defense-of-deliverable` findings,
    verification gate, and 1 delta-focused closing reviewer per
    `review-angles.md`); if a second defense-only stop occurs after that single
    pass was already used (or already at the resolved hard cap), escalate
    directly to the user with the branch intact rather than granting further
    rounds to extend test harnesses (using the two plain-English choices below).
  - *Deliverable convergence or closing verification:* otherwise, grant
    autonomously when accepted `target: deliverable` findings strictly
    decreased from the round before (or only a closing verification round is
    owed on the prior round's small fixes) **and** scope is not thrashing into
    unrelated areas. Log `sinan-report round --base`'s `net diff delta`,
    per-file and cumulative deltas, and file-set widening as diagnostic signals,
    **never** as a hard line-count veto (test additions that grow line delta do
    not halt a converging run).
  Record any grant and its continuation basis/evidence in the batch record,
  then send it to the same child — continuing one task is not reuse. If the
  runtime cannot continue it, or none of the grounds above authorize a grant,
  it goes to the user.
- **Anything else** — resolved hard cap spent (default `6` rounds), a blocker
  (including a child returning `blocked` for a within-soft-cap `sinan-run` §3.5
  stop-loss escalation, default rounds 1–3), a decision
  `sinan-run` puts to the user, or findings left open: to the user, branch
  intact (the supervisor never pushes under any flag). It blocks only the tasks
  that depend on it. For any cap-exhausted branch, **never recommend landing
  the cap-exhausted branch and patching surviving fixes directly on the default
  branch**. For a paused or cap-exhausted task, summarize the remaining state
  plainly in chat (pointing to the committed run report for verbatim details;
  on stalled, cap-exhausted, or stop-loss escalations, also summarize
  cumulative deliverable growth from `sinan-report round --base` and any
  newly introduced failure class when relevant, noting when the machinery's
  cost exceeds the task's value so abandoning the branch and withdrawing the
  todo stays available) and present **two plain-English choices** tailored to the
  task's state, verdict, and merge authority (keep internal mode names out of
  chat unless asked; a full extra round or plan change stays available on user
  request):
  - **When findings remain open:**
    1. **Fix the remaining gaps on the branch**, then continue the batch — match
       both scope and clean-pass outcome to this task:
       - *Scope:* when the branch qualifies for the narrow closeout rule below,
         say it will apply and verify only the listed items; otherwise say it
         will run another full review-fix pass to resolve the remaining issues.
       - *Clean-pass outcome:* with active merge authority — merge locally into
         `<default-branch>` without pushing; when merge authority is opted out —
         leave the branch ready without merging.
    2. **Merge as-is and file follow-ups, or leave paused**, then move on —
       when the branch qualifies for the as-is landing rule below, offer to
       merge locally into `<default-branch>` as-is without pushing and file the
       remaining non-regression findings as follow-up todos; otherwise, offer to
       leave the branch paused without merging, keeping open defects on the
       paused branch.
  - **When verification-only cap exhaustion holds** (`MERGEABLE` with zero
    actionable findings, but the final round's non-trivial fixes still need
    review verification — distinct from a verified clean pass):
    1. **Run one final verification pass on the last round's fixes**, then
       continue the batch — state the same clean-pass outcome per resolved merge
       authority above (merge locally without pushing when active, or leave
       ready when opted out).
    2. **Leave the branch paused without merging**, then move on.
  - **When `sinan-run` §3.5's mechanism/trust-boundary stop-loss triggered**
    (whether returned as `blocked` within the resolved soft cap, default rounds
    1–3, or caught before granting a post-soft-cap round up to the resolved hard
    cap, default rounds 4–6, or when cumulative machinery exceeds the task's
    value): instead
    of the standard two-choice cap-exhausted prompt above, summarize the pivot,
    cumulative deliverable growth (from `sinan-report round --base`), and any
    newly introduced failure class in plain English, and offer to:
    1. **Abandon the branch and withdraw the todo** (`sinan-todo-close`
       withdrawal when the machinery's cost exceeds the task's value), then
       move on.
    2. **Narrow scope or revert to a simpler mechanism** on the branch.
    3. **Approve the heavier mechanism** and continue on the branch.
  Internally:
  - For **open-findings choice 1**, record the user-granted continuation in the
    batch record (advancing sequentially to `(i+1)/N` when the existing cap `N`
    still has room, `i < N`, or raising the cap to `(N+1)/(N+1)` only when
    `i == N`), then resume the child — or launch a fresh continuation child per
    §6 — to execute `run-report.md`'s **Continuation on an existing branch**
    procedure: when the branch is `MERGEABLE` with a small, localized tail (for
    example, at most 5 concrete findings) and zero recent regressions, run a
    **branch-side surgical closeout** (restricted surgical fixer iteration plus
    1 delta-focused closing reviewer per `sinan-run` §4 and
    `review-angles.md`); otherwise (e.g., a larger, dispersed, regressed, or
    `NOT MERGEABLE` tail, or on user request), run a **full extra round**
    (unrestricted fixer scope + cumulative review). In both cases, land under
    §5's **Clean pass** procedure above (`sinan-land` or `landing-squash.md`
    when merge authority is active, or handing off unmerged when opted out) only
    on a clean pass; if any
    actionable findings still survive, re-finalize and escalate to the user
    rather than auto-chaining another round (including `sinan-run` §3.6's
    automatic defense-only test-fix pass).
  - For **verification-only choice 1**, record the user-granted continuation in
    the batch record (`(i+1)/N` when `i < N`, or raising the cap to
    `(N+1)/(N+1)` only when `i == N`) and resume the child (or launch a fresh
    continuation child per §6) to run a **closing verification round** via
    `run-report.md`'s **Continuation on an existing branch** procedure plus 1
    delta-focused closing reviewer (`review-angles.md`), landing under §5's
    **Clean pass** procedure above only on a clean pass, and otherwise
    re-finalizing and escalating to the user without auto-chaining another
    round.
  - Handle a user-requested **plan change**, **stop-loss resolution** (abandon
    the branch and withdraw the todo via `sinan-todo-close` from the primary
    checkout on `<default-branch>`, or record the user-approved narrowed scope
    or heavier mechanism in the batch record (reconciling any dropped or split
    tracker `Done when` criterion per `run-report.md` step 2) and resume the
    child — or launch a
    fresh continuation child per §6 carrying that approved scope/mechanism in
    `handoff.md`'s `Continuation` field — to run a `full extra round` via
    `run-report.md`'s **Continuation on an existing branch** procedure,
    persisting that authorization in the reopened run report and builder brief
    so the builder does not re-trigger the same stop-loss), or
    **choice 2** (for open findings:
    local as-is landing plus filing eligible surviving non-regression findings
    is allowed **only** when the branch is `MERGEABLE`, has active merge
    authority, **and has no open regressions**; whenever any open regression
    exists — or when merge authority is opted out or the branch is `NOT
    MERGEABLE`, and always on verification-only choice 2 — leave the branch
    paused without merging, keeping open defects on the paused branch and never
    filing regressions per `sinan-run` §3.5 Rule 1).

The next child launches only after the previous task is closed or with the
user.

## 6. Resume

Re-invoked with the same IDs, read the newest batch record whose selection is
the same and keep its grants (treat a pre-upgrade legacy saved grant
`default local-only (sinan-run-batch)` as equivalent to `local-only (default)`,
with local-only merge authority active) — except that a current `--no-land`
opt-out always takes precedence over a saved merge grant, and a current `--land`
override supersedes any saved local-only opt-out (whether saved from `--no-land`
or `Auto-land: off`) for remaining work (append and commit the updated authority
before landing anything); a different selection is a new batch. The
lifecycle check below applies before dispatch on **every invocation**, even
without a batch record. Search the default branch's committed `Run reports`
directory for reports of this exact todo ID (normally `*~todo-<id>.md`), and
its first-parent merge history for `Merge branch '<type>/todo-<id>'`. Include
the batch-record path when present. Inspect candidate reports and merges to
establish that they concern this task and carry its implementation; a report
can be an unfinished skeleton, and a merge subject alone is not proof. A
report can establish a squash or forge landing; an older merge can establish
a landing without a report. Conflicting or incomplete evidence goes to the
user, never to another child. Then per task:

- `resolve` answers `state=closed` — skip it.
- `resolve` answers `state=withdrawn` (on a saved batch record matched in §1) —
  report it as withdrawn (citing what `resolve` said) and skip it (never land or
  dispatch it), preserving that batch record's grants (subject to `--land` /
  `--no-land` above) for the remaining tasks.
- Open, with a proven landing on the default branch — never land or dispatch
  it again. Verify its Done-when through `sinan-todo-close`; unmet criteria go
  to the user. A branch or worktree it left is cleaned up first — resolving any
  live worktree locally via `git worktree list --porcelain` rather than reading
  host paths from the batch record — where the default contains the
  branch (`git merge-base --is-ancestor`), by re-running `sinan-land <branch>
  [--worktree <path>]`, pure cleanup there; after a squash, by
  `landing-squash.md`'s user-approved cleanup — and whatever remains is named
  to the user. Then `sinan-todo-close` it.
- Open, and a `<type>/todo-<id>` branch exists (`git branch --list
  '*/todo-<id>'`) — in flight — or the batch record shows it committed for
  landing: stop and hand it to the user, **unless** the user explicitly
  approved a branch-side surgical closeout, closing verification round, or full
  extra round on that existing branch. On an explicit continuation grant, record the grant (including any
  user-approved stop-loss narrowed scope or heavier mechanism, preserving
  supervisor merge authority and any current `--land` / `--no-land` override) in the batch
  record on the default branch, then resolve any live worktree locally via `git
  worktree list --porcelain` and fill `handoff.md`'s `Continuation` field
  (carrying any approved scope/mechanism decision for `full extra round` so the
  child persists it in the reopened run report and passes it into the builder
  brief) so the child follows `run-report.md`'s **Continuation on an existing
  branch** procedure (validating actors against the saved `## Provenance` block
  and reopening/committing the report to `in progress` without re-running
  `sinan-preflight`). Otherwise `sinan-preflight` refuses a branch that already
  exists, and a recorded landing these facts cannot prove is never dispatched
  again.
- No prior-work evidence — untouched; dispatch it.

## 7. Final report

Three lists: **completed** (merge SHA, run report, closed entry), **blocked**
(the reason, the branch, its run report) and **untouched** (not reached, or
waiting on a prerequisite). Link only evidence that exists, and say plainly
that the completed work sits unpushed on the local default branch. Commit the
batch record's last revision.
