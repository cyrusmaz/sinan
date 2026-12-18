# Process-group cleanup and signal fixtures — 2026-12-18

## Context: fixing `bin/sinan-agent-run`'s `terminate_process_group()` after session-leader exit (`20261217-sinan-agent-run-terminate-group-after-leader-exit`, landed at `b3987bd`)

### 1. `subprocess.Popen(..., text=True)` post-termination `communicate()` masks timeouts with `UnicodeDecodeError` and CPython 3.12 `KeyboardInterrupt` retries raise `AttributeError`

When `terminate_process_group()` kills an active child or surviving descendant mid-UTF-8 multibyte write (for example, `b"progress: \xc3"` before `b"\xa9"`), a subsequent `process.communicate()` on a `text=True` pipe raises `UnicodeDecodeError` instead of returning control to the `TimeoutExpired` or `KeyboardInterrupt` handler — turning an expected exit-2 `RunnerError` into an uncaught exit-1 traceback (reproduced at `ad095a1` across Claude, Codex, and Antigravity fake binaries). Separately, on CPython 3.12.3, calling `process.communicate()` a second time inside `except KeyboardInterrupt:` after `SIGINT` interrupts the first `communicate()` during initial `stdin.flush()` fails with `AttributeError: 'Popen' object has no attribute '_fileobj2output'` because `_communication_started` is already `True` before `_fileobj2output` is initialized (reproduced at `60ac024` via a trace hook on `Popen._communicate()`).

**Kind:** world surprise

**Mitigation:** **Use binary pipes on `subprocess.Popen` in timeout/signal-managed runners (`bin/sinan-agent-run:210-251`), decode normal completion strictly inside the `try:` block, decode post-timeout drains with `errors="replace"`, and omit any second `process.communicate()` in `except KeyboardInterrupt:` once `terminate_process_group()` has reaped the leader and a `finally:` closes the streams.**

### 2. Signal and process-group fixtures fail under Linux `PR_SET_CHILD_SUBREAPER` delayed reaping and inherited `SIG_IGN`

Two host-environment behaviors break naive process-group tests even when the production code is correct: (1) on Linux, an exited orphan descendant held unreaped by a child subreaper (`prctl(PR_SET_CHILD_SUBREAPER, 1)`) remains a zombie in its process group so `os.killpg(pgid, 0)` continues succeeding instead of raising `ProcessLookupError` (reproduced at `60ac024` under a Python subreaper wrapper: `125 passed, 2 failed`); (2) Python preserves inherited `SIG_IGN` dispositions across `fork`/`exec`, so running a suite from a non-interactive background shell job (`cmd &`, which ignores `SIGINT`) or a wrapper with `trap '' TERM` silently disables `KeyboardInterrupt` or default `SIGTERM` termination in test drivers and spawned descendants (reproduced at `60ac024` with `(trap '' INT; bash tests/runner.sh)` -> `123 passed, 4 failed`, and at `1a37820` with `(trap '' TERM; bash tests/runner.sh)` -> `127 passed, 1 failed`).

**Kind:** world surprise · cross-session recall

**Mitigation:** **Detect real descendant death via FIFO write-end EOF rather than `os.killpg(pgid, 0)` polling whenever a test does not directly reap the descendant; simulate or inject `ProcessLookupError` deterministically when asserting probe-exit timing; and explicitly install `signal.signal(signal.SIGINT, signal.default_int_handler)` in `SIGINT`-testing drivers and `signal.signal(signal.SIGTERM, signal.SIG_DFL)` in descendants that rely on default `SIGTERM` exit before signaling readiness.**
