# The differential record's cmp criterion, and counts derived from commands — 2026-09-02

## Context: loop-run on `fix/todo-20260826-differential-record-churns-across-runs` (PR #53, landed 7e797ae) — `failed_checks` redacts minted IDs and fixture SHAs so tests/mutation-differential.txt reproduces byte for byte; two rounds, six reviewers, landed with one round-2 finding open by the user's decision

### 1. Re-records of the differential record diverge at random under the harness's own fan-out

`DIFFERENTIAL=1 tests/mutation.sh` on an unchanged tree reproduced the
committed record byte for byte in 21 of 26 runs on 2026-09-02 and produced a
different record in 5. At least 3 of the 5 share one signature: a single
arbitrary mutant's `run_harness` list gains `list after a close: rc=0
<date>-cache-key<TAB>Fix the thing.<TAB>p-<TAB>bin, hygiene` and `loop-todo
contract failed — run tests/todo.sh`, flipping that block's SCOPED-ONLY
verdict to MISMATCH and `3 flagged` to 4. The other two came beside hundreds
of `getcwd: cannot access parent directories` stderr lines — fixture trees
deleted beneath the run while other sessions' sweeps shared the host. The
tree was never the variable: the same tree gave 7 consecutive clean runs, and
1 of the orchestrator's 4 close-time runs diverged with nothing else on the
host at all, so the harness's own 32-way dispatch is enough. The parent
commit carries the same flake. A reviewer spent most of a 45-minute round
telling contention from defect, and the entry's own `cmp` criterion failed on
its first pair at close before passing on the second.

**Kind:** world surprise; cross-session recall — three open entries carry "a
second re-record on the unchanged tree is byte-identical" as a Done-when
criterion, and every loop that verifies one meets this.

**Mitigation:** **run the cmp pair with nothing else of yours on the host and
a private `TMPDIR`, and `diff` a divergent run against
`tests/mutation-differential.txt` before calling it a finding** — two extra
lines in one block with the signature above is the flake (tracker:
`20260902-todo-list-after-close-flakes-under-load`), not the tree; re-run
the pair before reporting. Give the full re-records to one reviewer per
round, and brief that a divergent pair is re-run alone before it is
reported.

### 2. A count that carries its reproducing command can still be wrong

The round-2 builder wrote "six of the eighteen slug arguments tests/todo.sh
hands `loop-todo add`" and put the census command beside it, as the claims
rule requires; the command prints 18 lines, and two reviewers still refuted
the number, because `"g$p"` is one source line and three runtime slugs
(tests/todo.sh:206-208) and `'Bad` is a `sed 's/ .*//'` truncation of `'Bad
Slug'` — 20 handed, 2 refused, 18 minted. The rule as written proves that a
number reproduces, not that it counts what the sentence names; the finding
ended the loop N-exhausted and the count landed open by decision.

**Kind:** agent process failure

**Mitigation:** **when a sentence states a count derived from a command's
output, run each token the command prints through the thing the sentence is
about and count the results** — here `bin/loop-todo add <token>` on a
scratch host — or phrase the sentence as what the command literally counts
("the census prints 18 tokens"). Candidate clause for the claims rule in the
builder definitions, `loop-run` §3.1 and `review-angles.md` angle (e);
proposed as `20260902-claims-rule-derived-counts`, not applied.

**2026-09-11:** the clause landed, as `20260902-claims-rule-derived-counts`
with `20260910-builder-claim-rule-at-committed-tree`. The per-token method
above under-counts on this very incident: the census
`grep -oE '"\$LT" add [^)]*' tests/todo.sh | sed 's/"\$LT" add //;s/ .*//' | sort -u`
prints 18 tokens, so running each of them through `loop-todo add` yields 18,
where 20 slugs reach it — `"g$p"` at `tests/todo.sh:207` is three, inside the
`for p in 1 2 3` at 205-211. What shipped instead re-derives the count from
the things the sentence names, not from the tokens a command prints.
