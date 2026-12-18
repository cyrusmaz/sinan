# Landing where the host squashes

Read only when the host's `Landing` binding is squash. Everywhere else §4's
`sinan-land` sequence is the landing and this file does not apply. Nothing here
changes §4's landing-authority gate, the evidence bar, or the `Sinan-*` trailers —
it is the one landing path the script does not own.

`sinan-land`'s `--no-ff` merge is what preserves commit identity, so a squash
host leaves the script's path deliberately, not by exception. Everything below
follows from the branch's commits not surviving as commits.

- **Land by the host's own rule, from the primary checkout.** A squash run
  inside the loop's worktree reports success while squashing nothing — the same
  false-success shape that made the normal landing a script.
- **Say in the report that the per-iteration `Sinan-*` trailers will not survive
  it**, put the provenance roll-up (§5) into the landed commit's body, and place
  the structured `Sinan-{Orchestrator,Builder,Reviewer}-*` actor trailers at the
  bottom of the squash commit message — which is then the only durable home the
  record has. Render both before the squash, while the commits still exist:
  `.sinan/bin/sinan-report provenance` (roll-up) and
  `.sinan/bin/sinan-report provenance --trailers-only` (commit trailers).
- **The landed change must reference the item** so the trail survives.
- **Never run `sinan-land` on that branch afterwards.** The branch is no
  ancestor of the squash commit, so a plain run would land the same work a
  second time as a full-history merge.
- **Run `.sinan/bin/sinan-land-squash` from the primary checkout after the
  squash lands** (either locally or on the forge):

  ```bash
  .sinan/bin/sinan-land-squash <branch> --repo <primary-checkout> \
    --worktree <worktree-path> [--squash-commit <rev>]
  ```

  It fetches upstream before proving, verifies the branch's changes landed on
  the default branch (even when default moved before or after the squash),
  fast-forwards a clean local default when needed, removes the worktree,
  deletes `<branch>` only after the proof passes, and runs
  `.sinan/bin/sinan-todo check` on the committed default. Every refusal is
  final and leaves the branch and worktree intact; never bypass a refusal with
  a hand-run `git branch -D`.
