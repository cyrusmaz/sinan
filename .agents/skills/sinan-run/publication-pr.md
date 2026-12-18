# Publishing a loop as a pull request

Read when the loop's preflight resolved publication to `pr`. This is a
publication layer: two insertions into the loop's existing flow. It changes
nothing about the evidence bar, adjudication, the clean-pass rule, reviewer
isolation, or the `Sinan-*` trailers; at landing it reads the PR's CI checks
before `sinan-land` runs, leaving `sinan-land` itself git-only. The git trailers
remain the canonical provenance; the pull request mirrors them.

## Insertion (a) — at exit, before the verdict is presented

From the loop's worktree, once the run report's final revision is committed
on the branch:

```bash
git push -u origin <branch>
gh pr create --base <default-branch> --head <branch> \
  --title "<type>: <item or slug>" --body-file <generated body> [--draft]
```

If the local `<default-branch>` is ahead of `origin/<default-branch>` (which
`sinan-preflight` reports on its `base branch:` line without refusing), the PR
diff will include those unpushed default-branch commits until `<default-branch>`
is pushed.

The PR state mirrors the approval gate:

- clean pass — MERGEABLE, zero actionable findings, and no §3.5 stop-loss pause
  — ready for review, no `--draft`;
- N exhausted, stopped with findings open, or paused on §3.5's
  mechanism/trust-boundary stop-loss (including when zero actionable findings
  remain) — `--draft`, and the body's Outcome section states the stop-loss pivot
  and/or lists any open findings verbatim.

Then record the PR number and URL in the run report, commit, and push again
(the open PR follows the branch), and present the URL with the verdict. CI
starts on this push and is normally pending at presentation, so insertion (b)
reads the PR's checks right before `sinan-land` runs. The
body file is generated from the template below at a path outside the
repository or ignored by it, and is never committed.

If the user raises N at the gate and the resumed loop ends clean, the PR
already exists as a draft: push the new commits, regenerate the body from the
same template (`gh pr edit <number> --body-file`), and `gh pr ready <number>`.
The PR state keeps mirroring the gate; it is never created twice.

## Insertion (b) — pre-landing PR checks and post-landing sync

**Before `sinan-land` runs, read the pull request's CI checks** and show their
state to the user — `sinan-land` itself stays git-only and forge-free:

```bash
gh pr checks <number>
# when nonzero, separate failing checks from no CI configured:
gh pr checks <number> --json name,bucket,state
```

The user's landing approval must name the PR's check state. Action by state:

- **Pass (exit `0`, all checks passing):** report the passing checks and proceed
  to `sinan-land` once the user approves.
- **Pending (exit `8`, any check queued or running):** do not land yet. Wait for
  pending checks (or ask the user whether to wait or stop with the PR open),
  then re-read `gh pr checks <number>` before `sinan-land`.
- **Failing (nonzero exit with any check failing or cancelled):** stop the
  landing by default. A failing check lands **only** on an explicit user
  approval that names the failure, **and** with the PR body explaining the
  failure (update with `gh pr edit <number> --body-file <generated body>`
  before `sinan-land` if the explanation is not already there).
- **No checks reported (`gh pr checks` exits nonzero with `no checks reported`
  and `--json` returns `[]`):** **not a failure** — the host has no CI checks
  on this PR. State "no checks reported" when asking for landing approval, and
  proceed once the user approves.

Once approved, run §4's `sinan-land` in the primary checkout with the verdict as
the merge body (honoring the host's `Landing` binding). The landing already
removed the worktree and the local branch; the branch's commits survive inside
the landed merge (`<merge-commit>^2` re-creates the ref if it is ever needed).
Then, still from the primary checkout:

```bash
git push origin <default-branch>     # GitHub marks the PR merged when the
                                     # branch's commits reach the base
gh pr view <number> --json state     # expect MERGED before touching anything
git push origin --delete <branch>    # the remote ref is the last cleanup
```

Never `gh pr merge`: the landing commit is the local merge, and the forge
only observes it. A remote ref that is already gone — GitHub auto-deleted it
on merge — is not a failure.

If the default-branch push is rejected by branch protection: stop and report,
never retry with another strategy. If the user squash-merges the PR on GitHub
instead (or on a squash `Landing` host), run `.sinan/bin/sinan-land-squash`
per `landing-squash.md` from the primary checkout to fetch, prove the squash
landed, fast-forward local default, remove the worktree and local branch, and
run `sinan-todo check`; any remaining divergence between local and origin
default is resolved with the user.

## Pull request body

Assembled from artifacts the loop already holds — no new prose is written for
it. Title: `<type>: <item or slug>`.

```markdown
## Task
<task statement — the tracker entry's What plus Plan, or the restated free-text task>

**Done when.** <acceptance criteria>

## Outcome
<verdict: clean pass — MERGEABLE, zero actionable findings, after <i> of <N> iterations
 | N exhausted with findings open | N exhausted — final fixes awaiting verification
 | stopped with findings open
 | paused on mechanism/trust-boundary stop-loss>

<stop-loss pivot summary and/or the open findings, verbatim, when any>

## Iterations
### Iteration <i>/<N>
- Orchestrator: <runtime> · <exact model id> · <effort>
- Builder: <runtime> · <exact model id> · <effort> · <native | adapter>
- Reviewer: <runtime> · <exact model id> · <effort> · <native | adapter>
- Commits: <sha> <subject> — one line per commit carrying this Sinan-Iteration trailer

## Run report
`<path of the run report on the branch>`

## Provenance
The `Sinan-*` trailers on every commit of this branch are canonical; this description mirrors them.
```

Iterations come from `git log --format='%h %s%n%(trailers)' <merge-base>..<branch>`,
grouped by the `Sinan-Iteration` trailer — the trailer identifies the iteration,
never the commit count, and an iteration with several commits lists them all.

## Failure rules

- Missing `gh`, authentication, remote, or push permission is a hard preflight
  failure before branch or worktree creation; discovered later, stop with the
  branch intact. Never run the loop unpublished and report it as done.
- `git push` rejected — stop with the branch intact; never force, never rebase
  to make it fit.
- `gh pr create` fails — stop; the branch is pushed, say so, and leave it
  pushed for the user.
- Default-branch push rejected by branch protection — stop and report per
  insertion (b); never retry with another strategy, never `gh pr merge`.
- Failing PR checks — stop the landing unless the user's approval names the
  failure and the PR body explains it; pending checks wait and re-read before
  landing; no checks reported is not a failure.
- `gh` as a publication value is reserved and not implemented — a hard
  preflight failure, never treated as `none` or `pr`.
- The landing itself already removed the worktree and the local branch —
  insertion (b)'s design, with the commits surviving as `<merge-commit>^2`.
  The remote branch is the one cleanup that waits: never `git push origin
  --delete <branch>` until the PR state is `MERGED` on the forge.
