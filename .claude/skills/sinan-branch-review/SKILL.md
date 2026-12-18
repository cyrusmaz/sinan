---
name: sinan-branch-review
description: "Assess one branch's mergability into the default branch — clean merge, passing suite, policy compliance, and a light diff sanity read — ending in a MERGEABLE / NOT MERGEABLE verdict with blockers. Deliberately lighter than a full code review: one pass, no subagents, read-only. Also serves as sinan-run's objective gate. Triggers: 'review this branch', 'is this branch mergeable', '/sinan-branch-review <branch>', 'can I merge this'."
---

# Assess a branch's mergability

**Read-only skill.** It never merges, never pushes, never rebases, never checks
anything out over your working tree, never fixes what it finds, and never posts
anywhere. Its only product is the report in §6.

It is also deliberately shallow: one agent, one pass, no subagents, no full code
review. If the diff read surfaces something that smells deep, the report says
"needs a real review" and moves on — this skill does not chase it. That
lightness is the point; it is what makes the verdict cheap enough to run every
iteration of a loop.

## 1. Resolve the target

The branch is the skill argument if one was given, else the currently
checked-out branch (`git branch --show-current`).

```bash
git fetch origin                            # skip silently if no remote
git symbolic-ref refs/remotes/origin/HEAD   # default branch
```

No remote, or no `origin/HEAD`? Fall back to the local default branch — `main`
or `master`, whichever exists — and say in the report which ref you compared
against. Nothing here requires a network.

`.sinan/bindings.md`, when present, is consulted before discovery for the
default branch, landing rule, and verification gate it names; the host's own
statements win if they disagree.

**HARD GATE** — stop immediately and notify the user with the specific reason,
doing nothing else, when:

- the named branch does not exist locally or on `origin`;
- the target *is* the default branch (nothing to assess it against);
- HEAD is detached and no branch argument was given.

Prefer the freshest tip: if the branch exists both locally and on `origin` and
they differ, review the local tip and report the divergence in §6.

## 2. Mechanical mergability (no tree mutation)

Use full refs. For the default, select the local branch unless the lander
would fast-forward it to its refreshed upstream, in which case select that
remote-tracking ref. Report any divergence. Use the local task branch when
present. Prepare the gate snapshot with Git 2.38+:

```bash
.sinan/bin/sinan-verify merge-candidate --repo . --default <default-ref> --branch <branch-ref>
```

This runs `git merge-tree --write-tree` without moving refs or changing the
checkout. Conflicts block. On any other error report mergability unassessed
and stop. Use the returned `default` and `branch` commit IDs throughout:

```bash
git merge-base <default> <branch>
git rev-list --left-right --count <default>...<branch>
git log --oneline <merge-base>..<branch>
git diff --stat <merge-base>..<branch>
```

Record as **blockers**: merge conflicts, with the conflicting paths from the
`merge-tree` output; and rewritten published history where the repository's
landing rules forbid it. Check those rules in `.sinan/bindings.md` if
present, else in `CLAUDE.md` or `AGENTS.md` — many
repositories require merges that preserve commit identity, in which case a
rebased or squashed branch is a blocker rather than a style choice.

Record as **notes**: how far behind the default branch it is, junk or accidental
files in the diffstat, malformed or placeholder commit messages.

## 3. Test the prospective merge

Run the gate on `gate_commit` from §2. This is the task tip if its tree
matches the merge result. Otherwise it is a temporary two-parent commit
containing both changes. Never push or merge that temporary commit.

The gate is the repository's own build/test command — the `Verification gate`
line in `.sinan/bindings.md` when that file exists; otherwise discover it.
Find it in `CLAUDE.md` or
`AGENTS.md`; failing that, in package scripts, a `Makefile`, or CI config —
when several exist, prefer the one CI runs. If you cannot find one, say so in
the report and treat the suite check as not run
— never invent a command, and never report a verdict that implies tests passed
when none were found.

- If HEAD equals `gate_commit`, the tree is clean, and nothing
  else is working in that worktree, run it in place. Gating a loop whose
  reviewers share the worktree fails that last condition by design — use the
  scratch worktree below.
- Otherwise run it in a throwaway detached worktree. Put that worktree in a
  scratch location outside the repository — `$TMPDIR` or a session scratch
  directory — never beside any worktrees the repository manages for its own
  work, where it could be mistaken for one.

```bash
git worktree add --detach <scratch>/sinan-branch-review-<slug> <gate_commit>
cd <scratch>/sinan-branch-review-<slug> && <the repository's test command>
```

Some repositories need their gate invoked by absolute path, or need dependencies
installed, before it will run from a fresh worktree. Check what the repository
says about running its suite outside the primary checkout before concluding a
branch fails. Symlink or reuse the primary checkout's dependency directory
where the ecosystem allows it, falling back to a real install only when one is
missing — a cold install per verdict is exactly the cost that makes gates get
skipped.

Always `git worktree remove` every worktree this skill added, pass or fail.

Failures are reported verbatim — failing test names plus the relevant output.
**Never fix-then-rerun**: a failing suite is the branch author's repair, not
this skill's.

**A failure is a blocker only if the branch introduced it.** On failure, and
only then, run the same gate in a second detached worktree at the merge base from §2.
Compare that baseline with the tested merge result:

```bash
git worktree add --detach <scratch>/sinan-branch-review-<slug>-base <merge-base>
cd <scratch>/sinan-branch-review-<slug>-base && <the repository's test command>
```

Match failures by test name. A name that fails at both the merge base and the
merge result is **pre-existing** — reported under its own heading in §6, never a
blocker. A name that fails on the result and not at the merge base is
**introduced** — a blocker, and that includes a flaky test that happened to
pass at the base: demonstrating the flake is the branch author's job, not the
verdict's. Match by name, never by count — the same number of failures with a
different name among them is an introduced failure. A gate that cannot run at
the merge base at all — the branch added the command, or its dependencies —
yields no baseline: every failure blocks, and the report says why. Without the
baseline the skill cannot tell a failure the branch inherited from one it
caused, and in a host whose suite is red for reasons no branch can fix it
would return NOT MERGEABLE for every branch, forever.

## 4. Policy compliance scan

Read `git diff <merge-base>..<branch>` and the branch's commit messages against
the standing rules in the repository's `CLAUDE.md` or `AGENTS.md`, checking each
rule for a violation in the diff or the messages. If the repository states no
rules, say so and skip this section rather than substituting your own taste.

Rules the repository's tests already enforce still get checked here, for the
surfaces tests do not reach — commit messages and untested diff text.

## 5. Light diff sanity read

Using the diff already read in §4 — one read serves both sections — scan for
obvious problems only: leftover debug prints, dead code, documentation
contradicting the change, glaring logic slips.

Adapt, don't pad — when nothing stands out, say so in one line rather than
inventing nitpicks. Anything that would take real investigation to judge goes in
the report as "needs a real review", not a verdict.

## 6. Verdict

The skill never ends silently. Report in this shape, with no empty headings —
omit a section that has nothing in it:

```markdown
## branch-review: <branch> → <default>

**Verdict: MERGEABLE | NOT MERGEABLE**

**Gate evidence**
- <§2 commit and tree IDs for both inputs and the gate, exact command and result>

**Blockers**
- <each with its evidence: conflicting paths, failing test names, violated rule>

**Pre-existing failures (non-blocking)**
- <each failing test name that also fails at the merge base, with the base SHA>

**Notes (non-blocking)**
- <behind-count, hygiene remarks, "needs a real review" pointers, …>
```

Any blocker makes the verdict NOT MERGEABLE. Pre-existing failures and notes
alone never do.

## Gotchas

- A dirty working tree in the main checkout blocks nothing — tests run in the
  temp worktree — but it gets a note in the report.
- Always `git worktree remove` the temp worktrees, even after a test failure or
  an interrupt. A leftover worktree pins the branch and confuses the next run.
- Nothing here needs a forge or a network. Default-branch resolution falls back
  to local refs, and a missing remote is not a blocker.
- Local and origin tips differing is not itself a blocker — review the local tip
  and surface the divergence so the user knows what was assessed.
- A suite you could not find and a suite that passed are different outcomes.
  Never let the first read as the second.
