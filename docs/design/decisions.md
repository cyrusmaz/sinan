# Design constraints and decisions

sinan's own binding rules. Both series below are canonical: where any other
document in this repository disagrees with one, the rule here wins.

Two series live here, with distinct citation forms:

- **`D1`–`D10`** — the founding constraints, under "Constraints" below. Cited
  as `D9`.
- **`design decision N`** — dated choices made as the product was built,
  under "Design decisions" below (append-only from 1). Cited as `design decision 9`.

**The numbering in both series is permanent and append-only.** Never renumber,
never insert, never reuse a retired number. This is not a style preference:
`bin/sinan-todo` cites decisions 9, 10, 11, 15, 16 and 17 by bare number, and `install.sh`
ships that file into host repositories as `.sinan/bin/sinan-todo`. Renumbering
here silently mis-resolves citations in copies installed on machines this
repository will never touch.

For the same reason, cite a numbered rule **by number alone, never by file
path**. That convention is what let both series move into this file without a
sweep, and it is what will make the next move free.

Ousterhout's general principles — borrowed, advisory, and not specific to this
project — are in `principles.md`. The live specification these rules govern is
in `architecture.md`.

---

## Constraints

- **D1 — No project facts in skill bodies.** A skill body that names a specific
  repo, path convention, or domain has a defect.
- **D2 — Discovery over configuration.** Ask git, `gh`, and the host's
  CLAUDE.md at runtime. `gh repo view --json defaultBranchRef`, `gh label list`,
  "discover the test command in CLAUDE.md, package scripts, Makefile, or CI".
- **D3 — No new mandatory config file.** The host's CLAUDE.md/AGENTS.md is
  already auto-loaded into every session. Prefer it over any binding file this
  project invents.
- **D4 — Shallow indirection.** At most two hops from a skill to any fact it
  needs.
- **D5 — Guardrails are first-class.** Never trim a rule that prevents an
  observed failure. Trim restatement instead.
- **D6 — Runtime-neutral roles.** Skills name roles; they do not assume the
  Claude Code agent namespace. This is what makes a Codex builder/reviewer
  possible later.
- **D7 — Two fronts, installed not shimmed.** Claude Code and Codex both get
  real copies, written by `install.sh`. No hand-maintained shims.
- **D8 — Degrade gracefully.** With no host policy at all, every skill still
  runs by discovery and states what it assumed.
- **D9 — An abstraction needs at least two readers.** Fewer than two, and the
  content belongs inside its single reader. Factor out when the second reader
  actually arrives, never in anticipation of one.
- **D10 — No mechanism where prose suffices.** These skills are executed by an
  agent reading Markdown. A "hook" is a paragraph. No schemas, no templating,
  no JSON config.

### Amendment to D3 — 2026-08-21: bindings move to `.sinan/bindings.md`

**Why.** The bindings lived in the host's instruction file because it was
"already in context." That property died when Codex arrived: `sinan-run`'s
preflight came to read *both* `CLAUDE.md` and `AGENTS.md` explicitly, find the
marked block, and compare them — so the skills already paid the explicit-read
cost while also carrying the marker protocol, replace-don't-append,
never-touch-outside-the-markers, the orphaned hand-edited section, dual-file
identity, and the conflicting-block failure. A single sinan-owned file
defines every one of those error states out of existence, restores ownership
(sinan never edits a file it does not own), and separates two abstractions
the block conflated: repository facts (the host's) and sinan settings
(sinan's).

1. **Sinan never writes to host instruction files.** Discovery of repository
   facts — gate, default branch, landing policy — by *reading* the host's
   `CLAUDE.md`/`AGENTS.md`, package scripts, `Makefile`, and CI stays exactly
   as D2 says. Reading is the host's contract; writing was the overreach.
2. **Sinan-owned state lives in `.sinan/`** at the host repo root:
   `bindings.md` (the bindings) and `version` (the install stamp, moved from
   `.loopkit-version` before the `sinan` rename). Both are committed in the
   host repo, as before.
3. **The file is optional.** Every skill discovers when it is absent — D3's
   "no mandatory file" survives; only the location and the ownership change.
   *Second note, later on 2026-08-21:* the installer now seeds the file —
   headings only, no binding lines — so it always exists after `install.sh`,
   and a re-install never overwrites one that exists. Optionality moved from
   the file to each line: a missing line still means discover or ask. The
   owner's reason: one place, always present, for the configuration agents
   run under.
4. **One file, one source.** The dual-file conflict machinery is deleted, not
   rewritten. No skill detects or edits blocks in host instruction files.
5. **Historical migration retired on the `sinan` rename.** Before 2026-08-21,
   `loop-setup` wrote a `<!-- loopkit:begin -->` … `<!-- loopkit:end -->`
   block into host instruction files, and its one-time migration removed only
   that marked region on approval. With the fresh `sinan` rename (2026-12-08),
   that pre-rename migration and the pre-2026-08-21 `.loopkit-version` /
   `bin/loop-agent-run` retirements were retired: `sinan-setup` and
   `install.sh` never edit or delete host instruction files or files outside
   `.claude/`, `.agents/`, `.codex/`, and `.sinan/`.
6. **The file is Markdown** with the same lines the block held (Verification
   gate, Default branch, Landing, Tracker, Lessons, Worktrees, Run reports,
   Builder, Reviewer), split into two headed groups: "Repository facts" —
   resolved by discovery; the host's own statements win if they disagree;
   re-run `sinan-setup` to refresh — and "sinan settings". A one-line header
   says `sinan-setup` writes it and hand edits are welcome. Every binding rule
   (exact model ids, reviewer-not-weaker, cross-vendor approval, Claude
   frontmatter sync) is unchanged.
7. **In-context loading is the user's choice, not sinan's.** Claude Code
   users may add `@.sinan/bindings.md` to their own `CLAUDE.md`; sinan
   never adds it.

D2 (read to discover) and D4 (at most two hops — the file is one) still hold.
The bindings model in `architecture.md` describes the file as it stands after
this amendment, and the harness (`tests/portability.sh`, mutations 27–33)
enforces the new shape.

## Design decisions

Entries 1–8 were decided together on 2026-08-20; from 9 on, each entry
carries the date it was decided. Amendments are dated in place.

1. **Use each runtime conventionally.** Same-runtime work uses native agents;
   the runner exists only to cross from Claude to Codex or Codex to Claude.
2. **Install separate native role definitions.** Claude uses Markdown under
   `.claude/agents/`; Codex uses TOML under `.codex/agents/`. There is no
   symlink, hash manifest, or synthetic shared agent format.
3. **Install skills directly for both runtimes.** `install.sh` copies skills to
   `.claude/skills/` and `.agents/skills/`; a second installation command is
   not part of the normal flow.
4. **Codex role files do not pin execution.** Model and effort are explicit
   spawn bindings. Because custom-file values outrank spawn values, Codex TOMLs
   omit both.
5. **Claude native execution is definition-based.** Claude's native Agent tool
   accepts only a family model selector and — until the amendment below — no
   per-call effort override. The installed definition pins the exact model
   and effort, and preflight keeps both aligned with the binding.
   Cross-runtime Claude children use child-scoped model and effort
   environment overrides.
   **Amended 2026-11-09.** The Agent tool now takes a per-call `effort` (in
   its schema under Claude Code 2.1.319). A role launch leaves it unset, so
   the definition's pinned effort still governs; the model selector is still
   family-only.
6. **Exact model IDs only.** An ambiguous alias is a preflight failure, not a
   warning. Cross-vendor strength is an approved policy choice, not a fake
   numeric ordering.
7. **The runner remains a deliberate code mechanism.** Exact flag composition,
   environment hygiene, TOML/JSON parsing, process cleanup, and output capture
   are behavior that prose alone cannot enforce.
8. **Layer 3 precedes hybrid work, and cross-vendor review runs first.** The
   reviewer-only adapter is the smallest live boundary: prompt in, findings
   out, no iteration commit to construct.
9. **Deterministic steps are scripts (2026-08-21, issue #13).** The
   mechanical preflight (`sinan-preflight`) and the reviewer clone
   (`sinan-clone`) moved from skill prose into `.sinan/bin/`, under the rule
   AGENTS.md states: standard-library Python where JSON or TOML must be
   parsed, bash for git sequences, nothing installed. Preflight prints the
   Actors table and the `Sinan-*` trailers the orchestrator pastes, so no model
   id is ever retyped; the projection of a Claude binding onto the installed
   agent frontmatter is the same script's `--stamp`, run by the installer
   before it plans a write (closes #12) and by `sinan-setup` after it writes
   the bindings. Incidents retired: the wrong model id in trailers, the
   `opus/high` alias in a run report, the install-time frontmatter revert,
   the probe-retry rule, and the `cp -a` worktree detachment.
10. **One file per tracker item (2026-08-22).** The tracker is
    `.sinan/todo/<YYYYMMDD-slug>.md` for open items and `.sinan/todo/done/`
    for closed ones, in sinan's own namespace, replacing `TODO.md` and
    `TODO_complete.md` at the host root. It is the only shape: the `Tracker`
    binding is gone, so there is nothing to discover, configure, or state
    twice. The filename stem is the ID, which lets `sinan-run` tell an entry
    from a free-text task by whether the file exists rather than by matching a
    `TODO-` pattern. Two worktrees adding different items now touch different
    files, so `merge=union` is unnecessary — and with it goes the installer's
    only write outside its own namespace and `sinan-setup`'s instruction to
    hand-edit `.gitattributes`. What one file per item does *not* remove is two
    branches filing the same ID and closing it on one side: the open and the
    closed path differ, so git merges both in without a conflict and the entry
    is open and closed at once. `sinan-todo-close` therefore keeps a post-merge
    duplicate check, over filenames now rather than headings.
    *(Extended by decision 15: the tracker has four state directories, not
    two, and the duplicate check is over every pair of them —
    `bin/sinan-todo`'s own header carries the same pointer.)* Incident retired:
    three completions merging in sequence resurrected a closed entry into
    `TODO.md` while it also sat in `TODO_complete.md`.
11. **The tracker's mechanics are a script (2026-08-23).** One file per item
    replaced a text edit inside one tracked file with filesystem and git work:
    resolving an argument to an entry across two directories, probing whether
    git will hold the entry, refusing a taken ID, adding and committing it,
    creating `done/` and moving into it, and the post-merge duplicate scan.
    The first cut of decision 10 left all of it in skill prose and asserted
    that `bin/` stayed tracker-blind. That was not a trade-off anyone weighed,
    and review found a defect in every one of those steps: a `git mv` into a
    directory nothing created, an entry nothing ever committed so the `git mv`
    had no source, an ignore probe against the directory rather than the file
    it was about to write, a `grep` without `-F`, a scan that ran before the
    directory existed, and an argument that resolved a *closed* entry as an
    open one. `sinan-run` and `sinan-todo-plan` both stated the resolve rule and
    disagreed about it. Decision 9 already covered this and was simply not
    applied: `bin/sinan-todo` now owns the mechanics — bash, because it parses
    no JSON or TOML — with `tests/todo.sh` holding a case per defect above.
    What stays in prose is what needs judgement: the entry's content, which
    criterion is unmet, whether a second sighting extends an entry or opens a
    new one. The cost accepted in exchange is that the product gains a fifth
    installed script, and that reading the tracker by hand is no longer the
    only supported way to touch it.
12. **The landing sequence is a script (2026-08-24).** `bin/sinan-land` moves
    sinan-run §4's deterministic landing — primary-checkout proof, default
    sync with one sanctioned divergence shape, the `--no-ff` merge with the
    verdict as its body, cleanup only after a landing proof — out of prose,
    for the same reason as decisions 9 and 11: the motivating incident was a
    merge run inside the loop's worktree that merged the branch into itself
    while reporting success, measured, with the written rule already in
    place. Three review rounds then found most of its remaining defects in
    the edge paths and printed contracts, not the sequence — the script's
    output is what the orchestrator is ordered to trust, so a false "landed"
    is the same incident class as the false merge. Two trade-offs were
    weighed and accepted: the default-branch resolution is deliberately
    duplicated against `sinan-preflight` because no module spans bash and
    Python — `tests/land.sh` and `tests/mutation.sh` hold the two together,
    and the third review round still found day-one drift (CRLF, an empty
    code-span), so folding the grammar into `bin/sinan_defs.py` with sinan-land
    shelling out to it is recorded in the tracker as the deeper fix. *(That
    duplication is superseded — see the second amendment below.)*
    **Amended 2026-08-24.** The first cut also shipped four modes —
    `--squashed`, `--keep`, `--cleanup`, `--offline` — for the squash and
    publication flows, and the fourth review round measured where the
    defect mass sat: ten of its thirty-two verified findings, four of the
    six critical ones, were in those modes — including a squash proof that
    refused the normal forge shape and a reconcile sequence proven to
    dead-end. Machinery that never had one working end-to-end path. The
    modes are cut: sinan-land is single-mode and refuses what it does not
    handle; the squash and publication cleanups are prose in sinan-run §4
    and `publication-pr.md`; and their mechanical treatment is a tracker
    entry that returns only behind a live two-clone fixture proving each
    path. The cost accepted: until that entry lands, the squash cleanup
    re-admits a hand-run, user-approved `git branch -D`.
    **Amended again 2026-08-24.** The duplicated default-branch resolution is
    retired, and the premise it rested on was wrong: a module *can* span bash
    and Python, because a subprocess is the span — `install.sh` was already
    shelling from bash into `sinan-preflight --stamp`. The bindings grammar and
    the `Default branch` answer now live in `bin/sinan_defs.py` — once for
    every reader that reaches them through an interpreter, which the 2026-09-01
    amendment below narrowed from *once, full stop* — and `sinan-land` reaches
    them through one `python3 -c` importing the module from its own directory. Parity testing was not enough and could not be:
    after the parity mutants passed, the fourth review round found two more
    live divergences off one `bindings.md` — an empty binding, an interior
    backtick. Three costs replace that trade-off. The first two are
    conditional in mechanism and per-run in practice: a `python3 -c`
    subprocess on each `sinan-land` run that has to resolve the default branch
    itself — a `.sinan/bindings.md` present and no `--default-branch` given
    — and, on those runs only, a hard dependency on a system `python3` >= 3.11
    and on `sinan_defs.py` shipping beside `sinan-land`, named when it fails,
    where before it needed neither. Per-run in practice because `install.sh`
    seeds a `.sinan/bindings.md` on every host that has none and the landing
    command §4 documents passes no `--default-branch`; what the condition
    exempts is a host `install.sh` never touched and a caller that passes the
    flag itself. Measured on a PATH carrying no `python3`: a host with no
    bindings.md lands, `--default-branch main` lands, and a host binding
    `develop` refuses by name. The third cost is a bash/Python
    boundary that has to be byte-faithful in both directions — the payload
    crosses as UTF-8 bytes through `sys.stdout.buffer`, since the text stream
    re-encodes with whatever stdio codec `PYTHONIOENCODING` or a real legacy
    locale sets (a C/POSIX locale is not one: PEP 538 coerces it to UTF-8),
    and `sinan_defs` refuses a NUL because a command substitution drops one.
    `tests/land.sh` holds a case per cost — the three interpreter-failure arms
    among them, `nopy`/`nopyfree`/`nopyover` for the conditional dependency;
    `tests/bindings-differential.out` records what the two implementations
    answered before and after.
    **Amended 2026-09-01.** This is not the rule for every bash reader of
    `.sinan/bindings.md`. Decision 17 has `bin/sinan-todo` grep its own `Tags`
    line out of that file, restating the line grammar, the value's rules and
    `read_bindings`'s last-line-wins keying in `resolve_tags` rather than
    taking an interpreter dependency the script has never had, and states the
    trade-off there. So a change to `BINDING_LINE`, `strip_code` or
    `read_bindings` has to reach `resolve_tags` too.
    **Amended 2026-12-03.** Reversed the 2026-09-01 exception: `bin/sinan-todo`
    is now standard-library Python 3.11+ importing `sinan_defs.py` (see decision
    17's 2026-12-03 amendment), so `.sinan/bindings.md` parsing once again has
    a single implementation. Both `bin/sinan-todo` and `bin/sinan-land` also
    accept `--repo <dir>`, matching `sinan-config`, `sinan-preflight`, and
    `sinan-report`.
    **Amended 2026-12-08.** `bin/sinan-land` is ported from Bash 3.2 to
    standard-library Python 3.11+ importing `bin/sinan_defs.py` directly,
    retiring the `bash -> python3 -c` subprocess bridge (and its conditional
    `nopyfree`/`nopyover` python-free path), the `mktemp` stderr-capture
    plumbing for `git status` (defined out of existence by `subprocess.PIPE`),
    and the Bash markdown-fence / verdict / index-escaping / porcelain parsers.
    Shared git/status/markdown primitives (`git_run`, `git_error`,
    `resolve_abs_path`, `parse_worktrees`, `find_rebase_in_progress`,
    `resolve_default_branch`, `is_unreadable_status_line`, `render_index_path`,
    `find_unreadable_submodule_root`, `iter_unfenced_lines`,
    `status_is_in_progress`) live once in `bin/sinan_defs.py` and are shared
    across `bin/sinan-land`, `bin/sinan-land-squash`, and `bin/sinan-report`
    (D9). `tests/portability.sh` enforces behavioral parity across every arm
    between `bin/sinan-clone`'s Bash `unreadable_line` and
    `sinan_defs.is_unreadable_status_line`. Cost accepted: `sinan-land` now
    requires system Python 3.11+ unconditionally, matching `sinan-todo`,
    `sinan-land-squash`, and every other Python script in `bin/`.
13. **The run report is named from the branch, by the script (2026-08-23,
    issue #16).** §7 asked the orchestrator for a timestamped filename and
    claimed parallel loops "cannot collide"; the stated stamp resolved to the
    minute, two parallel runners wrote the same path, and the loser's report
    was lost silently — §7's exit check asks only whether a file of the
    expected name exists, which stayed true for both. Seconds would narrow the
    window, not close it. The branch closes it: §2 creates it with `git
    worktree add -b`, which git refuses when the branch exists, so uniqueness
    is a property of a mechanism the loop already runs. `sinan-preflight` mints
    the path — it already runs at branch resolution, already takes `--branch`,
    and already reads the `Run reports` binding — and prints it in the block
    the orchestrator pastes, so the slug rule, the stamp format, and the
    granularity question leave the skill's vocabulary entirely. `--branch`
    became required of every preflight, not only of `Publication: pr`. Under
    decision 9 this is a script gaining one output line rather than a new
    module: a dedicated `sinan-report-path` would re-implement the binding
    lookup its interface is barely wider than. One tier was dropped with the
    prose: §7 used to resolve an unbound host by finding where its
    `CLAUDE.md`/`AGENTS.md` keeps working notes, which is discovery a script
    cannot do. `sinan-setup` asks that question once and writes the binding,
    so an unbound host now falls straight to `.sinan/runs/`. The binding is
    validated where the others are not: a wrong `default branch` fails at git,
    but a wrong path fails nowhere — the orchestrator writes where it is told
    and §7's exit check asks only that the file it was told to write exists,
    which is issue #16's silence relocated rather than closed. Taking a
    binding on trust is a choice about how loudly it fails, not a house style.
    Review found both halves of the uniqueness argument resting on §2 rather
    than on the script that mints the path, and both moved into it: preflight
    refuses a branch a ref already holds, so a loop launched onto one another
    loop owns stops before the probes instead of after printing that loop's
    report path; and the slug substitutes `~`, which git forbids in a refname
    and is therefore reversible, because `-` mapped `feat/x/y` and `feat/x-y`
    onto one path — #16's clobber outliving its own fix.

14. **`Sinan-Role` has three values, defined once (2026-08-27).** The trailer
    block sinan-preflight emits names `worker | fixer`, but the landed record
    also carries `orchestrator` on the report and docs commits the
    orchestrator writes itself — at `fa3ca78` (before the `sinan` rename), 100 `fixer`, 40
    `orchestrator`, 27 `worker` by `git log fa3ca78
    --format='%(trailers:key=Loop-Role,valueonly)' | sort | uniq -c`. The
    practice is not uniform: of the nine commits that add a run report, three
    (`278c557`, `a9f46e4`, `7110446`) are stamped `worker`, by `git log
    fa3ca78 --diff-filter=A
    --format='%h|%(trailers:key=Loop-Role,valueonly,separator=,)|%s'
    --name-only -- '.loopkit/runs/*' | paste - - -`. Building
    `bin/sinan-report`'s validator from the documented pair is what surfaced
    the divergence; nothing had compared the values back to the block before.
    Refusing `orchestrator` would break a thing the loop already does, and
    accepting it as an undocumented side value would leave the divergence in
    place under a comment. So it is documented: `bin/sinan_defs.py` owns the
    whole vocabulary — `worker` and `fixer` for a build iteration's commits,
    `orchestrator` for the orchestrator's own — and both readers take it from
    there. sinan-preflight composes the block's per-commit half through
    `per_commit_lines()` and interpolates its actor lines; sinan-report
    validates against the same vocabulary, refuses any fourth value, and
    reports orchestrator commits apart from the build iterations so they are
    never counted as rounds. The emitted per-commit
    placeholder still reads `<worker | fixer>`, because it is the builder's
    instruction and a builder never commits as the orchestrator; `run-report.md`
    is where the third value is stated for the commits that carry it. The cost
    is that the vocabulary now has a documented value the pasted block does
    not show, which is why the owner's docstring and this entry both name all
    three. `tests/preflight.sh` pins the emitted field names to
    `trailer_fields()`, so the two cannot drift again.

15. **The tracker has four states, and a withdrawal is not a completion
    (2026-08-28).** Decision 10 gave the tracker two states, each derived from
    where a file sits: open at `.sinan/todo/<id>.md`, closed at
    `.sinan/todo/done/<id>.md`. Two more directories then grew on disk and
    held entries the script could not see — `.loopkit/todo/parked/` (4 entries
    at `0dadd67`) for proposals awaiting evidence, migrated from the
    `parked-design` GitHub label, and `.loopkit/todo/withdrawn/` (2; now under
    `.sinan/todo/`). Both were
    invisible three ways: `resolve` called a filed and tracked entry "a
    mistyped ID, not a task", `check` compared open against `done/` alone so an
    ID open *and* parked passed silently, and `list` ignored them (correctly).
    `skills/sinan-todo-close` documented a third answer, that a withdrawn entry
    moves into `done/` carrying `**Resolution.** withdrawn — <why>`; the tree
    and the skill had disagreed since 2026-08-24 and nothing caught it.
    Settled toward the tree, and the reason is the one thing `done/` cannot
    hold both of: a closure that produced nothing is a different record from a
    completion, and one directory for both loses the distinction permanently —
    "overtaken by an unrelated change" is a common resolution, and a reader of
    a merged `done/` can never again tell which closures produced anything.
    So `withdrawn/` is a state. `state_of` now answers with the list of states
    an ID is in rather than a fixed four-way token; `resolve` names the actual
    state; `check` compares every pair of the four, not the one pair it could
    see; and `close`, `withdraw` and `promote` are one `move_entry` with the
    refusals stated once, because three copies of that body would be three
    chances for one of them to lose a guard. `withdraw` refuses `completed:`
    by name — that key is what would file a fruitless closure as a completion.
    The cost is two more subcommands and a second closure key readers must
    know about; the alternative was deleting a directory holding tracked work.
    `tests/todo-differential.sh` runs `1c27918`'s whole `bin/loop-todo` beside
    this one over all 16 subsets of an ID's presence across the four
    directories and asserts, per subset, that the branch binds to every path
    the parent bound to and refuses wherever the parent refused; its recorded
    run is committed beside it. Five cases sit outside that cross-product.
    Four are the same difference in two separators and both directions: the
    keyed aggregate is itself visible at one bare stem, since it names each
    state beside the ID and `comm -12` cannot, but *what it keys on* is not —
    the whole ID and its first field answer alike there, so it takes two IDs
    sharing a first field, or one ID holding whitespace in two states, to
    tell whole-ID keying from first-field keying. The fifth is unrelated to
    keying — a directory named `<id>.md`, which is not an entry to either
    implementation and is run rather than assumed from the code.

16. **The tracker carries its own index: `priority:` and `tags:`
    (2026-08-28).** The tracker is the backlog's only index and nothing in it
    sorted. Ranking the entries open on 2026-08-27 meant reading every file:
    `blocks:` carries priority as prose and read "nothing …" on 46 of the 47
    open entries, and `owner:` carries the area as a path list; neither is
    greppable. That count is the triage's own, taken over `33553d2` — the
    2026-08-27 commit the triage read, the last to touch the tracker before
    the closure batch — whose `.loopkit/todo/*.md` is 58 files
    (`git ls-tree --name-only 33553d2:.loopkit/todo | grep -c '\.md$'`), less
    the eleven the triage found already landed and not yet closed. Those
    eleven are that batch, ending at `4d014b5`, so they re-derive too:
    `comm -23` over the two sorted `ls-tree` listings, `33553d2`'s minus
    `4d014b5`'s, prints exactly them, leaving the 47. Two flat scalars fix
    it, and `check_frontmatter` already admitted both. What they cost is
    staying true, so the script reads them: `sinan-todo list` orders by
    `priority:` with unset last, prints both after the `<id><TAB><What>`
    columns something already consumes, and filters with `--tag`. `add`
    requires `tags:` — a field nothing writes is never read — and refuses
    one outside the vocabulary, because a set that grows silently sorts
    nothing. The vocabulary is one area then one kind, declared once in
    `bin/sinan-todo`'s array — `sed -n 's/^DEFAULT_TAGS=(\(.*\))$/\1/p'
    bin/sinan-todo` prints it — with `tests/portability.sh` holding
    `skills/sinan-todo-add`'s copy equal to it. *(That array was named `TAGS`
    and was the whole vocabulary when this decision landed; since 2026-09-01 it
    is the default a host may replace — decision 17.)* `priority:` is `1`, `2` or `3`
    and is the user's call at the time they read the backlog: `add` refuses
    every value an agent sets, because a run raising its own finding's
    priority is the same failure as deferring in-scope work — and a `3` an
    agent wrote is indistinguishable in the file from a `3` the user wrote. Promotion out of
    `parked/` is the one move into the indexed set, so it requires `tags:`
    too — an entry promoted without them would break the invariant the moment
    it arrived. No entry ships ranked, though: `grep -l '^priority:'
    .sinan/todo/*.md` prints nothing. Backfilling the field as this decision
    landed would have put an agent-written rank on every open entry, sitting
    in the file indistinguishable from the user's own; absent is the truthful
    state, because nobody has ranked them. So the ordering `list` implements
    is exercised in `tests/todo.sh`'s three-priority fixture and nowhere in
    the live tracker, which the `grep -l` above shows is unranked. The guard
    is on `add`, and guarantees exactly what `add` does: no rank an agent
    files enters the open set through it. It is not a guarantee about the
    tracker, because `add` is not the only way in — `promote` moves a parked
    entry into the open set carrying whatever rank the file already holds,
    deliberately, since refusing the user's own `1` as an agent's mistake
    would leave them the hand `git mv` that `promote` exists to replace.

17. **The tag vocabulary is a host's to declare, and `sinan-todo` greps for it
    (2026-09-01).** `install.sh` ships `bin/sinan-todo` into hosts, so decision
    16's vocabulary was the shipped array and nothing else: a host needing a
    tag the array lacked could only edit the installed copy, which the next
    `./install.sh` overwrites. The consequence is on record — a consumer repo
    that wanted a draft tag invented an ad-hoc `status: draft` frontmatter
    field instead, which nothing validates, `list` does not print, and `--tag`
    cannot filter on.

    The set stays closed, because closedness buys exactly one thing and it is
    the thing the field exists for: `sinan-todo list --tag hygeine` exits
    non-zero naming the set, while `--tag hygiene` over a backlog carrying
    none exits 0 and prints nothing. Open the set and the typo becomes the
    empty backlog. Both arms are asserted in `tests/todo.sh`.

    So the set is closed *and* per host: one `- **Tags:**` line in
    `.sinan/bindings.md`, its value the comma-separated vocabulary, which
    **replaces** the shipped default rather than extending it. Replacement is
    the smaller rule — the set a host reads is the set it wrote — and its cost
    is that a host wanting the default plus one repeats the default in full;
    an extension syntax would instead have made every tag sinan ever shipped
    permanent in every host, including the ones a given host wants gone. A
    host with no `Tags` line — every host that existed before this decision —
    keeps the default, which is what makes the change safe to ship into
    installed hosts, and `tests/todo.sh` covers that host as well as the
    declaring one. `draft` joins the default, and it is a tag rather than a
    fifth tracker state (decision 15) because `parked` and `draft` are
    different axes: parked is "this is a todo, deferred", draft is "this might
    be a todo, not decided yet".

    **The trade-off against decision 12**, which put the
    `.sinan/bindings.md` grammar in `bin/sinan_defs.py` and had `bin/sinan-land`
    reach it through one `python3 -c`: this decision rules the other way for
    `bin/sinan-todo`, which greps its line and keeps the property that this
    script needs no interpreter at all. What differs is not how much
    duplication the two would cost — the whole grammar transfers here, the
    line form and the value's rules alike — but what each buys. `sinan-land`
    resolves a *refname*, and each value refusal it needed (an empty binding,
    an interior backtick, a NUL a command substitution drops) took a live
    divergence to find. `sinan-todo` resolves a comma-separated list this same
    script already splits for `tags:`, against a grammar this decision freezes
    rather than grows.

    So `resolve_tags` restates all of it, and is held to `sinan_defs`'s
    behaviour by `tests/todo.sh` — a case per rule, each against the shape a
    narrower reading would take: the list marker and the whitespace after it
    (a prose sentence mentioning `**Tags:**` is not a binding), the key
    stripped of the whitespace around it and matched case-insensitively, the
    last line of a repeated key winning because `read_bindings` keys a dict,
    and the value's own whitespace and code span stripped off it. The states
    that are not a binding are restated with them: a present-but-empty
    binding, a value that is not tag-shaped, and a file that cannot be read as
    text — a dangling symlink, a directory at the path, an unsearchable
    `.sinan/`, a NUL anywhere in it, and bytes anywhere in it that do not
    decode as UTF-8 — each refused by name rather than read as no binding at
    all. That last state is the pair's other half: `read_bindings` opens this
    same file `encoding="utf-8"` strict and raises, so a file it refuses should
    not be one `resolve_tags` quietly answers from. It is also why both the
    grep and every `read` that consumes a split `tags:` value are pinned to
    `LC_ALL=C` — an improperly encoded byte is what GNU grep calls binary, and
    what bash's `read` discards a partial last line over, in whichever locale
    the caller happened to have, and a vocabulary must not depend on that.

    The UTF-8 refusal alone is bounded twice, and both bounds are `iconv`'s:
    it is the probe, this script having no decoder of its own. A host without
    `iconv` skips the check and keeps only the locale-independent read; and
    where `iconv` exists, the agreement reaches exactly as far as `iconv`
    agrees with Python. glibc `iconv` accepts sequences above U+10FFFF and the
    retired five- and six-byte forms, each of which `read_bindings` refuses
    and this check passes. Measured, from `bin/`, with
    `printf '\364\220\200\200' > b` (and `\365\200\200\200`,
    `\367\277\277\277` likewise):
    `iconv -f UTF-8 -t UTF-8 < b >/dev/null; echo $?` prints 0 where
    `python3 -c 'open("b","rb").read().decode("utf-8")'` raises
    `UnicodeDecodeError`; overlongs, surrogates and a bare `\376` agree.
    Neither bound touches the locale-independence of the verdict — the
    `LC_ALL=C` pins carry that, and they need no `iconv`.

    Two costs are accepted for the restatement. The grammar has two
    implementations, so every change to `BINDING_LINE`, `strip_code` or
    `read_bindings`'s last-line-wins dict keying has to reach `resolve_tags`
    too; `bin/sinan_defs.py`'s own header, decision 12's 2026-09-01 amendment
    and `bin/sinan-preflight`'s bindings comment each say so, from the files an
    editor of the grammar is already in. And the two readers agree on
    `\n`-terminated lines whose whitespace is ASCII, not on every file: they
    disagree on two axes, and the narrower one is not the whitespace.

    Where a line ends. `read_bindings` splits with `str.splitlines()`, which
    also terminates on `\v`, `\f`, `\r`, `\x1c`–`\x1e` and U+0085; a grep line
    ends at `\n` and nowhere else. On ASCII-only input that makes the two read
    *different lines* of one file, in both directions. Measured, from `bin/`,
    with ``printf '# h\013- **Tags:** `ops`\n' > b.md``:
    `python3 -c 'import pathlib,sinan_defs;
    print(sinan_defs.read_bindings(pathlib.Path("b.md")))'` prints
    ``{'tags': '`ops`'}`` where
    ``LC_ALL=C grep -ci '^[[:space:]]*-[[:space:]][[:space:]]*\*\*[[:space:]]*tags[[:space:]]*:\*\*' b.md``
    prints 0 — and moving the `\013` inside the key (`` - **\013Tags:** ``)
    inverts it, to `{}` and 1.

    Which bytes are whitespace. `BINDING_LINE` is Python's Unicode `\s`
    and `.strip()`, the grep is POSIX `[[:space:]]` under `LC_ALL=C`, which is
    ASCII and nothing else — so a Tags line indented with U+00A0 or U+2009, a
    rendered-markdown paste, is a `tags` binding to one reader and no binding
    to the other. Measured with
    `printf '\342\200\211' | LC_ALL=C grep -c '[[:space:]]'`, which prints 0,
    beside `python3 -c 'import re; print(bool(re.match(r"\s", "\u2009")))'`,
    which prints True. Closing either — Unicode `\s`, or `splitlines`'s
    terminators — costs more from bash than the class it buys; closing them is
    tracker work rather than this decision's.

    **What a broken binding does not stop.** The vocabulary is resolved on
    first use, by the subcommands whose answer depends on it: `add` and
    `promote`, which file an entry's `tags:` against it, and `list --tag`,
    which filters by it. `check`, `resolve`, `search`, `close` and `withdraw`
    never consult it and so never resolve it. That is not a convenience.
    `bin/sinan-land` runs `sinan-todo check` after a landing and fails an intact
    landing on its exit 1 alone, which means "the tracker as committed is
    inconsistent" and which re-running sinan-land recovers nothing from; a
    binding defect resolved eagerly would arrive at that call site wearing the
    same exit code, failing a completed landing with guidance that cannot fix
    it. It would also make `check <rev>`, documented as an answer about a
    committed revision, depend on an uncommitted working-tree file.
    `tests/todo.sh` pins `check` and `check <rev>` at exit 0 against a
    malformed `Tags` binding, and `tests/land.sh` pins the landing itself.

    **Amended 2026-12-03.** `bin/sinan-todo` is ported to standard-library
    Python 3.11+ importing `bin/sinan_defs.py` (`DEFAULT_TAGS` and
    `bound_tags()`), retiring `resolve_tags` and every residual divergence
    between the two readers (`splitlines` line terminators, Unicode `\s` vs
    POSIX `[[:space:]]`, and `iconv`'s acceptance of sequences above U+10FFFF).
    Lazy resolution stays unchanged: `check`, `resolve`, `search`, `close`, and
    `withdraw` still never consult `Tags`. Both `bin/sinan-todo` and
    `bin/sinan-land` now accept `--repo <dir>`, closing the cwd-resolution
    hazard across all repository scripts.

    **Migration for the ad-hoc field.** An entry already carrying `status:
    draft` moves that value into its `tags:` line and drops the `status:`
    field — draft is a tag, so there is no second place for it to live.
    `grep -rln '^status:' .sinan/todo/` finds the entries to migrate; it
    prints nothing in this repository. Running it in a consumer repo is that
    repository's own change, not this one's.

    **Migration when a host adopts or replaces a set.** Because the declared
    set replaces rather than extends, an entry whose existing `tags:` the new
    set no longer admits is stranded: `promote` refuses to move it into the
    open set, and no new entry like it can be filed. Re-tag those entries as
    part of adopting the set — `promote` and `add` name the offending tag and
    the binding that ruled it out, so the refusals are the discovery
    procedure. That `check` and `list` say nothing about a stranded entry is
    the accepted consequence of replacement semantics, not an oversight: they
    do not consult the vocabulary at all, and a listing that refused the whole
    backlog over one stranded entry would cost more than the strand does.

18. **The adapter's timeout is the only one that fires; a host's foreground
    cap is not a budget (2026-09-01).** Decision 7 names process cleanup as
    the runner's job, and the launch rule around it undercut that: sinan-run
    §5 and the runner section of the architecture said the adapter runs in a
    *foreground* tool call, and under Claude Code a foreground Bash call is
    capped at `BASH_MAX_TIMEOUT_MS` — 600000 ms unless a host raises it, and
    120000 ms when the orchestrator sets no `timeout`, which the skill never
    told it to. So the adapter's `--timeout-seconds` (1800) could never fire
    first, and the cap that did fire returns without stopping the child,
    which the adapter starts in its own session: a Codex builder cut off that
    way keeps running and can still commit to the worktree after its
    iteration was declared failed. The word was incidental. The rule was
    born in `71468f5` to remove handoff *files*, and its two anchors in
    `tests/portability.sh` pin the stdin and no-files sentences, not
    "foreground". The live record had already broken with it: the
    2026-08-27 run's orchestrator launched all 13 Codex adapter calls with
    `run_in_background` and no `timeout`; the harness captured stdout,
    stderr and exit status, no file was written, five completed at exit 0
    (the longest in 14.7 minutes), three failed at exit 1, and five were
    killed by a Codex quota wall about 35 minutes in — read off the tool-use
    and task-notification timestamps in that session's transcript. Three
    changes, none touching the handoff rule. (1) The prose states the
    property — a call the host's foreground cap cannot cut short — and
    `runtime-boundaries.md` names the mechanics per orchestrator runtime;
    the Codex side is stated as a check to make, not a mechanism, because no
    background form of its shell tool is confirmed. (2) The Claude adapter
    forwards its budget into the child as `BASH_DEFAULT_TIMEOUT_MS` and
    `BASH_MAX_TIMEOUT_MS`, both equal to it: no one command may outlive the
    run, and a child that had to *ask* for a longer timeout is the failure
    being fixed. The same cap bit native Claude roles, where a full suite
    "timed out under roughly 12 concurrent agents"
    (`20260824-reviewer-watchdog-and-suite-lock`); the builder brief's rule
    to collect a backgrounded gate before yielding already covers that side
    and stays as it is. (3) `sinan-preflight` prints `--timeout-seconds` on
    the launch line, from the one constant `ADAPTER_TIMEOUT_SECONDS` in
    `sinan_defs.py` that both scripts read, so the budget is a value the
    orchestrator passes rather than a default it inherits. Rejected: a
    preflight check that the orchestrator's own `BASH_MAX_TIMEOUT_MS` covers
    the budget — once the call is backgrounded that cap no longer applies to
    it, and preflight cannot know a gate's duration, so the check could only
    fire on every host that has not set a variable, telling a real problem
    from a fine one no better than silence would. Left open, unconfirmed:
    third-party reports of a harness kill of background tasks near 30
    minutes. The printed value is the default precisely so a host that
    measures such a horizon lowers the number on the paste line rather than
    in code. Codex children receive no equivalent — their shell timeout is
    Codex configuration, not environment — so a long gate inside a Codex
    builder is bounded by that configuration, and this entry claims nothing
    about it.

19. **Role configuration is one skill over a deterministic editor
    (2026-09-22).** `sinan-config` gets and sets Builder/Reviewer runtime,
    model and effort in the existing bindings file. Separate get/set skills
    would split one interface and duplicate its policy; rerunning setup would
    replace unrelated host facts. The script preserves those facts and prose,
    validates both roles together, and prepares Claude projections before
    writing. Parsing, selection validation and projection live in
    `sinan_defs.py`, shared with preflight, rather than importing an executable
    or repeating its rules. Pair validation enforces effort ordering and the
    maintained Claude family ordering; unranked model pairs remain a user
    policy choice, and availability remains a preflight probe. Each file
    replacement is atomic, with rollback on ordinary write errors; a process
    killed between files can leave a projection for preflight to repair.
    This is Ousterhout's pull-complexity-downward trade-off: a smaller skill
    and reliable editor cost some script code, while avoiding another store,
    catalogue, or LLM-authored configuration rewrite.

20. **A batch of todos is supervised, never run inline (2026-11-09).**
    `sinan-run-batch` runs each explicitly named todo in a newly launched child
    orchestrator running `sinan-run`, one at a time, and keeps only what
    crosses tasks: the validated selection, the user's grants, and landing
    and closure. One orchestrator running `sinan-run` per task in turn would
    save an active agent but carry every earlier task's debate into the next.
    The cost accepted is that extra agent beside each task's builders and
    reviewers, and a handoff whose completeness the supervisor must check
    because the child knows nothing else; the gain is bounded per-task
    context and task reasoning independent of its neighbours. It adds no
    script and no second tracker: selection is `sinan-todo resolve`, landing
    `sinan-land` (or `sinan-run` §4's squash path on a squash host), closure
    `sinan-todo-close`, convergence `sinan-report round`, and its one
    artifact, the batch record, is a file in the run-reports directory that
    holds the user's grants across a resume. The child's effort is passed per
    launch, through the per-call `effort` design decision 5's amendment
    records. Evidence: one supervised run completed eight named todos this
    way on 2026-11-03, and needed extra rounds, permission handoffs and
    manual closure — what the batch record and the round limits now make
    explicit.
    *(Amended 2026-12-11 by design decision 26: `sinan-run-batch` defaults to
    local-only landing and todo closure on clean passes (`--no-land` opts out)
    and replaces the raw line-delta convergence veto with findings-based
    convergence under the soft-cap-3 / hard-cap-6 model.)*

21. **Read-only pre-verdict and workspace checks live in `bin/sinan-verify`
    (2026-12-03).** Following design decision 9 (deterministic checks are
    scripts) and design decision 12's mode-accretion warning (do not bolt
    unrelated modes onto `sinan-preflight`), the four non-trailer, non-report
    mechanical checks in `sinan-run` — `workspace` (tip, cleanliness, git
    identity, optional primary default-branch drift), `citations` (`file:line`
    bounds in added prose), `tree-match` (40-hex `rev^{tree}` equality for
    verdict reuse), and `skip-diff` (multiset diff of skip reasons, catching
    substitutions at constant total count) — live in standalone stdlib-only
    Python `bin/sinan-verify`, tested by `tests/verify.sh`. `sinan-report check`
    remains the owner of the committed run-report check.
    *(Amended 2026-12-17: `tree-match` adds optional repeatable fail-closed
    `--ignore-dir <rel-path>` so `sinan-run` (§3.2/§4), `sinan-run-batch` (§5),
    and `sinan-todo-close` (step 1) can reuse an orchestrator-executed
    `sinan-branch-review` full-gate verdict when trees differ only under the
    bound `Run reports` directory.)*

22. **Pre-landing PR CI checks stay in `publication-pr.md`, and squash-landing
    cleanup is sibling `bin/sinan-land-squash` (2026-12-03).** `bin/sinan-land`
    stays single-mode and git-only (`Publication: none` hosts have no forge
    dependency). On `pr` hosts, `publication-pr.md` insertion (b) reads
    `gh pr checks` before `sinan-land` runs — passing proceeds on approval,
    pending waits and re-reads, no checks reported is not a failure, and
    failing checks block unless the user explicitly approves naming the
    failure with the PR body explaining it. Fulfilling design decision 12's
    2026-08-24 amendment behind live two-clone offline fixtures
    (`tests/land-squash.sh`), sibling stdlib-only Python `bin/sinan-land-squash`
    fetches upstream before proving, verifies the branch's changes landed via
    3-way `git merge-tree --write-tree` (plus verbatim `patch-id` +
    `merge-tree` fallback when later commits edit squashed lines), fast-forwards
    a clean local default when behind upstream, removes the worktree and branch
    only after proof, and runs `sinan-todo check` on the committed default.

23. **Antigravity (`agy`) is a third runtime with conventional `.agents/agents/`
    definitions and adapter-backed execution (2026-12-03).** Adding Gemini
    models via `agy` alongside `claude` and `codex` extends `RUNTIMES` in
    `bin/sinan_defs.py` (`agy` → `Antigravity`), installs native workspace agent
    definitions (`agents/agy/sinan-agent-{builder,reviewer}/agent.md` →
    `.agents/agents/sinan-agent-{builder,reviewer}/agent.md`, already inside
    `install.sh`'s `.agents/` namespace and sharing `.agents/skills/`), and
    adds a third adapter branch in `bin/sinan-agent-run` plus a matching
    read-only `--mode plan` availability probe in `bin/sinan-preflight`.
    Four properties measured on `agy` 1.5.23 shape the boundary:
    (1) **Always adapter-launched for `agy` roles.** Unlike Claude's
    definition-pinned exact model and Codex's exact spawn arguments,
    Antigravity's native `invoke_subagent` tool accepts only coarse model tiers
    (`inherit`, `flash_lite`, `flash`, `pro`) and no effort parameter, and
    custom agent frontmatter carries the same coarse tier selector. Routing
    every `agy` role through `sinan-agent-run --runtime agy` — even when `agy`
    orchestrates — gives one uniform launch path that enforces exact `--model`,
    `--effort`, `--agent`, and non-interactive permissions without special-case
    branching or silent tier fallback (Ousterhout's define-special-cases-out-of-existence
    trade-off; an `agy` orchestrator still uses `sinan-preflight` and skips
    probing its own selection).
    (2) **`stream-json` for both stdin and corroboration.** `agy --print`
    takes the prompt on argv rather than stdin and `--output-format json` omits
    both `model` and `agent`. Using `--input-format stream-json --output-format
    stream-json` preserves `sinan-agent-run`'s artifact-free stdin contract
    (one NDJSON `user` event, no argv length hazard) and exposes `init.model`,
    `init.agent`, `result.status`, `result.response`, and `result.usage`; both
    the runner and preflight fail closed on any model, agent, or status
    mismatch.
    (3) **Scoped bare-host permissions without yolo.** On a bare host where
    `--mode auto` may be unavailable (e.g. AppArmor userns restrictions),
    `--mode accept-edits --settings '{"permissions":{"allow":["command(*)"]}}'`
    auto-approves workspace edits and shell commands without
    `--dangerously-skip-permissions`, mirroring Claude's `acceptEdits` +
    `Bash(*)` / `Edit` / `Write` grant.
    (4) **Definitions omit execution settings and declare required tools;
    effort-suffix conflicts fail early.** Like Codex TOMLs,
    `.agents/agents/<role>/agent.md` omits `model`, `effort`, and
    `commandExecutionPolicy` so launch flags govern, and explicitly lists
    `tools: [read_file, edit_file, write_file, run_command]` because `agy`
    1.5.23 strips file-editing and shell tools when `tools` is omitted
    (measured during the first live trial on 2026-12-03). `agy`
    accepts `low|medium|high|xhigh|max` (no `ultra`), and both effort-suffixed
    catalogue slugs (`gemini-4-neon-xhigh`) and unsuffixed versioned ids
    (`gemini-4-neon`), while refusing conflicting suffixes (`gemini-4-neon-low`
    with `--effort high`) — enforced in `sinan_defs.validate_selection` before
    writing bindings or probing. `sinan-run-batch` under `agy` launches fresh
    `self` child orchestrators with `Model: "inherit"` when model and effort
    match the supervisor, and blocks on per-task model/effort overrides.
    *(Amended 2026-12-11 by design decision 26: an `agy` orchestrator whose
    corroborated `transcript.jsonl` model id carries a valid effort suffix —
    such as `gemini-4-neon-high` — resolves effort directly from that suffix
    rather than prompting the user.)*

24. **Pre-land mechanical enforcement in `sinan-land` and per-round checkpoints
    in the committed run report (2026-12-07).** Two gaps left reliability to
    orchestrator prose: (1) `sinan-land` accepted any readable `--message-file`
    without checking for a `MERGEABLE` verdict, and trusted the orchestrator to
    have run `sinan-report check`, `sinan-report provenance`, and
    `sinan-verify citations` before calling it; (2) the run report was committed
    only at §2 (empty skeleton) and §4 (exit), so context compaction or session
    loss mid-loop stranded settled and open findings in dead chat history.
    Both close inside the existing git-native scripts and report file, with no
    daemon or external state store:
    (1) **`sinan-land` enforces the verdict and pre-land checks before step 4.**
    Whenever `--message-file` is passed and a merge is owed, a pure-bash guard
    (preserving design decision 12's `nopyfree`/`nopyover` python-free path)
    refuses unless the verdict resolves to `MERGEABLE` (never `NOT MERGEABLE`
    or the template placeholder). *(Amended 2026-12-08: now standard-library
    Python in `bin/sinan-land`, sharing `sinan_defs.iter_unfenced_lines` and
    `sinan_defs.status_is_in_progress` — see design decision 12's 2026-12-08
    amendment.)* When `--report <path>` is passed (required by
    `sinan-run` §4 and `sinan-run-batch` §5), `sinan-land` invokes sibling
    `sinan-report check`, `sinan-report provenance`, and `sinan-verify citations`
    against `<merge-base>..<branch>` before switching branches or mutating the
    default branch; `sinan-report check` likewise refuses a committed report
    whose top-level header still reads `**Status:** in progress`. Standalone
    `sinan-land` calls without `--report` keep working for non-loop branches and
    pure cleanup re-runs.
    (2) **Per-round checkpoints ride in the committed run report.** At the end
    of each adjudicated round when another round follows (§3.5), the
    orchestrator updates the committed report in place (`Sinan-Role: orchestrator`)
    with `**Status:** in progress — round <i>/<N> adjudicated`, the round's tip
    SHA, dispositions, open findings carried forward, and cost row. Keeping the
    `in progress` status prefix guarantees a mid-run checkpoint cannot pass
    `sinan-report check` or `sinan-land --report` prematurely while giving any
    resuming session a complete git-committed handoff.

25. **Actor provenance trailers on merge and squash commits (2026-12-08).**
    Per-iteration branch commits carried the 13-field `Sinan-*` block, but
    `sinan-land`'s `--no-ff` merge commit carried only the `sinan-branch-review`
    verdict, so `git log --first-parent` and GitHub's default-branch history
    showed no model or effort attribution without inspecting side-branch
    commits; squash landings likewise pasted only a Markdown roll-up rather than
    git-parseable trailers.
    - **One schema, defined once:** `bin/sinan_defs.py` exports
      `actor_trailer_fields()` (the 11 `Sinan-{Orchestrator,Builder,Reviewer}-*`
      fields, which `trailer_fields()` builds on). Merge and squash commits
      carry those 11 fields rather than inventing a fourth `Sinan-Role` value or
      a synthetic iteration denominator.
    - **Single emitter (`sinan-report provenance --trailers-only`):** runs the
      exact same validation as `sinan-report provenance`, fails closed if any
      problem exists or if no branch-own stamped commits exist, and prints the
      deduplicated actor trailers in canonical order (preserving chronological
      values if a binding changed mid-run). `sinan-land` captures this output
      in step 3d (hard gate under `--report`; best-effort when `--report` is
      omitted so non-loop branches still land) and appends it as the final
      paragraph of the merge commit message under `commit.cleanup=whitespace`.
    - **Squash parity without stranding cleanup:** `landing-squash.md` renders
      the squash commit's trailers with `sinan-report provenance --trailers-only`;
      `sinan-land-squash` inspects the proven squash commit and prints a
      non-blocking `note` when actor trailers are missing (refusing cleanup
      after a forge UI squash already merged would strand the local branch and
      worktree).

26. **Orchestrator and supervisor autonomy: soft cap 3 / hard cap 6,
    findings-based convergence, local-only clean-pass landing, and single-prompt
    preflight (2026-12-11).** Live runs exposed four friction points where
    ceremonial human gates contradicted sinan's core goal of letting agents
    iterate to a clean pass without micro-approval (Ousterhout principle #5,
    *make the most common usage as simple as possible*):
    (1) **Soft cap 3, hard cap 6, with automatic closing round.** Requiring
    separate user pre-approval for §3.6's closing verification round ("Budgeted
    is not granted") forced a launch prompt on every run and mid-run pauses on
    protocol. The default budget is now soft cap `3` / hard cap `6` (explicit
    `N` sets the soft cap; `N > 6` raises the hard cap), and the closing
    verification round is automatic protocol within the hard cap. Past the soft
    cap up to round `6`, standalone `sinan-run` orchestrators and
    `sinan-run-batch` supervisors autonomously grant one round at a time when
    convergence holds (logging the evidence in the committed run report or batch
    record); past `6`, only the user grants.
    (2) **Findings-based convergence instead of a raw line-delta veto.**
    `sinan-run-batch` §5 previously required `sinan-report round`'s raw
    `net diff delta` to strictly shrink on every fixer round after round 2, even
    though `run-report.md` called it an instrument rather than a threshold. A
    live converging run whose accepted findings dropped `23 → 17 → 10` with zero
    file-set widening escalated solely because round 3 added `+996` lines of
    reviewer-requested tests. Autonomous rounds 4–6 now gate on accepted
    `target: deliverable` findings strictly shrinking (or a closing verification
    round owed on small fixes) without runaway scope thrashing; `net diff delta`
    and file-set widening stay logged as diagnostic evidence rather than a hard
    veto, and the 100%-defensive `MERGEABLE` escalation stays intact to stop
    test-harness churn. *(Amended 2026-12-16: on first autonomous sighting below
    the resolved hard cap — outside a user-granted continuation round under
    `run-report.md` step 3 — a `MERGEABLE` branch with zero open deliverable
    findings and only `defense-of-deliverable` findings automatically takes at
    most one focused test-fix pass verified by 1 delta-focused closing reviewer
    per `review-angles.md`, escalating immediately to the user with the branch
    intact if any `defense-of-deliverable` finding still persists after that
    pass — regardless of `MERGEABLE` or deliverable status — or if a second
    defense-only stop occurs.)*
    (3) **Landing authority splits by blast radius.** Local-only clean passes
    (`Publication: none`, including all `sinan-run-batch` runs, which never push
    and remain fully reversible via git) now land locally (`sinan-land`) and
    close tracker entries (`sinan-todo-close`) by default, with `--no-land` as
    the opt-out; `sinan-run-batch` no longer blocks pre-launch waiting for
    explicit local merge words. Remote/published landings (`Publication: pr`)
    keep merging user-approved (naming PR CI check state), and pushing outside
    `pr` remains forbidden.
    (4) **Zero drip-feeding before launch.** Under Antigravity (`agy`), a
    corroborated effort-suffixed model id (e.g. `gemini-4-neon-high`) resolves
    orchestrator effort directly from the suffix because
    `sinan_defs.validate_selection` already rejects any conflicting effort; only
    unsuffixed ids ask. Cross-vendor pairs already recorded in
    `.sinan/bindings.md` or explicitly named in the user's prompt are already
    approved and never re-asked. Free-text tasks following an explicitly
    approved design/plan proceed without a second confirmation turn. Whenever
    required input is genuinely absent, triage and preflight ask every missing
    item in one consolidated message.
    **Trade-off accepted:** local default branches receive mechanically verified
    (`sinan-land` + `MERGEABLE` + zero actionable findings) unpushed merges
    automatically on `Publication: none` runs unless `--no-land` is passed, and
    converging loops can spend up to 6 rounds before stopping for a human. The
    alternative — waking the user for closing rounds, suffixed effort, local
    batch merges, and test-heavy converging diffs — turned autonomous loops into
    rubber-stamp interviews.

27. **Late-round convergence hygiene, delta-focused closing review, todo sizing,
    and branch-side surgical closeout (2026-12-13).** Two live 6-round batch
    tasks on a consumer host (`restdata-design-contract` at 1,221→2,700+ prose
    lines, deliverable findings `24→13→9→7→4→4`, and `restdata-core-engine` at
    `+8,987` Round-1 lines across 4 subsystems, deliverable findings
    `29→18→17→9→7→4` plus defense findings `7→8→11→4→4→4`, totaling 8 findings
    in Round 6) converged monotonically with zero regressions in Rounds 4–6 yet
    hit hard cap 6 with 4 small deliverable findings remaining, and exposed four
    concrete loop friction points:
    (1) **Past-soft-cap `new-defense` deferral (`sinan-run` §3.5 Rule 2).**
    In `restdata-core-engine`, non-regression `target: defense-of-deliverable`
    findings were accepted `fix-here` in every round (`7→8→11→4→4→4`, reaching
    4/8 = 50% of Round 6's 8 total findings and keeping Rounds 5–6 above
    `+1,200` lines). Past the resolved soft cap (e.g. round 4+ under default
    soft cap 3), `new-defense` findings that do not directly verify a
    deliverable fix applied in that round and do not block a failing `Done when`
    command now default to `route: tracker-candidate`, keeping late rounds
    focused on closing deliverable defects.
    (2) **Single delta-focused reviewer on closing, late low-churn, and surgical
    closeout rounds (`review-angles.md`, `sinan-run` §3.3).** On a 10,000+ line
    branch, launching 2 fresh reviewers against the full cumulative
    `<merge-base>..<branch>` diff in Round 6 runs a cold audit of untouched code
    instead of verifying the round's fixes (0 of `restdata-core-engine`'s 4
    Round-6 deliverable findings were Round-6 regressions), and passing the
    committed run report leaks recalled lessons and orchestrator checkpoints
    into blind reviewers. Standard rounds now exclude `<run-report-path>` from
    the diff. Closing verification rounds and user-granted branch-side surgical
    closeouts taper to **1 single reviewer** focused on the last build
    iteration's delta (`git diff <last-build-parent>..<last-build-tip> -- .
    ':!<run-report-path>'`) and touched call sites/sections; round 5+ after a
    zero-regression round likewise tapers to 1 reviewer (delta-focused by
    default, expanding to broader cumulative inspection when the latest build
    changes a cross-module invariant, introduces a new behavioral surface, or
    materially widens scope; user-granted full extra rounds retain cumulative
    review). Review scope (`cumulative` vs `delta`) is recorded in the run
    report, `parent-clean` disposition stays anchored to `<merge-base>` (never
    `<last-build-parent>`), and reviewer blindness to builder reasoning and
    recalled lessons stays unchanged.
    (3) **Todo scope-sizing guardrail (`sinan-todo-plan`, `sinan-todo-add`).**
    Packing 4 independent subsystems (`+8,987` lines) into one todo opens at
    30+ findings and substantially raises the risk of exhausting a 6-round cap.
    Both skills now flag work spanning 3 or more independent modules/state
    machines (or roughly 1,500–2,000+ lines of new code/prose) and propose
    splitting into sequenced entries before filing or running `sinan-run` /
    `sinan-run-batch`.
    (4) **Branch-side surgical closeout instead of patching the default branch,
    with one centralized continuation procedure (`run-report.md`, `sinan-run`
    §4, `sinan-run-batch` §4–§6, `handoff.md`).** At hard cap 6 with 4 tiny open
    findings, the supervisor previously recommended landing the cap-exhausted
    branch via `sinan-land` and applying the 4 fixes directly on the default
    branch — landing known open bugs and bypassing branch isolation, review,
    and `Sinan-*` trailers. Both skills now unconditionally forbid that
    recommendation on cap-exhausted branches and offer a user-approved
    **branch-side surgical closeout** (restricted fixer scope + 1 delta-focused
    reviewer) or **full extra round** (unrestricted fixer scope + cumulative
    review). Both delegate to `run-report.md`'s single **Continuation on an
    existing branch** procedure: validate actors against the saved
    `## Provenance` block (or probe a new epoch) without re-running
    `sinan-preflight`, reopen and commit the report to `in progress` with the
    raised `(N+1)/(N+1)` cap before dispatching the fixer, and delegate clean
    landing to the existing Clean pass path (`sinan-land`, `landing-squash.md`,
    `Publication: pr`, and `--no-land`).
    **Trade-off accepted:** tapering round 5+ after a zero-regression round and
    closing/surgical rounds to 1 delta-focused reviewer trades away repeated
    full-branch cold re-audits on giant diffs in exchange for reliable
    convergence and bounded token cost; the primary defense against giant-diff
    blind spots is keeping todos loop-sized up front via (3).
    **Amended 2026-12-17.** Routing `reach: peripheral` findings, closing-round
    `reach: adjacent` findings, and past-soft-cap `new-defense` findings to
    `route: tracker-candidate` (item (1) above and `sinan-run` §3.5 Rules 2–3)
    stopped branch churn, but mechanically filing every deferred candidate into
    `.sinan/todo/` shifted correctness-pressure ratcheting from the branch into
    the backlog, generating multi-generation hygiene-nit cascades and duplicate
    entries for already-open failure classes. The amendment splits ownership
    once across three surfaces with no new scripts, tags, or tracker states
    (D10):
    (a) `sinan-run` §3.5 owns the **tracker-worthiness bar** below Rules 1–4
    without altering Rule 1 (branch regressions remain unconditionally
    `fix-here`, never filed or declined), Rules 2–4's convergence defaults, or
    `review-angles.md`'s in-scope-deferral check (findings whose content falls
    inside the active task statement — `What`, `Plan`, or `Done when`,
    including explicitly requested tests or guards, whether `reach:
    contract-case` or `reach: adjacent` — are never declined as accepted
    bounds): only concrete pre-existing bugs, behavioral or contract defects,
    or meaningful missing guards become filed or deferred tracker entries
    (filed via `sinan-todo-add` when the run is permitted to write the tracker
    directly from the primary checkout on `<default-branch>`, or carried in the
    committed run report per `run-report.md` when deferred — such as under
    `sinan-run-batch` or a concurrent loop — without mutating `.sinan/todo/` or
    running `sinan-todo-add`), while trivial out-of-scope prose/comment/doc
    nits and unrequested marginal late `new-defense` test-pin refinements (once
    the deliverable invariant is already covered) are **declined as accepted
    bounds** and recorded with their concrete reason in the committed run
    report's `## Findings history` (not filed, not carried as deferred tracker
    entries, and not open at §3.6).
    (b) `run-report.md` (`## Proposals leave the report`) owns the
    report-to-tracker handoff and separation between accepted deferred tracker
    entries (belonging in `sinan-todo-add` when filed, or riding explicitly
    marked as deferred tracker entries when the run cannot write the tracker,
    pointing filing — including eventual landing of standalone deferred entries
    — at `sinan-todo-add` and `sinan-run-batch` §5's deferred-entry
    deduplication/extension and same-run grouping rule) and findings declined
    as accepted bounds (staying solely in `## Findings history` with their
    reason).
    (c) `sinan-run-batch` §5 owns supervisor Clean-pass deferred-entry
    processing on `<default-branch>`: process only accepted deferred tracker
    entries from the run report (never findings declined as accepted bounds in
    `## Findings history`), following `sinan-todo-add` §1 first
    (`.sinan/bin/sinan-todo search` to extend an existing open entry covering
    the same failure class rather than filing a duplicate) and grouping closely
    related findings from the same run into one loop-sized entry before calling
    `sinan-todo add`.
    **Trade-off accepted (2026-12-17 amendment):** declining trivial
    out-of-scope nits and unrequested marginal late `new-defense` refinements
    trades away an exhaustive backlog of minor polish items in exchange for
    keeping `.sinan/todo/` focused on concrete defects and preventing
    self-feeding hygiene cascades; every declined finding remains auditable
    with its reason in the committed run report's `## Findings history`.
    **Amended 2026-12-18.** To cut host-repo wall time and multi-round
    defense-of-deliverable churn without weakening final merge certification:
    (a) `sinan-run` §3.1 permits a brief-supplied **scoped round gate** on
    intermediate `worker`/`fixer` rounds (as well as §3.6 defense-only and §4
    surgical closeout passes) when the full repository gate is slow and the
    diff stays within verified module boundaries, while keeping
    `sinan-branch-review`'s independent full gate mandatory before landing
    (§3.2);
    (b) all three `sinan-agent-reviewer` definitions and `review-angles.md`
    scale independent differential harnesses and mutation sweeps to
    binding-class or high-risk logic changes (or explicitly assigned
    differential/test-quality angles) rather than running them unconditionally
    on routine bounded changes;
    (c) `sinan-run` §3.5 Rule 2 defaults `new-defense` test-hardening findings
    (that do not verify a round's deliverable fix or block a failing `Done
    when` command) to `route: tracker-candidate` starting from **round 2**
    rather than waiting until past the soft cap; and
    (d) `review-angles.md` tapers to **1 single delta-focused reviewer** from
    round 2+ on localized fixes (expanding to cumulative review on
    cross-module or behavioral-surface changes), and `sinan-setup` defaults
    presets to `high` effort for both roles (reserving `xhigh` for explicit
    user choice).
    **Trade-off accepted (2026-12-18 amendment):** trading exhaustive
    intermediate full-gate runs, unconditional routine mutation sweeps, and
    Round 2–3 new-test hardening rounds for materially faster convergence on
    host repositories; `sinan-branch-review` still runs the full gate
    independently before landing, and Rule 1 regressions plus binding-class
    reviews retain full rigor.

28. **Proportional verification in this repository (2026-12-13).** Keep
    `tests/gate.sh <ref>` as the complete offline gate and the only source
    of a `gate-stamp`. For ordinary documentation and tracker entries,
    `tests/gate.sh --quick <base> <ref>` may substitute when the caller knows
    the base passed the full gate. Compare the two committed trees inside
    the snapshot. Refuse differences beyond the narrow path list in the
    driver, including skills, agents, instructions, design records, tests
    and scripts. Run static portability checks including the repository's
    tracker integrity check and issue a distinct `quick-stamp`.

    **Trade-off accepted.** A caller supplies a verified base so a final
    documentation commit cannot hide earlier changes in the range. This
    avoids maintaining a verdict cache or inferring scope from branch
    history. The quick result describes only the static checks. The driver
    cannot attest to the base's verification history. The full gate remains
    the default for every ref and the command used by the loop and CI.

    **Amendment (2026-12-18):** For a standalone direct commit on `master`
    outside `sinan-run` (such as `sinan-todo add`/`close`/`withdraw`/`promote`
    or an ordinary docs edit), a fresh session may run
    `tests/gate.sh --quick HEAD~1 HEAD` without re-certifying prior sessions'
    commits on `master` (if the same session made multiple direct commits on
    `master` before verifying, it passes the pre-session `master` SHA instead
    of `HEAD~1`). Multi-commit branches, pull requests, merge commits,
    `sinan-run` loops, and CI (`.github/workflows/ci.yml`) keep the full-gate
    or `<verified-base>` requirement. In target snapshots carrying this
    amended driver, `tests/gate.sh --quick` additionally requires `<base>` to
    be an ancestor of `<ref>` and excludes `AGENTS.md` and `CLAUDE.md` at any
    path from the docs/tracker allowlist. **Trade-off accepted (2026-12-18
    amendment):** allowing `HEAD~1` for standalone direct commits on `master`
    relies on prior `master` commits having been gated by their own sessions
    and push CI rather than re-verifying historical `master` commits on every
    tracker or docs edit, avoiding a git verdict cache while keeping CI and
    multi-commit branches full-gate.

29. **Architectural-divergence and mechanism-escalation stop-loss, and
    host-agnostic per-file/cumulative round deltas (2026-12-16).** Findings-based
    convergence (design decision 26) and late-round taper (design decision 27)
    prevented test-harness growth from halting healthy runs, but a loop can
    still look tactically convergent (decreasing deliverable findings, zero
    file-set widening) while pivoting into disproportionate machinery or
    introducing a new failure class onto a happy path. `sinan-run` (§3.5) now
    defines a single mechanism/trust-boundary stop-loss checked on **any** round
    (including Rounds 1–3): if implementing the task or resolving an accepted
    finding pivots into a mechanism not contemplated by the task's
    `What`/`Plan`/`cost:` (plus any user-approved continuation scope or
    mechanism recorded in the run report) — crossing a native/FFI/unsafe boundary, adding a new
    runtime or third-party dependency, introducing a new failure class (crash,
    signal/memory hazard, data loss) on an unrelated or happy path, or replacing
    the planned mechanism with materially heavier or disproportionate deliverable
    machinery — the orchestrator stops and escalates to the user with the branch
    intact instead of dispatching another fixer round. `sinan-run` §3.6,
    `sinan-run-batch` §5, and `handoff.md` enforce §3.5's stop-loss as a hard
    precondition before any automatic continuation or rounds 4–6 grant (with
    Round 1–3 child stop-loss escalations returning `blocked`), and the three
    builder role definitions instruct builders to surface such pivots to the
    orchestrator instead of silently building heavier machinery (leaving the
    working tree clean). All stalled, cap-exhausted, and stop-loss escalations
    in `sinan-run` §4 and `sinan-run-batch` §5 surface cumulative deliverable
    growth and newly introduced failure classes in plain English when relevant;
    stop-loss or disproportionate-machinery escalations present the dedicated
    scope/mechanism/withdrawal decision (with `Publication: pr` publishing a
    draft PR and standalone tracker withdrawals running `sinan-todo-close` from
    the primary checkout on `<default-branch>`), while ordinary stalled or
    cap-exhausted escalations retain the standard two-choice prompt and allow
    proposing abandoning the branch and withdrawing the todo when machinery cost
    exceeds the task's value. To make deliverable growth visible without fragile
    language-specific test-file regexes, `bin/sinan-report round` prints
    host-agnostic per-file numstat below `net diff delta` and accepts optional
    `--base <REF>` to emit a true net `cumulative delta` and per-file breakdown
    (refusing non-ancestor bases, keeping rename-aware numstat, automatically
    advancing stale pre-sync bases past merged default-branch commits,
    preserving stacked branch bases, and combining incomparable local/remote
    sync bases via `git merge-tree --write-tree`); per-file and cumulative
    deltas remain supplementary diagnostic signals, never a hard line-count
    veto.

    **Trade-off accepted:** pausing early on mechanism or trust-boundary pivots
    trades a brief user check against multi-round sunk-cost hardening of
    disproportionate machinery, while host-agnostic per-file cumulative deltas
    expose deliverable bloat without language-specific path heuristics that
    misclassify inline tests or docs/test-only tasks.

30. **Optional `Auto-land: on | off` binding and `--land` / `--no-land`
    precedence for local-only runs (2026-12-17).** Design decision 26 made
    local-only clean passes (`Publication: none`, `--no-pr`, and
    `sinan-run-batch`) auto-land onto `<default-branch>` by default unless
    `--no-land` was passed on each invocation, leaving hosts that run parallel
    local-only threads with no repository-level way to keep clean passes in
    their worktrees without switching to `Publication: pr`. `.sinan/bindings.md`
    now accepts an optional `- **Auto-land:** on | off` line (default `on` when
    omitted, preserving design decision 26), parsed and validated once in
    `bin/sinan_defs.py` (`bound_auto_land`, `validate_auto_land`; case-insensitive,
    backtick-stripped, failing closed with exit 1 on empty or invalid values).
    `bin/sinan-preflight` accepts mutually exclusive `--land` and `--no-land`
    flags, resolves landing authority with precedence CLI flag > `Auto-land`
    binding > default (`on`), emits `**Landing authority:**` directly in the
    run report skeleton header so resumed sessions never lose it, keeps
    `Publication: pr` merges user-approved regardless of `Auto-land`, and
    refuses `--land` with `Publication: pr` (including `--pr --land`) with exit
    1 before mutation or network checks. `bin/sinan-config` supports getting
    (`get` / `get auto-land`), setting (`set auto-land on|off`, standalone or
    alongside role updates), and unsetting (`unset auto-land`) the setting with
    `--dry-run` support; `sinan-setup` carries any existing `Auto-land` line
    over verbatim on re-run (like `Tags`), and `sinan-run` / `sinan-run-batch`
    follow the same precedence (with current `--no-land` / `--land` flags
    taking precedence on batch resume).

    **Trade-off accepted:** adding one optional two-value binding and its
    symmetric `--land` CLI override keeps the landing matrix explicit and
    reversible without touching `Publication: pr`'s user-approval boundary or
    forcing parallel local sessions to pass `--no-land` on every invocation.

31. **Certify the prospective merge (2026-12-18).** Two tips can pass
    independently and still fail together without a Git conflict. Extend
    design decision 21 with `sinan-verify merge-candidate`. Gate the branch tip
    when its tree equals the predicted result. Otherwise write an unreferenced
    two-parent commit so even a commit-based host gate sees the combined tree.
    This costs temporary Git objects and keeps a single final gate. No ref moves.
    Record both input trees separately from the gated tree. For the local
    merge path in design decision 12, recheck the predicted tree after fetch
    before advancing the default, allowing the same report-only exception as
    verdict reuse. Merge the validated task SHA to avoid branch/tag ambiguity.
