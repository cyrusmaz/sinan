---
name: sinan-setup
description: "Run once per repository to bind sinan to it: discovers repository conventions, selects explicit builder and reviewer runtime/model/effort bindings, and writes the approved bindings to `.sinan/bindings.md` — never into CLAUDE.md or AGENTS.md. Skipping remains supported, but sinan-run must resolve role bindings before work. Triggers: '/sinan-setup', 'set up sinan here'."
---

# Bind sinan to this repository

Every sinan skill discovers what it needs at run time. That works, but it
repeats the same investigation on every run and occasionally guesses wrong.

This resolves those facts once and writes them into a file sinan owns:
`.sinan/bindings.md` at the repository root. Every skill reads that file
when it is present and falls back to discovery when it is not. **Skipping this
is supported** — nothing here is required.

The repository's own instruction files are read, never written: `CLAUDE.md`
and `AGENTS.md` belong to the host, and the facts they state are discovered
from them exactly as from package scripts, a `Makefile`, or CI.

Run it once per repository. Re-run it after the repository changes how it builds
or tests. For role-only changes, use `sinan-config`.

## 1. Discover what you can

Do the work before asking the user anything. Most of this is determinable, and
an interview that asks what you could have looked up is a bad interview.

**Verification gate** — the build/test command. Find it in `CLAUDE.md` or
`AGENTS.md`; failing that, in package scripts, a `Makefile`, or CI config —
when several exist, prefer the one CI runs. That is the one the project
actually treats as authoritative.

**Default branch** —

```bash
git symbolic-ref refs/remotes/origin/HEAD    # else fall back to local main/master
```

**Landing rules** — infer from history, then confirm:

```bash
git log --merges --oneline -20 <default-branch>
```

Merge commits present means the project merges and its commit identity matters,
so branches must land without being squashed or rebased. A perfectly linear
history means the project squashes or rebases, and sinan should follow that
rather than impose merges. Say which you inferred and from what.

**Lessons sink** — does the repository already keep durable engineering notes,
or a ledger of recurring agent errors? Match what exists; propose nothing beside
a thing that already works.

**Worktree location** — where should `sinan-run` put its worktrees? Default is a
sibling directory named after the repository. If the project already uses a
different convention, take it. Where the primary checkout is a mount point,
offer `.worktrees/` instead — the sibling falls outside the mount, and
`sinan-preflight` refuses it there; the host must git-ignore it. Ask the same
directory the check does, from whatever cwd you are in:

```bash
python3 -c 'import os,subprocess; print(os.path.ismount(os.path.dirname(os.path.realpath(subprocess.run(["git","rev-parse","--git-common-dir"],capture_output=True,text=True).stdout.strip()))))'
```

**Run reports** — where should `sinan-run` write its per-run report? Look for
an in-repo directory where the repository keeps working notes or run records
(reports are about the loop, not the host, so they live with sinan's other
state, unlike lessons, which are the host's and default to its docs). Check
any existing or custom directory against `.sinan/bin/sinan-preflight`
(`report_directory`) before proposing or writing it, or omit the line per the
§3 template.

**Installed runtimes and roles** — check `command -v agy`, `command -v codex`,
`command -v claude`, the two installed Antigravity custom agents
(`.agents/agents/sinan-agent-{builder,reviewer}/agent.md`), the two installed
Codex custom agents, and the two installed Claude named agents. Report what is
present; do not infer that a file on disk is registered in the current session.

**Publication tooling** — `command -v gh`, and `gh auth status` for the host
of `origin` (`git remote get-url origin`). Report whether `gh` exists and is
authenticated. This is information for the publication question below, never a
reason to choose publication: a host with no `gh` binds `none` and loses
nothing, since `gh` is a dependency of publishing only.

**Existing bindings** — read `.sinan/bindings.md` if it exists. Its values
are the current bindings and the starting point for every question below.

## 2. Ask only about what is left

Ask about what you genuinely could not determine, and about anything where the
inference was weak. Present what you found alongside each question in plain
English (no raw OID, mount-point, or internal frontmatter jargon) so the user
is confirming, not researching.

Read `.sinan/models.md` first if present, else `models.md` beside this file:
it has the exact model IDs and effort levels each runtime accepts and the
pairings that are invalid (run `.sinan/bin/sinan-config refresh-models`
anytime to refresh `.sinan/models.md` from installed CLIs).

Offer **numbered presets** (up to 4 concrete Builder + Reviewer options — fewer,
down to 1, when installed CLIs and the catalogue yield fewer valid pairs — plus
a custom option) derived from the **installed CLIs** (`agy`, `codex`, `claude`)
and `.sinan/models.md` / `models.md`, listing each preset's runtime, exact
model ID, and effort level plainly so the user can reply with a number instead
of typing raw `runtime / exact model id / effort` triples:

- When `.sinan/bindings.md` already has a saved pair, list it first as a
  selectable preset **only** when its runtimes are installed on this host
  **and** its saved model IDs and effort levels are valid on this host's
  catalogue; otherwise note that saved binding separately as unavailable or
  incompatible on this host without silently replacing it or listing it as a
  ready-to-run preset.
- Include only runtimes installed on this host, with exact model IDs and valid
  effort levels from the catalogue — never bare family aliases such as `opus`,
  `sonnet`, `gemini`, or an ambiguous GPT family name, and never silently
  choose or substitute a runtime, model, or effort.
- For a new Codex role, offer `gpt-6.3-astra` as the default model. Keep any
  existing binding or explicit user choice. If the host catalogue lacks the
  default, check `codex debug models` and ask for an available ID if needed.
- Default presets to `high` effort for both builder and reviewer (reserving
  `xhigh` for explicit user choice on high-risk or cross-cutting repositories).
- Within a maintained same-vendor ordering, the reviewer must not be weaker
  than the builder. Across vendors (or within a runtime with no maintained
  strength ordering), show both exact roles clearly in the preset or summary;
  **explicit user selection of both roles** (picking a numbered preset or
  naming both roles) is cross-vendor approval — do not pause for a second
  confirmation turn. Only ask separately for policy approval when the user did
  not explicitly select both roles together.

**Publication** is `none` unless the user asks for `pr`. Ask about it only
when the user wants loop branches published; never choose `pr` silently, and
never infer it from `gh` being present. With `pr`, `sinan-run` pushes the loop
branch and opens a pull request at exit — ready for review on a clean pass, a
draft when findings stay open — and refuses at preflight when `origin`, `gh`,
or its authentication is missing, rather than running unpublished. The loop
itself is unchanged either way; a per-run `--pr` / `--no-pr` overrides the
binding. `gh` as a value is reserved and not implemented.

## 3. Summarize the settings, then write them

Compose `.sinan/bindings.md` and **summarize the settings in plain English
before writing** (noting any changes from the existing file on a re-run); show
the raw `.sinan/bindings.md` file only on request. Every future sinan run in
the repository reads this file; replacing it is not a side effect to perform
quietly. With a user present this is an approval gate; in an autonomous run,
display the summary, proceed, and flag that in the report — never stall waiting
for input that cannot come.

```markdown
# sinan bindings

Written by `sinan-setup`; hand edits are welcome, and a re-run summarizes
changes before writing.

## Repository facts

Resolved by discovery; the host's own statements win if they disagree;
re-run `sinan-setup` to refresh.

- **Verification gate:** `<command>`
- **Default branch:** `<name>`
- **Landing:** <preserve commit identity — merge, never squash or rebase | squash | rebase>

## sinan settings

For `Run reports`, drop the line to take the `.sinan/runs/` default; any
non-empty value must be a repository-relative directory accepted by
`.sinan/bin/sinan-preflight` (`report_directory`).

- **Lessons:** `<path>` — or: none chosen yet
- **Tags:** `<comma-separated tracker tag vocabulary>`
- **Worktrees:** `<path>`
- **Run reports:** `.sinan/runs/`
- **Builder:** `<agy|codex|claude>` · `<exact model id>` · `<effort>`
- **Reviewer:** `<agy|codex|claude>` · `<exact model id>` · `<effort>`
- **Publication:** <none | pr>
- **Auto-land:** <on | off>
- **Timeout:** `<seconds>`
- **Rounds:** `<soft>/<hard>`
```

Write it to `.sinan/bindings.md` — the installer seeds that file with
headings only, so it already exists; replace its contents. **Re-running
replaces the file** — summarize what changed from the old file before writing
(and show the raw diff only on request), since a hand edit is the more current
information until the user says otherwise. This is the only host file this
skill writes, and it is the only place bindings live: one file, one source,
nothing to reconcile.

**Tags** is the one binding that is never yours to compose: it is the host's
tracker tag vocabulary, and `.sinan/bin/sinan-todo` refuses every tag outside
it. Omit the line unless the file already carries one; where it does, carry
that line over verbatim, because re-running replaces the file and a dropped
line silently changes what the tracker accepts.

**Auto-land** (`on` | `off`, default `on` when omitted) governs local-only clean
passes (`Publication: none` / `--no-pr`, including `sinan-run-batch`); under
`Publication: pr`, PR merges stay user-approved regardless. Omit the line unless
the user asks to bind it or the file already carries one; on a re-run where the
file already has an `Auto-land` line, carry it over verbatim (like `Tags`) so
re-running setup never silently drops it.

**Timeout** (positive finite seconds, at most `2147483`, default `1800` when
omitted) sets the adapter child budget emitted by `sinan-preflight` on
`--timeout-seconds`, and **Rounds** (`<soft>/<hard>` positive integers with
`1 <= soft <= hard`, default `3/6` when omitted) sets the default soft/hard
round caps for `sinan-run` and `sinan-run-batch`. Do not add mandatory setup
prompts for either; omit both lines unless the user asks to bind them or
`.sinan/bindings.md` already carries them, and on a re-run where the file
already has `Timeout` or `Rounds` lines, carry them over verbatim (like `Tags`
and `Auto-land`) so re-running setup never silently drops them.

After writing the bindings file, apply the approved triples:

```bash
.sinan/bin/sinan-config set \
  builder runtime <runtime> model <id> effort <effort> \
  reviewer runtime <runtime> model <id> effort <effort>
```

It validates the pair and projects each Claude binding onto the
installed named agent's `model:` and `effort:` frontmatter, using the same
projection as `sinan-preflight --stamp`. Mention in plain English which Claude
agent files (if any) were updated to match, and show the raw
`git diff -- .claude/agents/` only on request — git holds the previous content.
Native Claude can select only a model family per invocation and cannot select
effort, so the exact frontmatter values are authoritative and a mismatch is
not cosmetic; `install.sh` runs the same projection, so an update keeps them
aligned. Do not add `model`, `effort`, or `commandExecutionPolicy` to
Antigravity agent Markdown files, or `model`, `model_reasoning_effort`, or
`sandbox_mode` to Codex custom agent TOMLs; those values are passed at launch.

### Commit

Then **commit** — `.sinan/` (the bindings and the installer's version
stamp), any still-uncommitted installer artifacts (the skills and the agent
definitions), and the frontmatter update — with a message naming the binding step. An uncommitted
`.sinan/bindings.md` is invisible to `sinan-run`'s worktrees, which branch
from the local default branch's committed tip while it carries commits
`origin` lacks (sinan-run §2) — so commit, but no push is required.

## 4. Report

State each binding in plain English and how it was determined — discovered,
inferred, or answered. Then state plainly what is still unknown, since that is
what future runs will have to rediscover.

```
sinan bound to <repo> — wrote .sinan/bindings.md:
  verification gate   `<command>`                         (discovered: CI workflow)
  default branch      <default-branch>                    (discovered)
  landing             merge commits (keep branch history) (inferred: 20 merge commits)
  lessons             docs/lessons/                       (default — no existing home)
  worktrees           .worktrees/                         (inside the repo folder; git-ignored)
  run reports         .sinan/runs/                        (default)
  builder             agy / gemini-4-neon-high / high     (answered)
  reviewer            codex / gpt-6.3-astra / xhigh       (confirmed)
  publication         local only (`none`)                 (default; gh present, authenticated)

Not determined: <anything>, which each skill will discover per run.
```

## Gotchas

- **Do not invent a verification gate.** If the repository has no test command,
  say so and leave the binding out. A stated-but-wrong command is worse than an
  absent one: `sinan-branch-review` treats a missing gate as "not run", but a
  wrong one produces a confident false verdict.
- Prefer the command CI runs over one you find in a README. READMEs go stale;
  CI does not, because it fails when it is wrong.
- An inferred landing rule is a guess about intent. Confirm it — a project with
  a linear history might be squashing by policy, or might just never have
  branched.
- sinan-setup never writes to CLAUDE.md or AGENTS.md.
  Those files are the host's: repository facts are read from them, never
  written back. A user who wants the bindings in context can import the file
  from their own `CLAUDE.md` (`@.sinan/bindings.md`); sinan never adds that
  line.
- `CLAUDE_CODE_SUBAGENT_MODEL` and `CLAUDE_CODE_EFFORT_LEVEL` outrank native
  Claude agent frontmatter. Report these
  environment values with the binding: a conflicting value blocks a native
  Claude launch, while the cross-runtime adapter replaces both in its child.
- Agent definitions installed during the current session may not yet be
  registered. Tell the user a restart is required; do not replace the named
  role with a generic agent.
- This skill records host bindings and, when a Claude role is selected, keeps
  that installed agent's model fallback and effort frontmatter aligned with
  the approved binding through `sinan-config`, never by hand.
