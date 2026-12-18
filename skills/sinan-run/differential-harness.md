# The differential harness

Read at §3.1 when the change decides **which retained artifact something binds
to** — provenance, caching, resume or reuse selection, dependency identity.
That is the binding class, the first of the three tells for N=3 the skill body
states above §1, and on those changes this harness is required, not optional.
On any other change it does not apply. Nothing here changes the loop's gates,
the evidence bar, or what the builder's own role definition already requires
of it.

## What the builder builds

Run the parent version and the branch version of the deciding function over a
generated cross-product of reachable states, and diff the outcomes.

Assert the invariant — typically "the new code never reuses less than the old"
plus "no binding flips in reachable states" — and *argue* every state you
exclude as unreachable. Never assume it: an excluded state nobody argued is
the harness's blind spot, not its scope.

**Commit the harness and its recorded output on the branch** — a script or
test plus its run — so it rides inside the diff the reviewers receive. An
uncommitted harness is invisible to them.

## What it does not buy

Committing it does not spare the reviewers a rebuild. A builder's harness
asserts the design its builder believes in, so the reviewer's independent
rebuild is the control and the committed harness is part of the change it
reviews — the reviewer's brief says to review its invariant, not to trust it.
