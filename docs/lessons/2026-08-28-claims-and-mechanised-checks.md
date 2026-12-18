# Claims, and what breaks when a judgment becomes a program — 2026-08-28

## Context: the `loop-run` on `20260827-loop-run-contract-compaction-and-report-tooling` — four iterations, three review rounds, 35 finding groups, landed at `a3c81ad`. These are the findings that survived a round, split two reviewers, or cost a round to reproduce; the round-1 builder's own discoveries are in `2026-08-27-contract-compaction.md`.

### 1. A `%(trailers:...)` line count is not a commit count, and the blank-line count is not the untrailered count either

Deriving "how many commits carry `Loop-Role: orchestrator`" as a share, a
reviewer ran `git log <rev> --format='%(trailers:key=Loop-Role,valueonly)' |
sort | uniq -c` and read the output as 627 total commits with 460 untrailered.
Both numbers are artefacts. The real commit count is **460**
(`git rev-list --count`), and the format emits a **value line plus a trailing
blank** for a commit that has the trailer and **one blank** for a commit that
does not — so 167 trailered + 293 untrailered gives 167×2 + 293 = **627 lines**,
of which **460 are blank**. The blank count coincidentally equals the total
commit count, which is what makes the mistake so easy to keep: whichever of the
two numbers you reach for, it looks like it means something. The reviewer's
percentage was 6.4% where the truth is 8.7%, inside evidence that was otherwise
correct and was being used to refute someone else's false number.

**Kind:** world surprise; agent process failure

**Mitigation:** **Take commit counts from `git rev-list --count <rev>` and
nothing else.** Never derive a denominator from `wc -l` or `uniq -c` over a
`--format='%(trailers:...)'` stream. If you need per-commit trailer values,
give every record a non-empty anchor field so blank lines cannot be miscounted:
`git log --format='%h%x09%(trailers:key=K,valueonly,separator=%x2C)'` yields
exactly one line per commit.

### 2. A grep-based reproducing command, printed in the repository it greps, matches itself

Round 3 corrected a false claim and printed the command that proved it false
beside it: `` `git grep "half the rate"` over `docs/`, `.loopkit/runs/` and
`.loopkit/todo/` returns nothing ``. It does not return nothing. It returns
three hits — all of them the sentence itself and the findings entry describing
it, in a report living under `.loopkit/runs/`. Exit 0, not 1. A reader running
the command to check the claim sees hits and cannot tell whether the claim
holds or the command is broken. This was minted *in the bullet that restored a
rule about unverified claims*, in a run whose largest single defect class was
unverified claims, and it took another full review round to catch.

**Kind:** agent process failure

**Mitigation:** **Pin a grep-shaped reproducing command to a commit, or exclude
the file it lives in — then run it and check the exit code before printing it.**
`git grep <pattern> <rev> -- <paths>` searches the tree at `<rev>` and cannot
see the sentence you are writing; a `':!<path>'` pathspec is the alternative.
The general rule: any command asserting an absence, written into a tracked
file, is inside its own search space until you put it outside.

### 3. A claim single-homed in a code comment survives a sweep of the prose surfaces

A reviewer refuted the claim that `loop-preflight` composes its trailer block
through `trailer_fields()` — it imports `per_commit_lines()` only and
interpolates the actor lines, and a field added to `trailer_fields()` never
reaches the emitted block. The fix round corrected the sentence in
`docs/design/decisions.md` and in the run report, and stopped. The **third**
copy, in the module comment at `bin/loop_defs.py:52`, survived the whole round
untouched — and that is the copy `install.sh` ships into every host as
`.loopkit/bin/loop_defs.py` (`install.sh:131`). It was caught only by the next
round. The sweep missed it because the round was thinking in documentation
surfaces, and the most widely distributed copy of the claim was in a `.py` file.

**Kind:** agent process failure

**Mitigation:** **When correcting a claim, grep its distinctive phrase across
every file type, not the docs.** Take a phrase from the *refuted* wording — here
`trailer_fields() and per_commit_lines()` — and `git grep -n` it repo-wide
before declaring the correction complete. Weight the hits by distribution: a
copy inside a shipped script reaches more readers than the design document, so
it is the one that must not be missed.

### 4. Mechanising an orchestrator's eyeball narrows what the check can express — starting with the states the contract deliberately sanctions

The parent contract asked the orchestrator to eyeball `git log
--format='%(trailers)' <base>..<branch>` against the block preflight printed.
This run replaced it with `loop-report provenance --expect-file`. Run against
its own branch, that check returned **60 problems, exit 1, on a branch whose
trailers were entirely correct** — because a reviewer role had been rebound
mid-run, the report therefore carried three trailer blocks, and
`read_expected_block` folded every `Loop-*` line into one last-wins dict and
compared that single block against all 13 commits. A mid-run binding change is
not an edge case someone forgot: `run-report.md` explicitly instructs the
report to record one. The human check absorbed it silently; the program could
not express it. The fix then made the state's prescribed workaround
(hand-build a single-epoch expectation file) *reachable* while leaving the
adjacent partial-file defect unfixed — an expectation file containing one
unrelated line still printed `ok: … carry every 13-field trailer block`, exit
0, having compared one field. That took a further round.

**Kind:** cross-session recall; world surprise

**Mitigation:** **Before replacing a human check with a program, enumerate the
states the surrounding contract explicitly permits and confirm the program can
express each.** Then treat the program's *input* as a state space of its own:
if you add validation for one malformed input, enumerate the sibling
malformations in the same change — a partial input and a duplicated input are
one defect class, and fixing the loud half while documenting a workflow that
produces the quiet half is worse than fixing neither. A check that reports `ok`
naming coverage it did not perform is a false negative in the one place a false
negative is most expensive.

### 5. Two competent reviewers reaching opposite verdicts is a signal about the artefact, not about the reviewers

Two round-3 reviewers disagreed twice. One filed the `Loop-Role: fixer` stamp on
a report-revision commit as an inconsistency; the other declined it, citing
`run-report.md`'s scoping of `orchestrator` to commits *"the orchestrator makes
itself"* and a precedent commit from round 1. One routed `--entry-files`'s
silent discard of a repeated flag to the tracker; the other declined it as
documented argparse semantics. Averaging or picking the louder reviewer would
have lost the information. Adjudicating each split — dismissing the stamp with
the rule and precedent recorded, filing the flag because it had already
produced a wrong number in this very run — is what turned two disagreements
into one recorded decision and one tracker entry.

**Kind:** agent process failure

**Mitigation:** **Never average split reviewer verdicts, and never resolve one
by seniority of angle.** Go to the artefact both read and decide it yourself,
recording the reason on the losing side too. A split is evidence the thing is
genuinely underdetermined by the written rules, which means the durable output
is a decision written down somewhere — a dismissal with its reason, or a
tracker entry — not a silent choice.
