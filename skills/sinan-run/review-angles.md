# Review angles and the reviewer brief

Read at §3.3, each round, before dispatching reviewers. This is how a round's
fan-out is chosen and what each brief must carry. It changes nothing about the
evidence bar, reviewer isolation, adjudication, or the loop's gates — §3.3
states those and this file assumes them.

The reviewer's standing behaviour is in its own role definition: independent
rebuilds, mutation discipline, `sinan-clone` for a mutable copy,
workspace-anchored paths, no parking, the final-round rule, and the
inline-verdict rule. Never
restate those in a brief; carry only what the definition cannot know.

## Two degenerate reviewers

Always-finds-something burns N on nitpicks — enforce the failure-scenario bar.
Finds-nothing-on-pass-1 is suspicious for a non-trivial diff — check that it
actually cited the acceptance criteria before accepting the verdict.

## Threat model and proportion

Adversarial review tests the deliverable against realistic host states and the
acceptance contract (`Done when`), not an arbitrary hostile-filesystem threat
model. Do not file findings that rely on out-of-contract tool flags, non-default
linter rule sets or future target versions the contract does not name, or
hostile local setups the host does not target (such as FIFO files replacing git
refs, closed stdout paired with `/dev/full`, synthetic Markdown decoys inside
prose examples, or adversarial Python AST tricks against a shell test guard).
Keep test guards proportional to the invariant they check — never demand a
general-purpose parser or static analyzer inside a test script.

## Concurrency

The reviewers are read-only in the shared worktree — mutation work happens in
a `.sinan/bin/sinan-clone` copy — so the parallel-work cautions about
overlapping files do not apply to them. Concurrency does contend on the host,
though, not just the token budget: treat a suite failure under heavy
concurrent load as contention until it reproduces alone, and stagger
full-suite runs rather than letting every agent launch one.

## The angles

Adapt them to the task. Defaults:

- **(a) state-space differential** against the parent
- **(b) call-site and integration tracing** — does the change's stated
  rationale survive contact with its callers?
- **(c) test quality** — mutation-test the changed logic and verify each new
  regression test fails on the version it guards. Where the contract requires
  an exact result, try a plausible substitute a weak assertion would accept
  (e.g. `None` for `False` or a different exception type).
- **(d) policy and convention** — the repository's standing rules, and any
  documentation the change should have updated
- **(e) claims verification**, *whenever the diff touches contract prose* — not
  on every diff, or it dilutes the core angles: re-derive every number and
  categorical claim the branch's own prose asserts, and construct the
  counterexample that would falsify it. Re-derive a count from the things the
  sentence names — what actually reaches the thing it is about — not from the
  lines or tokens a command prints when those are not those things. Where the
  host pins prose with grep
  anchors, a match proves only that the pinned text is still present — never
  structure, semantics, or the absence of an appended contradiction. A finding
  that an anchor fails to defend those restates that bound rather than
  reporting a defect, in every host: the bound is a property of grep, not of a
  policy the host may or may not have written.
- **(f) black-box acceptance**, *whenever the diff changes an observable CLI,
  API, script, or UI surface* — not on pure prose or internal refactors: work
  outside-in from the acceptance contract (`Done when`) in a
  `.sinan/bin/sinan-clone` copy, exercising the real deliverable as an external
  caller (flags, pipes, exit codes, non-repo working directories, real flows)
  rather than trusting the branch's unit tests or mocks. Catches boundary,
  packaging, path, and exit-code failures that green mocked suites hide.

**The angle count is a ceiling, not a default, and it tracks the iteration's
delta, not the cumulative branch diff.** Taper the fan-out as rounds settle —
overlap between angles rises as the reviewed diff shrinks. Reserve heavy
differential-harness `(a)` and mutation-testing `(c)` angles chiefly for
binding-class or high-risk logic changes; on routine, bounded changes, prefer
direct contract and targeted-test verification rather than spawning separate
differential and mutation sweeps. Cut the test-quality angle last when it
applies. When the tail turns doc-heavy, (e) outranks (c): that ranking holds
while the rounds stay code-heavy, and in later rounds whose open findings are
sentences, not logic, claims verification out-earns mutation. A diff with no
branching logic gets no mutation pass at all.

**Closing rounds, localized fixer rounds, late low-churn rounds, and surgical closeouts (design
decision 27):**
- On a closing verification round or a user-granted **branch-side surgical
  closeout** (`sinan-run` §4) — or on `sinan-run` §3.6's single automatic
  defense-only test-fix pass — taper to **1 single reviewer** focused primarily
  on the **last build iteration's delta** — `git diff
  <last-build-parent>..<last-build-tip> -- . ':!<run-report-path>'` (from the
  parent of that build iteration's first `worker`/`fixer` commit to its final
  `worker`/`fixer` commit, never an orchestrator checkpoint commit or the run
  report itself) — and the call sites or sections its fixes touch (using
  `<merge-base>..<branch>` excluding `<run-report-path>` as context only for
  touched paths rather than launching a fresh multi-reviewer cold audit of
  untouched regions of a large branch).
- On **round 2+ when the latest build is a localized fix** (scoped fixes to
  prior findings with no new behavioral surface) — and on **round 5+ following
  a zero-regression round** (excluding a user-granted **full extra round**,
  which keeps standard cumulative review) — also taper to **1 single reviewer**,
  delta-focused by default — **expanding to broader cumulative inspection
  whenever the latest build changes a cross-module invariant, introduces a new
  behavioral surface, or materially widens scope**. Record the review scope
  (`cumulative` or `delta`) alongside each round's finding counts in the run
  report (`run-report.md`).
- Reviewer blindness to builder reasoning, plans, self-assessment, and recalled
  lessons stays unchanged.

On a rewrite-shaped diff — deletions rivaling insertions in prose, contracts,
or configuration — angle (a)'s analogue is a **rule-set differential**:
enumerate the normative rules in parent and branch and diff the sets. The
dominant defect class there is the silently dropped rule, and the worker's own
preservation check must use a method *different* from the one the worker used
— a check built to confirm a belief can fail to fail.

## What every brief carries

- **the angle** and any relevant contract boundaries. Before dismissing an
  out-of-scope failure, try the nearest in-scope variant that takes the same
  path (e.g. reverse the sign or test the inclusive endpoint).
- From round 2 on, **the settled findings** — verify those fixes
  are real and complete, hunt for what they missed, do not re-report them;
- **whether this is the final round** — the reviewer definitions carry a rule
  that fires only when told;
- **the three tags every finding must state** — `target: deliverable |
  defense-of-deliverable` (is the defect in the work, or in the pins, guards,
  and harness earlier rounds built around it?), `route: fix-here |
  tracker-candidate` (must it land on this branch, or is it real work the loop
  should file rather than do?), and `reach: contract-case | adjacent |
  peripheral`, which §3.5 sorts on — distance from the acceptance contract
  (the entry's Done-when, or a free-text task's accepted criteria), exactly
  one fitting: **contract-case**, the reproduction goes through a
  contract case, which the finding names; **adjacent**, no contract case
  reproduces it but the failing path is one the task statement names;
  **peripheral**, neither. Only the first names a case, the other two `none` —
  evidence, not a fourth tag. Say whether the parent commit (`<merge-base>`,
  never `<last-build-parent>`, which answers only iteration-regression
  telemetry) is clean — `yes` if the branch regressed deliverable behaviour or
  a pre-existing guard that passed at `<merge-base>`, `no` if it fails there
  too, `new-defense` if the finding is solely in a newly added
  `defense-of-deliverable` test harness that did not exist at `<merge-base>`,
  or `unchecked` if you did not run it. Classify; §3.5 disposes;
- **the in-scope-deferral check**, carrying the entries this run has filed or
  handed to §7's deferred-entries step — the orchestrator holds that list and
  neither the diff nor the task statement contains it, so paste it, or say
  there is none.
  An entry whose content falls inside the task statement is a finding, not a deferral.
  Only in-scope content: recording what is out of scope is the tracker's
  purpose, never a defect;
- **the workspace or clone path** its anchoring rule names. In fixtures,
  wrap every `.sinan/bin/*` call in `(cd "$H" && …)`, where `$H` is the
  fixture repository: an absolute script path and `git -C` on another command
  do not set that script's working directory. Also require
  `PYTHONDONTWRITEBYTECODE=1` on any probe that *imports* a `bin/` script rather
  than executing it — import-time caching writes `bin/__pycache__/` into the
  shared worktree before the script's own guard runs, and that write dirties
  the tree for every other reviewer.
