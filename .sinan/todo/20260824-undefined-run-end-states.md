---
added: 2026-08-24
found-during: two runs ended in states missing from §4
owner: skills/sinan-run/SKILL.md §4
cost: none — skill prose plus the gate
blocks: nothing — but both were improvised live, differently each time
tags: skills, design
---

**What.** Give §4 a defined shape for two end states that happened and have no
vocabulary: the **user-directed unreviewed direct fix**, and **user-executed
landing**.

**Why.** Both were legitimate and both were invented on the spot:

- 1114: the user declined a fourth round for two one-line fixes and directed a
  direct fix plus PR. It was improvised as an orchestrator commit trailered
  `4/3`, fixer recorded as the session model, no reviewer pass — by explicit
  user call. Nothing says what the trailers or the report should say, so the
  next run will invent it again, differently.
- 0819: the host's permission layer refuses agent mutation of `main`, so the
  `--no-ff` merge ran from the user's hands with a prepared message. §4's
  landing sequence assumes the orchestrator lands after approval; the
  prepare-and-hand-off path is real and undocumented.

**Gotchas.** Design decision 27 now forbids *recommending* landing a
cap-exhausted branch and patching surviving fixes directly on the default branch
(preferring a **branch-side surgical closeout** instead); keep any
user-directed unreviewed direct-fix rule strictly scoped to an explicit user
override on the branch without contradicting decision 27. The user-executed
landing path also wants an emit-commands-for-the-user mode from
`bin/sinan-land`; check what `sinan-land` already supports before adding flags.

**Done when.** §4 names both end states, states what the trailers and the run
report carry for each without contradicting design decision 27, and the
user-executed landing has a documented prepare-and-hand-off sequence;
`tests/gate.sh HEAD` passes.

**Files.**
`skills/sinan-run/SKILL.md` — §4 end states and landing sequence
`bin/sinan-land:1` — for the hand-off path
