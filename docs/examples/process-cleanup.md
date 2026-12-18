# Cleaning up after the process group leader exits

**Clean pass in four rounds.** Abridged from a self-hosted run that started
on December 17, 2026. Antigravity built the change and Codex reviewed it.

## What needed to work

An agent can start a child and exit while the child keeps running. On
timeout or interruption, [sinan-agent-run](../../bin/sinan-agent-run)
must still signal the process group. Cleanup can stop when the operating
system reports that the group no longer exists.

## Why it took four rounds

| Round | Elapsed | Findings | What the reviewers caught |
| --- | ---: | ---: | --- |
| 1 | 24m 16s | 5 | The full gate passed. An interrupt during the grace period could still skip the final kill signal. Stopping a process midway through a multibyte character could also break output decoding. |
| 2 | 30m 43s | 9 | A second call to `communicate()` after an interrupt could fail while flushing stdin. A test allowed just 50 ms for setup and could time out before exercising cleanup. |
| 3 | 29m 32s | 2 | Both findings concerned the tests. A fixture could inherit an ignored `SIGTERM` from the calling shell. |
| 4 | 18m 35s | 0 | The fixture restored the signal handler. The closing reviewer checked normal execution, a shell ignoring `SIGTERM`, and delayed reaping of orphaned processes. |

The fourth round verified a test-only fix. One finding from each of rounds
two and three was deferred. The recorded rounds took **1h 43m 06s** in all.

## Try it

Run `bash tests/runner.sh` from the repository root. The
[process cleanup lesson](../lessons/2026-12-18-process-group-cleanup-and-signals.md)
explains why observing the group leader alone can give the wrong answer.
