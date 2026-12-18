# Sinan

**Give a coding agent a task. Have fresh reviewers try to break the result.**

Green tests can mean the code is correct. They can also mean the agent that
wrote both the code and the tests made the same mistake twice. Sinan installs
skills and scripts in your Git repository to orchestrate an adversarial
build-and-review loop. One agent writes the code and tests on a branch.
Independent reviewers then examine the diff against your acceptance criteria,
without access to the builder's conversation. They look for bugs and tests that
pass for the wrong reasons.

Confirmed issues go back to a fresh builder. A fresh set of reviewers then
checks the fixes.

Use **Antigravity**, **Codex**, or **Claude Code** for the whole loop, or mix
them across vendors. For example, Antigravity or Claude Code can implement a
change and Codex can review it.

[How it works](#how-it-works) · [Ask your agent](#ask-your-agent) · [Quick start](#quick-start) · [Example runs](#example-runs)

## How it works

[![Sinan architecture: single-task adversarial build-and-review loop with optional batch supervision](docs/sinan-architecture.svg)](docs/sinan-architecture.svg)

1. **Preflight.** The coordinating agent checks the task, repository settings,
   and available models before creating a branch.
2. **Build.** A fresh builder implements the change or fixes confirmed findings
   and commits the result.
3. **Check and review.** Fresh reviewers independently investigate failure
   cases—such as a broken caller or a test that passes even when the
   implementation is wrong—while Sinan checks repository policy
   and mergeability. The final test run covers the prospective merge.
4. **Decide.** The coordinator weighs the check results and review findings
   together, accepting a finding only if it describes a concrete failure
   scenario or a violation of a repository rule. A clean pass requires a
   mergeable branch, passing checks, verified fixes, and zero actionable
   findings. Otherwise a fresh builder fixes the confirmed issues and fresh
   reviewers check the changes, or Sinan stops and hands you the remaining
   issues.

By default, Sinan budgets **three rounds**. It can extend one round at a time
up to **six** while the number of confirmed defects falls and the work stays
in scope, or to verify the last fixes. A round can involve several model
calls and test runs, so time and token usage vary.
[See the stopping rules](skills/sinan-run/SKILL.md).

### Why use scripts for Git operations?

Prompt instructions alone aren't reliable for Git state transitions—an agent can
run a merge in the wrong checkout and report success. Sinan leaves judgment
calls to agents and puts repeatable checks in [scripts](bin/). For example,
[`sinan-land`](bin/sinan-land) checks that the default branch contains the
reviewed commit before deleting the local branch.
[`sinan-report`](bin/sinan-report) checks the `Sinan-*` commit trailers that
record which roles, models, and effort levels were used.

## Example runs

These two abridged reports show what reviewers caught while Sinan was
working on its own code.

- [Parsing JSON Lines](docs/examples/json-lines.md) took three rounds. A test
  passed because the test harness had already converted its input.
- [Cleaning up child processes](docs/examples/process-cleanup.md) took four
  rounds. Reviewers found that interrupting cleanup could leave an agent
  running, even though the first version passed the full test suite.

## When to use Sinan

Use the full loop for work where subtle bugs or edge cases matter: tricky
features, multi-file refactors, security or data-handling code, or anything you
want stress-tested.

Each round takes time and consumes model tokens, so skip it for trivial edits.
For a smaller change on an existing branch,
[`sinan-branch-review`](skills/sinan-branch-review/SKILL.md) checks for merge
conflicts, runs your tests, and reviews the diff in a single pass without
making changes.

## Ask your agent

Try this prompt in a coding agent that can read your project.

```text
Take a look at https://github.com/cyrusmaz/sinan and this repo.
Could Sinan help me here? If so, show me a concrete example from this
project and explain how I'd get started. If it's overkill, tell me why.
```

## Quick start

You'll need macOS, Linux, or WSL with Bash, Git 2.38+, Python 3.11+ (standard
library only), your project's test tools, and at least one authenticated CLI
(`agy`, `codex`, or `claude`). Publishing pull requests also requires an
authenticated GitHub CLI (`gh`).

**Before installing**

- **Repository footprint.** Even if you use one CLI, the installer adds files
  under `.agents/`, `.claude/`, `.codex/`, and `.sinan/`. You commit them so
  every worktree gets the same skills, scripts, and settings. For a team
  project, try it in a disposable clone before proposing those changes.
- **Access and cost.** Agents can run shell commands. Even with a local
  branch, your CLIs may send code to model providers and incur charges.
  Use trusted repositories and prompts, and check
  [permissions](#permissions-and-worktrees) and [SECURITY.md](SECURITY.md).

### 1. Install into your project

Start in the root of **your project** with a clean working tree on the default
branch. Keep the Sinan clone outside your project.

```bash
git clone https://github.com/cyrusmaz/sinan.git ~/sinan
~/sinan/install.sh .
git status --short
```

<details>
<summary>Install directly from GitHub without keeping a clone</summary>

```bash
install_sh="$(curl -fsSL https://raw.githubusercontent.com/cyrusmaz/sinan/master/install.sh)" \
  && bash -s -- . <<< "$install_sh"
```

To pin both the installer and its contents, clone the repository and check out a
verified commit in `~/sinan` before running the local `install.sh` (see
[SECURITY.md](SECURITY.md)).

</details>

Review and commit the installed files, including `.sinan/`. The installer
leaves `AGENTS.md`, `CLAUDE.md`, `.gitignore`, and `.gitattributes` alone.

<details>
<summary>Uninstall from your project</summary>

Preview first with `--dry-run`, then choose **either** the default uninstall
(keeps `.sinan/` host state) **or** `--purge` (also removes `.sinan/`). Because
a real run deletes `.sinan/bin/sinan-uninstall` itself, pass `--purge` instead
of running the default command first if you want `.sinan/` removed too.

```bash
# 1. Preview removals without deleting anything
.sinan/bin/sinan-uninstall --dry-run

# 2. Choose one:
.sinan/bin/sinan-uninstall          # remove shipped skills, agents, scripts, and version stamp (keeps .sinan/ host state)
.sinan/bin/sinan-uninstall --purge  # also remove all of .sinan/ (bindings, todo, runs, and any other files under .sinan/)
```

Default mode removes only Sinan's shipped files (pruning empty directories),
leaves non-Sinan files and `.sinan/` host state alone, warns if linked
worktrees exist, and refuses to delete files with uncommitted, untracked, or
ignored changes unless `--force` is passed. Review with `git status` and
commit the removal.

</details>

### 2. Configure the repository

Restart your agent CLI in your project so it loads the new skills. Enter
these commands **in the agent session**.

| Action | Antigravity or Claude Code | Codex |
| --- | --- | --- |
| Run setup once | `/sinan-setup` | `$sinan-setup` |
| Inspect or change settings later | `/sinan-config` | `$sinan-config` |

Setup discovers your test command, default branch, and merge policy. Choose
a builder and reviewer, check the proposed model IDs and effort levels, and
approve the settings. Setup commits them to `.sinan/bindings.md`, which you
can edit by hand or update later with `/sinan-config` (models, effort,
auto-land, round caps, and timeouts).

#### Recommended configuration

If you have Antigravity and Codex, **start Antigravity in your project root**
with `gemini-4-neon-high` at `high` effort. That session orchestrates
`/sinan-run`. In [Sinan's own configuration](.sinan/bindings.md), Antigravity
builds the change (`gemini-4-neon-high` · `high`) and Codex reviews it
(`gpt-6.3-astra` · `high`).

<details>
<summary>Other runtime combinations and effort settings</summary>

| Launch in | Orchestrator · effort | Builder · effort | Reviewer · effort |
| --- | --- | --- | --- |
| Antigravity with Codex | `gemini-4-neon-high` · `high` | `gemini-4-neon-high` · `high` | `gpt-6.3-astra` · `high` |
| Antigravity only | `gemini-4-neon-high` · `high` | `gemini-4-neon-high` · `high` | `gemini-4-neon-high` · `high` |
| Codex only | `gpt-6.3-astra` · `high` | `gpt-6.3-astra` · `high` | `gpt-6.3-astra` · `high` |
| Claude Code only | `claude-opus-5-5` · `high` | `claude-opus-5-5` · `high` | `claude-opus-5-5` · `high` |

Start with `high` for all three roles by default. Try `xhigh` for the Codex
reviewer on high-risk or cross-cutting changes that need to trace many
callers. Reviewer effort must match or exceed builder effort. See the
[model catalog](skills/sinan-setup/models.md) for other options.

</details>

### 3. Try a task without merging or pushing

Adapt this example to a file in your project. Include the behavior you want
to preserve so reviewers can test it. In Codex, use `$sinan-run` in place
of `/sinan-run`.

```text
/sinan-run "Move parsing from cli.py to parser.py. Preserve flags and exit codes. Test two calls in one process." --no-pr --no-land
```

This creates commits on a local branch. Inspect the diff and the run report
under `.sinan/runs/` on that branch. The report records what reviewers found,
which findings were fixed or dismissed and why, and what remains open.

**Choose what happens to the branch** on subsequent runs.

| Options | Outcome |
| --- | --- |
| *(no flags)* | Follows `.sinan/bindings.md`: `Publication` defaults to `none`, where local clean passes merge without pushing unless `Auto-land` is `off`. With `Publication: pr`, opens a PR and requires your approval to merge. |
| `--no-pr --no-land` | Keep the branch for inspection, even after a clean pass. |
| `--no-pr` | Merge a clean pass into the local default branch without pushing (when `Auto-land` is `on`, the default; pass `--land` to override `Auto-land: off`). |
| `--pr` | Push and open a GitHub PR. Unresolved findings go into a draft. Sinan checks CI and asks for approval before merging. |

To skip local auto-merging by default, run `.sinan/bin/sinan-config set auto-land off`
(repositories bound to `Publication: pr` still need `--no-pr` to skip opening a PR).

## Optional workflows

You can give `sinan-run` a plain-language task or a tracked item ID.

| Goal | Skills |
| --- | --- |
| Track work with acceptance criteria in `.sinan/todo/` | [`sinan-todo-add`](skills/sinan-todo-add/SKILL.md), [`sinan-todo-plan`](skills/sinan-todo-plan/SKILL.md), [`sinan-todo-close`](skills/sinan-todo-close/SKILL.md) |
| Run selected items one at a time, each with a fresh coordinator | [`sinan-run-batch`](skills/sinan-run-batch/SKILL.md) |
| Save and recall lessons across runs | [`sinan-lessons`](skills/sinan-lessons/SKILL.md), [`sinan-lessons-recall`](skills/sinan-lessons-recall/SKILL.md) |

For `sinan-run-batch`, the session you launch supervises the batch. Each task
gets a fresh orchestrator with that session's model and effort by default.

## Permissions and worktrees

A Git worktree separates file changes. Agents still have the permissions
you grant them on the host.

- **Antigravity** uses `accept-edits` with `command(*)`.
- **Codex** adapter runs default to `workspace-write` for both builder and
  reviewer (override with `--sandbox`). For a `workspace-write` builder,
  `sinan-agent-run` adds `--add-dir` for the checkout's Git common dir and Git
  dir so commits work from linked worktrees.
- **Claude Code** uses `acceptEdits` with `Bash(*)`, `Edit`, and `Write` for
  adapter runs. Native roles need the same grants in the parent session.
- **Bind-mounted containers** need worktrees inside the mount. If you mount
  just the repository, set `Worktrees` to `.worktrees/` in the bindings and
  ignore that directory in Git. For paths that differ between host and
  container, enable `worktree.useRelativePaths` with Git 2.48+ on the host.

See [execution environments](docs/design/architecture.md#execution-environments)
for the isolation model and [runtime boundaries](skills/sinan-run/runtime-boundaries.md)
for launch permissions.

## Updating

CLI updates can break adapters. If Sinan can't verify a required model or
role during preflight, it stops before creating a branch. See the
[failure rules](docs/design/architecture.md#failure-rules) for details.

```bash
git -C ~/sinan pull --ff-only
~/sinan/install.sh .
```

Run this from your project root, then review and commit the changes. The
installer preserves existing bindings. It can overwrite committed edits to
installed skills and scripts, so check the diff for customizations you want
to keep. Restart your CLI to load the new definitions.

For hosts upgrading with a now-refused `Run reports` binding, remove that
line from `.sinan/bindings.md` to use `.sinan/runs/`, choose a repository-relative
directory such as `docs/sinan-runs/`, or rerun `sinan-setup`.

## Contributing

Public history starts with `v0.1.0`. Earlier design records and lessons
mention the project's former name, Loopkit, and refer to commits and
issues in the private development archive.

Sinan's [offline test gate](tests/gate.sh) runs contract tests against a
snapshot of a commit. The [mutation suite](tests/mutation.sh) introduces
deliberate defects, one at a time, to check that the tests catch them (see
[AGENTS.md](AGENTS.md) for the current mutant count and how to re-derive it).
While editing, run the relevant contract suite or `tests/portability.sh` for
static and installation checks. Commit your changes, then run the full gate
from the Sinan checkout.

```bash
tests/gate.sh HEAD
```

Allow several minutes. Run the gate on its own, with no builder or
reviewer running alongside it. For ordinary documentation or tracker edits,
[AGENTS.md](AGENTS.md) describes the quick check and when it applies. Only
the full gate issues a `gate-stamp`.

See the [architecture](docs/design/architecture.md) for runtime
contracts, and the [design decisions](docs/design/decisions.md) for rationale.

## License

Sinan is distributed under the [MIT License](LICENSE). The
[design principles appendix](docs/design/principles.md) is reproduced
with permission from its author, John Ousterhout.
