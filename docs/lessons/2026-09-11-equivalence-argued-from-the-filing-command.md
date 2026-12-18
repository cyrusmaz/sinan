# A mutant declared equivalent from what the filing command writes — 2026-09-11

## Context: the resolve bare-slug loop (todo 20260824-resolve-bare-slug-door) added a guard that globs the tracker's four state directories; round 1's state-space and test-quality reviewers declined three surviving mutants as "semantically equivalent", and round 2's state-space reviewer built a fixture that falsified each.

### 1. A guard that reads a directory is bounded by what the directory can hold, not by what `add` writes into it

The new guard in `cmd_resolve` carries three bounds — it runs on free text
only, on whitespace-free arguments only, and on regular files only. Removing
any one left `tests/todo.sh` green, and two reviewers argued the survivors
away the same way: "no slug carries whitespace", "no full ID is a substring of
another entry's slug", "an absent directory leaves a literal glob". Each
sentence is true of every file `loop-todo add` will ever write, because `add`
validates the slug and stamps the date. None is true of the directory: a
hand-filed `20260801-two words.md`, an entry `20260901-20260801-foo-bar.md`
whose slug embeds another entry's ID, and a directory named
`20260801-a-directory.md` all sit there legally — `git` tracks the two files, and the directory
needs only to exist — and with the bound removed the guard's answer flips — refusing a real free-text task,
refusing an open entry's own ID as "part of" a longer one, treating a
directory as a candidate. The equivalence held over the filed set the
reviewers imagined and not over the input space the code reads. It cost a
round: the next reviewer built the three fixtures and the fix was three
assertions.

**Kind:** agent process failure

**Mitigation:** **when a surviving mutant is declined as equivalent, the
argument must be over what the read can return — the directory listing, the
stderr stream, the file's bytes — never over what the repository's own writer
produces.** Write the offending file by hand (`printf > '20260801-two
words.md'`, `mkdir 20260801-a-directory.md`) and run the mutant against it
before calling the two behaviours equal; if the file can exist, the mutant is
live and the fixture that kills it is the file you just made.
