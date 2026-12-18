# A fixture satisfied by a sibling defense — 2026-09-11

## Context: the loop-clone dirty-guard loop (PR #55) fixed two `git status` reads that share one classifier, and twice shipped a fixture that the *other* read satisfied — once in round 1 for the guard, once in round 2 for the snapshot's new `stop` arm.

### 1. When two reads catch the same state, a fixture that asserts the shared outcome proves neither

`loop-clone`'s dirty guard reads the tree with `--untracked-files=no`; its
pre-clone snapshot reads a superset and runs before `git clone`. Both now
classify git's stderr, and both stop on an unreadable tracked path. Round 1's
fixture staged that path and greped the prefix both stops print (`git status
could not read`). Reverting the guard's read alone to the parent's output-only
test left the suite green: the snapshot refused the same tree a moment later,
under the same prefix, and only the stop's tail changed. The mutant shipped
beside it disabled the shared classifier (`if unreadable_line` → `if false`)
and so broke both reads at once — it proved the classifier, not either caller.
Round 2 repeated the shape one level down: a `note|stop` argument distinguishes
the two callers on exactly one arm (an unreadable path with a record already
in hand), and every fixture reached that arm with an empty record, where both
values behave identically; flipping the snapshot's `stop` to `note` survived.
Three reviewer angles found each survivor within the round; one angle declined
the first as "no behaviour changes", which was true and was the point.

**Kind:** agent process failure

**Mitigation:** **for every read or arm the change adds, revert or flip that
one alone — not the mechanism it shares — and watch the suite go red before
committing.** If it stays green, find what else catches the state: assert the
discriminator (the stop's own tail, a line the sibling never prints) or stage
the one state where only this arm decides (a non-empty record, an untracked
file beside the unreadable directory). A mutant on a shared mechanism kills
nothing about its callers; add one per caller.
