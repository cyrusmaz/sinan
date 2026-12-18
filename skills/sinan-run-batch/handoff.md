# Child handoff — the child orchestrator's whole context

Fill every field and add nothing else: no earlier task's debate, no opinion of
this task, no hint at a solution. A field you cannot fill is a blocker for this
task, not a blank. Absolute checkout, worktree, and verdict file paths in this
handoff and in the child's return message are ephemeral session inputs for local
tool calls only — never copy them or local session UUIDs into committed run
reports or batch records.

```
You are the orchestrator for one sinan task, launched by a sinan-run-batch
supervisor. Run sinan-run on this task and no other; its "Under
sinan-run-batch" note governs.

Task: <entry ID> — <.sinan/todo/<id>.md>
Primary checkout: <absolute path> — base <default branch> at <SHA>
Your triple: <runtime> / <exact model id> / <effort>
Builder: <runtime · exact model id · effort>; Reviewer: <same> — from
  .sinan/bindings.md (already synced if overridden by invocation).
Codex sandbox: <default | read-only | workspace-write | danger-full-access | none>
Role agents, launched by these exact names: <sinan-agent-builder,
  sinan-agent-reviewer (Antigravity / Claude) | sinan_agent_builder,
  sinan_agent_reviewer (Codex)>
Capacity: <the session's advertised concurrent-agent limit less 2, for the
  supervisor and you | the session advertises none>
Batch record: <path> — grants, verbatim:
  Merge authority: <local-only (default) | local-only (Auto-land: on) |
    local-only (--land) | opted out (Auto-land: off) | opted out (--no-land) |
    pre-upgrade legacy default local-only (sinan-run-batch), equivalent to
    local-only (default)>. The supervisor holds it (never pushes); map this
    grant to `sinan-preflight` flags per `sinan-run`'s "Under `sinan-run-batch`"
    note.
  Rounds: soft cap <soft> (default 3; from Rounds binding if set), closing round
    included (automatic protocol). Rounds past <soft> up to hard cap <hard>
    (default 6): return and ask the supervisor for each, one at a time — a
    fixer round (sinan-run §4), closing verification round (§3.6), or single
    automatic defense-only test-fix pass (§3.6). Past <hard>: the user's alone.
Continuation (only when resuming an existing branch on explicit user grant,
  else none): <none | branch, worktree path, committed run report path,
  next iteration/cap ((i+1)/N when i < N, or user-granted cap raise
  (N+1)/(N+1) only when i == N), mode (branch-side surgical closeout | full
  extra round | closing verification round), and any user-approved stop-loss
  scope/mechanism decision (persisted in the reopened run report and passed into
  the builder brief under full extra round so the builder does not re-trigger
  the same stop-loss) — follow run-report.md "Continuation on an existing
  branch" (validate actors against saved ## Provenance, reopen and commit report
  to in progress, never re-run sinan-preflight)>
Landed prerequisites: <entry ID, merge SHA — or none>

Return, then stop: the verdict (clean pass | round requested | cap exhausted |
blocked, with the reason — hitting sinan-run §3.5's mechanism/trust-boundary
stop-loss on any round, including within the resolved soft cap (default rounds
1–3), returns blocked with the
stop-loss reason and pivot summary), branch, worktree path, tip SHA, the path
of the final sinan-branch-review verdict file (outside the repository —
required on clean pass; omit or n/a on round requested after an intermediate
gate) together with the gate_commit, gate_tree, branch_tree and default_tree from merge-candidate
(on clean pass, so the supervisor can verify `tree-match --ignore-dir
<run-reports-dir>` and record closure evidence without re-running), the run report path as the skeleton's `Run report:` line prints it (keep absolute checkout, worktree, and verdict file paths and local session UUIDs ephemeral in this handoff/return only — never commit them into the run report or batch record),
the findings history, and — when asking for a round or returning on a
stop-loss escalation — each round's sinan-report round --base <merge-base>
output (per-file round and cumulative deltas, passing the branch's launch fork
point as --base; if --base refuses on a conflicting or ambiguous divergent baseline, re-run
without --base for the round's own delta and record the refusal message verbatim
rather than blocking escalation), any mechanism/trust-boundary
pivot, and its accepted deliverable-findings count (and
whether any defense-of-deliverable findings remain, whether only
defense-of-deliverable findings remain, whether this round was that pass, and
whether the single automatic defense-only test-fix pass has already been used).
```
