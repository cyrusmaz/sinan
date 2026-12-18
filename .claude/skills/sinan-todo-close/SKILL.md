---
name: sinan-todo-close
description: "Close a tracker entry — verify its Done-when is actually met, then move its file into done/ with the completion recorded on it, or into withdrawn/ with the reason, when the entry produced nothing and never will. Use for '/sinan-todo-close', 'close that todo', 'mark that entry done', 'withdraw that entry', or after finishing work an entry describes. Recording new work is its companion skill, sinan-todo-add."
---

# Close a work item

An entry closes when its own **Done when** is met — not when the work *feels*
finished, and not because a branch exists.

This skill exists because closing is where the failure mode lives: closing
against work that has not actually landed. Recording new work is
`sinan-todo-add`. This only closes.

## The files

- **`.sinan/todo/<id>.md`** — one open item per file.
- **`.sinan/todo/done/`** — items that were completed.
- **`.sinan/todo/withdrawn/`** — items closed having produced nothing.

Nothing regenerates these, so a bad edit is a real loss. Closing moves a file,
so openness is where the file sits rather than a field. That removes the
union-merge interleaving, not every collision — see **Merge hazard** below.

## Before you move anything

### 1. Check the entry's own Done when, criterion by criterion

Read the entry's **Done when** and verify each line by its kind —
`sinan-todo-add` marks every criterion `command:` or `prose:`. A `command:`
criterion is verified by running it (recording the command and its exit code)
— or, when that exact command already exited 0 inside an orchestrator-executed
`sinan-branch-review` full-gate run (never a builder self-report), by reusing
that certified result iff `.sinan/bin/sinan-verify tree-match --repo
<primary-checkout> --expected-tree <certified-tree-sha> --rev <landed-sha>
--ignore-dir <run-reports-dir>` passes (where `<run-reports-dir>` is the bound
`Run reports` directory, default `.sinan/runs`) **and** — whenever
`refs/heads/<default-branch>` has moved past `<landed-sha>` (for example,
delayed/resumed closure or a post-landing commit on `<default-branch>`) —
`.sinan/bin/sinan-verify tree-match --repo <primary-checkout> --expected-tree
<certified-tree-sha> --rev refs/heads/<default-branch> --ignore-dir
<run-reports-dir>` also passes; any diff outside `<run-reports-dir>` on
`<landed-sha>` or current `<default-branch>` fails `tree-match` and requires
re-running the command.
Nothing else counts. When reusing a certified result, the **Resolution.** line
must record the exact command, exit 0, the certified commit/tree SHA as
command-reuse provenance (distinct from the landed completion commit
`<landed-sha>` cited in `by:`), and the `sinan-verify tree-match --ignore-dir
<run-reports-dir>` check verifying equivalence on `<landed-sha>` (and
`refs/heads/<default-branch>` if it moved past `<landed-sha>`). A `prose:` criterion — or
one an older entry left unmarked — is verified by a reader:
record a sign-off naming who verified it and what they looked at; a bare "met"
is an assertion, not a verification. Both records go in the **Resolution.**
line, one per criterion.

If a criterion cannot be verified, **say which one and stop.** Do not close on
"probably".

If the work turned out differently from what the entry proposed, that is fine
and common — record it in the **Resolution.** line below. What is not fine is
closing while a criterion is simply unmet.

### 2. Verify any commit the closure cites

**Any completion commit the closure cites (`<landed-sha>` / frontmatter `by:`)
must be on the mainline of the repository it names.** A commit sitting on an
unmerged branch is not a completion: the work is invisible to every future
session, which is usually the entire point of the entry.

```bash
git merge-base --is-ancestor <landed-sha> refs/heads/<default-branch> && echo landed || echo NOT LANDED
```

Check the repository the work actually landed in, against *its* own mainline:
the **Default branch** binding in `.sinan/bindings.md` names this
repository's, and a repository nested inside it may use another. This check
exists because an entry was once closed citing a commit that was one merge
behind its mainline, so the change it described was never in effect. A
pre-squash certified commit/tree SHA recorded in `**Resolution.**` strictly as
step 1 command-reuse provenance is not a completion commit and need not be a
mainline ancestor — it is anchored to mainline by step 1's `tree-match
--ignore-dir <run-reports-dir>` equivalence against `<landed-sha>` (and
`refs/heads/<default-branch>`).

## Closing

1. Record the closure on the entry — two keys in the frontmatter:

   ```yaml
   completed: YYYY-MM-DD
   by: <commit SHA, or run>
   ```

   and one line at the end of the body:

   ```markdown
   **Resolution.** <what was actually done, how it differed from the plan, and
   the per-criterion evidence from step 1>
   ```

2. Leave the original **What / Why / Gotchas / Done when** untouched. The value
   of a completed entry is that it shows what was believed at the time against
   what turned out to be true. Never rewrite history to match the outcome.

3. Move it, keeping its name — anything that referenced the ID stays valid,
   including entries already closed:

   ```bash
   .sinan/bin/sinan-todo close <id>
   ```

   It moves the file and commits the move alone, refusing anything unsafe.
   **If it refuses, fix what it names** rather than moving the file by hand —
   the checks are the point.

## Withdrawing instead of completing

**Never delete an entry to close it.** An item that turns out to be wrong,
obsolete, or overtaken is *withdrawn*, which is its own state and not a
completion: a closure that produced nothing is a different record from a
completion, and one directory for both loses that distinction permanently.
"Overtaken" is a real and common resolution — an entry whose defect class was
eliminated by an unrelated change is withdrawn with that change named.

Record it on the entry, then move it:

```yaml
withdrawn: YYYY-MM-DD
by: <commit SHA, or run>
```

```markdown
**Resolution.** withdrawn — <why, and what overtook it if anything did>
```

```bash
.sinan/bin/sinan-todo withdraw <id>
```

It refuses `completed:` on a withdrawn entry, by name: that key is what would
record a fruitless closure as a completion. Step 1's Done-when verification
does not apply — a withdrawal is the case where the criteria will never be
met, and the **Resolution.** line says why instead.

## Merge hazard

Two branches that file the same ID and move it on one side merge **cleanly**
into an entry in two states at once: the two paths differ, so git sees nothing
to raise. `sinan-todo add` refuses a collision it can see, and a branch it has
not merged is one it cannot. Resolving a delete/modify conflict as "keep the
version I edited" lands in the same state. Every pair of the four states can
arrive that way, not only open and closed. After any merge that touched
`.sinan/todo/`:

```bash
.sinan/bin/sinan-todo check
```

It names each ID beside every state holding it, and its refusal carries the
rule: **merge them**, keeping the copy whose state records the outcome,
carrying over what exists only in the other (a Plan block, evidence appended
after the branch), then `git rm` the other. Two of the four states record an
outcome — `closed` and `withdrawn` — so the rule decides every pair except
the two `check` defers to this section by name:

| the pair `check` names | keep | why |
| --- | --- | --- |
| `open parked` | the open copy | neither records an outcome. Parked is a proposal awaiting evidence, and being open says the evidence arrived |
| `closed withdrawn` | ask, then keep the one that happened | both record an outcome and they contradict — a completion and a closure that produced nothing. Never resolve it by keeping the closed copy on the grounds that `done/` is where closures live: that is exactly the record decision 15 says `done/` cannot hold |

Three or four states at once needs no ranking and no further rule: at most two
copies record an outcome, so the same rule and the same two rows decide it.

What `git rm` takes is gone: a withdrawn copy the rule discards holds the
`**Resolution.** withdrawn — <why>` line that is the whole record of that
withdrawal, and `open withdrawn` resolved as "the work is live again" is where
it is lost. Move it into the kept copy as history first — that is the
"carry over what exists only in the other" step, and it is not optional.

The same slug filed on the same date is the loud case: one path, two bodies,
and git stops the merge with an **add/add conflict**. The check above pairs
two paths; two open bodies share one path, so here the conflict is the
warning. Resolve it, never prevent it. Same item: merge the
bodies into one entry keeping the union of evidence, never pick a winner. Two
items that collided on a slug too generic to be a name: refile one under a
specific slug. What is forbidden is suffixing the ID to disambiguate the *same*
item — that trades a conflict git raises for two entries nothing detects.

## Report

Give the ID, the resolution in one line, and anything the closure freed — a
blocked entry that is now unblocked, a dependent item that can start. If you
declined to close, name the unmet criterion rather than describing the work
that was done.

## Quality bar

- [ ] Every **Done when** criterion is verified by its kind — exit code, or
      named sign-off — or the close was declined.
- [ ] Any completion commit cited (`<landed-sha>` / `by:`) is on its
      repository's mainline (and any pre-squash certified SHA recorded for
      step 1 command-reuse provenance is anchored via `tree-match --ignore-dir`).
- [ ] The original entry text is unmodified; only the closure fields were added.
- [ ] An entry that produced nothing was withdrawn, never recorded as completed.
- [ ] No ID is in two tracker states at once.
