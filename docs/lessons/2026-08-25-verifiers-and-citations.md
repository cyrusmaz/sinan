# Verifiers, citations, and editing a running harness — 2026-08-25

## Context: the mutation-harness scoping loop (4 iterations, 6 reviewers, 15 findings) on a tree three other sessions were pushing to

### 1. Every defect was in the verifier, none in the work it verified

The task was scoping 96 mutants to narrower runners — mechanical, and the
tracker entry named the risk as "a mutant scoped to a suite that cannot kill
it". That risk never materialised: two reviewers checked all 77 EQUAL blocks
by hand and sampled 21 across every family, and the kill set was byte-identical
to the merge base from the first iteration onward. But the task *also* required
inventing a verifier — a `DIFFERENTIAL=1` mode that proves each mutant dies for
the same named reason under its scoped runner — and all 15 findings across two
review rounds landed there. Three were structural: the mode certified a mutant
that **nothing** detects as `UNSCOPED-OK` and exited 0; its `MISMATCH` verdict
was unreachable by construction, so the wrong-reason kill it existed to catch
recorded as `EQUAL`; and its committed record embedded `$TMPDIR` PIDs, so the
re-record-and-diff check it told readers to run could never come back clean.

**Kind:** agent process failure · cross-session recall

**Mitigation:** When a task requires **building a new verifier** to prove the
work, brief the reviewers on the verifier, not the work. Concretely: ask "what
does this check certify when it passes, and can it pass while checking
nothing?" — and construct the input that makes it pass vacuously. All three
structural defects here were found by exactly that question, and none by
inspecting the scoping.

### 2. Under concurrent sessions there are no stable line numbers and no stable sentences

One branch broke its own citations three times. First, `file:line` citations
into `tests/portability.sh` were shifted +25 by the branch's own edit to that
file. The fix replaced line numbers with **quoted sentences**, on the theory
that prose does not move — and within hours another session reworded the quoted
sentence (`"the gate's own seventh entry"` → `"one of the gate's own entries"`)
for reasons that were correct on their own merits. The third break came when a
merge moved a shell function out from under a line number that had survived the
first two rounds.

**Kind:** agent process failure · cross-session recall

**Mitigation:** In a repo with parallel sessions, cite **the name of the
thing** — a function name, a heading, a stable identifier like a review-finding
ID — never a line number and never a quoted sentence. Both of the latter are
someone else's to change without knowing you depend on them. Grep for
`[A-Za-z0-9_./-]+\.(sh|md|py):[0-9]+` before landing; a zero result is the
target.

### 3. A citation sweep that checks the line exists is not checking the citation

An orchestrator swept every `file:line` on a branch and reported them all
resolving, then committed a message asserting exactly that. A reviewer found
`tests/mutation.sh:122`, cited as "the MISMATCH legend", pointing at a
`SCOPED-ONLY` continuation line — an earlier commit in the same round had grown
that legend by one line. The sweep had verified each cited line **existed**,
which is a strictly weaker property than it saying what the citation claims,
and every stale citation on the branch satisfied it.

**Kind:** agent process failure

**Mitigation:** A citation check must compare the **content** at the target
against what the citing text claims is there. Existence checks pass on every
line of every file and prove nothing. If the citation names a thing
(`differential()`, "the MISMATCH legend"), grep for that thing and assert the
line number matches — or better, apply lesson 2 and remove the line number.

### 4. Rewriting a running shell script in place truncates its execution silently, exit 0

`bash` reads a script incrementally, keeping a byte offset into an open file
descriptor rather than loading the file. Rewriting that file **in place** — a
`>` redirect, which keeps the inode — makes bash resume at its saved offset,
land past the new EOF, and stop. No error, no diagnostic, **exit 0**. Measured
directly: a three-line script rewritten mid-run printed its first line and
nothing else, and neither the original second line nor the replacement ran.
`sed -i` is safe because it writes a new file and renames, so the running
process keeps reading the original inode.

**Kind:** world surprise

**Mitigation:** Never edit a script while a process is executing it — and note
that `git checkout`, `git stash`, and an editor's save may or may not preserve
the inode, so "I used a tool, not a redirect" is not a guarantee. For a test
harness this is the dangerous shape: a gate that silently stops before its
install checks is indistinguishable from one that passed them. Where commits
must be split while a run is in flight, stage through the index
(`git hash-object` / `git update-index`) and leave the working tree alone.

**Proposed, not applied:** `AGENTS.md`'s frozen-tree rule currently justifies
itself by *straddling* — a run reporting pre-edit results for early suites and
post-edit for late ones. The mechanism above is sharper and worth one sentence
there. Left for the user; lessons do not edit standing instructions.
