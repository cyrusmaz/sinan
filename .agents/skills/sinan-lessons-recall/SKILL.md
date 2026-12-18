---
name: sinan-lessons-recall
description: "Read-only recall of prior lessons bearing on a task: locates the host's lessons sink, runs in a subagent so the sink stays out of the caller's context, and returns at most 5 relevant entries verbatim with file paths. Called by sinan-run before iteration 1, and usable directly. Triggers: '/sinan-lessons-recall', 'check past lessons', 'recall lessons for this task'."
---

# Recall lessons bearing on a task

Read-only lookup of recorded lessons before work begins. **Runs by default;**
when `lessons=off` is set, skip it and report `Recall not run (lessons=off)`.

**Run in a read-only subagent** given only the task statement (and named files,
if any), so the sink's files never enter the caller's context. Never edit files.

## 1. Locate the sink

Ask, in order, and stop at the first answer:

1. **Does `.sinan/bindings.md` name a `Lessons` sink?** Use it.
2. **Does `CLAUDE.md` or `AGENTS.md` name a location** for learnings, a mistakes
   ledger, or durable memory? Use it.
3. **Does the repository already keep notes of this kind?** Look for a
   directory or file that is visibly used for durable engineering notes or for
   a ledger of recurring agent errors.
4. **Otherwise** read `docs/lessons/`.

If `.sinan/bindings.md` says `none chosen yet`, continue down the list.

## 2. Select and return

Scan the sink for entries that directly bear on the task's surface, tools, or
failure modes.

- Return **at most 5** entries **verbatim**, each headed by its repository
  file path. Copy the whole entry, including any in-place `**Falsified**`
  paragraph — never paraphrase or trim annotations.
- If the sink is absent, empty, or nothing in it applies, return exactly:
  `Nothing recorded bears on this.`
- Never return silence for a clean empty lookup: `Nothing recorded bears on
  this.` distinguishes a completed recall from one that was skipped or failed.
