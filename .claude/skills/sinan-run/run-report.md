# The run report — lifecycle and convergence instruments

Read at §2, once the branch exists and before the Builder is dispatched, and
again at the exit step. This is the report's own methodology: what the
skeleton becomes, which measurements go in it, and which of them a script
settles. It changes nothing about the loop's gates, the evidence bar,
adjudication, landing, or the `Sinan-*` trailers.

`sinan-report` owns the facts a command can settle — round metrics, trailer
validation and roll-up, the final mechanical checks. Everything below that
calls for judgement is the orchestrator's and stays here.

## Lifecycle

**At branch creation, before Builder dispatch.** Write the document
`sinan-preflight` printed at §1, unchanged (its header already carries the
resolved `**Landing authority:**` line — `local-only (default)`, `local-only
(Auto-land: on)`, `local-only (--land)`, `opted out (Auto-land: off)`, `opted
out (--no-land)`, or `pr (user-approved)` — so a resumed session never loses
`Auto-land` or `--land`/`--no-land`), to its `Run report:` path and commit it. `mkdir -p` the directory first — preflight validates the path but
creates nothing. Never name the file yourself. This early docs commit makes
the report durable even if a long orchestrator context ends before final
synthesis.

**At the end of each adjudicated round (§3.5, when another round follows).**
Checkpoint the round in place in that same file and commit it
(`Sinan-Role: orchestrator`, carrying the full `Sinan-*` block) before
dispatching the next round's Builder:

- Fill `**Task:**`, `**Iteration cap:**`, and `## Acceptance contract` on round
  1 if still placeholders.
- Keep `**Status:** in progress — round <i>/<N> adjudicated` (the `in progress`
  prefix ensures `sinan-report check` and `sinan-land --report` still refuse
  premature landing).
- Under `## Iterations`, append the round's tip SHA, objective gate outcome,
  review scope (`cumulative` or `delta`), remaining rounds (soft cap / hard
  cap), whether `sinan-run` §3.6's single automatic defense-only test-fix pass
  has been used for this branch, and — for any autonomous post-soft-cap grant
  (default rounds 4–6) — the
  continuation basis that authorized it (convergence evidence under §3.6 item 4,
  or the single automatic defense-only test-fix pass under §3.6 item 2).
- Under `## Findings history`, record each finding's disposition (`fixed`,
  `accepted -> fix-here`, `filed / deferred`, `declined as accepted bound` with
  reason, or `dismissed` with reason) and the open findings carried into round
  `i+1`.
- Under `## Cost`, append the round's row from `sinan-report round`.

**Resuming a checkpointed branch.** After a crash, compaction, or quota stop,
read the committed report at the branch tip to recover settled findings, open
findings for the next Builder, remaining cap, `**Landing authority:**` (so
`Auto-land: off` and `--land`/`--no-land` survive resume), and the
`## Provenance` trailer block.
Never re-run `sinan-preflight` on an existing branch; continue from the next
round in place.

**At the exit state, clean pass or N exhausted.** Finalize that same file —
changing `**Status:**` off `in progress`, filling the provenance roll-up and
final measurements — and commit it on the branch before calling `sinan-land
--report <report>` (or beside the surviving branch on N exhausted). After
landing, an optional docs-only commit on the default branch may record the
merge SHA and PR URL under `## Landing`.

**Continuation on an existing branch (user-granted cap raise or surgical
closeout).** Whenever the user grants an extra round (`branch-side surgical
closeout`, `full extra round`, or `closing verification round`) after a
paused, cap-exhausted, or stalled exit, follow this single transition
procedure — never re-run `sinan-preflight` on an existing branch:

1. **Validate actors against `## Provenance`.** Confirm current orchestrator,
   Builder, and Reviewer selections match the report's saved `## Provenance`
   actor block before dispatching. If a role binding changed since the prior
   round, do not mix unverified actors: either align back to the saved block or
   explicitly establish and availability-probe a validated new binding epoch
   (adding a dated row to `## Actors` and a new epoch block per
   `## Filling the skeleton`, validating provenance per epoch).
2. **Reopen and commit the report before dispatching the fixer or closing
   reviewer.** Revise the same report **in place** — changing `**Status:**`
   back to `in progress — round <N+1>/<N+1> continuation` when the current cap
   `N` is already spent (`i == N`, recording the user-granted `(N+1)/(N+1)` cap
   raise so commit trailers never exceed their denominator), or `in progress —
   round <i+1>/<N> continuation` when the existing cap `N` still has room
   (`i < N`, advancing sequentially without skipping round numbers — e.g.,
   resuming an early pause at `1/3` continues at `2/3`). That `in progress`
   prefix ensures `sinan-report check` and `sinan-land --report` refuse
   premature landing if this round is interrupted. Record the active iteration
   and cap, the continuation mode (`branch-side surgical closeout | full extra
   round | closing verification round` — use `full extra round` when continuing
   after a §3.5 stop-loss decision), the active `**Landing authority:**`
   (honoring any current `--no-land` or explicit plain-English opt-out, or
   explicit `--land` override on local-only runs), any user-approved narrowed scope
   or heavier mechanism decision (passed into the builder brief and treated as
   part of the updated active contract for §3.3 review, §3.5 adjudication, and
   §3.5 stop-loss checks so the approved mechanism does not re-trigger the same
   stop-loss while any further unapproved pivot still triggers it), and either
   the open findings carried forward, `none — verification only`, or `none —
   stop-loss scope approved` — and commit that reopened report
   (`Sinan-Role: orchestrator`) on the branch before dispatching the fixer or
   closing reviewer. When narrowing scope on a tracker entry, either preserve
   every original `Done when` criterion or — when the user explicitly authorizes
   dropping or splitting a `Done when` criterion — reconcile the tracker entry's
   `Done when` according to landing mode (never leave un-updated `Done when`
   criteria that `sinan-todo-close` will refuse to close): on a normal
   `sinan-land` landing (local-only `Publication: none`, or normal `Publication:
   pr` local merge + push per `publication-pr.md`), update the tracker entry's
   `Done when` (and file any deferred portion via `sinan-todo-add`) on
   `<default-branch>` from the primary checkout before closing with
   `sinan-todo-close` (for `Publication: pr`, carry the update on the PR branch
   or apply it on `<default-branch>` after `sinan-land` merges locally and push
   with `<default-branch>`); on a forge-squash landing (`landing-squash.md`),
   never commit the tracker amendment onto local `<default-branch>` before the
   forge squash (which would diverge local `<default-branch>` from
   `origin/<default-branch>` and cause `sinan-land-squash` to refuse cleanup) —
   either include the user-authorized `Done when` update on the PR branch so it
   lands with the forge squash, or apply the update (and any deferred
   `sinan-todo-add`) and close with `sinan-todo-close` only after
   `sinan-land-squash` fast-forwards local `<default-branch>` to
   `origin/<default-branch>`.
3. **Preserve clean-pass exit and landing rules.** After the continuation round
   finishes, return to §4's standard Clean pass landing procedure (following its
   resolved landing authority, `sinan-land`, `landing-squash.md`,
   `Publication: pr`, and `sinan-run-batch` supervisor ownership) only on a clean pass; if actionable
   findings still survive, re-finalize and take §4's cap-exhausted exit without
   auto-chaining another round (including `sinan-run` §3.6's automatic
   defense-only test-fix pass).

Keep the path that report already has: preflight is §1's gate on a branch that
does not yet exist, and it refuses to run again once §2 has created it.

Write the path in backticks wherever *else* it lands in Markdown: the slug's
`~` reads as strikethrough unfenced.

A report's default home is `.sinan/runs/` — the host's `Run reports` binding
overrides it, and `sinan-preflight` resolves both; lessons are about the host
and default to its docs. Convergence measurements and ordinary narrative prose
never gate landing, while the committed report's finalized state and host-path
hygiene (`--report`) do: `sinan-land` refuses an absent, still-`in progress`,
or host-path-leaking report before touching the default branch.

**Repo-portable records (no host-local paths or session UUIDs).** Committed run
reports and batch records must stay repository-portable: omit host-local
absolute paths (`$HOME`, primary checkout or worktree paths, agent scratch or
temporary verdict file paths, and expanded `--repo`/`--worktree`/`--message-file`
absolute arguments — use repo-relative paths or placeholders like
`<primary-checkout>` and `<verdict>`) and omit local session or conversation
UUIDs. Before committing any report or batch-record revision, run:

```bash
.sinan/bin/sinan-report hygiene --repo <checkout> --file <report-path>
```

where `<checkout>` is the worktree or checkout holding the edited file (never
`<primary-checkout>` with a repo-relative path that only exists on the worktree
branch). `sinan-report hygiene` checks recognizable host-local path and local
session UUID patterns without requiring finalized status (so it works on `in
progress` checkpoints and batch records); `sinan-report check` runs the same
guard on the committed report, and `sinan-land --report` additionally enforces
the exact `--message-file` path and caller-supplied checkout/worktree roots at
landing.

**Commit ranges.** For every run, `<base>` is the skeleton's `Base:` ref, and `<merge-base>`
is `git merge-base <base> <branch>`. No round starts before that boundary:
local default-branch commits already present at launch are not this task's
work. `<import-ref>` is `refs/remotes/origin/<default-branch>` when that
tracking ref exists, otherwise `<base>`. Pass it as `sinan-report`'s `--default-branch` so
commits imported by a §2 sync remain excluded even when the local default has
not moved. The range boundary and the import ref serve different purposes.

## Filling the skeleton

- `## What this run measured about the loop` — measure the loop's own design
  compared with earlier reports, never this run alone. Record
  `sinan-lessons-recall`'s outcome here: `lessons=off` (not run),
  `Nothing recorded bears on this.`, or one line per injected lesson naming its
  file path and fate — `heeded`, `irrelevant`, or `contradicted` (amended at
  §6).
- `## Proposed improvements` — flag any proposal that contradicts existing
  skill text.
- `## Landing` — for `pr`, the pull request number and URL.
- `## Actors` — kept **verbatim**; a binding that changes mid-run adds a row
  naming the iteration it took effect. The table is the one place this
  configuration lives in the report: never fold it into a cost-table column, a
  "Mode" line, or prose.
- `## Provenance` — the roll-up goes under the skeleton's own heading, below
  the emitted fence, which stays as the record of the block every commit took
  its trailers from. A finished report has one provenance section and the
  skeleton is still written unchanged. The roll-up must agree with the Actors
  table.

Render the roll-up rather than transcribing trailers by hand, and let the same
call prove the branch carries the block preflight printed:

```bash
.sinan/bin/sinan-report provenance --repo <primary-checkout> \
  --range <merge-base>..<branch> --default-branch <import-ref> \
  [--expect-file <the saved skeleton>]
```

`--default-branch` is how it tells a §2 sync's imported commits from the
branch's own: an untrailered commit the default branch already carries is an
import, and any other is a builder that lost the block.

`--expect-file` holds the branch to one block. When a binding changed mid-run
— the state the Actors row above records — the report carries one block per
epoch, and passing the whole report is refused by name rather than resolved by
taking whichever block came last. Run it once per epoch instead, `--range`
spanning that epoch's own commits and `--expect-file` a file holding only its
block; the whole-range call without `--expect-file` still renders the roll-up
and still validates every field.

It groups by `Sinan-Iteration` — the trailer identifies the iteration, never
the commit count — and reports a missing, empty, or malformed field, including
a numerator past its own denominator. A final reviewer whose zero-findings
pass produced no commit has no iteration of its own: add that line by hand,
because no commit records it.

**The skeleton commit, and every later report or docs commit the orchestrator
makes itself, carries `Sinan-Role: orchestrator`** (design decision 14).
Use `Sinan-Iteration: 0/<N>` before the first build and the current iteration
thereafter. Keep all actor fields. The `worker | fixer` placeholder applies
only to builder commits. `provenance` groups orchestrator commits separately
and never counts them as rounds.

Agent token counts come from harness notifications or adapter metadata and are
approximate: record each agent's first-notification value and move on.

## The cost table and its four convergence instruments

The table records wall clock per phase, tokens per agent, rounds, and suite
runs, and carries four per-iteration convergence instruments, one row per
round. Two are read from git and two are counted from the round's findings:

```bash
# Pass the branch's launch fork point (the `<base>` commit SHA the branch forked
# from at §2 — recorded once, never re-derived from a moving local default branch
# after a concurrent sync) as `--base`; `sinan-report round` automatically
# advances past synced `<import-ref>` commits relative to `<round-end>`.
.sinan/bin/sinan-report round --repo <primary-checkout> \
  --from <round-start> --to <round-end> \
  --default-branch <import-ref> \
  --base <merge-base> \
  --report "<Run report path from the skeleton>" \
  [--entry-files <the entry's Files>] [--previous-files <last round's set>] \
  [--tag 'target: …' --tag 'reach: …' ...]
```

- **net diff delta** and **file-set widening** — the two git instruments in the
  cost table, scoped to the round's **own** commits (`--not <default-branch>`)
  so a mid-run §2 sync is never scored as this round's work. Pass the exact
  `--report` path on both calls to exclude it from round and cumulative file
  metrics. Other files in its directory still count. A `--entry-files`
  or `--previous-files` item ending in `/` covers every path under it, so an
  entry that named a directory is not reported back to itself as widening.
- **defensive share** — of **every finding the round produced**, the fraction
  tagged `target: defense-of-deliverable` (§3.3). The script counts the tags
  and refuses one outside the vocabulary; which tag a finding deserves is never
  its question.
- **contract-case share** — of **the findings §3.5 accepted** (§3.5's word),
  the fraction tagged `reach: contract-case` (§3.3). Routing
  does not move it, promotion included; dismissing does — read it beside the
  reasons §3.5 recorded.

**Supplementary per-file and cumulative breakdowns** (recorded in round
checkpoints and escalation summaries alongside the four cost-table instruments,
never as a fifth cost-table column): `sinan-report round` prints a host-agnostic
per-file numstat breakdown directly below `net diff delta`, and passing the
branch's launch fork point (the `<base>` commit SHA forked at §2 — recorded
once, never re-derived from a moving local default branch after a concurrent
sync) as `--base` additionally prints the branch's true net `cumulative delta`
and its per-file breakdown — netting out add-then-delete edits across rounds,
keeping rename-aware counts, and automatically advancing past synced
`<import-ref>` commits relative to `<round-end>` (handling divergent
local/remote syncs via `merge-tree` without charging unpushed local commits or
upstream imports) — without language-specific path heuristics, so deliverable
complexity growth stays visible independently of test growth and informs
`sinan-run` §3.5 / §4's stop-loss check. If `sinan-report round --base` refuses
on a conflicting or ambiguous divergent baseline, re-run `sinan-report round` without
`--base` for the round's own delta and record the refusal message verbatim in
the checkpoint or handoff rather than blocking escalation.

The populations differ, so the moment does: run the command twice. **As the
round closes, before §3.5 adjudicates**, pass a `target:` tag per finding
produced — the git instruments and the defensive share are what §3.5 and §3.6
weigh. **Once §3.5 has accepted**, pass a `reach:` tag per accepted finding;
that run's contract-case share is the one the cost row carries, and the final
revision transcribes both.

Past round 1, a delta that grows or a file set that widens is a round building
rather than converging, a share trending defensive is the loop reviewing its
own guards, and a contract-case share that falls is the loop drifting off the
task's own subject. They are instruments, not thresholds: prose rounds
legitimately trend differently from code rounds, and none of the four refuses
anything.

## Proposals leave the report

A report is a record, not a queue. Only proposals that clear `sinan-run` §3.5's
tracker-worthiness bar belong in the tracker (`sinan-todo-add`). Findings
declined as accepted bounds under §3.5 stay solely in `## Findings history`
with their reason — never carried as deferred tracker entries or filed into the
tracker. When the run is not permitted to write the tracker — a concurrent loop
owns the default branch, or the run's charter forbids landing — accepted
tracker-worthy proposals ride in the committed report explicitly marked as
deferred tracker entries, and moving them into the tracker becomes a named step
of the eventual landing. Whenever accepted proposals or deferred tracker entries
are filed into the tracker, follow `sinan-todo-add` and `sinan-run-batch` §5's
deferred-entry deduplication/extension and same-run grouping rule. Deferral is
sanctioned; an accepted tracker-worthy proposal with no next owner is not.

## Before the final response

**Commit the report** (and any lessons files) — on the default branch once the
loop has landed, or beside the surviving branch when it did not. An
uncommitted report is invisible to every future session. A commit touching only
the bound `Run reports` directory is the report-only movement `sinan-run` §3.2
exempts from verdict invalidation; any commit adding lessons or other files
outside `<run-reports-dir>` does not qualify for reuse.

After any branch mutation and before sending the final response, verify
mechanically that the expected report file exists, that it is committed at the
tip of the branch that now holds it, and that the tree it was read from is
clean:

```bash
.sinan/bin/sinan-report check --repo <primary-checkout> --branch <ref> \
  --report <the report's path> --tree <checkout>
```

`--branch` and `--tree` name where the report lives **now**, which differs by
state:

- **before landing** — the loop branch and its worktree;
- **after landing** — the default branch and the primary checkout. `sinan-land`
  deletes the loop branch and the worktree, so naming either here fails on a
  ref that no longer exists; their absence is the landing having finished, not
  a check to make.

A nonzero exit names which check failed. Finish the report and commit it, or
explicitly report that hard failure; never silently end with only an in-chat
summary.
