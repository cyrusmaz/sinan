# Parallelizing a self-certifying harness — 2026-08-26

## Context: the mutation-harness parallelization loop (path 2 of 20260824-cut-mutation-harness-wall-time; 4 iterations, 14 reviewer launches, 31 raw findings) on a host four other sessions were using

### 1. A footprint invariant about "the harness's directory" misses everything the harness *runs*

The parallel dispatcher gave each slot its own `$WORK`, and the first fix for
a hard-kill leak nested each slot's `$WORK` under the parent's — proven by a
fixture whose stubs created only their own `$WORK`. It took a second round to
notice that every scoped runner execs a sibling suite (`tests/preflight.sh`,
`tests/land.sh`, `tests/gate-driver.sh`, `tests/runner.sh`, `tests/clone.sh`,
`tests/todo.sh`, `tests/mutation-dispatch.sh`) that mints its own
`loopkit-<suite>.<pid>` from `$TMPDIR` — the caller's `$TMPDIR`, so `JOBS`
sibling trees sat beside the one tree the fixture proved. A third round found
the sentence describing the serial harness's footprint ("never orphaned past
the run") was false too: `install.sh`'s `mktemp -d` orphans on SIGKILL, on
master as on the branch. The same finding survived three rounds because each
fixture measured the layer the fix touched and nothing below it.

**Kind:** agent process failure · cross-session recall

**Mitigation:** When the invariant is "what a run leaves behind", **enumerate
every process the run forks and what each mints under `$TMPDIR`** before
writing the fixture, and make the fixture's stubs mint what a real runner
mints (a separate process creating `loopkit-<letters>.<pid>` from `$TMPDIR`),
not only what the layer under test creates. Assert the footprint by counting
every `loopkit-*` name, never one. In this harness the mechanism that closes
the class is `export TMPDIR="$WORK"` in the child — and the `export` keyword
is untestable by a fixture launched with a prefix assignment, which is now a
tracker entry.

### 2. A check named for a defect can pass against it while collateral checks kill the mutant

The dispatch suite's check "a signalled slot is reported as not judged"
(`grep -q '1 not judged'`) stayed green when the child's TERM trap was
deleted: the signalled slot recorded a clean judged slot and the `1 not
judged` came from the *tail* slot GNU xargs never dispatched after a child
died by signal. The mutant that models the defect was still killed — by the
kill count and a hardcoded name — so `DIFFERENTIAL=1`'s verdict block read
SCOPED-ONLY and nothing flagged it. The record answers containment, not
attribution (`20260824-mutation-differential-attribution` exists for that),
and a reviewer reading the check names the mutant *actually* failed against
its label was what found it.

**Kind:** agent process failure

**Mitigation:** For every new mutant, **read the check names its verdict block
lists against the check the mutant was written for**; a kill by collateral
checks only is an attribution hole even when the record says SCOPED-ONLY.
When a fixture's count check can be satisfied by two different slots, assert
the slot's *name* under the heading, and place the provoking slot where no
innocent slot can supply the count.

### 3. GNU xargs halts on a child that dies *by* a signal, and continues on a child that traps it and exits 143

`xargs -P` stops dispatching the moment a child is killed by a signal (exit
125, "terminated by signal N") — but a child that traps TERM and `exit 143`s
is a normal nonzero exit, and xargs keeps dispatching (exit 123 at the end).
Both prose claims on the branch ("kill a slot outright and xargs stops") and
both signal fixtures depend on that distinction, and the conventional
signal idiom — restore the default handler and re-raise — silently turns the
second case into the first, dropping every slot after the first signal. BSD
xargs documents the same rule.

**Kind:** world surprise · cross-session recall

**Mitigation:** In an `xargs -P` fan-out, **trap and `exit 128+N`; never
re-raise**, unless halting the whole fan-out is the intent — and pin the
continuing behaviour with a fixture that puts the signalled slot *before*
another and asserts the later one was still judged.

### 4. A `require_target` anchor that appears in the mutant's own quoted `sed` text cannot detect the defect committed at the real line

Mutant 148 models "`$VERBOSE` not forwarded to the child" by `sed`-ing the
dispatch line. Its `require_target` pattern also matches the block's own
quoted `sed` string, so committing the defect at the real line alone never
prints `target gone`: the mutant's `sed` rewrites its own line into a no-op,
the copy still carries the committed defect, and the run reports `163 killed`
at exit 0 — the gate fails through the dispatch suite instead. A whole-file
injection (both occurrences) gives `162 killed, 1 survived`; the two
injections were confused across two rounds and a comment shipped the wrong
one as "measured".

**Kind:** world surprise · agent process failure

**Mitigation:** When a mutant's `sed` target text is quoted inside the mutant
block itself, **the anchor is not unique and `require_target` cannot fire for
the real line** — say so in the block, or anchor on a line-unique fragment.
When reproducing a claimed measurement, name the exact injection beside the
figure; "commit the defect" is two different commands here.

### 5. A published wall-time band on a scheduler-bound step is falsified by the next run

Three consecutive rounds published a range for the gate's elapsed time and
the mutation step (50–52s / 32–35s, then 52–58s / 34–39s) and each was
outside the next measured run — at `JOBS=32` the step is scheduler-bound, so
seconds vary run to run on the same commit. The contract asked for the budget
"re-derived from the gate's own summary", which a band satisfied literally and
a reader could not use.

**Kind:** agent process failure

**Mitigation:** State a **round order of magnitude** and point the reader at
their own run's summary; if a spread is published at all, it is the full
observed spread over every run the branch records, enumerated in the commit
message, never the last run's.

### 6. On a shared host, a reviewer's cleanup sweep or kill-by-name reads as a defect in the harness

One reviewer's `rm -rf $TMPDIR/loopkit-mutation.*` during a SIGKILL-orphan
experiment deleted a sibling reviewer's live parent `$WORK`; the victim filed
"cross-run PID collision" as a fix-here defect with a mechanism two live
processes cannot produce. A `pkill`-style probe TERMed a third reviewer's
slots mid-run. Both were found by grepping the reviewers' transcripts for
the sweep.

**Kind:** agent process failure · cross-session recall

**Mitigation:** Every builder and reviewer brief that touches the harness
carries: **never sweep a `loopkit-*` glob under the shared `$TMPDIR`; never
kill by name; anything that leaves state or gets killed runs under a private
`TMPDIR`; kill only PIDs whose `/proc/<pid>/cwd` is your clone.** When a
finding's mechanism is impossible (live PIDs are unique), look for the
sibling's sweep before accepting the observation as the harness's.

### 7. A prose-fix round mints a new categorical sentence at about the rate it retires one

Rounds 3, 4 and 5 each corrected sentences the previous round's fix had
written false — a wall-time band, then a mutant comment's "measured" figure
that came from a different injection, then an exemption clause ("only
`run_harness` and `run_static` are exempt … mints no tree") stated as fact
while the same commit message noted the install tree master orphans. In each
case the false sentence was a categorical claim about the tree ("every",
"only", "never", a range) that the builder wrote as if measured and had not
measured in that round; the review that caught it ran one command.

**Kind:** agent process failure

**Mitigation:** In a fixer brief for prose, **put the measuring command
beside every categorical claim the fix must state**, require the builder to
run it in-round and quote the observation in the commit message, and forbid
adding any categorical claim the round did not measure. Verify the round
with the claims angle re-running those commands, not with a read. When the
claim is about what a run leaves behind, the measurement is a sampler over
`$TMPDIR` during the run, not a listing after it.
