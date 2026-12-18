# Codex JSONL Parsing and Python `splitlines()` — 2026-12-16

## Context: Round 2 Codex reviewers crashed after a U+2028 worktree fixture landed in `tests/runner.sh`

### 1. Python `str.splitlines()` splits valid RFC 8259 JSONL on literal U+2028 inside JSON strings

`codex exec --json` serializes JSONL events separated by LF (`\n`) without escaping U+2028 (LINE SEPARATOR, valid unescaped inside RFC 8259 JSON strings). Because `bin/sinan-agent-run` parsed child stdout with `stdout.splitlines()`, any JSONL event whose tool output or file path contained a literal UTF-8 U+2028 was cut mid-string and rejected with `sinan-agent-run: Codex returned malformed JSONL at line <N>: Unterminated string starting at: ...` (exit 2). Adding a U+2028 linked-worktree test in Round 2 immediately killed two consecutive ~12-minute Codex review runs (`task-73`, `task-74`) on `b8eb7d0d2ee8545d3f1dc43995b138369aba2947` before the root cause was fixed in `0181f67ce` (certified at `bd3149455f9819a5e122294869cd1d89e0c6ae2e` via `tests/runner.sh`'s `FAKE_MODE=u2028_event` check).

**Kind:** world surprise · cross-session recall

**Mitigation:** **Split JSONL/NDJSON streams strictly on LF (`stdout.split("\n")` with `.removesuffix("\r")`), never `str.splitlines()`.** When checking existing parsers in `bin/` at `bd3149455f9819a5e122294869cd1d89e0c6ae2e`, run `git grep -n "splitlines" bin/` (2 callers remain in `bin/sinan_defs.py` at lines 577 and 612 for `claude_result_payload` and `agy_stream_result`); switch any JSON-line parser you touch to LF-only splitting and include a literal U+2028 string payload in its fixture.
