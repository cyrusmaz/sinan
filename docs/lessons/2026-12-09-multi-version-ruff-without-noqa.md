# Multi-version Ruff without `# noqa` — 2026-12-09

## Context: `fix/todo-20260824-loop-defs-ruff-clean` (rounds 1–4 across Ruff 0.15.1, 0.16.8, and 0.17.6)

### 1. Any `# noqa` suppression in shipped stdlib scripts breaks across Ruff versions or Python targets

Shipped scripts under `bin/` carry no repository-local Ruff config, so host CI
lints them under whatever Ruff version and `requires-python` the host pins.
Across Ruff 0.15.1, 0.16.8, and 0.17.6, default rule sets conflict directly on
`# noqa`: Ruff 0.15.1 enables `E402` without `RUF100`, Ruff 0.16.8 targets
Python 3.10 with `RUF100` enabled (making `# noqa: UP017` an unused directive),
and Ruff 0.17.6 disables `E402` while enabling `RUF100` (making `# noqa: E402`
an unused directive). Similarly, dropping `from __future__ import annotations`
to clear `TC003` on Python 3.11–3.13 triggers `FA102` when a host's
`pyproject.toml` declares `requires-python = ">=3.9"` and still fails `TC003`
on `--target-version py314`.

Reproduced at `4e174fc8f24f6fcb9ce2bfe1c5fe3f75495141c4` via `uvx ruff@0.15.1`,
`uvx ruff@0.16.8`, and `uvx ruff@0.17.6` (`check --isolated` and
`format --isolated --check` across `py39`–`py314`, `TC`, `ICN`, `FA`, `E402`,
`PLC0415`, `RUF100`, `UP`, `I`).

**Kind:** world surprise

**Mitigation:** Eliminate the diagnostic structurally instead of adding
`# noqa` in shipped `bin/` scripts:
- Load post-guard or post-`sys.path` modules (`sinan_defs`, `tomllib`) with
  `importlib.import_module(...)` at module level (avoids `E402`, `PLC0415`,
  and `RUF100`).
- Use `import datetime as dt` above the pre-3.11 guard and `dt.UTC` inside
  guarded runtime functions (avoids `UP017`, `ICN001`, `RUF100`, and pre-3.11
  `ImportError`).
- Keep `from __future__ import annotations` and bind `collections.abc` typing
  imports in a runtime alias (e.g. `LineIterator = Iterator[str]`) so `FA102`,
  `TC003`, `UP035`, and `typing.get_type_hints(...)` all hold from `py39`
  through `py314`.
