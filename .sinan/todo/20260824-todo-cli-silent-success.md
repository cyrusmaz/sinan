---
added: 2026-08-24
found-during: tracker use in a host repository
owner: bin/sinan-todo — cmd_list, cmd_search, cmd_check
cost: none
blocks: nothing — deferred by choice
tags: bin, hygiene
---

**What.** Give `sinan-todo` an unambiguous empty result, and make `search`
output usable: today empty `list`, empty `search`, and a clean `check` all
print nothing and exit 0, which is indistinguishable from the command silently
failing.

**Why.** The caller is usually an LLM, and "no output, rc=0" is exactly the
shape a broken invocation has. One line settles it. Relatedly, `search` prints
bare paths with no title and no matching line, so with twenty entries the
caller may have to open twenty files to identify the relevant entry.

**Gotchas.** Anything printed on the empty path must not land on stdout in a
form that a caller parsing IDs would read as an ID — `list`'s contract is
`<id><TAB><What line>` per line, and `resolve` and `add` print `key=value`.
Send the human sentence to stderr, or make it unmistakably not a record. The
same applies to any title `search` starts printing: something already consumes
its bare-path output.

**Done when.** Empty `list`, empty `search`, and a clean `check` each emit a
distinguishable message without polluting the parseable stdout contract;
`search` output identifies each hit by more than its path; `tests/todo.sh`
covers the empty cases; `tests/gate.sh HEAD` passes.

**Files.**
`bin/sinan-todo:387` — `cmd_list`
`bin/sinan-todo:447` — `cmd_search`
`bin/sinan-todo:702` — `cmd_check`
`tests/todo.sh:1`
