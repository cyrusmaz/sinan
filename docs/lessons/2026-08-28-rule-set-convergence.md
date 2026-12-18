# Rule-set convergence — 2026-08-28

## Context: the `loop-run` on `20260827-loop-run-contract-distance-and-claim-narrowing` — four rounds plus an orchestrator direct fix at the exit gate, findings per pass 10, 10, 10, 6, 3, ended N exhausted with findings open at `ba06b2b`. Report: `.loopkit/runs/20260828T1330Z-feat~todo-20260827-loop-run-contract-distance-and-claim-narrowing.md`. These are the three that survived rounds, split reviewers, or were seeded by the loop itself.

### 1. A rule stated in three places does not converge under adversarial iteration

The regression rule — *a defect this branch introduced in behaviour that
worked before it is `fix-here`* — lived in `skills/loop-run/SKILL.md` §3.5, in
§3.6's closing-round scope, and a third time in `review-angles.md`'s
brief-composition contract. Every change to it needed three coordinated edits.
Round 3 changed §3.5 and left §3.6 contradicting it; round 4 changed §3.6 and
left it contradicting §3.5 for two of six reach/regression cells; the
orchestrator's own exit fix changed §3.5 and §3.6 and left `review-angles.md`
stating the un-narrowed rule. Each miss was a real, evidenced finding the next
pass raised, and each pass was diligent — the exit review's first finding was
literally *"you updated two of the three copies"*. That is why the finding
count never fell below the rate at which fixes introduce defects: every round
could correct a genuine contradiction and create another.

`AGENTS.md` already forbids the pattern — *"a skill points at the script,
test, or template that carries a rule — it does not describe it a second time
in prose"* — and the change under test violated that rule in its own
construction. The triplication was invisible as a defect because each of the
three statements was individually correct when written.

**Kind:** cross-session recall

**Mitigation:** **before editing a rule, `grep` for every statement of it and
count them.** If the count is above one, the edit is not the change — collapsing
the statements to one, with the others pointing at it, is. Budget that
collapse as the work. A loop whose subject is a rule stated in N places will
spend at least N rounds discovering that, one missed copy at a time.

### 2. A reviewer's decline can rest on an asserted symmetry nobody ran

Dropping the `continue` after an invalid `reach:` value in `bin/loop-report`
survives `tests/report.sh`. Three separate reviewers across three rounds
declined it, each on the same reasoning: *the identical hole exists for
`TARGETS` and `ROUTES`, so this is a pre-existing symmetric pattern the branch
merely replicated.* The orchestrator accepted all three declines.

The exit reviewer checked the symmetry instead of asserting it. It is false:
the `route:` branch has no inner `continue` because it counts nothing and falls
through to a shared one, while the `reach:` branch's `continue` guards
`reaches += 1` and is load-bearing. Dropping it makes an invalid tag inflate
the contract-case denominator — `1/1 (100%)` becomes `1/2 (50%)`. The finding
was in scope from round 1 and was declined four times on an analogy that a
`sed -n` of twelve lines refutes.

What distinguished the reviewer that got it right was not being more
suspicious. It was running the comparison.

**Kind:** agent process failure

**Mitigation:** **a decline that rests on "the same thing is true elsewhere"
must show the elsewhere.** Paste the two code paths, or the two outputs, into
the decline. Treat "pre-existing", "symmetric with", and "the same pattern as"
as claims carrying the same evidence bar as findings — because a decline is a
finding about the finding. When an adjudicator sees that phrasing without a
comparison beside it, that is the one to re-open.

### 3. An adjudicator applying a criterion loosely teaches the next round to codify the looseness

The `reach:` tag is defined as distance from the acceptance contract. At round
2 a reviewer tagged the `AGENTS.md` mutant-count finding `reach: peripheral`,
correctly: the entry never names `AGENTS.md`. The orchestrator overruled it to
`adjacent`, reasoning *"the branch caused it, so it is not peripheral"* — which
is an authorship test, not a contract-distance test.

In round 3 the builder wrote exactly that test into the criterion:
*"**adjacent**, no contract case reproduces it but the failing path is one this
branch changed."* Two reviewers caught it as a defect, and one showed it
inverts the entry's own motivating example — the drift case the entry exists
to stop classifies `adjacent` under the authorship reading, carries no default,
and gets fixed. Round 4 had to restore the contract-distance wording, and the
anchor round 3 had added was by then pinning the wrong sentence in place.

The orchestrator's adjudication is the one artifact in the loop that no
reviewer sees. A loose application of a rule does not stay a one-off: the next
builder reads the adjudication as the rule's meaning and writes it down.

**Kind:** agent process failure

**Mitigation:** **when overruling a reviewer's tag, quote the criterion and
show the finding satisfying it — or accept the tag.** If the reasoning for the
overrule cannot be stated in the criterion's own vocabulary, the overrule is
wrong, or the criterion is, and either way that is the finding. On a run whose
subject *is* the criterion, an adjudication in the wrong vocabulary is a defect
injected into the deliverable through the one channel nothing reviews.
