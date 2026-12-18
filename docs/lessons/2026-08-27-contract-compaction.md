# Compacting a contract that grew by accretion — 2026-08-27

## Context: `20260827-loop-run-contract-compaction-and-report-tooling` — `skills/loop-run/SKILL.md` compacted to under the entry's 4,600-word budget without an intended behaviour change, its §7 methodology moved to resources, and `bin/loop-report` added for the report's git facts

The entry required that every parent normative rule land somewhere nameable —
retained skill text, a script interface, a role definition, a conditional
resource, or a deletion whose evidence already lives elsewhere. Most of the
incident narration the skill carried did already live elsewhere; the facts
below are the ones that did not, plus what the compaction itself turned up.

### 1. Clause-level trimming cannot reach a word budget a structural split can

The first pass rewrote sentences — removing restatement, collapsing
explanation into its rule, deleting the incident clauses the entry named — and
stalled well short of the target, each further edit weakening a sentence that
was already only a rule. No intermediate word count from that phase was
committed, so its size is not stated here; the terminal figures are, and
reproduce:

```bash
git show fa3ca78:skills/loop-run/SKILL.md | wc -w   # 7,589
wc -w skills/loop-run/SKILL.md                      # the branch's count
```

What moved the number was extracting conditional resources beside `SKILL.md`
and pushing static role behaviour into the role definitions. The compaction
added four (`run-report.md`, `review-angles.md`, `differential-harness.md`,
`landing-squash.md`) to the two that already existed (`publication-pr.md`,
`runtime-boundaries.md`), for six. The largest single extraction was §7's
report methodology:

```bash
git show fa3ca78:skills/loop-run/SKILL.md \
  | awk '/^## 7\. Run report/,/^## Gotchas/' | wc -w    # 893
awk '/^## 7\. Run report/,/^## Gotchas/' skills/loop-run/SKILL.md | wc -w
wc -w skills/loop-run/run-report.md
```

An extraction is not free prose: `run-report.md` is longer than the §7 it
replaced, because a resource states in full what the skill body was
compressing. What it buys is that none of it loads on the runs that never read
it — and none of the four dropped a rule.

**Kind:** agent process failure

**Mitigation:** on a compaction with a word target, enumerate the conditional
paths first and split those, then trim. Trimming first spends the round's
budget on the sentences a later split would have moved wholesale, and it is
the phase where rules get thinned by accident.

### 2. A grep anchor pinned to a wrapped sentence breaks on rewrap alone

Three `tests/portability.sh` anchors failed after the compaction —
`one minimal, read-only` and `the expected report file exists` (both `grep
-q`), and `Never run the loop unpublished and report it as done` (`grep -qF`)
— with every rule they defend still present and unchanged in meaning. The
rewrite had rewrapped the paragraphs, so each pinned phrase now straddled a
newline and no line-oriented match could find it. The `-F` is beside the
point: `grep` matches a line at a time either way, and a phrase split across
two lines is on neither of them.

The harness was right to fail, and the repair is not to relax the anchor: it
is to rewrap so the pinned phrase sits on one line. That makes line-wrapping
part of the contract for any sentence an anchor names, which is a real cost
and is invisible to whoever is editing the prose.

The same shape bit a mutant: `mutant_173`'s `sed` target
(`is a finding, not a deferral`) did not exist in the new
`review-angles.md` until that sentence was put on its own line. A `sed` whose
target is absent is a silent no-op, so the mutant would have reported a
kill it never made.

**Kind:** world surprise

**Mitigation:** after any rewrap of anchored prose, re-run the anchors before
reading the diff for meaning; and when adding a mutant against prose, put the
target phrase on one line in the source and check `grep -q` finds it there
before trusting the mutant.

### 3. A trailer block needs a blank separator line, and a substitution cannot end with one

`tests/report.sh`'s fixture built commit messages as
`msg="$subject"$'\n'"$(trailers ...)"` — one newline between subject and
block, where git requires a blank line, so the block was not a trailer block
at all and `git log --format='%(trailers)'` reported nothing.

Command substitution is why the separator could not simply be moved into the
heredoc: `$( ... )` strips *trailing* newlines and preserves leading ones, the
opposite of what a first guess assumes. Reproduce:

```bash
v="$(printf '\n\nS\nT\n\n\n')"; printf '%s' "$v" | od -c
# 0000000  \n  \n   S  \n   T
```

So a substitution can never carry the separator at its end, and one written at
its start lands *inside* the block instead of before it. The fix is two `-m`
arguments — git joins them with a blank line itself.

Several assertions failed at once, which is what made it visible. The
dangerous version is the opposite: had the suite asserted only that provenance
*passes*, every case would have passed vacuously against a fixture carrying no
trailers.

**Kind:** world surprise

**Mitigation:** never build a git trailer block through a command
substitution. When a fixture's whole point is a message's structure, assert
something that fails if the structure is absent, not only something that
passes when it is present.

### 4. A validator written from the documented vocabulary refused the record

`bin/loop-report provenance` was written to check `Loop-Role` against the
`worker | fixer` pair the skill's fenced block names. Run against real landed
history it refused a large class of commits: the orchestrator's own report
commits carry `Loop-Role: orchestrator`, a value the block has never named.
Count what history holds:

```bash
git log --format='%(trailers:key=Loop-Role,valueonly)' <ref> | sort | uniq -c
```

At `fa3ca78` that reads 100 `fixer`, 40 `orchestrator`, 27 `worker`. It is the
dominant practice for report commits but not universal — of the nine commits
that add a run report, three are stamped `worker`:

```bash
git log <ref> --diff-filter=A \
  --format='%h|%(trailers:key=Loop-Role,valueonly,separator=,)|%s' \
  --name-only -- '.loopkit/runs/*' | paste - - -
```

so the divergence was between the documented vocabulary and a practised one
that was itself not quite consistent.

Neither refusing the value nor silently accepting it was right: the first
changes what the loop does, the second leaves the divergence in place with a
comment. It was resolved as a decision — design decision 14 documents the
third value and its meaning at the single owner, `bin/loop_defs.py`, which is
also what composes the block, so the two cannot drift again.

**Kind:** cross-session recall

**Mitigation:** validate a new checker against the repository's own history
before its fixtures. History is the one corpus that shows what the contract
actually produced rather than what it says; a checker that refuses it is
reporting a divergence, and which side is wrong is a decision, not a bug fix.
Record that decision where the vocabulary lives, and make the composing side
read it, or the next checker rediscovers the same gap.
