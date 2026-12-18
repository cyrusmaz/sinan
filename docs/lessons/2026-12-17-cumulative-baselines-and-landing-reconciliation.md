# Cumulative Git Baselines and Multi-Mode Landing Rules — 2026-12-17

## Context: `feat/todo-20261216-architectural-divergence-stop-loss` (Rounds 1–6)

### 1. Single-result `git merge-base` silently drops a second common ancestor after concurrent default-branch syncs

When a local default branch carries an unpushed commit `L`, an independent upstream commit `R` advances `origin/<default>`, the task branch merges `R`, and a concurrent session independently merges `L` and `R` onto `origin/<default>`, `git merge-base --all origin/<default> <tip>` returns **both** `L` and `R` as best common ancestors. Calling single-result `git merge-base` returns only one of them (such as `L` when `L` has the later timestamp), so diffing from that single ancestor silently charges all of `R`'s upstream lines to the task branch. This survived two fix rounds before `git merge-base --all` plus maximal-ancestor filtering closed it.

**Kind:** world surprise · cross-session recall

**Mitigation:** **Always use `git merge-base --all` when computing a branch baseline against a ref that may have merged divergent history.** Take the maximal incomparable subset of `{launch_base} | set(sync_bases)`, combine two incomparable baselines via `git merge-tree --write-tree --no-messages` (capturing raw bytes before checking exit status), and fail closed if more than two incomparable ancestors remain or if `merge-tree` conflicts.

### 2. Grouping `Publication: pr` with forge-squash landings breaks one of the two landing paths

Rules for updating tracker entries around landing failed across two rounds because `Publication: pr` spans two distinct git flows: normal `sinan-land` merges locally onto `<default-branch>` and pushes (so local `<default-branch>` is never fast-forwarded to `origin/<default-branch>`), whereas `landing-squash.md` merges on the forge and relies on `sinan-land-squash` fast-forwarding local `<default-branch>` (so any local-only commit on `<default-branch>` before the forge squash triggers a divergence refusal).

**Kind:** agent process failure · cross-session recall

**Mitigation:** **When writing any pre- or post-landing rule that touches `<default-branch>`, enumerate all three landing paths explicitly — local-only `sinan-land`, normal `Publication: pr` (`sinan-land` + push), and forge-squash (`landing-squash.md` / `sinan-land-squash`) — and verify whether each path pushes local commits or fast-forwards to `origin/<default-branch>`.**
