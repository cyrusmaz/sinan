# sinan bindings

Written by `sinan-setup`; hand edits are welcome, and a re-run shows its
replacement before writing it.

## Repository facts

Resolved by discovery; the host's own statements win if they disagree;
re-run `sinan-setup` to refresh.

- **Verification gate:** `tests/gate.sh HEAD`
- **Default branch:** `master`
- **Landing:** preserve commit identity — merge, never squash or rebase

## sinan settings

- **Lessons:** `docs/lessons/`
- **Worktrees:** `../sinan-worktrees/`
- **Run reports:** `.sinan/runs/`
- **Builder:** `agy` · `gemini-4-neon-high` · `high`
- **Reviewer:** `codex` · `gpt-6.3-astra` · `high`
- **Publication:** pr
