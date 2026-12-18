---
added: 2026-08-24
found-during: dependency or environment drift in at least four of seven early runs
owner: skills/sinan-run/SKILL.md §2 and §3.2
cost: none — skill prose plus the gate
blocks: nothing — deferred by choice
tags: skills, design
---

**What.** Absorb three measured rules about where and how the objective gate
runs: build a dependency directory in the worktree rather than repairing the
primary; run the gate in an engine worktree under the repository's worktree
root, never a scratch clone, when the host derives configuration from checkout
layout; and run base-versus-branch suites concurrently only when the suite is
tmp-isolated.

**Why.** Each rule is a run that lost time learning it, and every run
converged on the same remedy independently:

- A broken primary `.venv` — interpreter mismatch, foreign shebangs — hit
  0954, 1013, 1114 and both 0822 runs. 0954's proposal: when the primary
  checkout's dependency directory is unusable on this machine, build one in
  the worktree, **never repair the primary**, and keep the gate command
  literal.
- 1114 spent **three final-gate attempts** learning that a scratch clone is
  not the repository when the host derives configuration from checkout layout:
  missing sibling libraries produced 43 skips, and a leaked environment
  variable produced 5 false failures.
- 1013 ran base and branch suites **concurrently** and got a false delta from
  a test writing a fixed `/tmp` path.

**Gotchas.** Two suites writing to the same path can interfere even on an
idle host. This risk is independent of machine load. Preserve the default
isolation of the clone and the commit snapshot. Describe how a host that
derives its configuration from the checkout layout can opt into a compatible
layout without changing the primary checkout.

**Done when.** §2 explains how to build dependencies without repairing the
primary checkout. §3.2 covers layout-sensitive hosts and requires isolated
temporary paths for concurrent comparisons. Each rule cites the observed
failure that motivated it. `tests/gate.sh HEAD` passes.

**Files.**
`skills/sinan-run/SKILL.md` — §2, §3.2
