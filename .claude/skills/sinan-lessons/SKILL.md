---
name: sinan-lessons
description: "Record a non-obvious fact a run learned, so it is not rediscovered later. Classifies each as a world surprise, an agent process failure, or cross-session recall, and writes it to the sink the host repo names. Called by sinan-run at exit off its findings history, and usable directly. Triggers: '/sinan-lessons', 'capture what we learned', 'save this for later'."
---

# Record what a run learned

A session that ends without recording what it learned throws away its most
expensive output. This extracts the hard-won knowledge before it fades into git
history.

**Writes by default.** Pass `lessons=off` to suppress. Writing is the default
because a lesson not written at the moment it is understood is a lesson lost —
the session holding the evidence is the one about to end.

## 1. What qualifies

**Capture:** non-obvious discoveries, gotchas, workarounds, infrastructure
quirks, API behaviour surprises, failure modes — things that cost time because
nobody had written them down.

**Don't capture:** anything derivable from the code, standard library
behaviour, well-documented patterns, or implementation details that belong in a
code comment.

**Litmus test:** *would a future engineer waste 30+ minutes rediscovering this?*
If no, it is not a lesson.

For each candidate, identify three things — if you cannot, it is not ready to
record:

- **the surprise** — what was unexpected, stated as the problem and not the fix
- **the impact** — what broke, what time was lost
- **the mitigation** — the right thing to do going forward, actionable

## 2. Classify it

Three kinds, and they go to different places:

- **World surprise** — the world behaved unexpectedly. An API returned something
  undocumented, a tool has a real gotcha, an environment differs from its docs.
- **Agent process failure** — *your* process was wrong: a check skipped, the
  real path mocked away, an owner duplicated, a claim made without running the
  thing. Not the world being surprising — the agent being sloppy. These are
  rules-in-waiting: a recurrence is what promotes one into a standing
  instruction.
- **Cross-session recall** — a fact that would change decisions in unrelated
  future work, not just work on this subject.

A lesson can be more than one. Say which it is; the classification is the
judgement this skill exists to make.

## 3. Where each one lands

Ask, in order, and stop at the first answer:

1. **Does `.sinan/bindings.md` name a `Lessons` sink?** Use it.
2. **Does `CLAUDE.md` or `AGENTS.md` name a location** for learnings, a mistakes
   ledger, or durable memory? Use it.
3. **Does the repository already keep notes of this kind?** Look for a
   directory or file that is visibly used for durable engineering notes or for
   a ledger of recurring agent errors. Match the name and shape it already
   uses — do not impose a name of your own next to one that exists.
4. **Otherwise** write `docs/lessons/YYYY-MM-DD-<topic>.md` and **say in your
   report that you chose it**, so the user can redirect you once instead of
   every time.

Agent process failures belong in a separate ledger if the repository keeps one,
because they have a different lifecycle from world knowledge: they are a queue
of candidate rules, not an archive. If there is no such ledger, keep them in the
same file under their own heading rather than inventing one unasked.

**Never edit `CLAUDE.md` or `AGENTS.md` as part of capturing a lesson.** If a
lesson reveals a gap in the repository's standing instructions, *propose* the
edit and let the user approve it. Those files steer every future session; they
are not a side effect of note-taking.

## 4. Write it

```markdown
# <Topic> — YYYY-MM-DD

## Context: <one line on what happened>

### 1. <Title: the surprise, not the fix>

<2–3 sentences on the problem. Be specific — exact error messages, service
names, observed behaviour.>

**Kind:** world surprise | agent process failure | cross-session recall

**Mitigation:** <bold, actionable, copy-pasteable where possible.>
```

Rules:

- Number the entries. Title each with the **problem**, not the solution — that
  is what a future reader will be searching for.
- The body explains *why*: root cause, mechanism, the gotcha itself.
- **Mitigation** is mandatory and must be actionable. "Be careful" is not a
  mitigation.
- Each entry stands alone. Someone should be able to read entry 3 without
  entries 1 and 2.
- The builder definitions' claim rule binds the writer here too: a number
  carries beside it the command that reproduces it at the tree the lesson is
  about, its output read against what the sentence counts; a categorical claim
  is one you tried to falsify at that tree, or narrowed until it holds.
- Filename `YYYY-MM-DD-<topic>.md`, topic two to four kebab-case words.
- **A lesson later falsified is annotated in place, never rewritten or
  deleted.** Append a dated `**Falsified YYYY-MM-DD.**` paragraph to the
  entry naming what falsified it and where the rule that held now lives — a
  successor entry, a script, a closed tracker entry — and leave the original
  text as the record of what was believed. A reader who follows the entry
  meets the pointer before the rule, and an entry returned verbatim carries
  its own refutation.
- **Commit the file.** An uncommitted lesson is invisible to every future
  session, which is the exact loss this skill exists to prevent.

## 5. When `sinan-run` calls this

`sinan-run` invokes this at its end state, and its **findings history is the
detector** — the loop already knows what it got wrong. Three signals:

- a finding that **survived a round** — the first fix missed something, and why
  it missed is usually a fact about the system rather than about the code
- a finding **dismissed and then re-raised** by a different reviewer angle —
  either the dismissal reasoning was wrong, or the thing is genuinely subtle
- a finding that cost an iteration just to **reproduce** — the reproduction path
  is itself the lesson

A finding that was simply found and fixed is not a lesson. That is the loop
working.

**Nothing qualifying is the normal outcome, and it is reported as such.** Do not
manufacture a lesson to have something to write. A file of thin entries makes
the real ones harder to find, which is the exact failure this skill exists to
prevent.

## 6. Report

```
Captured N lessons to <path>:
  1. <title> (<kind>)
  2. <title> (<kind>)

  - [proposed] CLAUDE.md gap: <what> — awaiting your approval
```

Say which sink you chose and why, if you fell through to the default. If nothing
qualified, say that in one line rather than padding.

## Quality bar

- [ ] Would this waste someone 30+ minutes if it were not written down?
- [ ] Does it state the actual root cause, not just the symptom?
- [ ] Is the mitigation actionable, not an exhortation to be careful?
- [ ] Is it self-contained — understandable without the rest of the file?
- [ ] Is its kind stated, and does the sink match the kind?
- [ ] Does every number carry its reproducing command and tree, and was every
      categorical claim tried against that tree?
