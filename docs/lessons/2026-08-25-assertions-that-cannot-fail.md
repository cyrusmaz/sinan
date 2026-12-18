# Assertions that cannot fail, and the axes a harness forgets — 2026-08-25

## Context: the `loop_defs` default-branch fold (PR #37) — 5 iterations, 10 reviewer angles, 20 accepted findings, on a tree two other sessions were landing to

### 1. A test that greps stderr for a phrase passes when a traceback carries that phrase

Round 2 wrote a fixture proving a refusal survives an ASCII stdio encoding. It
asserted `! loop-land ... 2>err && grep -q 'present but empty' err`. When the
code was broken, the inline `python3` died with an uncaught `BindingError`
whose traceback printed *the same sentence* to the same stream — so the grep
matched, and the fixture reported `ok` **on the exact tree it was written to
reject**. Three sibling fixtures had the same shape. A mutant turning
`except BindingError` into `except ValueError` — which shows a user a raw
traceback plus the wrong diagnosis — left the suite at `131 passed, 0 failed`.

An unanchored substring match does not test "the script said X"; it tests "the
string X appeared somewhere", and a traceback is the most likely other source
because it quotes the same message the script would have relayed.

**Mitigation:** assert the *shape* of the diagnostic, not a substring of it.
On a healthy tree these paths emit exactly one line, so:
`grep -q '^loop-land: .*<fragment>' err` plus an assertion that `wc -l < err`
is 1. And prove every new fixture fails against the code it guards:
`git checkout <pre-fix-sha> -- <file> && bash tests/<suite>.sh` must show
*that named assertion* among the failures, not merely some failure.

### 2. Counting with an anchored grep silently misses continuation-form calls

`AGENTS.md` recorded the mutant count, derived as
`grep -cE '^[[:space:]]*expect_fail "'`. That anchor misses the eight calls
written as `require_target ... \` + `&& expect_fail "..."`, so the file said
117 when the real figure was 125. The undercount survived because it *matched
the file exactly at the time it was written* — a coincidence of an anchor and a
tree, mistaken for a maintained convention.

Three reviewers reported three different counts (119, 126, 128) and the harness
printed a fourth (`133 killed`, one ahead because a non-mutant baseline shares
the counter). The orchestrator adjudicated using the same bad anchor,
**overruled the reviewer who was directionally right**, and handed a wrong
number to the fixer, who measured it and pushed back.

**Mitigation:** a number written onto a contract surface carries the command
that produces it, in the file, beside it — `AGENTS.md` now does. When a count
and a program's own output disagree, reconcile *all* the numbers before picking
one: here `142 tokens = 140 calls + 1 definition + 1 prose mention`, and
`141 killed = 140 + 1 baseline`. Two numbers agreeing is not corroboration when
both come from the same anchor.

### 3. Two independently built differential harnesses shared a blind spot

The builder committed a differential harness over ~29 `bindings.md` states; a
reviewer, told to distrust it, independently rebuilt one over 51 states. Both
reported the fold sound. Both missed a live defect where the two scripts
resolved *different branch names* from one line, because both varied **the
input file** and neither varied **the environment** — the defect only appears
under a non-UTF-8 `PYTHONIOENCODING`.

Independence of authorship does not give independence of *axis*. Two people
handed the same artifact will usually pick the same obvious dimension to vary.

An earlier and stronger sighting sits in the 2026-08-18 document reviews. The
same artifact was reviewed adversarially twice — once under Claude, once under
Codex on a GPT-5 model at `high` — different vendors, different runtimes, no
shared context. Seven of the Codex review's eight findings restated defects the
Claude review had already ranked. It contributed exactly one the other missed:
an unguarded `rm -rf` on a caller-supplied path in `tests/scenario.sh`, which
would erase the repository when invoked from its root, and which the Codex
review ranked first. So independence of *vendor* does not give independence of
axis either — but the single finding that crossing vendors did buy was the one
worth the whole second review.

**Mitigation:** enumerate the axes in the brief and require the rebuild to
cross a named one the committed harness did not (environment, locale,
interpreter, filesystem permissions — not just input content). And require the
harness to demonstrate its own sensitivity: revert the fix, re-run, and show it
reports failures. One harness here did that — 0 mismatches of 525 on the fixed
tree, 70 on the reverted one — and that control is what made its pass evidence
rather than an assertion.

### 4. `LC_ALL=C` does not select a legacy stdio codec on Python 3.7+

Five sites on the branch justified a byte-faithfulness guard by saying the
stdio codec is set by "`PYTHONIOENCODING` or a legacy locale". Measured on
CPython 3.12.3:

```
LC_ALL=C LANG=C                              -> utf-8
LC_ALL=C PYTHONCOERCECLOCALE=0               -> utf-8
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0  -> ascii
```

PEP 538 coerces the C/POSIX locale to UTF-8, and PEP 540's UTF-8 mode has to be
disabled *as well* before an ASCII codec appears. `locale charmap` still reports
`ANSI_X3.4-1968`, which is what makes the wrong belief so easy to hold.

The guard was necessary; only its stated reproduction was wrong — so a reader
trying the obvious `LC_ALL=C` would have found the justification failing and
might have removed a correct guard.

**Mitigation:** reproduce a claimed environment condition before writing it
down. For a genuinely non-UTF-8 stdio, use `PYTHONIOENCODING=ascii`, or a real
`*.ISO-8859-1` locale — PEP 538 coerces only `C` and `POSIX`, never an actual
legacy locale.

### 5. `git status --porcelain` reports a clean tree when it cannot read a file

A permission failure goes to **stderr**; stdout is empty and the exit status is
**0**. Any guard that tests only the captured output reads an unreadable tree as
an unmodified one. Reproduced from scratch on git 2.43 with a *modified* tracked
file made unreachable:

```
$ printf 'MODIFIED\n' > sub/f.txt && chmod 000 sub
$ out="$(git status --porcelain --untracked-files=no)"; echo "exit=$?"
sub/f.txt: Permission denied          # stderr only
exit=0
$ [ -z "$out" ] && echo CLEAN
CLEAN
```

`loop-land`'s dirty-checkout guard is exactly that test, under a refusal message
that calls the tree "the user's state; landing waits for their say-so".

**Mitigation:** never infer "clean" from empty porcelain output alone. Capture
stderr separately and treat any output on it as unknown-state, refusing rather
than proceeding. Do **not** fold stderr into the same capture with `2>&1` — that
makes every warning read as a porcelain record and inverts the bug into a
phantom modification. Tracked as
`.loopkit/todo/20260825-dirty-guard-reads-eacces-as-clean.md`.

**Falsified 2026-09-01.** The mitigation's second sentence — capture stderr
and treat *any* output on it as unknown-state — was shipped as `loop-land`'s
guard and refused clean, fully-read trees: git writes to stderr with exit 0
and a complete record on healthy trees (attributes warnings, fsmonitor and
`post-index-change` hook chatter, stale commit-graphs, sparse-checkout
warnings, an unreadable `core.excludesFile`), which all five round-1
reviewers of PR #50 found independently. The first sentence stands: never
infer "clean" from empty porcelain output alone. The rule that held
classifies each stderr line by shape — `bin/loop-land`'s `unreadable_line` —
and is recorded in `docs/lessons/2026-09-01-classifying-git-stderr.md` §1;
the entry tracked above closed on it, at
`.loopkit/todo/done/20260825-dirty-guard-reads-eacces-as-clean.md`.
