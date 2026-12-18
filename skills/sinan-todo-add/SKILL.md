---
name: sinan-todo-add
description: "Record a work item discovered mid-run into the repo's tracker, with the evidence, the gotchas, and checkable done-criteria, so a later agent can act on it without re-deriving anything. Use for '/sinan-todo-add', 'add a todo', 'note that for later', 'we should fix X but not now', or whenever a run turns up real work that is out of its own scope."
---

# Record a work item

A run turns up work it should not do. A fix reveals a second instance of the
same class somewhere else. An investigation finds a real defect that is nobody's
task today. Each of those is real work with real evidence, and the evidence is
in a conversation that is about to end.

This writes it down where the next agent will find it, in enough detail that the
next agent does not have to rediscover anything.

## When this, and when something else

| situation | use |
| :--- | :--- |
| work found mid-run, belongs in this repo | **this skill** |
| an existing item is finished and should be closed | `sinan-todo-close` |
| an existing item needs an implementation plan | `sinan-todo-plan` |
| a non-obvious *fact* worth keeping — a gotcha, an API surprise | `sinan-lessons` |
| the thing is in scope for the run you are in | just do it |

**A tracker is not a place to park work you were asked to do.** If the user's
request covers it, finish it. Deferring in-scope work and writing a note about
it is scaling the task down without asking, which is the user's call and not
yours.

## The files

- **`.sinan/todo/<id>.md`** — one open item per file.
- **`.sinan/todo/done/`** — completed items, moved there by `sinan-todo-close`.
- **`.sinan/todo/withdrawn/`** — items closed having produced nothing, moved
  there by `sinan-todo withdraw`. Not `done/`: a closure that produced nothing
  is a different record from a completion.
- **`.sinan/todo/parked/`** — proposals awaiting evidence rather than work;
  moved into the open set by `.sinan/bin/sinan-todo promote <id>`. Every move
  is gated on what its *destination* requires, so `promote` requires the
  `tags:` the open set is indexed by and nothing else: never the closure
  fields, which record an outcome a promotion does not have.

The open set is the glob `.sinan/todo/*.md`; it does not recurse, so being
open is a property of where a file sits rather than a field anyone has to
parse. `sinan-todo list` prints it ordered by `priority:`, unset last.

These are hand-maintained and **nothing regenerates them**, so a bad edit is a
real loss rather than a rebuild. `.sinan/bin/sinan-todo` owns every mechanical
step below — where an entry goes, whether git will hold it, whether the ID is
free, and the commit that makes it real. It refuses rather than warns: **if it
exits non-zero, stop and report what it said.** Never work around it by writing
the file by hand.

## 1. Check it is not already there

```bash
.sinan/bin/sinan-todo search '<subject>'   # every state, parked/ and withdrawn/ too
```

Read only what matches. If an open entry covers it, **extend that entry** with
the new evidence rather than adding a second one. A second sighting is exactly
the information that decides priority, and it is worth far more attached to the
original than filed beside it. A hit in another state is not noise: a parked
entry the sighting is the evidence for is `sinan-todo promote <id>` and then
extended, and one already closed or withdrawn is a decision already taken —
read it before refiling the subject. `add` will not catch that one: its
collision guard is on the ID, `<today>-<slug>`, so a closed or withdrawn entry
filed on any earlier date leaves the slug free and the duplicate lands at exit
0. This scan is what catches it, which is why it is step 1.

## 2. File the entry

Compose the entry in the shape below and hand it to `sinan-todo add`, which
stamps today's date onto the slug to form the ID, writes the file, and commits
it:

```bash
.sinan/bin/sinan-todo add <short-slug> <<'ENTRY'
---
added: YYYY-MM-DD
found-during: <what run or task surfaced it>
owner: <who or what owns the fix — use the repo's taxonomy if it has one>
cost: none | <what acting on this will cost, if anything>
blocks: <what is stuck, or "nothing — deferred by choice">
tags: <one area and one kind, comma-separated — see below>
---

**What.** One or two sentences. The change to make, in the imperative.

**Why.** The evidence, with numbers and `path:line`. What is wrong today and
what it costs. If this is a repeat sighting, say which sighting and where the
others are.

**Gotchas.** What will bite whoever picks this up — the thing that is not
obvious from reading the code. If there is none, delete the heading rather than
writing "none".

**Done when.** One criterion per line, each marked with its kind:
- command: `<one command; its exit 0 is the whole verdict>`
- prose: <the claim a reader verifies, and where to look — never "X is fixed">

**Files.** `path:line` — one per line, the places to start.
ENTRY
```

Rules that make an entry usable later:

- **Keep each entry loop-sized.** If newly discovered work spans 3 or more
  independent modules or state machines (or roughly 1,500–2,000+ lines of new
  code or prose), flag it as oversized and propose splitting it into sequenced
  entries before filing rather than dumping one mega-todo into the tracker
  (design decision 27).
- **The slug is the name, not a number.** Two agents in two worktrees would race
  on `0007`; a dated stem cannot collide by accident, and two *different* items
  that collide anyway share a slug too generic to be a name. Two sightings
  of the *same* item are the other case — merge the bodies,
  never refile under a narrower slug; `sinan-todo-close`'s **Merge hazard**
  owns that resolution.
  `sinan-todo` refuses a same-day reuse of the slug; across days only step 1's
  search catches a duplicate, which is why that step is not optional.
- **Not from a loop worktree.** `sinan-todo add` commits where it stands: on a
  loop branch the entry is stranded if the branch never lands, and its commit
  carries none of the run's `Sinan-*` trailers. File from the primary checkout,
  or hand the item to the run report's deferred-entries step (`sinan-run` §7).
- **Frontmatter is flat scalars only** — no nesting, no lists. `sinan-todo add`
  refuses anything else, and its message says why.
- **"Why" carries numbers or it carries nothing.** "Fails on 3 of the 11
  fixtures, all of them multi-byte" is actionable. "Some inputs have this
  problem" costs the next agent the whole investigation again.
- **Each "Done when" criterion is marked `command:` or `prose:`.** A
  `command:` criterion is one backticked command whose exit 0 is the whole
  verdict — fold "and prints X" into the command, not the sentence. A
  `prose:` criterion is a claim a reader verifies, and says where to look.
  Mark honestly: a criterion that cannot be a command is real information
  about the entry, and `sinan-todo-close` verifies the two kinds differently.
  Prefer the host's own **Verification gate** from `.sinan/bindings.md`
  over a command you invent. If you cannot write a criterion, the item is
  not understood well enough to record yet. This field is load-bearing
  beyond the tracker: `sinan-run` reads it as the acceptance contract its
  reviewers check the work against.
- **Name the cost.** An item that needs a paid re-run is a different decision
  from one that needs an edit, and the owner should see which before picking it
  up. The field names the class of resource acting will consume — a paid run,
  an edit plus the gate — never a duration or effort estimate: the class is a
  fact knowable at filing time, an estimate is a guess the schema would dress
  as one.
- **Tag it, from the set and only from the set.** `tags:` is one
  comma-separated line: an area, then the kind of work. The default vocabulary is
  `bin, skills, tests, docs, ci, bug, hygiene, design, experiment, paid, draft`.
  A host may replace it with its own — one `- **Tags:**` line in
  `.sinan/bindings.md` — so read that line first where the file has one.
  `sinan-todo add` refuses a tag outside whichever set applies and names that
  set, and `sinan-todo list --tag <t>` is what the field is for. The area is a
  fact you already know from `owner:`, so filling it is not a judgement call.
- **Do not set priority.** `priority:` is `1`, `2` or `3`, and it is the
  user's call at the time they read the backlog. Leave it unset —
  `sinan-todo add` refuses every value, not just a raised one: a `3` an agent
  wrote is indistinguishable in the file from the user's own. A run raising
  its own finding's priority is the same failure as deferring in-scope work.

## 3. Report

Show the user the ID, the title, and one line on why it is deferred rather than
done. If the item has a cost, say so in that line.

## Closing an item

Use `sinan-todo-close`. It owns the move into `done/` or `withdrawn/`, the
closure fields, the check that the entry's own **Done when** is actually met,
and the cited-commit check. Do not hand-move an entry where a subcommand
exists — the checks are the point, and `.sinan/bin/sinan-todo` carries
`close`, `withdraw` and `promote`.

## Quality bar

An entry earns its place only if all of these hold:

- [ ] A different agent, in a fresh session, could act on it without asking a question.
- [ ] "Why" cites evidence — a number, a path, a measurement — not an impression.
- [ ] Each "Done when" criterion carries its kind, and is checkable as that kind.
- [ ] `tags:` carries an area and a kind, both from the set in force — this
      host's `- **Tags:**` line where `.sinan/bindings.md` has one, else the
      default above.
- [ ] It is genuinely out of scope for the run that found it.
