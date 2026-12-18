# Git safety positive index coverage and Ruff py314 exception tuples — 2026-12-18

## Context: Implementing and hardening `bin/sinan-uninstall` across 5 adversarial review rounds

### 1. Scoped `git status --porcelain` silently omits untracked files inside nested repos, under `core.ignorecase=true` collisions, and behind `--skip-worktree`/`--assume-unchanged` (where lowercase `s` means both)

Treating an empty `git status --porcelain -z --ignored -uall -- <path>` record as proof that a planned file is cleanly tracked caused silent deletion of local edits across three distinct host states in `bin/sinan-uninstall` (Rounds 1–3):

1. Files inside a nested Git repository or linked worktree under a walked subtree return no records when queried by individual path from the outer repository.
2. On a case-sensitive filesystem with `core.ignorecase=true`, an untracked case-colliding file (e.g., `.sinan/BINDINGS.md` beside tracked `.sinan/bindings.md`) returns no record from either `git status` or `git ls-files -v`.
3. Files marked `--skip-worktree` (`S`) or `--assume-unchanged` (lowercase tag) omit working-tree edits from `git status`; when **both** flags are set on one file via separate `git update-index` calls, `git ls-files -v` emits lowercase `s` (not `S`), so clearing only `--assume-unchanged` leaves `S` active and `git add -A` still skips the deletion.

Reproduced on commit `e16beeab793d02d04882e2182f2b0b7ecd610be3` via `bash tests/uninstall.sh` (`316 passed, 0 failed`, covering nested repos/worktrees, `core.ignorecase=true` collisions, and `--skip-worktree` / `--assume-unchanged` / combined `s` fixtures).

**Kind:** world surprise · cross-session recall

**Mitigation:** **Never treat empty `git status` output as positive proof that Git tracks a file cleanly.** Stop traversal at nested `.git` markers and registered worktree boundaries, require exact-path membership in `git --literal-pathspecs ls-files -v -z -- <batch>` (decoded with `os.fsdecode` so non-UTF-8 locales match filesystem paths), treat lowercase `s` as carrying both `--skip-worktree` and `--assume-unchanged`, and emit separate `git update-index --no-skip-worktree -- <path>` and `git update-index --no-assume-unchanged -- <path>` commands when both are present.

### 2. Parenthesized `except (A, B):` fails `ruff format --check --target-version py314` while unparenthesized `except A, B:` is a `SyntaxError` on Python 3.11

Shipped `bin/` scripts must stay Python 3.11+ compatible and pass multi-version Ruff lint/format checks across `py39`–`py314` without `# noqa`. Under Ruff 0.15.1, 0.16.8, and 0.17.6, `ruff format --isolated --check --target-version py314` rejects parenthesized multi-exception handlers (`except (OSError, RuntimeError):`), rewriting them to PEP 758's `except OSError, RuntimeError:`, which raises `SyntaxError` on Python 3.11.

Verified on commit `e16beeab793d02d04882e2182f2b0b7ecd610be3` via `uvx ruff@{0.15.1,0.16.8,0.17.6} format --isolated --check --target-version py314 bin/sinan-uninstall` (all passed).

**Kind:** world surprise · cross-session recall

**Mitigation:** **Bind multi-exception tuples at module level (e.g., `_RESOLVE_ERRORS = (OSError, RuntimeError)`) and write `except _RESOLVE_ERRORS:`** so both Python 3.11+ execution and Ruff `py314` formatting pass cleanly with zero `# noqa`.
