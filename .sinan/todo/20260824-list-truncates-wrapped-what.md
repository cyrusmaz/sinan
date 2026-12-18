---
added: 2026-08-24
found-during: tracker use in a host repository and in Sinan
owner: bin/sinan-todo cmd_list
cost: none
blocks: nothing — cosmetic, but it is the backlog's only index
tags: bin, bug
---

**What.** Make `sinan-todo list` print the first *sentence* of **What**, not
the first physical line — or state in `sinan-todo-add` that **What** must stay
on one line. Either fixes it; the two disagree today.

**Why.** `bin/sinan-todo:431-432` takes only the first physical line starting
with `**What.** `:

    if line.startswith("**What.** "):
        what = line[len("**What.** ") :]

`sinan-todo-add`'s own template shows **What** as a wrapped prose paragraph, so
following the template as written yields a backlog listing cut mid-clause.
Reproduced in the dogfood host and again in this repository:

    20260824-resolve-bare-slug-door	Before `resolve` falls through to free-text: if the argument carries

**Gotchas.** Unwrapping to the first sentence needs a sentence boundary rule
that survives the abbreviations these entries actually contain — `§3.3`,
`e.g.`, `path:line`, version numbers like `3.11`. The cheaper fix is the other
one: constrain the template. Pick one and make the two agree, because the
present state is a template that guarantees the defect.

**Done when.** `sinan-todo list` output for an entry whose **What** wraps shows
a complete clause; the `sinan-todo-add` template and the script agree on
whether wrapping is allowed; `tests/todo.sh` covers a wrapped **What**;
`tests/gate.sh HEAD` passes.

**Files.**
`bin/sinan-todo:431-432` — first-line extraction in `cmd_list`
`skills/sinan-todo-add/SKILL.md` — the template that wraps
`tests/todo.sh:1`
