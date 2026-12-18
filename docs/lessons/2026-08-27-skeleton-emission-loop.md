# Rewrite-shaped diffs, in-round docstrings, and the differential record — 2026-08-27

## Context: loop-run on `chore/preflight-report-skeleton` (PR #45) — `loop-preflight` prints the run-report skeleton, `loop-run` §1/§7 stop restating it; two rounds, six reviewers, one owner-directed fix, a sync merge after PR #44 landed first

### 1. A sentence-level rule-set differential reads a six-item list sentence as one rule

Round 1's rule-set differential (§3.3's method for rewrite-shaped diffs)
extracted normative *sentences* from the parent and the branch. §7's deleted
required-contents sentence was one sentence holding six list items; three
reviewer angles recovered three of its clauses (finding A), the fourth
("compared with earlier reports") surfaced only when round 2 re-ran the
differential cumulatively (finding G), and the builder's own criterion-4
preservation table had mapped the whole sentence to "`render()` stubs" — the
same blind spot from the other side. Cost: a second-round finding on a
first-round deletion, and an owner-directed fix to close it.

**Kind:** agent process failure

**Mitigation:** **on a deleted enumeration, extract at list-item granularity,
not sentence granularity** — split every `;`-separated or bulleted item into
its own rule before diffing — and verify a builder's preservation table
row-by-row against the parent's *items*, never its sentences. Candidate rule
for `skills/loop-run/SKILL.md` §3.3's rewrite-shaped-diff paragraph; proposed
in the run report, not applied.

### 2. A fix round mints categorical claims into docstrings, and the final-round rule lets them pass

The round-2 fixer wrote "a ref that resolves on this host now" into three
`bin/loop-preflight` docstrings and "local branch" into a stderr suffix
without a reproducing command; a bound default that exists nowhere falsifies
all four. The reviewer that found it declined it as a final-round non-defect
("strictly improved behaviour, over-strong sentence"); it shipped only because
the orchestrator took it anyway. §3.1's rule — a claim added to a contract
surface carries its reproducing command — was applied to skill prose and not
to docstrings, and §3.3's angle (e) names "contract prose", which a reviewer
can read as excluding code comments.

**Kind:** agent process failure (a recurrence of the claims class the
2026-08-26 report records for prose)

**Mitigation:** **treat docstrings and comments written in the round as claim
surfaces**: before committing a fix round, `git diff --cached -U0 | command
grep -nE '^\+.*(always|never|resolves|exists|guarantees|cannot|is the only)'`
and give every hit a measurement in the commit message or a softer verb.
Brief angle (e) with "prose *and* the round's docstrings/comments".

### 3. `tests/mutation-differential.txt` merges cleanly into a record that is wrong

Two loops that both appended a mutant and both regenerated the differential
record merged with **no conflict** in that file: git interleaved two
consistent records into one inconsistent one (line numbers from two trees,
verdict lists from two mutant sets), while `tests/mutation.sh` and `AGENTS.md`
did conflict and got resolved by hand. No suite validates the record's
contents, so the bad merge is silent until the next regeneration. AGENTS.md
says to re-derive the *count* after adding a mutant; it does not say the
record must be regenerated after a *merge*.

**Kind:** world surprise

**Mitigation:** **after any merge that touches `tests/mutation.sh`, check
renumbering and run differential scoping on demand** — renumber the second
lander's mutants first (both loops will have appended at the same `# N.` /
`mutant_NNN()`), then run `DIFFERENTIAL=1 tests/mutation.sh` (capturing output
outside the tracked tree, e.g. `/tmp/mutation-differential.txt`, if inspecting
it) and compare its summary line's verdict count with the re-derived mutant
count. _(2026-12-08 note: `tests/mutation-differential.txt` was retired as a
committed artifact, eliminating the silent-merge failure mode on the committed
record while keeping on-demand `DIFFERENTIAL=1` verification.)_
