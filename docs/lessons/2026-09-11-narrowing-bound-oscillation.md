# A prose bound that oscillates round to round — 2026-09-11

## Context: the loop that landed the builder's claim rule (entries 20260910-builder-claim-rule-at-committed-tree, 20260902-claims-rule-derived-counts, 20260902-loop-run-closing-round-pre-approval)

### 1. Each fix to the narrowing clause satisfied its finding's scenario and reopened the previous one

The clause "a categorical claim is one you tried to falsify there, or
narrowed until it holds" was found unbounded in round 1 (a docstring the
contract requires gets narrowed instead of the code fixed), bounded "to the
contract" in round 2, found to have no referent for a report claim in round
2's review ("all 237 mutants kill" has no contract to narrow to), rewritten
in the closing round as "to what is actually true at that tree ... and,
where the claim is contract prose, no further than the contract", and found
in the closing round's review to exclude a docstring again — the round-1
scenario, back through the new filter. Three rounds, one clause, and every
fix was verified against the finding that asked for it and not against the
finding before it. The run report's findings history is the record; the
last state is filed, not fixed, because the closing round has no round after
it.

**Kind:** agent process failure

**Mitigation:** **when a finding asks for a bound on a rule, brief the fix
with every scenario the rule has already been held to, not only the new one,
and make the reviewer of that round re-run the earlier scenarios by name.**
A prose bound has two failure directions and a fix for one is the other's
counterexample; the scenario list is the only thing that stops the
oscillation, and it lives in the orchestrator's adjudication notes, which no
brief carries unless it is told to.
