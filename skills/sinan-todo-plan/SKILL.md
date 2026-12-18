---
name: sinan-todo-plan
description: "Propose how to implement one specific tracker entry, appending a dated Plan block to the entry itself — analysis and plan only, never implementation. Covers code work, content work, or both. Escalates to human review when no option is clearly best instead of forcing a recommendation. Triggers: '/sinan-todo-plan', 'plan a fix for that todo', 'draft an approach for that entry'."
---

# Plan a work item

Analyse one tracker entry and record ONE well-grounded plan on it.

This **proposes only**. It never implements, never opens a branch, and never
edits the entry beyond adding the plan. Implementing is `sinan-run`'s job, and a
good plan is its input — `sinan-run` reads the entry's **What** plus any **Plan**
block as its task statement, and its **Done when** as the acceptance contract
its reviewers check against.

## Where the work item lives

| | |
| :--- | :--- |
| item | a `<YYYYMMDD-slug>` entry in `.sinan/todo/` |
| tracker | `.sinan/todo/` open; `done/`, `withdrawn/` and `parked/` beside it |
| read | the entry file in full |
| open? | `.sinan/bin/sinan-todo resolve <id>` — it reports `state=open`, or refuses with the reason |
| spec | the entry's **What** / **Done when**, plus any prior **Plan** block |
| record | append a dated **Plan** block to the end of the file, then commit |

## 1. Read the entry — and gate before doing any work

Read the entry in full. Hard gates — if any fail, report to the user and stop.
Do not record anything:

- **The entry must be open** — `sinan-todo resolve` says so, naming the state
  it found. Closed, superseded, withdrawn and parked entries get no plan, and
  an ID in more than one tracker state at once is an unresolved merge
  (`sinan-todo-close`), not work.
- **The entry must be concrete enough to plan against.** If it is too vague to
  identify what is wrong or where — no symptom, no location, no goal — don't
  post a guess. Tell the user what is missing instead.
- **No double-posting.** If a prior **Plan** block already exists, don't add a
  competing one. Surface the existing plan, and record a new one only if asked
  for a revision or if the entry has materially changed since.
- **Already done?** If the entry's history, linked work, or the repository
  itself shows the work is done or in flight, say so instead of planning.

## 2. Classify the work: code, content, or both

Use the entry's own taxonomy when it has one — its `owner:` frontmatter, a
label — otherwise judge from the entry body and say that you judged it. Hybrid
items are common: split the plan into a code part and a content part, each
handled by its own rules below. State the classification explicitly at the top
of the plan.

## 3. Ground the plan in the codebase

A plan is only useful if it survives contact with the code.

- Open the affected files. Verify every path, symbol, and line reference you are
  about to cite actually exists.
- Existence is not truth. A measurable claim the plan *leans on* — a count, a
  yield, "the parser emits X" — is verified by measuring it, or the plan names
  it unmeasured and states the probe that would decide it. The entry's own
  **Why** and **What** are the first source of such claims, not only the ones
  the plan introduces: the plan is written against them, and a false one there
  propagates through the plan into the fix. In a measured run a
  plan's central recommendation rested on a claim one read-only probe refuted
  (its measured yield was 0 of 5), and the refutation had to be re-derived
  downstream; the plan had passed existence-grounding untouched.
- Find the root cause when it is cheap to find. Grep the pattern; check whether
  it repeats elsewhere — scoping the real extent saves whoever implements it a
  search, and a second instance often changes the right fix.
- Check the conventions that constrain the fix: `.sinan/bindings.md` (the
  verification gate the plan must pass, the default branch, how work lands),
  `CLAUDE.md`, `AGENTS.md`, contributing docs, and any project skills
  prescribing a required flow for this kind of change. A plan that violates a
  documented convention is worse than no plan.

Time-box this. It is a plan, not the fix: read, grep, and run read-only
probes; don't build or modify anything.

## 4. Compose the plan — decision tree

**Scope sizing check (before planning a mega-todo):** if the planned change
spans **3 or more independent modules or state machines**, or is likely to
exceed roughly **1,500–2,000 lines** of new code or prose, flag it as
**oversized for a single loop** and propose splitting it into sequenced,
dependency-ordered tracker entries (each covering 1–2 cohesive modules) before
running `sinan-run` or `sinan-run-batch` (design decision 27).

**Straightforward code fix** → say it is straightforward, then give the full
plan: root cause, exact files (with line references where they are stable), the
change in one or two sentences (a small snippet is fine), and pass criteria. The
bar: whoever implements this could execute it without re-deriving anything.

**Code fix requiring a judgement call** — multiple valid approaches, a
trade-off, unclear scope → say so explicitly. Lay out two or three options with
one-line trade-offs, recommend one, and name the decision the owner needs to
make. Never disguise a judgement call as a settled plan.

**Simple content fix** — a heading, a label, one sentence of copy → propose the
actual wording plus where it goes, approvable at a glance.

**Full content creation** — a new page, article, or section rewrite → propose a
**brief outline only**: working title, section headings with a one-line purpose
each, key points, style constraints. Do not write the content itself. Drafting
is its own task with its own review.

**Content judgement calls** — tone, positioning, claims → flag them as decisions
for the owner rather than deciding silently.

**Not obvious → escalate.** If the root cause cannot be pinned down with
confidence, or no option is an obvious winner, do **not** force a
recommendation. Mark the plan **⚠️ needs human review**, present what you *do*
know, and put the specific decisions under **Open questions**. Forcing a
recommendation you don't believe costs more than saying you are unsure.

## 5. Record the plan

Append at the end of the file, after its last field (typically **Files.**), in
the entry's own bold-lead style rather than new headings, so the block reads as
part of the entry:

```markdown
**Plan (YYYY-MM-DD).** <Classification and assessment on the first line:
code | content | both, from taxonomy or judged — say which; and
straightforward | judgement call | outline only | ⚠️ needs human review.>

<The substance, per the decision tree.>

<Entry claims checked: each load-bearing claim of the entry's own, with how it
was measured and what was found, or named unmeasured with the probe that
would decide it.>

<Pass criteria as a checklist, for code plans.>

<Open questions, only if real judgement calls exist.>
```

Use only the parts that carry real information — no empty headings.

Commit the edit on the current branch with a message naming the entry ID, for
example `docs: plan <YYYYMMDD-slug>`.

Report back the entry ID, the commit that recorded the plan, and a one-line
summary.

## Gotchas

- A revision replaces nothing. Append a newer dated **Plan** block so the
  history of what was believed, and when, stays legible.
- Pass criteria must be checkable — a command that exits zero, a count that
  moves, a test that exists. "X is fixed" is not a criterion.
- If grounding the plan reveals the entry is wrong about what is broken, say
  that plainly instead of planning against a false premise. The entry is
  evidence, not scripture.
