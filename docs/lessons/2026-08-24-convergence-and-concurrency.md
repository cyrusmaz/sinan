# Review convergence and shared-tree concurrency — 2026-08-24

## Context: PR #24 (loop-land, rounds 1–6), PR #32 (first self-hosted run), and three concurrency incidents in one day

### 1. Review rounds diverged because each fix round rewrote the artifact under review

`bin/loop-land` went 147 → 527 lines across three review rounds; each "close
the findings" commit churned 200–400 lines of the script, so every round
reviewed 30–70% new code and found new defects in it. Round 4 returned more
findings (32) than round 1 (15). The mechanism: findings about unhandled git
states were answered with **handlers** (new code paths, each with its own
edge cases) instead of **refusals** (one-line named stops), so the state
space grew faster than review drained it. After cutting to refusals-only and
a single mode, round 5 halved to 16 findings, none against the approach, and
round 6 closed.

**Kind:** agent process failure · cross-session recall

**Mitigation:** For any guard/sequencer script, **freeze the state table
first** (every state → proceed or refuse-by-name), answer review findings
with refusals unless the finding is "a sanctioned path behaves wrongly", and
treat rising per-round churn of the artifact itself as the divergence alarm —
stop and cut scope, do not schedule round N+1.

### 2. When findings target the defense instead of the deliverable, the loop has hit a bound

Three instances in the measured record: the 0954 run (findings against the
check being built), PR #24 round 4 (10 of 32 findings in the landing modes),
PR #32 rounds 2–3 (findings against the grep pins, with mutant X3 *proving*
no pin scheme survives an appended contradiction). In each case another
round could only sample the defense's unbounded false-negative surface, not
drain it.

**Kind:** cross-session recall

**Mitigation:** Classify each accepted finding as *deliverable* or
*defense-of-deliverable*. When defense findings predominate, exit and record
the bound instead of raising N. Standing records: issue #25 comment (tell
A2-c, awaiting §3.6 absorption), design decision 12's 2026-08-24 amendment,
AGENTS.md "Prose anchors in the harness".

### 3. `install.sh` silently preserves locally-modified tracked destinations

Sequence that bit: edit `skills/` → `./install.sh .` (copies now modified,
uncommitted) → edit `skills/` again → `./install.sh .` again — the second
run **kept the stale copies**, because the installer deliberately refuses to
overwrite a tracked destination that carries local modifications. The drift
was committed unnoticed and became PR #24's round-5 blocker: a red
deploy-sync gate at PR head, with the gate numbers in the PR comment measured
on the pre-drift tree.

**Kind:** world surprise · agent process failure

**Mitigation:** After **every** source edit under `skills/`, `agents/`, or
`bin/`, re-run `./install.sh .` and verify mechanically —
`diff -r skills/ .claude/skills/` (and `.agents/`) — before trusting
anything; commit the synced copies before editing source again. The gate run
must be the last act before push, on the final tree
(`.loopkit/todo/20260824-gate-snapshot-of-a-commit.md` retires the
discipline into a script).

### 4. Nobody held the "is this still worth it?" budget, because that question cannot be delegated

Every individually-correct review finding was accepted and fixed for three
rounds while the artifact tripled, because reviewers asked "is this
correct?" and no actor asked "is this worth 527 lines?" — a value judgment,
not a correctness one. Correctness pressure ratchets one way; an AI reviewer
told to find errors will find them forever and will never volunteer that the
artifact has outgrown its purpose. The owner's inability to explain the
artifact back was the earliest true signal and outranked every green gate.

**Kind:** agent process failure (orchestration) · cross-session recall

**Mitigation:** Put a **comprehension gate** beside the review gate: before
authorizing round N+1 on any artifact, the owner (or orchestrator, on the
owner's behalf) restates what the artifact does in a few sentences; failure
to restate is a scope-cut trigger, not a documentation task. Weigh
standing dissent before implementing (issue #14's "reasonable to leave as
prose indefinitely" was on record and never weighed against #22's "biggest
win" — surface such conflicts to the owner as a decision, per AGENTS.md's
weigh-before-not-justify-after rule).
