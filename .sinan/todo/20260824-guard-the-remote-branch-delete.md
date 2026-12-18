---
added: 2026-08-24
found-during: review of remote branch deletion in publication-pr.md
owner: bin/sinan-land, skills/sinan-run/publication-pr.md
cost: one fetch in the guarded path
blocks: nothing — the prose gate ("expect MERGED before touching anything") stands
tags: bin, skills, design
---

**What.** Give the publication flow's one destructive hand-run step —
`git push origin --delete <branch>` — a deterministic proof: a `sinan-land`
flag such as `--delete-remote <remote>` that fetches and requires
`git merge-base --is-ancestor <branch-tip> <remote>/<default>` before
deleting the remote branch, leaving the `gh pr view` poll as judgment about
when, not whether.

**Why.** Fired while the PR is still open — a pending protected push, a
misread `gh` JSON — the delete makes GitHub close the PR unmerged: the forge
trail ends in a closed, unmerged PR even though the local merge exists.
Today the only gate is a comment. That is the written-rule-instead-of-script
shape whose measured failure motivated `sinan-land` itself (design decision 12).

**Gotchas.** The ancestor proof must run against a freshly fetched
`<remote>/<default>`, not the last-known ref — the whole point is proving
the forge has the commits now. A forge squash means the branch tip is never
an ancestor: the guard must either refuse there (correct — the remote branch
still carries the only full history) or accept an explicit tree proof.
Use a fake remote in `tests/land.sh` to keep the test offline.

**Done when.** The publication flow's delete step is a `sinan-land` invocation
whose refusal names what is missing, `publication-pr.md`'s code block uses it,
a `tests/land.sh` case proves both the refusal (PR not merged) and the pass,
and `tests/gate.sh HEAD` passes.
