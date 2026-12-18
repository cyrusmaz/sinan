# Classifying git's stderr — 2026-09-01

## Context: the dirty-guard EACCES loop (PR #50) spent four rounds making `loop-land` distinguish "git found nothing modified" from "git could not look"; three designs were falsified by review before one held.

### 1. git's stderr is not a verdict channel

`git status --porcelain` writes to stderr, with exit 0 and a complete record,
on healthy trees: `.gitattributes` typos, fsmonitor and `post-index-change`
hook chatter (including git's own shipped `fsmonitor-watchman` sample without
watchman), stale or truncated commit-graphs, sparse-checkout pattern
warnings, an unreadable `core.excludesFile`. "Any stderr byte → refuse"
refused all of them; the entry's own EACCES case is one *shape* on that
stream, not the stream. Conversely some could-not-look states write nothing
at all (an unreadable submodule root), and perror paths can belong to another
index (submodule-relative) or span lines (a newline in a tracked name). Two
full rounds went to relearning this.

**Kind:** world surprise

**Mitigation:** classify per line, by shape, and own the bound in the
comment: `bin/loop-land`'s `unreadable_line` (prefix rule + strerror-tail
rule) is the shipped shape — reuse it: `bin/loop-clone` now carries a copy of
it, with a comment on each side and a `tests/portability.sh` comparison of the
two function bodies that fails when they drift. A comment alone was not
enough: `tests/clone.sh` stages only the two shapes an unreadable directory
reaches, so dropping either of the other two from the copy left that suite
green. Never
gate on "stderr non-empty", and never assume a could-not-look state
announces itself (`.loopkit/todo/20260901-dirty-guard-blind-to-unreadable-submodule-root.md`).

### 2. Locale splits a single diagnostic line between two catalogs

`warning: konnte Verzeichnis 'junk/' nicht öffnen: Permission denied` is a
real line: git's message text comes from git's own translation catalog
(`git.mo`), the strerror tail from glibc's (`libc.mo`), and hosts routinely
ship one without the other. A text-matching guard is therefore correct only
under a pinned locale, and a fixture that stages "a translated line" has
staged only *half* a translated line unless it checks both parts.

**Kind:** world surprise

**Mitigation:** pin `LC_ALL=C` on the specific git invocation whose output
is matched (not the suite around it), and gate any locale fixture on **both**
halves being translated — `tests/land.sh`'s `loc` case is the shipped
example, including its honest skip when `libc.mo` is absent.

### 3. A pinning test must be watched failing before its coverage is claimed

The first `loc` fixture asserted "the guard reads git in C" and passed with
`LC_ALL=C` deleted from the guard: the staged state was caught by a
*different* classifier arm, same verdict, so the fixture pinned nothing —
and its comment used that claimed coverage to argue away a mutation-harness
mutant, leaving the property with neither fixture nor mutant. The suite was
green the whole time. Same family as
`docs/lessons/2026-08-25-assertions-that-cannot-fail.md`, one step subtler:
this assertion *could* fail, just not for the reason it named.

**Kind:** agent process failure

**Mitigation:** before claiming a fixture or mutant pins X, **break X and
watch that exact check fail** — a pass proves nothing about which arm
produced the verdict. In review briefs, ask for the demonstrated kill, not
the assertion. A comment that argues away a defense on the strength of a
fixture inherits that fixture's burden of proof.

### 4. Brief wording decides what a builder does with deferred work

A builder brief said a gap "is FILED AS A TRACKER ENTRY"; the builder read
that as an instruction and ran `loop-todo add` from the loop worktree, which
loop-run §3.5 forbids — costing a revert commit and an audit-trail scar.
Separately, two concurrent reviewers overwrote each other's generically
named probe scripts (`probe.sh`) in the shared session scratchpad; one
noticed only by luck, and a clobbered harness can invalidate a verification
silently.

**Kind:** agent process failure

**Mitigation:** in builder briefs, phrase deferred candidates as **"handed
to the run report's deferred-entries step — do not file it yourself"**; in
every parallel-agent brief, require **a uniquely named scratch subdirectory
per agent** (this loop added both from round 3 on, and the failures
stopped).
