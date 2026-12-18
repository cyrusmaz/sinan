# git check-ignore as a batch guard — 2026-09-18

## Context: making install.sh refuse files git ignores (`fix/todo-20260824-installer-refuses-ignored-writes`), where paths the obvious `check-ignore --stdin` batch cannot judge — behind symlinks, under gitlinks — drew findings in every one of the run's four review rounds

Every fact below was reproduced with git 2.55.0 in a throwaway repository
(`GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_SYSTEM=/dev/null`, an empty
`XDG_CONFIG_HOME`).

### 1. One path beyond a symlink or under a gitlink kills the whole `check-ignore` batch

`printf '%s\0' ok/x lnk/x other/y | git check-ignore -v -n -z --stdin`, with
`lnk` a symlink, prints the record for `ok/x`, then dies with `fatal:
pathspec 'lnk/x' is beyond a symbolic link` at exit 128 — `other/y` never gets
a record. A path under a gitlink dies the same way (`fatal: Pathspec 'sub/x' is
in submodule 'sub'`) **even when the gitlink exists only in the index and its
directory is absent** (`git update-index --add --cacheinfo 160000,<sha>,sub`):
git reads the index, not the filesystem. A host sharing one skills tree
(`.agents/skills -> ../.claude/skills`) or keeping `.claude` as a submodule
therefore turns a naive installer check into a false refusal that also hides
every genuinely ignored path in the same batch.

**Kind:** world surprise

**Mitigation:** **locate each path before the batch — walk its leading
components; at a symlink, judge the link's own path and then re-walk from where
it resolves (inside the target only); at any component the index records as
mode 160000 (`git ls-files -s -z -- ":(literal)<dir>"`, present on disk or not),
stop and send nothing.** Decide from the filesystem and the index, never from
git's error text. install.sh's `locate()` is the worked example; its bounds
(a link resolved in one `cd -P` step, a path's last component never walked)
are stated in its comment and in the tracker.

### 2. `check-ignore`'s output needs three flags and two filters to be read by position

- `-v` prints a path whose last match is a **negated** pattern, and the exit is
  **0** although git does not ignore it: with `/a/*` then `!/a/keep`,
  `git check-ignore -v a/keep` prints `.git/info/exclude:2:!/a/keep` and exits
  0; without `-v` it prints nothing and exits 1. Skip any record whose pattern
  starts with `!`.
- `-n` (`--non-matching`) gives one record per input, in order, so records map
  back to inputs by position; a tracked path's record has empty rule fields
  (`|||real/.keep|`, exit 1) — git never matches a tracked path to a rule.
- `-z` keeps paths unquoted.
- Pathspec magic cannot be switched off: `:(literal)` is refused (`pathspec
  magic not supported by this command: 'literal'`, exit 128), and so is
  `GIT_LITERAL_PATHSPECS=1` — a directory name beginning with `:` or holding
  glob characters is read as a pathspec.

**Kind:** world surprise

**Mitigation:** **`git check-ignore -v -n -z --stdin`, map records by position,
treat an empty or `!`-prefixed pattern as not ignored, and exit status 1 as
"nothing ignored", above 1 as a failed check.** Names git would read as
pathspec magic remain unsolved (tracked for install.sh).

### 3. `git init` with a hooks-only template directory creates no `.git/info/`

`git init --template=<dir holding only hooks/>` produces `config HEAD hooks
objects refs` — no `.git/info/`, so a fixture's `printf … >> .git/info/exclude`
fails with "No such file or directory". A global `init.templateDir` of that
shape — a way to install hooks into every new repository — lives on a
developer's machine, not a CI runner, so a suite can pass in CI and fail
locally; a round-2 reviewer found this branch's own fixtures failing that way
before its `exclude` helper learned to create the directory.

**Kind:** world surprise

**Mitigation:** **`mkdir -p .git/info` before appending to
`.git/info/exclude`, or write to `$(git rev-parse --git-path info/exclude)` —
never assume `git init` created it.**
