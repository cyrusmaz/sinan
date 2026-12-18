#!/usr/bin/env bash
# Offline contract tests for bin/sinan-report: the deterministic facts a run
# report needs — round metrics, Sinan-* trailer validation and roll-up, and the
# final mechanical checks.
#
# Every case runs against a fixture repository this script builds, so nothing
# here reads the sinan checkout it lives in. What is asserted is the
# boundary the tracker entry draws: the script settles facts and refuses what
# a report must not paste, and it never decides a finding's target, route, or
# meaning.

set -uo pipefail

# Isolate fixture git operations and sinan-report invocations from host/global
# git config (e.g., diff.renames=false or core.quotePath=false).
unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-report.$$"
REPO="$WORK/repo"
REPORT="bin/sinan-report"
CMD="$SRC/$REPORT"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok()  { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi
}
head_() { printf '\n\033[1m%s\033[0m\n' "$1"; }

# The 13-field block every iteration commit carries. Held here as the literal
# a real orchestrator pastes, so a field added to sinan_defs.trailer_fields()
# without this fixture learning of it fails the roll-up cases below rather
# than passing vacuously.
# The separator git needs between subject and trailer block is supplied by the
# caller, never by this heredoc: `$(...)` strips trailing newlines, so a
# substitution cannot carry a separator at its end, and one written at the
# start here would put a blank line inside the block instead. Without the
# separator the block lands one line after the subject rather than after a
# blank line, `git log --format=%(trailers)` reports nothing, and every
# assertion below passes vacuously against a fixture carrying no trailers.
trailers() { # $1 iteration, $2 role
  cat <<EOF
Sinan-Iteration: $1
Sinan-Role: $2
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-fable-5
Sinan-Orchestrator-Effort: xhigh
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-5.6-sol
Sinan-Reviewer-Effort: high
EOF
}

commit() { # $1 subject, $2 iteration or "", $3 role or ""
  if [[ -n "${2:-}" ]]; then
    # Two -m arguments: git joins them with a blank line, which is exactly the
    # separator the trailer block needs and the one a substitution eats.
    git -C "$REPO" commit -q -m "$1" -m "$(trailers "$2" "$3")"
  else
    git -C "$REPO" commit -q -m "$1"
  fi
}

head_ "Fixture"
mkdir -p "$REPO" "$WORK/fake-home"
# Synthetic HOME distinct from /tmp and /home/my user/repo so caller HOME=/tmp
# never breaks clean host-path hygiene fixtures.
export HOME="$WORK/fake-home"
(
  git -C "$REPO" init -q
  git -C "$REPO" symbolic-ref HEAD refs/heads/main
  git -C "$REPO" config user.email sinan@example.invalid
  git -C "$REPO" config user.name  sinan-report
) || bad "could not init the fixture repository"

# main: one commit, then the branch cut from it.
printf 'base\n' > "$REPO/base.txt"
git -C "$REPO" add -A && commit "base"
BASE="$(git -C "$REPO" rev-parse HEAD)"

git -C "$REPO" checkout -q -b feat/loop
mkdir -p "$REPO/.sinan/runs"
printf '# run report\n' > "$REPO/.sinan/runs/run.md"
git -C "$REPO" add -A && commit "docs: run report skeleton" "1/2" worker
R1="$(git -C "$REPO" rev-parse HEAD)"

printf 'one\ntwo\nthree\n' > "$REPO/src.txt"
git -C "$REPO" add -A && commit "feat: add src" "1/2" worker
R1_END="$(git -C "$REPO" rev-parse HEAD)"

printf 'one\ntwo\n' > "$REPO/src.txt"
printf 'extra\n' > "$REPO/extra.txt"
git -C "$REPO" add -A && commit "fix: round 2" "2/2" fixer
R2_END="$(git -C "$REPO" rev-parse HEAD)"
ok "fixture repository built"

# --- round -------------------------------------------------------------------
head_ "round — commit membership, net diff delta, file-set widening"

out="$WORK/round.out"
"$CMD" round --repo "$REPO" --from "$BASE" --to "$R1_END" --default-branch main >"$out" 2>&1
check "round exits 0 on a well-formed range" test $? -eq 0
grep -q '^commits          2$' "$out" \
  && ok "round counts the range's own non-merge commits" \
  || bad "round miscounted commits: $(grep '^commits' "$out")"
# skeleton (1 line) + src.txt (3 lines) inserted, nothing deleted
grep -q 'net diff delta   +4/-0' "$out" \
  && ok "round sums insertions and deletions from numstat" \
  || bad "round's net diff delta is wrong: $(grep 'net diff delta' "$out")"
grep -q 'file-set widening 2' "$out" \
  && ok "round counts every touched path as new when no prior set is given" \
  || bad "round's widening count is wrong: $(grep 'file-set widening' "$out")"

# The report is still a member of the commit range. Its edits never
# count as task growth, even in a directory shared with deliverables.
if "$CMD" round --repo "$REPO" --from "$BASE" --to "$R1_END" --default-branch main \
    --base "$BASE" --report .sinan/runs/run.md --entry-files src.txt >"$out" 2>&1 \
    && grep -qxF 'commits          2' "$out" \
    && grep -qxF 'net diff delta   +3/-0 (3 lines)' "$out" \
    && grep -qxF 'cumulative delta +3/-0 (3 lines)' "$out" \
    && grep -qxF 'files touched    1' "$out" \
    && grep -qxF 'file-set widening 0' "$out" \
    && ! grep -qF '.sinan/runs/run.md' "$out"; then
  ok "round removes the named report from both deltas and widening"
else
  bad "report bookkeeping leaked into task metrics or changed membership"
fi

(
  git -C "$REPO" checkout -qb custom-report "$BASE" &&
  mkdir -p "$REPO/docs" &&
  printf 'skeleton\n' > "$REPO/docs/run*.md" &&
  git -C "$REPO" add docs && commit "skeleton" "0/3" orchestrator &&
  printf 'checkpoint\n' >> "$REPO/docs/run*.md" &&
  printf 'deliverable\n' > "$REPO/docs/runbook.md" &&
  git -C "$REPO" add docs && commit "build" "1/3" worker &&
  "$CMD" round --repo "$REPO" --from HEAD~1 --to HEAD --default-branch main \
    --base "$BASE" --report 'docs/run*.md' >"$out" 2>&1 &&
  grep -qxF 'net diff delta   +1/-0 (1 lines)' "$out" &&
  grep -qxF 'cumulative delta +1/-0 (1 lines)' "$out" &&
  grep -qxF 'file-set widening 1' "$out" &&
  grep -qxF '  docs/runbook.md' "$out" &&
  "$CMD" provenance --repo "$REPO" --range "$BASE..HEAD" --default-branch main >"$out" 2>&1 &&
  grep -qF '1 build iteration(s) and 1 orchestrator commit(s)' "$out"
) && ok "custom report path is literal and the skeleton is outside build iterations" \
  || bad "custom report masked a sibling, counted its checkpoint, or broke provenance"
git -C "$REPO" checkout -q feat/loop || bad "could not return to round fixture"
# A sync can take the entire upstream tree even though the builder
# independently made one of those edits. Path-limited log normally prunes it.
(
  git -C "$REPO" checkout -qb sync-task "$R1" &&
  printf 'same\n' > "$REPO/x" &&
  git -C "$REPO" add x && commit "builder edit" &&
  git -C "$REPO" checkout -qb sync-default "$BASE" &&
  printf 'same\n' > "$REPO/x" && printf 'upstream\n' > "$REPO/y" &&
  git -C "$REPO" add x y && commit "upstream also edits x" &&
  git -C "$REPO" checkout -q sync-task &&
  git -C "$REPO" merge -q --no-edit sync-default &&
  "$CMD" round --repo "$REPO" --from "$R1" --to HEAD --default-branch sync-default \
    --base "$BASE" --report .sinan/runs/run.md >"$out" 2>&1 &&
  grep -qxF 'commits          1' "$out" &&
  grep -qxF 'net diff delta   +1/-0 (1 lines)' "$out" &&
  grep -qxF 'cumulative delta +0/-0 (0 lines)' "$out" &&
  grep -qxF 'file-set widening 1' "$out" &&
  grep -qxF '  x' "$out"
) && ok "report exclusion retains independent round edits shared with a sync" \
  || bad "report exclusion pruned an independent edit at a merge"
git -C "$REPO" checkout -q feat/loop || bad "could not return from sync fixture"
for unsafe in /tmp/example.md ../notes.md docs/ .; do
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$R1_END" --default-branch main \
    --report "$unsafe" >"$out" 2>&1
  check "round rejects invalid report path $unsafe" test $? -eq 2
done

# The entry's Files list and the previous round's set narrow the widening to
# what this round reached for that nobody expected.
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
  --entry-files src.txt --previous-files .sinan/runs/run.md >"$out" 2>&1
grep -q 'file-set widening 1' "$out" \
  && ok "round excludes the entry's Files and the previous round's set" \
  || bad "round did not narrow widening: $(grep 'file-set widening' "$out")"
grep -q '^  extra\.txt$' "$out" \
  && ok "round names the paths that widened the set" \
  || bad "round did not name extra.txt as the widening path"
grep -q 'net diff delta   +1/-1' "$out" \
  && ok "round counts a deletion as a deletion" \
  || bad "round mis-summed round 2: $(grep 'net diff delta' "$out")"

# A Files item naming a directory covers everything under it. An entry that
# says `docs/lessons/` has already said where those files go, so reporting
# each one as widening reports the entry back to itself.
git -C "$REPO" checkout -q -b feat/dircover "$R2_END"
mkdir -p "$REPO/docs/lessons"
printf 'lesson\n' > "$REPO/docs/lessons/a.md"
printf 'lesson\n' > "$REPO/docs/lessons/b.md"
printf 'elsewhere\n' > "$REPO/outside.txt"
git -C "$REPO" add -A && commit "docs: two lessons and one stray" "3/3" fixer
DIRCOVER="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$DIRCOVER" --default-branch main \
  --entry-files 'docs/lessons/' >"$out" 2>&1
grep -q 'file-set widening 1' "$out" && grep -q '^  outside\.txt$' "$out" \
  && ok "an entry-files item ending in / covers every path under it" \
  || bad "a directory in --entry-files did not cover its children: $(grep 'file-set widening' "$out")"
# The same coverage for the previous round's set, and an exact item still
# matches only itself: `docs/lesson` must not swallow `docs/lessons/a.md`.
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$DIRCOVER" --default-branch main \
  --entry-files 'docs/lesson' 'outside.txt' >"$out" 2>&1
grep -q 'file-set widening 2' "$out" \
  && ok "an item without a trailing / stays an exact path" \
  || bad "a non-directory item matched by prefix: $(grep 'file-set widening' "$out")"

# Repeating either file flag accumulates. A caller who passes an entry's Files
# as one flag per path must get what one flag with the whole list gets: under
# argparse's default `store` the earlier groups are discarded without a word,
# and the number that reaches a report is wrong in the silent direction. Each
# flag is asserted twice over — against its own single-flag call, and against
# the widening this range actually has once both paths are known (0: the two
# items cover every path it touched) — so neither label's verdict rides on the
# other flag's answer, and a pair of calls that agree on a wrong number fails
# the label that named the flag.
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$DIRCOVER" --default-branch main \
  --entry-files 'docs/lessons/' 'outside.txt' >"$out" 2>&1
single="$(grep 'file-set widening' "$out")"
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$DIRCOVER" --default-branch main \
  --entry-files 'docs/lessons/' --entry-files 'outside.txt' >"$out" 2>&1
repeated="$(grep 'file-set widening' "$out")"
[[ "$repeated" == "$single" && "$single" == *'file-set widening 0' ]] \
  && ok "a repeated --entry-files accumulates instead of discarding earlier groups" \
  || bad "a repeated --entry-files did not match the single-flag call: repeated [$repeated] single [$single]"
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$DIRCOVER" --default-branch main \
  --previous-files 'docs/lessons/' 'outside.txt' >"$out" 2>&1
single="$(grep 'file-set widening' "$out")"
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$DIRCOVER" --default-branch main \
  --previous-files 'docs/lessons/' --previous-files 'outside.txt' >"$out" 2>&1
repeated="$(grep 'file-set widening' "$out")"
[[ "$repeated" == "$single" && "$single" == *'file-set widening 0' ]] \
  && ok "a repeated --previous-files accumulates instead of discarding earlier groups" \
  || bad "a repeated --previous-files did not match the single-flag call: repeated [$repeated] single [$single]"
git -C "$REPO" checkout -q feat/loop

# --not <default-branch> is what keeps a mid-run sync from being scored as
# this round's work: commits reachable from main are excluded even when the
# range spans them. Merge main into the branch and re-measure round 2.
git -C "$REPO" checkout -q main
printf 'default moved\n' > "$REPO/default.txt"
git -C "$REPO" add -A && commit "chore: default branch moves"
git -C "$REPO" checkout -q feat/loop
git -C "$REPO" merge -q --no-edit main >/dev/null 2>&1
SYNCED="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$SYNCED" --default-branch main >"$out" 2>&1
grep -q '^  default\.txt$' "$out" \
  && bad "round scored the mid-run sync's imported file as this round's work" \
  || ok "round excludes what a mid-run sync imported (--not <default-branch>)"
# Each instrument is scoped separately, so each is asserted separately: a
# scope dropped from one of the three shows up in exactly one of these three
# numbers and nowhere else.
grep -q '^commits          1$' "$out" \
  && ok "commit membership excludes the sync's imported commit" \
  || bad "commit membership scored an imported commit: $(grep '^commits' "$out")"
grep -q 'net diff delta   +1/-1' "$out" \
  && ok "the net diff delta excludes the sync's imported lines" \
  || bad "the delta scored imported lines: $(grep 'net diff delta' "$out")"
grep -q 'files touched    2$' "$out" \
  && ok "the touched-path set excludes the sync's imported path" \
  || bad "the touched-path set scored an imported path: $(grep 'files touched' "$out")"
# --no-merges, on its own: the sync's own merge commit must not be counted as
# one of the round's commits, and its combined diff must not be summed.
[[ "$(git -C "$REPO" rev-list --no-walk --count --merges "$SYNCED")" == 1 ]] \
  && ok "the fixture's synced tip is the merge commit --no-merges must skip" \
  || bad "the fixture's synced tip is not a merge — the --no-merges case proves nothing"

# A binary file's numstat columns are "-", not counts. Nothing else in this
# suite commits one, so without this case the guard that skips them is proved
# by nothing — and unguarded, int("-") raises on any round that adds an image.
git -C "$REPO" checkout -q -b feat/binary "$R2_END"
printf '\x00\x01\x02\x03\x00\n' > "$REPO/blob.bin"
printf 'text\n' > "$REPO/beside.txt"
git -C "$REPO" add -A && commit "feat: a binary blob beside a text line" "3/3" fixer
BINARY="$(git -C "$REPO" rev-parse HEAD)"
[[ "$(git -C "$REPO" show --numstat --format= "$BINARY" | grep -c $'^-\t-\t')" == 1 ]] \
  && ok "the fixture's blob.bin is the file numstat reports as -/-" \
  || bad "the fixture's blob.bin is not binary — the numstat guard case proves nothing"
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$BINARY" --default-branch main >"$out" 2>&1
check "round survives a round that added a binary file" test $? -eq 0
grep -q 'net diff delta   +1/-0' "$out" \
  && ok "a binary file's -/- numstat columns are skipped, not summed" \
  || bad "round mis-summed a binary file: $(grep 'net diff delta' "$out")"
git -C "$REPO" checkout -q feat/loop

head_ "round — per-file numstat and --base cumulative delta"

# Per-file round numstat: descending (ins + del), then ascending path, and
# `  binary  <path>` for binary-only files so per-file lines never collide with
# the `^  <path>$` widening format.
"$CMD" round --repo "$REPO" --from "$BASE" --to "$R1_END" --default-branch main >"$out" 2>&1
per_file_r1="$(sed -n '/^net diff delta/,/^files touched/p' "$out" | sed '1d;$d')"
expected_r1=$'  +3/-0  src.txt\n  +1/-0  .sinan/runs/run.md'
[[ "$per_file_r1" == "$expected_r1" ]] \
  && ok "round per-file numstat orders by descending (ins + del)" \
  || bad "round per-file numstat wrong for R1: [$per_file_r1]"
grep -q '^cumulative delta' "$out" \
  && bad "round emitted cumulative delta without --base" \
  || ok "round omits cumulative delta when --base is not passed"

"$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main >"$out" 2>&1
per_file_r2="$(sed -n '/^net diff delta/,/^files touched/p' "$out" | sed '1d;$d')"
expected_r2=$'  +1/-0  extra.txt\n  +0/-1  src.txt'
[[ "$per_file_r2" == "$expected_r2" ]] \
  && ok "round per-file numstat breaks equal-delta ties by ascending path" \
  || bad "round per-file tie-break wrong for R2: [$per_file_r2]"

"$CMD" round --repo "$REPO" --from "$R2_END" --to "$BINARY" --default-branch main >"$out" 2>&1
per_file_bin="$(sed -n '/^net diff delta/,/^files touched/p' "$out" | sed '1d;$d')"
expected_bin=$'  +1/-0  beside.txt\n  binary  blob.bin'
[[ "$per_file_bin" == "$expected_bin" ]] \
  && ok "round per-file numstat formats binary-only paths as '  binary  <path>'" \
  || bad "round per-file binary formatting wrong: [$per_file_bin]"

# Non-collision with widening: when all files are covered by --entry-files,
# no `^  <path>$` line exists even though per-file lines name every path.
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$BINARY" --default-branch main \
  --entry-files beside.txt blob.bin >"$out" 2>&1
grep -q 'file-set widening 0' "$out" \
  && ! grep -q '^  blob\.bin$' "$out" \
  && ! grep -q '^  beside\.txt$' "$out" \
  && ok "per-file delta lines never collide with file-set widening greps" \
  || bad "per-file delta lines collided with file-set widening greps"

# --base cumulative delta: true net diff across rounds (add-then-delete nets out).
# R1 added 3 lines to src.txt and 1 to .sinan/runs/run.md; R2 removed 1 line from
# src.txt and added 1 line to extra.txt -> net cumulative is +4/-0 (src.txt +2/-0).
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
  --base "$BASE" >"$out" 2>&1
check "round --base exits 0 on a valid commit ref" test $? -eq 0
grep -q '^cumulative delta +4/-0 (4 lines)$' "$out" \
  && ok "round --base nets add-then-delete across rounds instead of double-counting" \
  || bad "round --base cumulative total wrong: $(grep '^cumulative delta' "$out")"
cum_r2="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
expected_cum_r2=$'  +2/-0  src.txt\n  +1/-0  .sinan/runs/run.md\n  +1/-0  extra.txt'
[[ "$cum_r2" == "$expected_cum_r2" ]] \
  && ok "round --base per-file breakdown reflects net cumulative diff sorted descending then path" \
  || bad "round --base per-file breakdown wrong: [$cum_r2]"

# Full add-then-delete of a file across rounds + path with spaces (-z parsing):
# temp.txt added in R1 and deleted in R2 disappears from cumulative delta;
# a space-containing path parses cleanly without git C-quoting.
git -C "$REPO" checkout -q -b feat/net-and-spaces "$BASE"
printf 'ephemeral\n' > "$REPO/temp.txt"
printf 'spaced one\n' > "$REPO/my file.txt"
git -C "$REPO" add -A && commit "feat: add temp and spaced file" "1/2" worker
NET1="$(git -C "$REPO" rev-parse HEAD)"
rm -f "$REPO/temp.txt"
printf 'spaced one\nspaced two\n' > "$REPO/my file.txt"
git -C "$REPO" add -A && commit "fix: delete temp and grow spaced file" "2/2" fixer
NET2="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$NET1" --to "$NET2" --default-branch main \
  --base "$BASE" >"$out" 2>&1
cum_net="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
[[ "$cum_net" == '  +2/-0  my file.txt' ]] \
  && grep -q '^cumulative delta +2/-0 (2 lines)$' "$out" \
  && ok "round --base drops fully reverted files and parses space-containing paths cleanly" \
  || bad "round --base add-then-delete / space path wrong: [$cum_net]"
git -C "$REPO" checkout -q feat/loop

# Mid-run default-branch sync isolation for --base:
# Both a refreshed --base (merge-base main SYNCED) and a stale pre-sync --base ($BASE)
# must exclude default.txt imported by merging main into feat/loop.
SYNC_MB="$(git -C "$REPO" merge-base main "$SYNCED")"
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$SYNCED" --default-branch main \
  --base "$SYNC_MB" >"$out" 2>&1
cum_refreshed="$(sed -n '/^cumulative delta/,/^files touched/p' "$out")"
grep -q 'default\.txt' <<<"$cum_refreshed" \
  && bad "round --base with refreshed merge-base scored synced default.txt" \
  || ok "round --base with refreshed merge-base excludes synced default-branch imports"
grep -q '^cumulative delta +4/-0 (4 lines)$' "$out" \
  && ok "round --base with refreshed merge-base matches branch net cumulative delta" \
  || bad "round --base with refreshed merge-base wrong: $(grep '^cumulative delta' "$out")"

"$CMD" round --repo "$REPO" --from "$R1_END" --to "$SYNCED" --default-branch main \
  --base "$BASE" >"$out" 2>&1
cum_stale="$(sed -n '/^cumulative delta/,/^files touched/p' "$out")"
[[ "$cum_stale" == "$cum_refreshed" ]] \
  && ok "round --base advances a stale pre-sync --base to sync_base to exclude synced imports" \
  || bad "round --base with stale pre-sync ref leaked synced imports: [$cum_stale]"

# When default-branch moves further ahead WITHOUT being merged into the branch,
# sync_base stays at the merged commit (not the unmerged newer default tip).
git -C "$REPO" checkout -q -b main-ahead main
printf 'unmerged default\n' > "$REPO/unmerged_default.txt"
git -C "$REPO" add -A && commit "chore: unmerged default move"
git -C "$REPO" checkout -q feat/loop
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$SYNCED" --default-branch main-ahead \
  --base "$BASE" >"$out" 2>&1
cum_ahead="$(sed -n '/^cumulative delta/,/^files touched/p' "$out")"
[[ "$cum_ahead" == "$cum_refreshed" ]] \
  && ok "round --base excludes both synced and later unmerged default-branch commits" \
  || bad "round --base drifted on unmerged default-branch move: [$cum_ahead]"

# Stacked branch: explicit --base is a descendant of merge-base(default, until)
# and must be preserved rather than rewound to default-branch.
git -C "$REPO" checkout -q -b feat/stack-parent main
printf 'parent1\nparent2\n' > "$REPO/parent_only.txt"
git -C "$REPO" add -A && commit "feat: parent branch work" "1/1" worker
STACK_PARENT="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q -b feat/stack-child "$STACK_PARENT"
printf 'child1\n' > "$REPO/child_only.txt"
git -C "$REPO" add -A && commit "feat: child branch work" "1/1" worker
STACK_CHILD="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$STACK_PARENT" --to "$STACK_CHILD" --default-branch main \
  --base "$STACK_PARENT" >"$out" 2>&1
cum_stack="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
grep -q '^cumulative delta +1/-0 (1 lines)$' "$out" \
  && [[ "$cum_stack" == '  +1/-0  child_only.txt' ]] \
  && ok "round --base preserves an explicit --base on a stacked branch" \
  || bad "round --base failed to preserve stacked --base: [$cum_stack]"
git -C "$REPO" checkout -q feat/loop

# Binary file handling under --base cumulative delta.
"$CMD" round --repo "$REPO" --from "$R2_END" --to "$BINARY" --default-branch main \
  --base "$BASE" >"$out" 2>&1
cum_bin="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
grep -q '^cumulative delta +5/-0 (5 lines)$' "$out" \
  && grep -q '^  binary  blob\.bin$' <<<"$cum_bin" \
  && ok "round --base reports binary files without corrupting cumulative totals" \
  || bad "round --base binary handling wrong: [$cum_bin]"

# Invalid --base refs fail closed with exit 1.
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --base refs/heads/no-such-base >"$out" 2>&1; then
  bad "round accepted a non-existent --base ref"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'does not name a commit' "$out" \
    && ok "round refuses an invalid --base ref with exit 1" \
    || bad "round invalid --base failure wrong (exit $status): $(cat "$out")"
fi
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --base "${BASE}^{tree}" >"$out" 2>&1; then
  bad "round accepted a tree object as --base"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'does not name a commit' "$out" \
    && ok "round refuses a non-commit object as --base with exit 1" \
    || bad "round non-commit --base failure wrong (exit $status): $(cat "$out")"
fi

# 1. Multi-commit round touching the same path across commits: per-file round
#    counts must accumulate across commits instead of keeping only the last commit.
git -C "$REPO" checkout -q -b feat/multi "$BASE"
printf 'l1\nl2\n' > "$REPO/multi.txt"
git -C "$REPO" add -A && commit "feat: multi commit 1" "1/2" worker
printf 'l1\nl2_mod\nl3\n' > "$REPO/multi.txt"
git -C "$REPO" add -A && commit "feat: multi commit 2" "1/2" worker
MULTI_END="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$BASE" --to "$MULTI_END" --default-branch main \
  --base "$BASE" >"$out" 2>&1
round_multi="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$out" | sed '1d;$d')"
cum_multi="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
[[ "$round_multi" == '  +4/-1  multi.txt' ]] \
  && [[ "$cum_multi" == '  +3/-0  multi.txt' ]] \
  && ok "multi-commit round accumulates per-file counts across commits while --base nets them" \
  || bad "multi-commit accumulation wrong: round=[$round_multi] cum=[$cum_multi]"

# 2. Mixed binary + text history on the same path: text counts must not be lost
#    when a later commit in the same round turns the path binary.
git -C "$REPO" checkout -q -b feat/mixbin "$BASE"
printf 't1\nt2\n' > "$REPO/mix.dat"
git -C "$REPO" add -A && commit "feat: text mix.dat" "1/2" worker
printf '\x00\x01\x02\x00\n' > "$REPO/mix.dat"
git -C "$REPO" add -A && commit "feat: binary mix.dat" "1/2" worker
MIX_END="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$BASE" --to "$MIX_END" --default-branch main >"$out" 2>&1
per_file_mix="$(sed -n '/^net diff delta/,/^files touched/p' "$out" | sed '1d;$d')"
grep -q '^net diff delta   +2/-0 (2 lines)$' "$out" \
  && [[ "$per_file_mix" == '  +2/-0  mix.dat' ]] \
  && ok "mixed text+binary history on one path keeps its text counts instead of printing binary" \
  || bad "mixed text+binary history wrong: [$per_file_mix]"

# 3. Reverse-chronological equal-weight tie-breaking: commit 1 adds a_tie.txt,
#    commit 2 adds z_tie.txt (so git log visits z_tie.txt first); output must
#    still order a_tie.txt before z_tie.txt.
git -C "$REPO" checkout -q -b feat/tie "$BASE"
printf 'a\n' > "$REPO/a_tie.txt"
git -C "$REPO" add -A && commit "feat: add a_tie" "1/2" worker
printf 'z\n' > "$REPO/z_tie.txt"
git -C "$REPO" add -A && commit "feat: add z_tie" "1/2" worker
TIE_END="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$BASE" --to "$TIE_END" --default-branch main >"$out" 2>&1
per_file_tie="$(sed -n '/^net diff delta/,/^files touched/p' "$out" | sed '1d;$d')"
expected_tie=$'  +1/-0  a_tie.txt\n  +1/-0  z_tie.txt'
[[ "$per_file_tie" == "$expected_tie" ]] \
  && ok "equal-delta tie-breaking orders ascending path even against reverse-chronological git log" \
  || bad "reverse-chronological tie-breaking wrong: [$per_file_tie]"

# 4 & 5. Sorting by total (ins + del), not ins alone, AND documented --base
#    invocation asserting BOTH round per-file rows and cumulative ins/del + rows.
git -C "$REPO" checkout -q -b feat/sortdel "$BASE"
printf '1\n2\n3\n4\n5\n6\n' > "$REPO/del_heavy.txt"
git -C "$REPO" add -A && commit "base: seed del_heavy" "1/2" worker
SORT_BASE="$(git -C "$REPO" rev-parse HEAD)"
printf '1\n' > "$REPO/del_heavy.txt"
printf 'a\nb\n' > "$REPO/ins_small.txt"
git -C "$REPO" add -A && commit "fix: delete 5 lines, add 2 lines" "2/2" fixer
SORT_END="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$SORT_BASE" --to "$SORT_END" --default-branch main \
  --base "$SORT_BASE" >"$out" 2>&1
round_sort="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$out" | sed '1d;$d')"
cum_sort="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
expected_sort=$'  +0/-5  del_heavy.txt\n  +2/-0  ins_small.txt'
grep -q '^net diff delta   +2/-5 (7 lines)$' "$out" \
  && [[ "$round_sort" == "$expected_sort" ]] \
  && grep -q '^cumulative delta +2/-5 (7 lines)$' "$out" \
  && [[ "$cum_sort" == "$expected_sort" ]] \
  && ok "per-file sorting ranks by total (ins + del) and --base emits both round and cumulative rows with deletions" \
  || bad "sort-by-total / --base both-sections check wrong: round=[$round_sort] cum=[$cum_sort]"

# 6. Rename-aware accounting in both round and cumulative output: a 1,000-line
#    pure rename reports +0/-0 (0 lines), and a 1,000-line rename + 1 added line
#    reports +1/-0 (1 lines) with `old => new` rather than +1001/-1000.
git -C "$REPO" checkout -q -b feat/rename "$BASE"
python3 -c 'print("\n".join(f"line {i}" for i in range(1000)))' > "$REPO/orig.txt"
git -C "$REPO" add -A && commit "base: seed 1000-line file" "1/3" worker
REN_BASE="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" mv orig.txt mid.txt
commit "refactor: pure rename" "2/3" fixer
REN_PURE="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$REN_BASE" --to "$REN_PURE" --default-branch main \
  --base "$REN_BASE" >"$out" 2>&1
round_ren0="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$out" | sed '1d;$d')"
cum_ren0="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
grep -q '^net diff delta   +0/-0 (0 lines)$' "$out" \
  && grep -q '^cumulative delta +0/-0 (0 lines)$' "$out" \
  && [[ "$round_ren0" == '  +0/-0  orig.txt => mid.txt' ]] \
  && [[ "$cum_ren0" == '  +0/-0  orig.txt => mid.txt' ]] \
  && ok "pure 1000-line rename reports +0/-0 (0 lines) in both round and cumulative output" \
  || bad "pure rename wrong: round=[$round_ren0] cum=[$cum_ren0] $(grep 'delta' "$out")"

printf 'extra line\n' >> "$REPO/mid.txt"
git -C "$REPO" mv mid.txt final.txt
git -C "$REPO" add -A && commit "fix: rename and append 1 line" "3/3" fixer
REN_EDIT="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$REN_PURE" --to "$REN_EDIT" --default-branch main \
  --base "$REN_BASE" >"$out" 2>&1
round_ren1="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$out" | sed '1d;$d')"
cum_ren1="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
grep -q '^net diff delta   +1/-0 (1 lines)$' "$out" \
  && grep -q '^cumulative delta +1/-0 (1 lines)$' "$out" \
  && [[ "$round_ren1" == '  +1/-0  mid.txt => final.txt' ]] \
  && [[ "$cum_ren1" == '  +1/-0  orig.txt => final.txt' ]] \
  && ok "1000-line rename + 1 added line reports +1/-0 (1 lines) in both round and cumulative output" \
  || bad "rename+edit wrong: round=[$round_ren1] cum=[$cum_ren1] $(grep 'delta' "$out")"

# 7. Non-UTF-8 filenames (caf\xe9.txt, notes\x85.txt), Unicode C1 control path
#    (notes\xc2\x85.txt), UTF-8 filename under ASCII locale
#    (LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii),
#    CR/LF-containing filenames, and literal backslash-escaped siblings
#    (caf\\xe9.txt, hello\\nworld): built via Git index plumbing so invalid
#    UTF-8 paths are never written to disk (APFS-safe on macOS CI). Verifies no
#    crash, no universal-newline merge, no spoofed widening line, distinct
#    labels for raw byte 0x85 (\x85) vs Unicode C1 control U+0085 (\u0085), and
#    distinct counts/labels for literal backslash-escaped siblings.
SPEC_END="$(
  python3 - "$REPO" "$BASE" "$WORK/special.index" "$(trailers "1/1" worker)" <<'PY'
import os, subprocess, sys
repo, base, idx, trailer_block = sys.argv[1:5]
env = os.environ.copy()
env["GIT_INDEX_FILE"] = idx
if os.path.exists(idx):
    os.unlink(idx)
subprocess.run(["git", "-C", repo, "read-tree", base], env=env, check=True)
files = [
    (b"docs/caf\xc3\xa9.txt", b"utf8\n"),
    (b"caf\xe9.txt", b"latin1\n"),
    (b"caf\\xe9.txt", b"literal-latin1-escape\n"),
    (b"notes\x85.txt", b"raw-85\n"),
    (b"notes\xc2\x85.txt", b"c1-u0085\n"),
    (b"hello\rworld", b"cr\n"),
    (b"hello\nworld", b"lf\n"),
    (b"hello\\nworld", b"literal-lf-escape\n"),
    (b"x\n  outside.txt", b"spoof\n"),
]
entries = bytearray()
for path_b, content_b in files:
    blob = subprocess.run(
        ["git", "-C", repo, "hash-object", "-w", "--stdin"],
        input=content_b, capture_output=True, check=True, env=env,
    ).stdout.strip()
    entries.extend(b"100644 blob " + blob + b"\t" + path_b + b"\x00")
subprocess.run(
    ["git", "-C", repo, "update-index", "-z", "--index-info"],
    input=bytes(entries), env=env, check=True,
)
tree = subprocess.run(
    ["git", "-C", repo, "write-tree"],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
commit_sha = subprocess.run(
    ["git", "-C", repo, "commit-tree", tree, "-p", base,
     "-m", "feat: special pathnames", "-m", trailer_block],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
subprocess.run(
    ["git", "-C", repo, "update-ref", "refs/heads/feat/special-paths", commit_sha],
    env=env, check=True,
)
os.unlink(idx)
print(commit_sha)
PY
)"
"$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
  --base "$BASE" >"$out" 2>&1
rc_utf8=$?
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
  --base "$BASE" >"$WORK/round-ascii.out" 2>&1
rc_ascii=$?
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
  >"$WORK/round-ascii-nobase.out" 2>&1
rc_ascii_nb=$?
spec_round_utf8="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$out")"
spec_cum_utf8="$(sed -n '/^cumulative delta/,/^files touched/p' "$out")"
spec_round_ascii="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$WORK/round-ascii.out")"
spec_cum_ascii="$(sed -n '/^cumulative delta/,/^files touched/p' "$WORK/round-ascii.out")"
[[ "$rc_utf8" -eq 0 && "$rc_ascii" -eq 0 && "$rc_ascii_nb" -eq 0 ]] \
  && grep -q '^net diff delta   +9/-0 (9 lines)$' "$WORK/round-ascii.out" \
  && grep -q '^cumulative delta +9/-0 (9 lines)$' "$WORK/round-ascii.out" \
  && grep -qFx '  +1/-0  hello\rworld' <<<"$spec_round_utf8" \
  && grep -qFx '  +1/-0  hello\nworld' <<<"$spec_round_utf8" \
  && grep -qFx '  +1/-0  hello\\nworld' <<<"$spec_round_utf8" \
  && grep -qFx '  +1/-0  caf\xe9.txt' <<<"$spec_round_utf8" \
  && grep -qFx '  +1/-0  caf\\xe9.txt' <<<"$spec_round_utf8" \
  && grep -qFx '  +1/-0  hello\rworld' <<<"$spec_round_ascii" \
  && grep -qFx '  +1/-0  hello\nworld' <<<"$spec_round_ascii" \
  && grep -qFx '  +1/-0  hello\\nworld' <<<"$spec_round_ascii" \
  && grep -qFx '  +1/-0  caf\xe9.txt' <<<"$spec_round_ascii" \
  && grep -qFx '  +1/-0  caf\\xe9.txt' <<<"$spec_round_ascii" \
  && grep -qFx '  +1/-0  hello\nworld' <<<"$spec_cum_ascii" \
  && grep -qFx '  +1/-0  hello\\nworld' <<<"$spec_cum_ascii" \
  && grep -qFx '  +1/-0  caf\xe9.txt' <<<"$spec_cum_ascii" \
  && grep -qFx '  +1/-0  caf\\xe9.txt' <<<"$spec_cum_ascii" \
  && grep -qF '  +1/-0  docs/caf\u00e9.txt' "$WORK/round-ascii.out" \
  && grep -qF '  +1/-0  notes\x85.txt' <<<"$spec_round_utf8" \
  && grep -qF '  +1/-0  notes\u0085.txt' <<<"$spec_round_utf8" \
  && grep -qF '  +1/-0  notes\x85.txt' <<<"$spec_cum_utf8" \
  && grep -qF '  +1/-0  notes\u0085.txt' <<<"$spec_cum_utf8" \
  && grep -qF '  +1/-0  notes\x85.txt' <<<"$spec_round_ascii" \
  && grep -qF '  +1/-0  notes\u0085.txt' <<<"$spec_round_ascii" \
  && grep -qF '  +1/-0  notes\x85.txt' <<<"$spec_cum_ascii" \
  && grep -qF '  +1/-0  notes\u0085.txt' <<<"$spec_cum_ascii" \
  && ! grep -q '^  outside\.txt$' "$WORK/round-ascii.out" \
  && ! grep -q '^  outside\.txt$' "$out" \
  && ok "raw -z numstat handles index-only Latin-1, distinct C1 control vs invalid byte, UTF-8 under ASCII locale, CR/LF paths, and literal backslash-escaped siblings without crash, collision, or widening spoof" \
  || bad "special pathnames failed (rc=$rc_utf8/$rc_ascii/$rc_ascii_nb): $(cat "$WORK/round-ascii.out")"

# 7b. touched_paths raw -z parsing and safe widening output under both
#     core.quotePath=true and core.quotePath=false, UTF-8 and ASCII locales:
#     - Single-file UTF-8 path docs/café.txt matches --entry-files docs/ and
#       --previous-files docs/ (file-set widening 0) as well as exact path,
#       while non-directory docs stays exact (file-set widening 1) and escapes
#       safely under PYTHONIOENCODING=ascii.
#     - Multi-path SPEC_END under core.quotePath=false exits 0 without
#       UnicodeDecodeError/UnicodeEncodeError, covers docs/café.txt via docs/
#       (file-set widening 8), keeps CR/LF/raw-0x85/U+0085 and literal
#       backslash-escaped siblings distinct, and never emits a spoofed
#       `  outside.txt` widening line.
UTF8_DOC_END="$(
  python3 - "$REPO" "$BASE" "$WORK/utf8doc.index" "$(trailers "1/1" worker)" <<'PY'
import os, subprocess, sys
repo, base, idx, trailer_block = sys.argv[1:5]
env = os.environ.copy()
env["GIT_INDEX_FILE"] = idx
if os.path.exists(idx):
    os.unlink(idx)
subprocess.run(["git", "-C", repo, "read-tree", base], env=env, check=True)
blob = subprocess.run(
    ["git", "-C", repo, "hash-object", "-w", "--stdin"],
    input=b"utf8\n", capture_output=True, check=True, env=env,
).stdout.strip()
subprocess.run(
    ["git", "-C", repo, "update-index", "-z", "--index-info"],
    input=b"100644 blob " + blob + b"\tdocs/caf\xc3\xa9.txt\x00",
    env=env, check=True,
)
tree = subprocess.run(
    ["git", "-C", repo, "write-tree"],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
commit_sha = subprocess.run(
    ["git", "-C", repo, "commit-tree", tree, "-p", base,
     "-m", "docs: add utf8 doc", "-m", trailer_block],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
os.unlink(idx)
print(commit_sha)
PY
)"
UTF8_DOC_PATH="$(printf 'docs/caf\303\251.txt')"
for qp in true false; do
  git -C "$REPO" config core.quotePath "$qp"

  "$CMD" round --repo "$REPO" --from "$BASE" --to "$UTF8_DOC_END" --default-branch main \
    --entry-files 'docs/' >"$out" 2>&1
  rc_dir=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$UTF8_DOC_END" --default-branch main \
    --previous-files 'docs/' >"$WORK/round-prev.out" 2>&1
  rc_prev=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$UTF8_DOC_END" --default-branch main \
    --entry-files "$UTF8_DOC_PATH" >"$WORK/round-exact-ascii.out" 2>&1
  rc_exact=$?
  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$UTF8_DOC_END" --default-branch main \
    --entry-files 'docs' >"$WORK/round-nodir-utf8.out" 2>&1
  rc_nodir_utf8=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$UTF8_DOC_END" --default-branch main \
    --entry-files 'docs' >"$WORK/round-nodir-ascii.out" 2>&1
  rc_nodir_ascii=$?
  widen_nodir_utf8="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/round-nodir-utf8.out" | sed '1d;$d')"
  widen_nodir_ascii="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/round-nodir-ascii.out" | sed '1d;$d')"

  [[ "$rc_dir" -eq 0 && "$rc_prev" -eq 0 && "$rc_exact" -eq 0 && "$rc_nodir_utf8" -eq 0 && "$rc_nodir_ascii" -eq 0 ]] \
    && grep -q '^files touched    1$' "$out" \
    && grep -q '^file-set widening 0$' "$out" \
    && grep -q '^file-set widening 0$' "$WORK/round-prev.out" \
    && grep -q '^file-set widening 0$' "$WORK/round-exact-ascii.out" \
    && grep -q '^file-set widening 1$' "$WORK/round-nodir-utf8.out" \
    && [[ "$widen_nodir_utf8" == "  $UTF8_DOC_PATH" ]] \
    && grep -q '^file-set widening 1$' "$WORK/round-nodir-ascii.out" \
    && [[ "$widen_nodir_ascii" == '  docs/caf\u00e9.txt' ]] \
    && ok "touched_paths covers UTF-8 path under docs/ and renders widening safely (core.quotePath=$qp)" \
    || bad "touched_paths UTF-8 coverage failed (core.quotePath=$qp, rc=$rc_dir/$rc_prev/$rc_exact/$rc_nodir_utf8/$rc_nodir_ascii): $(cat "$out") | $(cat "$WORK/round-nodir-ascii.out")"

  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
    --entry-files 'docs/' $'caf\350.txt' >"$WORK/spec-utf8.out" 2>&1
  rc_spec_utf8=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
    --entry-files 'docs/' $'caf\350.txt' >"$WORK/spec-ascii.out" 2>&1
  rc_spec_ascii=$?
  widen_utf8="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/spec-utf8.out" | sed '1d;$d')"
  widen_ascii="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/spec-ascii.out" | sed '1d;$d')"

  [[ "$rc_spec_utf8" -eq 0 && "$rc_spec_ascii" -eq 0 ]] \
    && grep -q '^files touched    9$' "$WORK/spec-utf8.out" \
    && grep -q '^file-set widening 8$' "$WORK/spec-utf8.out" \
    && grep -q '^files touched    9$' "$WORK/spec-ascii.out" \
    && grep -q '^file-set widening 8$' "$WORK/spec-ascii.out" \
    && ! grep -q 'docs/caf' <<<"$widen_utf8" \
    && ! grep -q 'docs/caf' <<<"$widen_ascii" \
    && grep -qFx '  caf\xe9.txt' <<<"$widen_utf8" \
    && grep -qFx '  caf\\xe9.txt' <<<"$widen_utf8" \
    && grep -qFx '  notes\x85.txt' <<<"$widen_utf8" \
    && grep -qFx '  notes\u0085.txt' <<<"$widen_utf8" \
    && grep -qFx '  hello\rworld' <<<"$widen_utf8" \
    && grep -qFx '  hello\nworld' <<<"$widen_utf8" \
    && grep -qFx '  hello\\nworld' <<<"$widen_utf8" \
    && grep -qFx '  x\n  outside.txt' <<<"$widen_utf8" \
    && grep -qFx '  caf\xe9.txt' <<<"$widen_ascii" \
    && grep -qFx '  caf\\xe9.txt' <<<"$widen_ascii" \
    && grep -qFx '  notes\x85.txt' <<<"$widen_ascii" \
    && grep -qFx '  notes\u0085.txt' <<<"$widen_ascii" \
    && grep -qFx '  hello\rworld' <<<"$widen_ascii" \
    && grep -qFx '  hello\nworld' <<<"$widen_ascii" \
    && grep -qFx '  hello\\nworld' <<<"$widen_ascii" \
    && grep -qFx '  x\n  outside.txt' <<<"$widen_ascii" \
    && ! grep -q '^  outside\.txt$' "$WORK/spec-utf8.out" \
    && ! grep -q '^  outside\.txt$' "$WORK/spec-ascii.out" \
    && ok "touched_paths handles non-UTF-8/C1/CR/LF paths and literal backslash-escaped siblings cleanly with safe widening output (core.quotePath=$qp)" \
    || bad "touched_paths special paths failed (core.quotePath=$qp, rc=$rc_spec_utf8/$rc_spec_ascii): $(cat "$WORK/spec-ascii.out")"
done
git -C "$REPO" config --unset core.quotePath

# 7c. Significant boundary whitespace in --entry-files / --previous-files is
#     preserved (while empty "" entries are ignored), so leading-space
#     directories, trailing-space exact paths, and spaced-vs-unspaced siblings
#     match raw Git path bytes accurately under core.quotePath=true and false.
read -r WS_LEAD_END WS_TRAIL_GUIDE_END WS_TRAIL_UTF8_END WS_LEAD_PAIR_END WS_TRAIL_PAIR_END < <(
  python3 - "$REPO" "$BASE" "$WORK/ws.index" "$(trailers "1/1" worker)" <<'PY'
import os, subprocess, sys
repo, base, idx, trailer_block = sys.argv[1:5]
env = os.environ.copy()
env["GIT_INDEX_FILE"] = idx

def make_commit(files: list[tuple[bytes, bytes]], msg: str) -> str:
    if os.path.exists(idx):
        os.unlink(idx)
    subprocess.run(["git", "-C", repo, "read-tree", base], env=env, check=True)
    entries = bytearray()
    for path_b, content_b in files:
        blob = subprocess.run(
            ["git", "-C", repo, "hash-object", "-w", "--stdin"],
            input=content_b, capture_output=True, check=True, env=env,
        ).stdout.strip()
        entries.extend(b"100644 blob " + blob + b"\t" + path_b + b"\x00")
    subprocess.run(
        ["git", "-C", repo, "update-index", "-z", "--index-info"],
        input=bytes(entries), env=env, check=True,
    )
    tree = subprocess.run(
        ["git", "-C", repo, "write-tree"],
        capture_output=True, text=True, env=env, check=True,
    ).stdout.strip()
    sha = subprocess.run(
        ["git", "-C", repo, "commit-tree", tree, "-p", base,
         "-m", msg, "-m", trailer_block],
        capture_output=True, text=True, env=env, check=True,
    ).stdout.strip()
    os.unlink(idx)
    return sha

shas = [
    make_commit([(b" docs/caf\xc3\xa9.txt", b"lead\n")], "docs: leading-space utf8"),
    make_commit([(b"docs/guide.txt ", b"trail-guide\n")], "docs: trailing-space guide"),
    make_commit([(b"docs/caf\xc3\xa9.txt ", b"trail-utf8\n")], "docs: trailing-space utf8"),
    make_commit(
        [(b" docs/caf\xc3\xa9.txt", b"lead\n"), (b"docs/caf\xc3\xa9.txt", b"plain\n")],
        "docs: leading-space sibling pair",
    ),
    make_commit(
        [(b"docs/guide.txt ", b"trail\n"), (b"docs/guide.txt", b"plain\n")],
        "docs: trailing-space sibling pair",
    ),
]
print(" ".join(shas))
PY
)
for qp in true false; do
  git -C "$REPO" config core.quotePath "$qp"

  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_LEAD_END" --default-branch main \
    --entry-files '' ' docs/' >"$WORK/ws-lead-entry.out" 2>&1
  rc_le=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_LEAD_END" --default-branch main \
    --previous-files ' docs/' >"$WORK/ws-lead-prev.out" 2>&1
  rc_lp=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_LEAD_END" --default-branch main \
    --entry-files '' >"$WORK/ws-empty.out" 2>&1
  rc_em=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_TRAIL_GUIDE_END" --default-branch main \
    --previous-files 'docs/guide.txt ' >"$WORK/ws-trail-guide.out" 2>&1
  rc_tg=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_TRAIL_UTF8_END" --default-branch main \
    --previous-files "${UTF8_DOC_PATH} " >"$WORK/ws-trail-utf8.out" 2>&1
  rc_tu=$?

  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_LEAD_PAIR_END" --default-branch main \
    --entry-files ' docs/' >"$WORK/ws-lp-spaced.out" 2>&1
  rc_lps=$?
  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_LEAD_PAIR_END" --default-branch main \
    --entry-files 'docs/' >"$WORK/ws-lp-plain.out" 2>&1
  rc_lpp=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_TRAIL_PAIR_END" --default-branch main \
    --previous-files 'docs/guide.txt ' >"$WORK/ws-tp-spaced.out" 2>&1
  rc_tps=$?
  "$CMD" round --repo "$REPO" --from "$BASE" --to "$WS_TRAIL_PAIR_END" --default-branch main \
    --previous-files 'docs/guide.txt' >"$WORK/ws-tp-plain.out" 2>&1
  rc_tpp=$?

  w_lps="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/ws-lp-spaced.out" | sed '1d;$d')"
  w_lpp="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/ws-lp-plain.out" | sed '1d;$d')"
  w_tps="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/ws-tp-spaced.out" | sed '1d;$d')"
  w_tpp="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/ws-tp-plain.out" | sed '1d;$d')"

  [[ "$rc_le" -eq 0 && "$rc_lp" -eq 0 && "$rc_em" -eq 0 && "$rc_tg" -eq 0 && "$rc_tu" -eq 0 ]] \
    && [[ "$rc_lps" -eq 0 && "$rc_lpp" -eq 0 && "$rc_tps" -eq 0 && "$rc_tpp" -eq 0 ]] \
    && grep -q '^file-set widening 0$' "$WORK/ws-lead-entry.out" \
    && grep -q '^file-set widening 0$' "$WORK/ws-lead-prev.out" \
    && grep -q '^file-set widening 1$' "$WORK/ws-empty.out" \
    && grep -q '^file-set widening 0$' "$WORK/ws-trail-guide.out" \
    && grep -q '^file-set widening 0$' "$WORK/ws-trail-utf8.out" \
    && grep -q '^file-set widening 1$' "$WORK/ws-lp-spaced.out" \
    && [[ "$w_lps" == "  $UTF8_DOC_PATH" ]] \
    && grep -q '^file-set widening 1$' "$WORK/ws-lp-plain.out" \
    && [[ "$w_lpp" == "   $UTF8_DOC_PATH" ]] \
    && grep -q '^file-set widening 1$' "$WORK/ws-tp-spaced.out" \
    && [[ "$w_tps" == '  docs/guide.txt' ]] \
    && grep -q '^file-set widening 1$' "$WORK/ws-tp-plain.out" \
    && [[ "$w_tpp" == '  docs/guide.txt ' ]] \
    && ok "known paths preserve leading/trailing whitespace and distinguish spaced vs unspaced siblings (core.quotePath=$qp)" \
    || bad "boundary-whitespace coverage failed (core.quotePath=$qp, rc=$rc_le/$rc_lp/$rc_em/$rc_tg/$rc_tu/$rc_lps/$rc_lpp/$rc_tps/$rc_tpp): lps=[$w_lps] lpp=[$w_lpp] tps=[$w_tps] tpp=[$w_tpp]"
done
git -C "$REPO" config --unset core.quotePath

# 7d. Raw non-UTF-8 exact --entry-files / --previous-files arguments against
#     SPEC_END under core.quotePath=true/false and UTF-8/ASCII locales: kills
#     mutations that decode or re-encode known paths with strict/replace UTF-8.
LATIN1_FILE="$(printf 'caf\351.txt')"
for qp in true false; do
  git -C "$REPO" config core.quotePath "$qp"

  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
    --entry-files 'docs/' --previous-files "$LATIN1_FILE" >"$WORK/l1-prev-utf8.out" 2>&1
  rc_pu=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
    --entry-files 'docs/' --previous-files "$LATIN1_FILE" >"$WORK/l1-prev-ascii.out" 2>&1
  rc_pa=$?
  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
    --entry-files 'docs/' "$LATIN1_FILE" >"$WORK/l1-entry-utf8.out" 2>&1
  rc_eu=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$SPEC_END" --default-branch main \
    --entry-files 'docs/' "$LATIN1_FILE" >"$WORK/l1-entry-ascii.out" 2>&1
  rc_ea=$?

  w_pu="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/l1-prev-utf8.out" | sed '1d;$d')"
  w_pa="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/l1-prev-ascii.out" | sed '1d;$d')"
  w_eu="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/l1-entry-utf8.out" | sed '1d;$d')"
  w_ea="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/l1-entry-ascii.out" | sed '1d;$d')"

  [[ "$rc_pu" -eq 0 && "$rc_pa" -eq 0 && "$rc_eu" -eq 0 && "$rc_ea" -eq 0 ]] \
    && grep -q '^files touched    9$' "$WORK/l1-prev-utf8.out" \
    && grep -q '^file-set widening 7$' "$WORK/l1-prev-utf8.out" \
    && grep -q '^files touched    9$' "$WORK/l1-prev-ascii.out" \
    && grep -q '^file-set widening 7$' "$WORK/l1-prev-ascii.out" \
    && grep -q '^file-set widening 7$' "$WORK/l1-entry-utf8.out" \
    && grep -q '^file-set widening 7$' "$WORK/l1-entry-ascii.out" \
    && ! grep -qFx '  caf\xe9.txt' <<<"$w_pu" \
    && ! grep -qFx '  caf\xe9.txt' <<<"$w_pa" \
    && ! grep -qFx '  caf\xe9.txt' <<<"$w_eu" \
    && ! grep -qFx '  caf\xe9.txt' <<<"$w_ea" \
    && grep -qFx '  caf\\xe9.txt' <<<"$w_pu" \
    && grep -qFx '  caf\\xe9.txt' <<<"$w_pa" \
    && grep -qFx '  caf\\xe9.txt' <<<"$w_eu" \
    && grep -qFx '  caf\\xe9.txt' <<<"$w_ea" \
    && grep -qFx '  notes\x85.txt' <<<"$w_pa" \
    && grep -qFx '  notes\u0085.txt' <<<"$w_pa" \
    && grep -qFx '  hello\rworld' <<<"$w_pa" \
    && grep -qFx '  hello\nworld' <<<"$w_pa" \
    && grep -qFx '  hello\\nworld' <<<"$w_pa" \
    && grep -qFx '  x\n  outside.txt' <<<"$w_pa" \
    && ok "raw non-UTF-8 exact --entry-files/--previous-files match raw Git bytes across UTF-8 and ASCII locales (core.quotePath=$qp)" \
    || bad "non-UTF-8 exact known-path coverage failed (core.quotePath=$qp, rc=$rc_pu/$rc_pa/$rc_eu/$rc_ea): $(cat "$WORK/l1-prev-ascii.out")"
done
git -C "$REPO" config --unset core.quotePath

# 7e. Raw non-UTF-8 directory prefix arguments, directory-boundary enforcement,
#     anchored prefix matching, distinct invalid-byte siblings, and multi-commit
#     deduplication in touched_paths: two-commit fixture adds caf\xe9/a,
#     caf\xe8/b, caf\xe9-old/b, and other/caf\xe9/c, then modifies caf\xe9-old/b
#     in commit 2.
NONUTF8_DIR_END="$(
  python3 - "$REPO" "$BASE" "$WORK/nonutf8dir.index" "$(trailers "1/2" worker)" "$(trailers "2/2" fixer)" <<'PY'
import os, subprocess, sys
repo, base, idx, t1, t2 = sys.argv[1:6]
env = os.environ.copy()
env["GIT_INDEX_FILE"] = idx
if os.path.exists(idx):
    os.unlink(idx)
subprocess.run(["git", "-C", repo, "read-tree", base], env=env, check=True)

def stage(files: list[tuple[bytes, bytes]]) -> None:
    entries = bytearray()
    for path_b, content_b in files:
        blob = subprocess.run(
            ["git", "-C", repo, "hash-object", "-w", "--stdin"],
            input=content_b, capture_output=True, check=True, env=env,
        ).stdout.strip()
        entries.extend(b"100644 blob " + blob + b"\t" + path_b + b"\x00")
    subprocess.run(
        ["git", "-C", repo, "update-index", "-z", "--index-info"],
        input=bytes(entries), env=env, check=True,
    )

stage([
    (b"caf\xe9/a", b"one\n"),
    (b"caf\xe8/b", b"sibling-byte\n"),
    (b"caf\xe9-old/b", b"two\n"),
    (b"other/caf\xe9/c", b"three\n"),
])
tree1 = subprocess.run(
    ["git", "-C", repo, "write-tree"],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
c1 = subprocess.run(
    ["git", "-C", repo, "commit-tree", tree1, "-p", base,
     "-m", "feat: add non-utf8 dir tree", "-m", t1],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()

stage([(b"caf\xe9-old/b", b"two\nupdated\n")])
tree2 = subprocess.run(
    ["git", "-C", repo, "write-tree"],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
c2 = subprocess.run(
    ["git", "-C", repo, "commit-tree", tree2, "-p", c1,
     "-m", "fix: modify caf-old", "-m", t2],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
os.unlink(idx)
print(c2)
PY
)"
LATIN1_DIR="$(printf 'caf\351/')"
EXPECTED_NONUTF8_WIDEN=$'  caf\\xe8/b\n  caf\\xe9-old/b\n  other/caf\\xe9/c'
for qp in true false; do
  git -C "$REPO" config core.quotePath "$qp"

  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$NONUTF8_DIR_END" --default-branch main \
    --previous-files "$LATIN1_DIR" >"$WORK/dir-prev-utf8.out" 2>&1
  rc_dpu=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$NONUTF8_DIR_END" --default-branch main \
    --previous-files "$LATIN1_DIR" >"$WORK/dir-prev-ascii.out" 2>&1
  rc_dpa=$?
  PYTHONIOENCODING=utf-8 \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$NONUTF8_DIR_END" --default-branch main \
    --entry-files "$LATIN1_DIR" >"$WORK/dir-entry-utf8.out" 2>&1
  rc_deu=$?
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
    "$CMD" round --repo "$REPO" --from "$BASE" --to "$NONUTF8_DIR_END" --default-branch main \
    --entry-files "$LATIN1_DIR" >"$WORK/dir-entry-ascii.out" 2>&1
  rc_dea=$?

  w_dpu="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/dir-prev-utf8.out" | sed '1d;$d')"
  w_dpa="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/dir-prev-ascii.out" | sed '1d;$d')"
  w_deu="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/dir-entry-utf8.out" | sed '1d;$d')"
  w_dea="$(sed -n '/^file-set widening/,/^defensive share/p' "$WORK/dir-entry-ascii.out" | sed '1d;$d')"

  [[ "$rc_dpu" -eq 0 && "$rc_dpa" -eq 0 && "$rc_deu" -eq 0 && "$rc_dea" -eq 0 ]] \
    && grep -q '^files touched    4$' "$WORK/dir-prev-utf8.out" \
    && grep -q '^file-set widening 3$' "$WORK/dir-prev-utf8.out" \
    && grep -q '^files touched    4$' "$WORK/dir-prev-ascii.out" \
    && grep -q '^file-set widening 3$' "$WORK/dir-prev-ascii.out" \
    && grep -q '^files touched    4$' "$WORK/dir-entry-utf8.out" \
    && grep -q '^file-set widening 3$' "$WORK/dir-entry-utf8.out" \
    && grep -q '^files touched    4$' "$WORK/dir-entry-ascii.out" \
    && grep -q '^file-set widening 3$' "$WORK/dir-entry-ascii.out" \
    && [[ "$w_dpu" == "$EXPECTED_NONUTF8_WIDEN" ]] \
    && [[ "$w_dpa" == "$EXPECTED_NONUTF8_WIDEN" ]] \
    && [[ "$w_deu" == "$EXPECTED_NONUTF8_WIDEN" ]] \
    && [[ "$w_dea" == "$EXPECTED_NONUTF8_WIDEN" ]] \
    && ok "raw non-UTF-8 directory prefixes enforce boundary, anchor at start, distinguish invalid-byte siblings, and deduplicate across commits (core.quotePath=$qp)" \
    || bad "non-UTF-8 directory coverage failed (core.quotePath=$qp, rc=$rc_dpu/$rc_dpa/$rc_deu/$rc_dea): dpu=[$w_dpu] dea=[$w_dea]"
done
git -C "$REPO" config --unset core.quotePath

# 7f. Portable legacy-locale os.fsencode regression coverage (no localedef
#     needed at test time):
#     - Multibyte legacy codec (euc_jp, outside exact argv byte-matching
#       fidelity): when argv decoding yields code points os.fsencode cannot
#       re-encode (e.g. '\x85', '\x97'), cmd_round skips the unencodable entry,
#       exits 0 without UnicodeEncodeError, and does not fabricate bytes that
#       falsely cover distinct UTF-8 C1 paths like notes\xc2\x85.txt.
#     - Single-byte legacy codec whose libc mbrtowc and Python os.fsencode
#       codecs agree (ISO-8859-1 / latin-1): os.fsencode preserves exact raw
#       argv bytes rather than UTF-8 double-encoding them.
fsenc_out="$(
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$CMD" "$REPO" "$BASE" "$UTF8_DOC_END" "$SPEC_END" <<'PY' 2>&1
import argparse
import contextlib
import importlib.machinery
import importlib.util
import io
import os
import subprocess
import sys
import types

report_path, repo, base, utf8_end, spec_end = sys.argv[1:6]
loader = importlib.machinery.SourceFileLoader("sinan_report_fsenc_mod", report_path)
spec = importlib.util.spec_from_loader(loader.name, loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)


def eucjp_fsencode(value: str | bytes | os.PathLike[str] | os.PathLike[bytes]) -> bytes:
    raw = os.fspath(value)
    return raw if isinstance(raw, bytes) else raw.encode("euc_jp", "surrogateescape")


def latin1_fsencode(value: str | bytes | os.PathLike[str] | os.PathLike[bytes]) -> bytes:
    raw = os.fspath(value)
    return raw if isinstance(raw, bytes) else raw.encode("latin-1", "surrogateescape")


def run_round(until: str, entry_files: list[str], previous_files: list[str]) -> tuple[int, str]:
    buf = io.StringIO()
    ns = argparse.Namespace(
        repo=repo,
        since=base,
        until=until,
        default_branch="main",
        base=None,
        report=None,
        entry_files=entry_files,
        previous_files=previous_files,
        tag=[],
    )
    with contextlib.redirect_stdout(buf):
        rc = mod.cmd_round(ns)
    return rc, buf.getvalue()


def widening_lines(text: str) -> list[str]:
    lines = text.splitlines()
    start = next(i for i, line in enumerate(lines) if line.startswith("file-set widening "))
    end = next(i for i, line in enumerate(lines[start + 1 :], start + 1) if line.startswith("defensive share"))
    return lines[start + 1 : end]


orig_os = mod.os
try:
    for qp in ("true", "false"):
        subprocess.run(["git", "-C", repo, "config", "core.quotePath", qp], check=True)

        # Simulated ja_JP.eucjp filesystem codec (glibc mbrtowc maps raw 0x85 -> U+0085
        # and UTF-8 '日本/' -> '\udce6\x97\u30e6\x9c\udcac/', both raising UnicodeEncodeError
        # under euc_jp).
        mod.os = types.SimpleNamespace(fsencode=eucjp_fsencode)

        rc, text = run_round(
            utf8_end,
            entry_files=["docs/"],
            previous_files=["notes\x85.txt", "\udce6\x97\u30e6\x9c\udcac/"],
        )
        assert rc == 0 and "\nfile-set widening 0\n" in text and widening_lines(text) == [], (qp, rc, text)

        rc, text = run_round(
            utf8_end,
            entry_files=["\udce6\x97\u30e6\x9c\udcac/"],
            previous_files=[],
        )
        assert rc == 0 and "\nfile-set widening 1\n" in text, (qp, rc, text)

        rc, text = run_round(
            spec_end,
            entry_files=["docs/"],
            previous_files=["notes\x85.txt"],
        )
        wlines = widening_lines(text)
        assert rc == 0 and "\nfile-set widening 8\n" in text, (qp, rc, text)
        assert "  notes\\x85.txt" in wlines, (qp, wlines)
        assert "  notes\\u0085.txt" in wlines, (qp, wlines)

        # Simulated ISO-8859-1 filesystem codec: raw b"caf\xe9.txt" decoded as latin-1
        # must round-trip via os.fsencode back to b"caf\xe9.txt", not UTF-8 b"caf\xc3\xa9.txt".
        mod.os = types.SimpleNamespace(fsencode=latin1_fsencode)
        rc, text = run_round(
            spec_end,
            entry_files=["docs/"],
            previous_files=[b"caf\xe9.txt".decode("latin-1")],
        )
        wlines = widening_lines(text)
        assert rc == 0 and "\nfile-set widening 7\n" in text, (qp, rc, text)
        assert "  caf\\xe9.txt" not in wlines, (qp, wlines)
        assert "  caf\\\\xe9.txt" in wlines, (qp, wlines)
finally:
    mod.os = orig_os
    subprocess.run(["git", "-C", repo, "config", "--unset", "core.quotePath"], check=False)
PY
)"
rc_fsenc=$?
[[ "$rc_fsenc" -eq 0 ]] \
  && ok "cmd_round survives legacy multibyte os.fsencode UnicodeEncodeError and preserves matching-codec single-byte legacy os.fsencode bytes" \
  || bad "legacy-locale os.fsencode probe failed (rc=$rc_fsenc): $fsenc_out"

# 8. Divergent local + remote default-branch sync isolation: unpushed local
#    default commit + independently advanced origin/main merged into feature
#    branch -> cumulative excludes upstream.txt and reports only actual.txt.
#    Give local-main a later timestamp than remote-main so single-result
#    `git merge-base` against the concurrently merged default ref below returns
#    LOCAL_MAIN alone — exercising `merge-base --all`.
git -C "$REPO" checkout -q -b remote-main "$BASE"
python3 -c 'print("\n".join(f"upstream {i}" for i in range(25)))' > "$REPO/upstream.txt"
git -C "$REPO" add -A \
  && GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" \
     commit "chore: independent upstream default commit"
git -C "$REPO" checkout -q -b local-main "$BASE"
python3 -c 'print("\n".join(f"local {i}" for i in range(10)))' > "$REPO/local_unpushed.txt"
git -C "$REPO" add -A \
  && GIT_AUTHOR_DATE="2026-01-02T00:00:00Z" GIT_COMMITTER_DATE="2026-01-02T00:00:00Z" \
     commit "chore: unpushed local default commit"
LOCAL_MAIN="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q -b feat/divsync "$LOCAL_MAIN"
git -C "$REPO" merge -q --no-edit remote-main >/dev/null 2>&1
printf 'actual work\n' > "$REPO/actual.txt"
git -C "$REPO" add -A && commit "feat: one line of actual work" "1/1" worker
DIV_END="$(git -C "$REPO" rev-parse HEAD)"
"$CMD" round --repo "$REPO" --from "$LOCAL_MAIN" --to "$DIV_END" \
  --default-branch remote-main --base "$LOCAL_MAIN" >"$out" 2>&1
rc_div=$?
cum_div="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
[[ "$rc_div" -eq 0 ]] \
  && grep -q '^cumulative delta +1/-0 (1 lines)$' "$out" \
  && [[ "$cum_div" == '  +1/-0  actual.txt' ]] \
  && ! grep -q 'upstream\.txt' "$out" \
  && ok "divergent local + remote default-branch sync excludes upstream commits from cumulative delta" \
  || bad "divergent sync isolation wrong (rc=$rc_div): cum=[$cum_div] out=[$(cat "$out")]"

# Concurrent default-branch sync: local-main ALSO merges remote-main (standing
# in for an advanced origin/main incorporating both L and R) after feat/divsync
# forked from LOCAL_MAIN and merged remote-main. Because LOCAL_MAIN has a later
# timestamp than remote-main, single-result `git merge-base local-main DIV_END`
# returns LOCAL_MAIN alone while `merge-base --all` returns both LOCAL_MAIN and
# remote-main. Passing `--default-branch local-main --base $LOCAL_MAIN` must
# combine both maximal merge-bases and yield only +1/-0 actual.txt.
git -C "$REPO" checkout -q local-main
git -C "$REPO" merge -q --no-edit remote-main >/dev/null 2>&1
git -C "$REPO" checkout -q feat/divsync
mb_count="$(git -C "$REPO" merge-base --all local-main "$DIV_END" | wc -l | tr -d ' ')"
single_mb="$(git -C "$REPO" merge-base local-main "$DIV_END")"
"$CMD" round --repo "$REPO" --from "$LOCAL_MAIN" --to "$DIV_END" \
  --default-branch local-main --base "$LOCAL_MAIN" >"$out" 2>&1
rc_conc=$?
cum_conc="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
[[ "$mb_count" -eq 2 && "$single_mb" == "$LOCAL_MAIN" && "$rc_conc" -eq 0 ]] \
  && grep -q '^cumulative delta +1/-0 (1 lines)$' "$out" \
  && [[ "$cum_conc" == '  +1/-0  actual.txt' ]] \
  && ! grep -q 'local_unpushed\.txt' "$out" \
  && ! grep -q 'upstream\.txt' "$out" \
  && ok "concurrent default-branch sync (2 merge-bases against advanced default ref) excludes both unpushed local and upstream commits" \
  || bad "concurrent sync isolation wrong (mb=$mb_count single_mb=$single_mb local=$LOCAL_MAIN rc=$rc_conc): cum=[$cum_conc] out=[$(cat "$out")]"

# More than 2 maximal incomparable base commits fail closed cleanly with exit 1
# rather than silently inflating cumulative growth.
git -C "$REPO" checkout -q -b base-c1 "$BASE"
printf 'c1\n' > "$REPO/c1.txt"
git -C "$REPO" add -A && commit "chore: base c1"
C1="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q -b base-c2 "$BASE"
printf 'c2\n' > "$REPO/c2.txt"
git -C "$REPO" add -A && commit "chore: base c2"
C2="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q -b base-c3 "$BASE"
printf 'c3\n' > "$REPO/c3.txt"
git -C "$REPO" add -A && commit "chore: base c3"
C3="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q -b default-3way "$C2"
git -C "$REPO" merge -q --no-edit "$C3" >/dev/null 2>&1
git -C "$REPO" checkout -q -b feat/3way "$C1"
git -C "$REPO" merge -q --no-edit "$C2" >/dev/null 2>&1
git -C "$REPO" merge -q --no-edit "$C3" >/dev/null 2>&1
printf 'work3\n' > "$REPO/work3.txt"
git -C "$REPO" add -A && commit "feat: 3way work" "1/1" worker
THREE_END="$(git -C "$REPO" rev-parse HEAD)"
if "$CMD" round --repo "$REPO" --from "$C1" --to "$THREE_END" \
     --default-branch default-3way --base "$C1" >"$out" 2>&1; then
  bad "3 incomparable base commits silently succeeded"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'ambiguous cumulative baseline' "$out" \
    && ok "more than 2 incomparable base commits fail closed cleanly with exit 1" \
    || bad "3 incomparable base commits failure wrong (exit $status): $(cat "$out")"
fi

# Maximal-ancestor filtering: THREE_END~2 (merge of C1 and C2) dominates C2
# among the 3 candidates {THREE_END~2, C2, C3}, collapsing to the 2 incomparable
# maximal commits {THREE_END~2, C3} whose merge-tree leaves only +1/-0 work3.txt.
"$CMD" round --repo "$REPO" --from "${THREE_END}~2" --to "$THREE_END" \
  --default-branch default-3way --base "${THREE_END}~2" >"$out" 2>&1
rc_3way_max=$?
cum_3way_max="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
[[ "$rc_3way_max" -eq 0 ]] \
  && grep -q '^cumulative delta +1/-0 (1 lines)$' "$out" \
  && [[ "$cum_3way_max" == '  +1/-0  work3.txt' ]] \
  && ! grep -qE 'c1\.txt|c2\.txt|c3\.txt' "$out" \
  && ok "3 candidate base commits collapse to 2 maximal incomparable commits via ancestor filtering" \
  || bad "maximal-ancestor filtering wrong (rc=$rc_3way_max): cum=[$cum_3way_max] out=[$(cat "$out")]"

# Conflicting divergent baseline fails closed cleanly with exit 1 rather than
# attributing imported upstream lines to the task.
git -C "$REPO" checkout -q -b conflict-local "$BASE"
printf 'local side\n' > "$REPO/base.txt"
git -C "$REPO" add -A && commit "chore: local base edit"
CONF_LOCAL="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q -b conflict-remote "$BASE"
printf 'remote side\n' > "$REPO/base.txt"
git -C "$REPO" add -A && commit "chore: remote base edit"
git -C "$REPO" checkout -q -b feat/confdiv "$CONF_LOCAL"
git -C "$REPO" merge -q --no-edit conflict-remote >/dev/null 2>&1 || true
printf 'resolved side\n' > "$REPO/base.txt"
git -C "$REPO" add -A && git -C "$REPO" commit -q --no-edit
CONF_END="$(git -C "$REPO" rev-parse HEAD)"
if "$CMD" round --repo "$REPO" --from "$CONF_LOCAL" --to "$CONF_END" \
     --default-branch conflict-remote --base "$CONF_LOCAL" >"$out" 2>&1; then
  bad "conflicting divergent baseline silently succeeded"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'cannot compute clean cumulative baseline' "$out" \
    && ok "conflicting divergent baseline fails closed cleanly with exit 1" \
    || bad "conflicting divergent baseline failure wrong (exit $status): $(cat "$out")"
fi

# Conflicting divergent baseline on UTF-8 (naïve.txt) and raw Latin-1
# (caf\xe9.txt) paths under core.quotePath=false and ASCII locale
# (LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0): must fail closed cleanly with
# exit 1 and no UnicodeDecodeError traceback (index-plumbed for APFS safety).
read -r CONF_NONASCII_LOCAL CONF_NONASCII_REMOTE CONF_NONASCII_END <<<"$(
  python3 - "$REPO" "$BASE" "$WORK/conf-nonascii.index" <<'PY'
import os, subprocess, sys
repo, base, idx = sys.argv[1:4]
env = os.environ.copy()
env["GIT_INDEX_FILE"] = idx

def make_commit(parents, files, msg):
    if os.path.exists(idx):
        os.unlink(idx)
    subprocess.run(["git", "-C", repo, "read-tree", base], env=env, check=True)
    entries = bytearray()
    for path_b, content_b in files:
        blob = subprocess.run(
            ["git", "-C", repo, "hash-object", "-w", "--stdin"],
            input=content_b, capture_output=True, check=True, env=env,
        ).stdout.strip()
        entries.extend(b"100644 blob " + blob + b"\t" + path_b + b"\x00")
    subprocess.run(
        ["git", "-C", repo, "update-index", "-z", "--index-info"],
        input=bytes(entries), env=env, check=True,
    )
    tree = subprocess.run(
        ["git", "-C", repo, "write-tree"],
        capture_output=True, text=True, env=env, check=True,
    ).stdout.strip()
    cmd = ["git", "-C", repo, "commit-tree", tree]
    for p in parents:
        cmd.extend(["-p", p])
    cmd.extend(["-m", msg])
    return subprocess.run(
        cmd, capture_output=True, text=True, env=env, check=True,
    ).stdout.strip()

c_local = make_commit(
    [base],
    [(b"na\xc3\xafve.txt", b"local naive\n"), (b"caf\xe9.txt", b"local latin1\n")],
    "chore: local non-ascii conflict side",
)
c_remote = make_commit(
    [base],
    [(b"na\xc3\xafve.txt", b"remote naive\n"), (b"caf\xe9.txt", b"remote latin1\n")],
    "chore: remote non-ascii conflict side",
)
c_end = make_commit(
    [c_local, c_remote],
    [(b"na\xc3\xafve.txt", b"resolved naive\n"), (b"caf\xe9.txt", b"resolved latin1\n")],
    "merge: resolve non-ascii conflict",
)
if os.path.exists(idx):
    os.unlink(idx)
print(c_local, c_remote, c_end)
PY
)"
git -C "$REPO" config core.quotePath false
if LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
     "$CMD" round --repo "$REPO" --from "$CONF_NONASCII_LOCAL" --to "$CONF_NONASCII_END" \
     --default-branch "$CONF_NONASCII_REMOTE" --base "$CONF_NONASCII_LOCAL" >"$out" 2>&1; then
  git -C "$REPO" config --unset core.quotePath
  bad "non-ASCII conflicting divergent baseline under LC_ALL=C silently succeeded"
else
  status=$?
  git -C "$REPO" config --unset core.quotePath
  [[ "$status" -eq 1 ]] \
    && grep -q 'cannot compute clean cumulative baseline' "$out" \
    && ! grep -qE 'Traceback|UnicodeDecodeError' "$out" \
    && ok "non-ASCII conflicting divergent baseline under core.quotePath=false and LC_ALL=C fails closed cleanly without traceback" \
    || bad "non-ASCII conflicting divergent baseline failure wrong (exit $status): $(cat "$out")"
fi

# 9. Incompatible non-ancestor --base (ahead of --to, unrelated orphan commit,
#    and post-sync merge-base replaying pre-sync Round 1) must fail closed exit 1.
if "$CMD" round --repo "$REPO" --from "$BASE" --to "$R1_END" --default-branch main \
     --base "$R2_END" >"$out" 2>&1; then
  bad "round accepted --base ahead of --to"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'not an ancestor' "$out" \
    && ok "round refuses --base ahead of --to with exit 1" \
    || bad "round ahead --base failure wrong (exit $status): $(cat "$out")"
fi
git -C "$REPO" checkout -q --orphan feat/orphan
git -C "$REPO" rm -rfq .
printf 'unrelated\n' > "$REPO/orphan.txt"
git -C "$REPO" add -A && commit "chore: unrelated root"
ORPHAN="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -q feat/loop
if "$CMD" round --repo "$REPO" --from "$BASE" --to "$R2_END" --default-branch main \
     --base "$ORPHAN" >"$out" 2>&1; then
  bad "round accepted unrelated orphan commit as --base"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'not an ancestor' "$out" \
    && ok "round refuses unrelated commit as --base with exit 1" \
    || bad "round unrelated --base failure wrong (exit $status): $(cat "$out")"
fi
if "$CMD" round --repo "$REPO" --from "$BASE" --to "$R1_END" --default-branch main \
     --base "$SYNC_MB" >"$out" 2>&1; then
  bad "round accepted post-sync merge-base against pre-sync Round 1 --to"
else
  status=$?
  [[ "$status" -eq 1 ]] && grep -q 'not an ancestor' "$out" \
    && ok "round refuses post-sync merge-base when replaying pre-sync Round 1" \
    || bad "round post-sync --base failure wrong (exit $status): $(cat "$out")"
fi

# 10. log.showSignature=true on signed commits must not corrupt git log output
#     (numstat insertions, touched paths, commit list, or provenance). Build a
#     forged gpgsig commit via hash-object and use a portable fake gpg.program
#     outside $REPO so Linux and macOS CI both exercise signature output offline.
cat > "$WORK/fake-gpg" <<'EOF'
#!/bin/sh
echo 'gpg: Good signature from "Sinan Test <sinan@example.invalid>"' >&2
exit 0
EOF
chmod +x "$WORK/fake-gpg"
SIGNED="$(
  python3 - "$REPO" "$BASE" "$WORK/signed.index" "$(trailers "1/1" worker)" <<'PY'
import os, subprocess, sys
repo, base, idx, trailer_block = sys.argv[1:5]
env = os.environ.copy()
env["GIT_INDEX_FILE"] = idx
if os.path.exists(idx):
    os.unlink(idx)
subprocess.run(["git", "-C", repo, "read-tree", base], env=env, check=True)
blob = subprocess.run(
    ["git", "-C", repo, "hash-object", "-w", "--stdin"],
    input=b"a = 1\nb = 2\nc = 3\n", capture_output=True, check=True, env=env,
).stdout.strip()
subprocess.run(
    ["git", "-C", repo, "update-index", "-z", "--index-info"],
    input=b"100644 blob " + blob + b"\tmodule.py\x00", env=env, check=True,
)
tree = subprocess.run(
    ["git", "-C", repo, "write-tree"],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
obj_format = subprocess.run(
    ["git", "-C", repo, "rev-parse", "--show-object-format"],
    capture_output=True, text=True, env=env, check=True,
).stdout.strip()
if obj_format == "sha1":
    sig_header = "gpgsig"
elif obj_format == "sha256":
    sig_header = "gpgsig-sha256"
else:
    raise SystemExit(f"unsupported object format: {obj_format}")
raw_commit = (
    f"tree {tree}\n"
    f"parent {base}\n"
    "author sinan-report <sinan@example.invalid> 1700000000 +0000\n"
    "committer sinan-report <sinan@example.invalid> 1700000000 +0000\n"
    f"{sig_header} -----BEGIN PGP SIGNATURE-----\n"
    " \n"
    " iQIzBAABCAAdFiEEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACgkQAAAAAAAAAAAA\n"
    " -----END PGP SIGNATURE-----\n"
    "\n"
    "feat: signed commit\n"
    "\n"
    f"{trailer_block}\n"
)
sha = subprocess.run(
    ["git", "-C", repo, "hash-object", "-t", "commit", "-w", "--stdin"],
    input=raw_commit, capture_output=True, text=True, env=env, check=True,
).stdout.strip()
subprocess.run(
    ["git", "-C", repo, "update-ref", "refs/heads/feat/signed", sha],
    env=env, check=True,
)
os.unlink(idx)
print(sha)
PY
)"
git -C "$REPO" config log.showSignature true
git -C "$REPO" config gpg.program "$WORK/fake-gpg"
raw_sig_log="$(git -C "$REPO" log --no-merges --numstat -z --format= "$BASE..$SIGNED" | tr '\0' '\n')"
grep -q 'gpg: Good signature' <<<"$raw_sig_log" \
  && ok "signed-commit fixture emits signature output under log.showSignature=true" \
  || bad "signed-commit fixture did not emit signature output — test would pass vacuously: [$raw_sig_log]"
"$CMD" round --repo "$REPO" --from "$BASE" --to "$SIGNED" --default-branch main \
  --base "$BASE" >"$out" 2>&1
rc_sig_round=$?
round_sig="$(sed -n '/^net diff delta/,/^cumulative delta/p' "$out" | sed '1d;$d')"
cum_sig="$(sed -n '/^cumulative delta/,/^files touched/p' "$out" | sed '1d;$d')"
[[ "$rc_sig_round" -eq 0 ]] \
  && grep -q '^commits          1$' "$out" \
  && grep -q '^net diff delta   +3/-0 (3 lines)$' "$out" \
  && [[ "$round_sig" == '  +3/-0  module.py' ]] \
  && grep -q '^cumulative delta +3/-0 (3 lines)$' "$out" \
  && [[ "$cum_sig" == '  +3/-0  module.py' ]] \
  && grep -q '^files touched    1$' "$out" \
  && ok "round preserves insertions, commits, and touched paths on signed commits under log.showSignature=true" \
  || bad "round corrupted output under log.showSignature=true (rc=$rc_sig_round): round=[$round_sig] cum=[$cum_sig] out=[$(cat "$out")]"
"$CMD" provenance --repo "$REPO" --range "$BASE..$SIGNED" --default-branch main >"$out" 2>&1
rc_sig_prov=$?
[[ "$rc_sig_prov" -eq 0 ]] \
  && grep -q '^ok: 1 commit(s) in 1 build iteration(s)' "$out" \
  && ok "provenance validates signed commits cleanly under log.showSignature=true" \
  || bad "provenance failed under log.showSignature=true (rc=$rc_sig_prov): $(cat "$out")"
git -C "$REPO" config --unset log.showSignature
git -C "$REPO" config --unset gpg.program

head_ "round — finding tags are counted, never assigned"
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
  --tag 'target: deliverable' --tag 'target: defense-of-deliverable' \
  --tag 'target: defense-of-deliverable' --tag 'route: fix-here' \
  --tag 'reach: contract-case' --tag 'reach: adjacent' \
  --tag 'reach: peripheral' >"$out" 2>&1
check "a round with well-formed tags exits 0" test $? -eq 0
grep -q 'defensive share  2/3 (66%)' "$out" \
  && ok "defensive share is the fraction of counted target: tags" \
  || bad "defensive share is wrong: $(grep 'defensive share' "$out")"
# Every reach: value is exercised, the two off-contract ones included: a
# numerator widened to `adjacent` would read 2/3 here and inflate the
# instrument in the on-subject direction, which is the drift it exists to show.
grep -q 'contract-case share  1/3 (33%)' "$out" \
  && ok "contract-case share counts only the contract-case reach: tags" \
  || bad "contract-case share is wrong: $(grep 'contract-case share' "$out")"
grep -q 'defensive share  not counted' <("$CMD" round --repo "$REPO" --from "$R1_END" \
  --to "$R2_END" --default-branch main 2>&1) \
  && ok "no --tag reports the share as not counted, never as zero" \
  || bad "a round with no tags reported a share it could not know"
grep -q 'contract-case share  not counted' <("$CMD" round --repo "$REPO" --from "$R1_END" \
  --to "$R2_END" --default-branch main 2>&1) \
  && ok "no --tag reports the contract-case share as not counted either" \
  || bad "a round with no tags reported a contract-case share it could not know"
# The two shares count different tags, so they must carry different
# denominators: a round tagged only for reach has no target: denominator at all,
# and borrowing one would report a defensive share nothing was tagged for.
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
  --tag 'reach: contract-case' >"$out" 2>&1
check "a round tagged only for reach exits 0" test $? -eq 0
grep -q 'defensive share  0/0 (no target: tags counted)' "$out" \
  && grep -q 'contract-case share  1/1 (100%)' "$out" \
  && ok "the two shares carry separate denominators" \
  || bad "the shares share a denominator: $(grep 'share' "$out" | tr '\n' ';')"
# and the mirror, which is every host still on the two-tag habit: an empty
# denominator names the key it counted, or a run reports `defensive share 0/1
# (0%)` beside `contract-case share 0/0 (no target: tags counted)`.
"$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
  --tag 'target: deliverable' --tag 'route: fix-here' >"$out" 2>&1
check "a round tagged only for target and route exits 0" test $? -eq 0
grep -q 'contract-case share  0/0 (no reach: tags counted)' "$out" \
  && ok "an empty denominator names the key it counted, not another one" \
  || bad "the empty reach denominator named the wrong key: $(grep 'contract-case share' "$out")"
# A misspelled tag would otherwise fall into "not defensive" and move the
# share with nothing saying so. This grep and the two below are anchored to
# the end of the line: an unanchored prefix of the vocabulary would still
# match after a value is appended to it, which is exactly the expansion the
# assertion exists to refuse.
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --tag 'target: defence-of-deliverable' >"$out" 2>&1; then
  bad "a tag outside the vocabulary was silently bucketed"
else
  grep -q 'unrecognised tag' "$out" \
    && grep -q "'target: defence-of-deliverable' is not one of deliverable/defense-of-deliverable$" "$out" \
    && ok "a tag outside the finding vocabulary is refused, not bucketed" \
    || bad "the target refusal did not name the vocabulary"
fi
# The route: half of the vocabulary is checked on its own. A route value is
# never counted into the share, so an unchecked one would be refused by
# nothing at all — and §3.5 sorts on it.
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --tag 'target: deliverable' --tag 'route: file-it-later' >"$out" 2>&1; then
  bad "a route: value outside the vocabulary was accepted"
else
  grep -q "'route: file-it-later' is not one of fix-here/tracker-candidate$" "$out" \
    && ok "a route: value outside the vocabulary is refused by name" \
    || bad "the route refusal did not name the vocabulary"
fi
# The reach: half of the vocabulary is checked on its own too: a misspelling
# that fell into "not contract-case" would move the fourth instrument with
# nothing saying so, and §3.5 defaults a peripheral finding to the tracker.
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --tag 'reach: contract case' >"$out" 2>&1; then
  bad "a reach: value outside the vocabulary was accepted"
else
  grep -q "'reach: contract case' is not one of contract-case/adjacent/peripheral$" "$out" \
    && ok "a reach: value outside the vocabulary is refused by name" \
    || bad "the reach refusal did not name the vocabulary"
fi
# Refusing an invalid `reach:` value is not enough on its own: it must also
# stay out of the reach denominator. A value that drew a refusal *and* was
# counted would deflate the contract-case share against findings that were
# never tagged --- the share moving with nothing saying so, which is what
# count_tags exists to prevent. The share is printed before the run fails, so
# an orchestrator reads it either way.
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --tag 'reach: contract-case' --tag 'reach: bogus' >"$out" 2>&1; then
  bad "an invalid reach: value was accepted"
else
  grep -qF 'contract-case share  1/1 (100%)' "$out" \
    && ok "an invalid reach: value stays out of the reach denominator" \
    || bad "an invalid reach: value entered the reach denominator: $(grep 'contract-case share' "$out")"
fi
# A mistyped key is refused by naming every key there is: the message is the
# only place a caller learns the vocabulary it missed.
if "$CMD" round --repo "$REPO" --from "$R1_END" --to "$R2_END" --default-branch main \
     --tag 'reachh: contract-case' >"$out" 2>&1; then
  bad "a tag with an unrecognised key was accepted"
else
  grep -q "'reachh: contract-case' names none of target:, route: or reach:" "$out" \
    && ok "an unrecognised tag key is refused by naming every key" \
    || bad "the unknown-key refusal named the wrong vocabulary: $(grep 'unrecognised tag' "$out")"
fi
check "an unknown ref is refused" \
  sh -c "! '$CMD' round --repo '$REPO' --from nope --to HEAD --default-branch main"
check "a non-repository --repo is a usage error (exit 2)" \
  sh -c "'$CMD' round --repo '$WORK' --from HEAD --to HEAD --default-branch main; test \$? -eq 2"

# --- provenance --------------------------------------------------------------
head_ "provenance — trailer validation and the roll-up"

out="$WORK/prov.out"
"$CMD" provenance --repo "$REPO" --range "$BASE..$R2_END" --default-branch main >"$out" 2>&1
check "provenance exits 0 when every commit carries the block" test $? -eq 0
grep -q '^- \*\*Iteration 1/2\*\*$' "$out" \
  && grep -q '^- \*\*Iteration 2/2\*\*$' "$out" \
  && ok "the roll-up groups commits by Sinan-Iteration" \
  || bad "the roll-up did not group by Sinan-Iteration"
# two commits share iteration 1/2: the trailer identifies the iteration, never
# the commit count.
[[ "$(grep -c '^  - `' "$out")" == 3 ]] \
  && ok "an iteration with several commits lists them all under one heading" \
  || bad "the roll-up lost a commit or split an iteration"
grep -q 'Builder: Claude Code · claude-opus-5 · high · native' "$out" \
  && grep -q 'Reviewer: Codex · gpt-5.6-sol · high · adapter' "$out" \
  && ok "each iteration names every role's runtime, model, effort and launch" \
  || bad "the roll-up omits a role's runtime/model/effort/launch"
grep -q 'Orchestrator: Claude Code · claude-fable-5 · xhigh$' "$out" \
  && ok "the orchestrator line carries no launch field" \
  || bad "the orchestrator was given a launch boundary it does not have"

# A commit with no Sinan-* trailer at all is a sync import ONLY when the
# default branch already carries it: the range legitimately spans those.
"$CMD" provenance --repo "$REPO" --range "$BASE..$SYNCED" --default-branch main >"$out" 2>&1
check "a synced-in commit with no Sinan-* trailers does not fail the branch" test $? -eq 0
grep -q 'a sync import, not an iteration commit' "$out" \
  && ok "an untrailered commit main carries is reported as a sync import" \
  || bad "an untrailered commit was silently ignored"

# The other direction, and the defect this operation exists to catch: a
# builder that lost the whole block. Untrailered and on the branch alone, so
# main does not carry it and it cannot be an import. Blessing it would let a
# branch with no provenance at all pass the promised validation.
git -C "$REPO" checkout -q -b feat/unstamped "$R2_END"
printf 'unstamped\n' > "$REPO/unstamped.txt"
git -C "$REPO" add -A && commit "fix: builder dropped the whole block"
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/unstamped" \
     --default-branch main >"$out" 2>&1; then
  bad "an untrailered commit main does not carry was blessed as an import"
else
  grep -q 'no Sinan-\* trailers at all' "$out" \
    && grep -q 'builder dropped the whole block' "$out" \
    && ok "an untrailered branch commit is refused and named" \
    || bad "the refusal did not name the untrailered branch commit"
fi
git -C "$REPO" checkout -q feat/loop

# A commit carrying SOME of the block is exactly the defect diffs cannot show.
git -C "$REPO" checkout -q -b feat/partial "$R2_END"
printf 'partial\n' > "$REPO/partial.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "fix: partial trailers

Sinan-Iteration: 3/3
Sinan-Role: fixer
Sinan-Orchestrator-Runtime: Claude Code"
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/partial" --default-branch main >"$out" 2>&1; then
  bad "a commit missing most of the block passed provenance"
else
  grep -q 'missing Sinan-Orchestrator-Model' "$out" && grep -q 'Sinan-Builder-Model' "$out" \
    && ok "a partial trailer block is refused and the missing fields named" \
    || bad "the refusal did not name the missing trailer fields"
fi

# `4/3` is the spelling a raise can never produce: a raise grows the
# denominator, so the numerator cannot outrun it.
git -C "$REPO" checkout -q -b feat/badnum "$R2_END"
printf 'badnum\n' > "$REPO/badnum.txt"
git -C "$REPO" add -A && commit "fix: impossible denominator" "4/3" fixer
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/badnum" --default-branch main >"$out" 2>&1; then
  bad "Sinan-Iteration 4/3 passed provenance"
else
  grep -q 'past its own N' "$out" \
    && ok "a numerator past its own denominator is refused" \
    || bad "the 4/3 refusal did not name the denominator problem"
fi

# A field present but empty. Git round-trips `Sinan-Builder-Model:` with no
# value, so the block is complete and only the empty-value refusal can catch
# it; with that branch inert the roll-up renders an empty cell and exits 0.
# run-report.md promises a missing, EMPTY, or malformed field is reported —
# missing is covered above, empty is covered here.
git -C "$REPO" checkout -q -b feat/emptyfield "$R2_END"
printf 'emptyfield\n' > "$REPO/emptyfield.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "fix: an emptied trailer value" \
  -m "$(trailers "2/2" fixer | sed 's/^Sinan-Builder-Model: claude-opus-5$/Sinan-Builder-Model:/')"
[[ "$(git -C "$REPO" log -1 --format='%(trailers:only,unfold)' \
      | grep -c '^Sinan-Builder-Model:')" == 1 ]] \
  && [[ -z "$(git -C "$REPO" log -1 \
              --format='%(trailers:key=Sinan-Builder-Model,valueonly)' | tr -d ' \n')" ]] \
  && ok "the fixture's Sinan-Builder-Model is present and empty, as git stores it" \
  || bad "the empty-field fixture did not round-trip a present, empty trailer"
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/emptyfield" \
     --default-branch main >"$out" 2>&1; then
  bad "a present-but-empty trailer field passed provenance"
else
  grep -q 'Sinan-Builder-Model is empty' "$out" \
    && ok "a present-but-empty trailer field is refused by name" \
    || bad "the refusal did not name the empty field"
fi

# A Sinan-Iteration that is not <i>/<N> at all. The 4/3 case above exercises
# the comparison; this exercises the shape check that must pass before it,
# without which int("two of three") raises instead of reporting.
git -C "$REPO" checkout -q -b feat/prosenum "$R2_END"
printf 'prosenum\n' > "$REPO/prosenum.txt"
git -C "$REPO" add -A && commit "fix: an iteration written in prose" "two of three" fixer
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/prosenum" \
     --default-branch main >"$out" 2>&1; then
  bad "Sinan-Iteration 'two of three' passed provenance"
else
  grep -q "Sinan-Iteration 'two of three' is not <i>/<N>" "$out" \
    && ok "a Sinan-Iteration that is not <i>/<N> is refused by name" \
    || bad "the malformed-iteration refusal did not name the shape it wanted"
fi

# The orchestrator's own report and docs commits carry Sinan-Role:
# orchestrator, the third documented value (design decision 14). They are
# validated as full 13-field blocks like any other, and reported apart from
# the build iterations because no builder authored them.
git -C "$REPO" checkout -q -b feat/orch "$R2_END"
printf 'orch\n' > "$REPO/orch.txt"
git -C "$REPO" add -A && commit "docs: run report" "2/2" orchestrator
"$CMD" provenance --repo "$REPO" --range "$R2_END..feat/orch" --default-branch main >"$out" 2>&1
check "Sinan-Role: orchestrator is a documented value, not a refusal" test $? -eq 0
grep -q 'Orchestrator commits\*\* (not build iterations)' "$out" \
  && ok "an orchestrator commit is rolled up apart from the build iterations" \
  || bad "an orchestrator commit was folded into the build iterations"
grep -q '0 build iteration(s) and 1 orchestrator commit(s)' "$out" \
  && ok "an orchestrator commit is never counted as a build iteration" \
  || bad "the roll-up counted an orchestrator commit as a build iteration: $(grep '^ok:' "$out")"
# An orchestrator commit missing a field is a stamping defect like any other:
# the third role is documented, not exempted from the block.
git -C "$REPO" checkout -q -b feat/orchpartial "$R2_END"
printf 'orchpartial\n' > "$REPO/orchpartial.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "docs: partial orchestrator block" -m "Sinan-Iteration: 2/2
Sinan-Role: orchestrator
Sinan-Orchestrator-Runtime: Claude Code"
check "an orchestrator commit missing fields is refused like any other" \
  sh -c "! '$CMD' provenance --repo '$REPO' --range '$R2_END..feat/orchpartial' --default-branch main"

# A Launch value outside native/adapter, on its own: every other field of the
# block is well formed, so nothing but the launch check can catch it. The
# launch boundary is what says whether the role crossed runtimes.
git -C "$REPO" checkout -q -b feat/badlaunch "$R2_END"
printf 'badlaunch\n' > "$REPO/badlaunch.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "fix: invented launch mode" \
  -m "$(trailers "2/2" fixer | sed 's/^Sinan-Builder-Launch: native$/Sinan-Builder-Launch: teleport/')"
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/badlaunch" \
     --default-branch main >"$out" 2>&1; then
  bad "Sinan-Builder-Launch: teleport passed provenance"
else
  grep -q "Sinan-Builder-Launch 'teleport' is not native/adapter" "$out" \
    && ok "a launch value outside native/adapter is refused by name" \
    || bad "the launch refusal did not name the vocabulary"
fi

git -C "$REPO" checkout -q -b feat/badrole "$R2_END"
printf 'badrole\n' > "$REPO/badrole.txt"
git -C "$REPO" add -A && commit "fix: invented role" "2/2" reviewer
if "$CMD" provenance --repo "$REPO" --range "$R2_END..feat/badrole" \
     --default-branch main >"$out" 2>&1; then
  bad "a Sinan-Role outside the three documented values passed"
else
  grep -q "is not one of worker/fixer/orchestrator" "$out" \
    && ok "a Sinan-Role outside the three documented values is refused by name" \
    || bad "the refusal did not name the documented vocabulary"
fi
# The vocabulary has one owner: sinan_defs. A role sinan_defs does not name must
# be refused, and every role it does name must be accepted, or the validator
# and the block preflight composes have drifted apart.
python3 - "$SRC/bin" <<'PY' \
  && ok "sinan-report validates Sinan-Role against sinan_defs' vocabulary alone" \
  || bad "sinan-report's Sinan-Role vocabulary is not sinan_defs'"
import sys
# No .pyc into bin/: the shipped scripts set this too, and the mutation
# harness's static pass flags a __pycache__ a suite left behind.
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs
sys.exit(0 if sinan_defs.SINAN_ROLES == (*sinan_defs.BUILD_ROLES, sinan_defs.ORCHESTRATOR_ROLE)
         and len(sinan_defs.SINAN_ROLES) == 3
         and sinan_defs.ORCHESTRATOR_ROLE not in sinan_defs.BUILD_ROLES else 1)
PY
git -C "$REPO" checkout -q feat/loop

# --expect-file holds the branch to the block preflight actually printed, which
# is the check no reviewer can make: diffs exclude commit messages.
git -C "$REPO" checkout -q feat/loop
trailers "<i>/<N>" "<worker | fixer>" > "$WORK/expect.txt"
"$CMD" provenance --repo "$REPO" --range "$BASE..$R2_END" --default-branch main --expect-file "$WORK/expect.txt" >"$out" 2>&1
check "provenance accepts a branch matching the emitted block" test $? -eq 0
sed 's/claude-opus-5/claude-opus-4/' "$WORK/expect.txt" > "$WORK/expect-wrong.txt"
if "$CMD" provenance --repo "$REPO" --range "$BASE..$R2_END" --default-branch main \
     --expect-file "$WORK/expect-wrong.txt" >"$out" 2>&1; then
  bad "a branch whose model differs from the emitted block passed"
else
  grep -q 'not the .claude-opus-4. preflight printed' "$out" \
    && ok "a trailer that differs from the emitted block is refused by name" \
    || bad "the mismatch refusal did not name the emitted value"
fi
# An expectation file carrying two blocks is the state run-report.md sanctions
# when a binding changed mid-run. Folding every Sinan-* line into one dict and
# keeping the last would report every commit of the other epoch as a mismatch,
# so the ambiguity is refused as a usage error naming the fields that disagree.
cat "$WORK/expect.txt" "$WORK/expect-wrong.txt" > "$WORK/expect-two.txt"
"$CMD" provenance --repo "$REPO" --range "$BASE..$R2_END" --default-branch main \
  --expect-file "$WORK/expect-two.txt" >"$out" 2>&1
status=$?
[[ $status -eq 2 ]] && grep -q 'carries more than one block' "$out" \
  && grep -q "Sinan-Builder-Model is 'claude-opus-5' and 'claude-opus-4'" "$out" \
  && ok "an expectation file carrying two blocks is refused, never silently resolved" \
  || bad "an ambiguous --expect-file was resolved by picking one block (exit $status)"
# The same block written twice is one block, not two: a report legitimately
# repeats the emitted fence, and only differing values make it ambiguous.
cat "$WORK/expect.txt" "$WORK/expect.txt" > "$WORK/expect-twice.txt"
check "the same block repeated is still one block" \
  "$CMD" provenance --repo "$REPO" --range "$BASE..$R2_END" --default-branch main \
  --expect-file "$WORK/expect-twice.txt"
# The other half of the same defect, and the one the per-epoch call invites:
# the caller hand-builds this file, so a dropped line or a fat-fingered field
# name leaves the comparison scoped to whatever survived while the `ok` line
# still claims every field was compared. Refused by name, symmetric with the
# two-block refusal above. One mistyped line is both halves at once — the real
# field is gone and an unknown one is present — so one fixture asserts both.
sed 's/^Sinan-Reviewer-Model:/Sinan-Reveiwer-Model:/' "$WORK/expect.txt" > "$WORK/expect-partial.txt"
"$CMD" provenance --repo "$REPO" --range "$BASE..$R2_END" --default-branch main \
  --expect-file "$WORK/expect-partial.txt" >"$out" 2>&1
status=$?
[[ $status -eq 2 ]] && grep -q 'is not a whole actor block' "$out" \
  && grep -q 'missing Sinan-Reviewer-Model' "$out" \
  && grep -q 'Sinan-Reveiwer-Model is not a Sinan-. trailer name' "$out" \
  && ok "an expectation file that is not a whole actor block is refused, never under-compared" \
  || bad "a partial --expect-file was accepted and reported whole-block coverage (exit $status)"

check "a range with no commits is refused" \
  sh -c "! '$CMD' provenance --repo '$REPO' --range '$R2_END..$R2_END' --default-branch main"
check "a non-range argument is a usage error (exit 2)" \
  sh -c "'$CMD' provenance --repo '$REPO' --range HEAD --default-branch main >/dev/null 2>&1; test \$? -eq 2"

# --trailers-only validates identically and prints only the 11 actor trailers
# in exact canonical order (deduplicated chronologically across commits).
tr_out="$WORK/trailers-only.out"
"$CMD" provenance --trailers-only --repo "$REPO" --range "$BASE..$R2_END" --default-branch main >"$tr_out" 2>"$WORK/trailers-only.err"
check "provenance --trailers-only exits 0 on a valid branch" test $? -eq 0
cat > "$WORK/trailers-only.want" <<'EOF'
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-fable-5
Sinan-Orchestrator-Effort: xhigh
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-5.6-sol
Sinan-Reviewer-Effort: high
EOF
cmp -s "$tr_out" "$WORK/trailers-only.want" \
  && ok "provenance --trailers-only emits all 11 actor trailers in exact canonical order" \
  || bad "provenance --trailers-only output mismatch: $(diff -u "$WORK/trailers-only.want" "$tr_out")"

# Multi-model branch: a second iteration switching reviewer model/effort
# preserves both values in exact canonical and chronological order.
git -C "$REPO" checkout -q -b feat/multi-model "$R2_END"
printf 'multi\n' > "$REPO/multi.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "fix: upgraded reviewer" -m "Sinan-Iteration: 3/3
Sinan-Role: fixer
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-fable-5
Sinan-Orchestrator-Effort: xhigh
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-6.2-astra
Sinan-Reviewer-Effort: xhigh"
"$CMD" provenance --trailers-only --repo "$REPO" --range "$BASE..feat/multi-model" --default-branch main >"$tr_out" 2>&1
cat > "$WORK/trailers-multi.want" <<'EOF'
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-fable-5
Sinan-Orchestrator-Effort: xhigh
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-5.6-sol
Sinan-Reviewer-Model: gpt-6.2-astra
Sinan-Reviewer-Effort: high
Sinan-Reviewer-Effort: xhigh
EOF
cmp -s "$tr_out" "$WORK/trailers-multi.want" \
  && ok "provenance --trailers-only preserves multi-model changes in exact canonical chronological order" \
  || bad "provenance --trailers-only multi-model mismatch: $(diff -u "$WORK/trailers-multi.want" "$tr_out")"
git -C "$REPO" checkout -q feat/loop

# Sync-imported commits from default_branch carrying another run's 13 trailers
# or a squash commit's 11 actor trailers must neither fail provenance nor leak
# their models into this branch's --trailers-only output; and a range with ONLY
# a stamped sync import must fail closed.
git -C "$REPO" checkout -q -b main-sync-test main
printf 'sq\n' > "$REPO/imported-squash.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "feat: prior squashed run" -m "Sinan-Orchestrator-Runtime: Antigravity
Sinan-Orchestrator-Model: gemini-4-neon-high
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Antigravity
Sinan-Builder-Launch: adapter
Sinan-Builder-Model: gemini-4-neon-high
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-6.1-sol
Sinan-Reviewer-Effort: xhigh"
printf 'st\n' > "$REPO/imported-stamped.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "feat: prior stamped commit" -m "Sinan-Iteration: 1/1
Sinan-Role: worker
Sinan-Orchestrator-Runtime: Antigravity
Sinan-Orchestrator-Model: gemini-4-neon-high
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Antigravity
Sinan-Builder-Launch: adapter
Sinan-Builder-Model: gemini-4-neon-high
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-6.1-sol
Sinan-Reviewer-Effort: xhigh"
git -C "$REPO" checkout -q -b feat/synced-imports "$R2_END"
git -C "$REPO" merge -q --no-edit main-sync-test
"$CMD" provenance --trailers-only --repo "$REPO" --range "$BASE..feat/synced-imports" --default-branch main-sync-test >"$tr_out" 2>"$WORK/trailers-only.err"
rc=$?
(( rc == 0 )) && cmp -s "$tr_out" "$WORK/trailers-only.want" \
  && ok "stamped/squash sync imports neither fail provenance nor leak into --trailers-only" \
  || bad "stamped/squash sync import leaked or failed (rc=$rc): out=$(cat "$tr_out") err=$(cat "$WORK/trailers-only.err")"
if "$CMD" provenance --trailers-only --repo "$REPO" --range "$BASE..main-sync-test" --default-branch main-sync-test >"$tr_out" 2>"$WORK/trailers-only.err"; then
  bad "provenance --trailers-only passed on a range containing only stamped sync imports"
else
  [[ ! -s "$tr_out" ]] && grep -q 'no Sinan-\* stamped branch commits' "$WORK/trailers-only.err" \
    && ok "provenance --trailers-only fails closed on a range with only sync imports" \
    || bad "import-only failure output wrong: out=$(cat "$tr_out") err=$(cat "$WORK/trailers-only.err")"
fi
git -C "$REPO" checkout -q feat/loop

# Duplicate trailer key on a single commit (e.g. broken + valid) must be
# refused, never overwritten by the last occurrence.
git -C "$REPO" checkout -q -b feat/dup-key "$R2_END"
printf 'dup\n' > "$REPO/dup.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "fix: duplicate launch trailer" -m "Sinan-Iteration: 3/3
Sinan-Role: fixer
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: broken
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-5.6-sol
Sinan-Reviewer-Effort: high"
if "$CMD" provenance --trailers-only --repo "$REPO" --range "$BASE..feat/dup-key" --default-branch main >"$tr_out" 2>"$WORK/trailers-only.err"; then
  bad "provenance --trailers-only accepted a commit with duplicate Sinan-Builder-Launch"
else
  [[ ! -s "$tr_out" ]] && grep -q 'duplicate Sinan-Builder-Launch trailer' "$WORK/trailers-only.err" \
    && ok "provenance --trailers-only refuses duplicate Sinan-* trailer keys on one commit" \
    || bad "duplicate trailer refusal wrong: out=$(cat "$tr_out") err=$(cat "$WORK/trailers-only.err")"
fi
git -C "$REPO" checkout -q feat/loop

# --trailers-only still fails closed on invalid/untrailered commits and prints
# nothing to stdout.
git -C "$REPO" checkout -q -b feat/tr-bad "$R2_END"
printf 'bad\n' > "$REPO/bad.txt"
git -C "$REPO" add -A && commit "fix: dropped block"
if "$CMD" provenance --trailers-only --repo "$REPO" --range "$BASE..feat/tr-bad" --default-branch main >"$tr_out" 2>"$WORK/trailers-only.err"; then
  bad "provenance --trailers-only passed on an untrailered branch commit"
else
  [[ ! -s "$tr_out" ]] && grep -q 'provenance problem' "$WORK/trailers-only.err" \
    && ok "provenance --trailers-only fails closed with empty stdout on invalid commits" \
    || bad "provenance --trailers-only failure output wrong: stdout=$(cat "$tr_out") stderr=$(cat "$WORK/trailers-only.err")"
fi
git -C "$REPO" checkout -q feat/loop

# --- check -------------------------------------------------------------------
head_ "check — the report exists, is committed at the tip, and the tree is clean"

out="$WORK/check.out"
"$CMD" check --repo "$REPO" --branch feat/loop \
  --report .sinan/runs/run.md --tree "$REPO" >"$out" 2>&1
check "check exits 0 on a committed report and a clean tree" test $? -eq 0
grep -q 'ok   the expected report file exists' "$out" \
  && grep -q 'ok   the tip of feat/loop contains' "$out" \
  && grep -q 'ok   the tree is clean' "$out" \
  && ok "check reports all three conditions by name" \
  || bad "check did not report all three conditions"

# The on-disk existence check, on its own. The absent-report case below fails
# tip-containment too, so nothing there separates the two. This pairs the loop
# branch with a checkout that never held the report — the mis-pairing the
# two-state --branch/--tree interface makes reachable — so the tip carries it
# and the tree does not.
git -C "$REPO" worktree add -q "$WORK/elsewhere" main
if "$CMD" check --repo "$REPO" --branch feat/loop \
     --report .sinan/runs/run.md --tree "$WORK/elsewhere" >"$out" 2>&1; then
  bad "check passed with the report absent from the tree it was told to read"
else
  grep -q 'the expected report file does not exist' "$out" \
    && grep -q 'ok   the tip of feat/loop contains' "$out" \
    && ok "a report absent on disk is refused while the tip still carries it" \
    || bad "the refusal did not separate on-disk absence from tip containment"
fi
git -C "$REPO" worktree remove --force "$WORK/elsewhere"

printf 'uncommitted revision\n' >> "$REPO/.sinan/runs/run.md"
if "$CMD" check --repo "$REPO" --branch feat/loop \
     --report .sinan/runs/run.md --tree "$REPO" >"$out" 2>&1; then
  bad "check passed with an uncommitted revision to the report"
else
  grep -q 'differs from the copy committed' "$out" \
    && ok "a report revised but not committed is refused" \
    || bad "the refusal did not name the uncommitted revision"
fi
grep -q 'is not clean' "$out" \
  && ok "check also reports the dirty tree" \
  || bad "check missed the dirty tree"
git -C "$REPO" checkout -q -- .sinan/runs/run.md

check "a report the branch tip does not contain is refused" \
  sh -c "! '$CMD' check --repo '$REPO' --branch feat/loop --report .sinan/runs/absent.md --tree '$REPO'"
# The tip-containment branch, on its own: a report that exists on disk and in
# no commit. The absent-report case above fails on disk existence first, so
# without this one, disabling tip-containment alone changes nothing.
printf '# never committed\n' > "$REPO/.sinan/runs/uncommitted.md"
if "$CMD" check --repo "$REPO" --branch feat/loop \
     --report .sinan/runs/uncommitted.md --tree "$REPO" >"$out" 2>&1; then
  bad "a report on disk but in no commit passed the tip-containment check"
else
  grep -q "does not contain .sinan/runs/uncommitted.md" "$out" \
    && ok "a report on disk but in no commit is refused by the tip check alone" \
    || bad "the refusal did not name the report the tip lacks"
fi
rm -f "$REPO/.sinan/runs/uncommitted.md"
check "an unknown branch is refused" \
  sh -c "! '$CMD' check --repo '$REPO' --branch feat/nope --report .sinan/runs/run.md --tree '$REPO'"

# The post-landing state: sinan-land has merged the branch into the default and
# deleted both the branch and the worktree, so the report is committed on the
# default branch and read from the primary checkout. The same three facts, at
# the pair run-report.md names for that state — no argument here refers to the
# branch or worktree that no longer exist.
git -C "$REPO" checkout -q main
git -C "$REPO" merge -q --no-ff --no-edit feat/loop -m "merge: land the loop" >/dev/null 2>&1
git -C "$REPO" branch -q -D feat/loop
"$CMD" check --repo "$REPO" --branch main \
  --report .sinan/runs/run.md --tree "$REPO" >"$out" 2>&1
check "check runs in the post-landing state, against the default branch" test $? -eq 0
grep -q 'ok   the tip of main contains .sinan/runs/run.md' "$out" \
  && ok "after landing the report is verified where it then lives" \
  || bad "check could not verify the landed report on the default branch"
check "the deleted loop branch is refused by name, not silently passed" \
  sh -c "! '$CMD' check --repo '$REPO' --branch feat/loop --report .sinan/runs/run.md --tree '$REPO'"

# Finalization guard: an unfilled skeleton or mid-run checkpoint carrying
# `**Status:** in progress` in its top-level header must be refused by `check`,
# while a finalized status passes even if a later section or code fence quotes
# the literal `**Status:** in progress` line.
git -C "$REPO" checkout -q -b feat/status-check main
mkdir -p "$REPO/.sinan/runs"
cat > "$REPO/.sinan/runs/skeleton.md" <<'EOF'
# sinan-run — feat/status-check

**Status:** in progress

## Iterations
EOF
git -C "$REPO" add -A && commit "docs: skeleton" "1/2" orchestrator
if "$CMD" check --repo "$REPO" --branch feat/status-check \
     --report .sinan/runs/skeleton.md --tree "$REPO" >"$out" 2>&1; then
  bad "check accepted an unfilled 'in progress' skeleton"
else
  grep -q "still has Status 'in progress'" "$out" \
    && ok "check refuses an unfilled 'in progress' skeleton" \
    || bad "the in-progress refusal did not name Status 'in progress': $(cat "$out")"
fi

cat > "$REPO/.sinan/runs/skeleton.md" <<'EOF'
# sinan-run — feat/status-check

**Status:** in progress — round 1/2 adjudicated

## Iterations
- Round 1 adjudicated.
EOF
git -C "$REPO" add -A && commit "docs: round 1 checkpoint" "1/2" orchestrator
if "$CMD" check --repo "$REPO" --branch feat/status-check \
     --report .sinan/runs/skeleton.md --tree "$REPO" >"$out" 2>&1; then
  bad "check accepted a mid-run checkpoint still marked 'in progress'"
else
  grep -q "still has Status 'in progress'" "$out" \
    && ok "check refuses a mid-run checkpoint carrying 'in progress — round 1/2'" \
    || bad "the checkpoint refusal did not name Status 'in progress': $(cat "$out")"
fi

cat > "$REPO/.sinan/runs/skeleton.md" <<'EOF'
# sinan-run — feat/status-check

````text
```
````
**Status:** in progress — round 1/2 adjudicated

## Iterations
EOF
git -C "$REPO" add -A && commit "docs: nested fence before in-progress status" "1/2" orchestrator
if "$CMD" check --repo "$REPO" --branch feat/status-check \
     --report .sinan/runs/skeleton.md --tree "$REPO" >"$out" 2>&1; then
  bad "check let a nested shorter fence mask an unfenced 'in progress' status"
else
  grep -q "still has Status 'in progress'" "$out" \
    && ok "check catches an unfenced 'in progress' status after a nested-fence block" \
    || bad "nested-fence in-progress refusal wrong: $(cat "$out")"
fi

cat > "$REPO/.sinan/runs/skeleton.md" <<'EOF'
# sinan-run — feat/status-check

**Status:** clean pass — MERGEABLE, zero actionable findings

## Iterations
- Round 1 started with `**Status:** in progress`.
```markdown
**Status:** in progress
```
EOF
git -C "$REPO" add -A && commit "docs: finalize report" "2/2" orchestrator
if "$CMD" check --repo "$REPO" --branch feat/status-check \
     --report .sinan/runs/skeleton.md --tree "$REPO" >"$out" 2>&1; then
  ok "check accepts a finalized report even when a later section quotes '**Status:** in progress'"
else
  bad "check falsely refused a finalized report: $(cat "$out")"
fi
git -C "$REPO" checkout -q main
git -C "$REPO" branch -q -D feat/status-check

# --- hygiene (host paths and local session UUIDs) ----------------------------
head_ "hygiene — host-local paths, scratch verdicts, metadata lines, and session UUIDs"

# Helper asserting a proper prefixed refusal (`^sinan-report:`) on the last
# stderr line with exit 1 and zero Python tracebacks.
hygiene_refuses() { # $1 label, $2 file, $3 stderr fragment, rest: optional env VAR=VAL
  local label="$1" file="$2" want="$3" status=0
  shift 3
  env "$@" "$CMD" hygiene --repo "$REPO" --file "$file" \
    >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
  if (( status != 1 )); then
    bad "$label — expected exit 1, got $status: $(cat "$WORK/hyg.err")"
  elif grep -q 'Traceback' "$WORK/hyg.err"; then
    bad "$label — stderr carried a Python traceback: $(cat "$WORK/hyg.err")"
  elif tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
       && grep -qE "$want" "$WORK/hyg.err"; then
    ok "$label"
  else
    bad "$label — unexpected stderr: $(cat "$WORK/hyg.err")"
  fi
}

# Clean repo-portable report & in-progress batch record with every accepted
# generic fixture example must pass hygiene (exit 0).
cat > "$WORK/clean-batch.md" <<'EOF'
# sinan-run-batch — 20261218T0000Z

**Status:** in progress — task 1/2 running

## Notes
- Fixture paths: `/home/my user/repo`, `/tmp`, `tests/fixtures/.gemini/sample.json`, `./.gemini/local.md`, `.claude/agents/sinan-agent-builder.md`, `tests/fixtures/[id]/.gemini/sample.json`.
- Skill path: `skills/sinan-branch-review/SKILL.md`.
- Bare pattern mentions: `'/.gemini/'` and `/.claude/` are checked.
- Portable non-ASCII and symbol agent paths: Updated `tests/café/.gemini/a.json` and `tests/C++/.gemini/fixture.json`.
- Bare pattern mentions at end of sentence: Reject paths under /.gemini/ and /.claude/.
- URLs: https://example.com/.gemini/docs, http://example.com/tmp/sinan-branch-review-1.md, http://[::1]/.claude/docs, http://[::1]/tmp/sinan-branch-review-task.md, and [ipv6](http://[::1]/.claude/docs).
- Placeholder flag: `sinan-land --message-file <verdict>` and pattern `--message-file /...`.
- Generic non-session UUID: `12345678-1234-1234-1234-123456789abc` (request_id=`12345678-1234-1234-1234-123456789abc`, request_id=12345678-1234-1234-1234-123456789abc, "request_id": "12345678-1234-1234-1234-123456789abc").
- **Child orchestrator:** `agy` / `gemini-4-neon-high` / `high`.
- **Verdict file:** n/a (omitted from committed records).
- Worktree: /
- Worktree: /<path>
EOF
printf -- '- IPv6 URL masking live HOME: http://[::1]%s/docs\n' "$HOME" >> "$WORK/clean-batch.md"
if "$CMD" hygiene --repo "$REPO" --file "$WORK/clean-batch.md" >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "hygiene accepts a clean in-progress batch record with generic fixture prose and URLs"
else
  bad "hygiene falsely refused clean batch record: $(cat "$WORK/hyg.err")"
fi

# Negative in-progress batch record: leaks a host path and must be refused even
# while Status is 'in progress'.
cat > "$WORK/bad-batch.md" <<'EOF'
# sinan-run-batch — 20261218T0000Z

**Status:** in progress — task 1/2 running

- **Worktree:** `/other/host/sinan-worktrees/todo-123`
EOF
hygiene_refuses "hygiene refuses an in-progress batch record carrying a Worktree absolute path" \
  "$WORK/bad-batch.md" 'host-local metadata path'

# Live $HOME (plain and spaced) — deterministic exact match.
printf 'Ran from %s/projects/demo\n' "$HOME" > "$WORK/leak-home.md"
hygiene_refuses "hygiene refuses live \$HOME path" "$WORK/leak-home.md" 'live \$HOME'

mkdir -p "$WORK/my spaced home"
printf 'Ran from %s/projects/demo\n' "$WORK/my spaced home" > "$WORK/leak-spaced-home.md"
hygiene_refuses "hygiene refuses spaced live \$HOME path" \
  "$WORK/leak-spaced-home.md" 'live \$HOME' HOME="$WORK/my spaced home"

# Single-violation HOME unset test: Path.home() fallback catches the account's home.
acct_home="$(env -u HOME python3 -c 'from pathlib import Path; print(Path.home())' 2>/dev/null || true)"
if [[ "$acct_home" == /* && "${#acct_home}" -gt 1 ]]; then
  printf 'Account dir: %s/projects/demo\n' "$acct_home" > "$WORK/leak-unset-home.md"
  hygiene_refuses "hygiene refuses account home via Path.home() fallback when HOME is unset" \
    "$WORK/leak-unset-home.md" 'live \$HOME' -u HOME
else
  bad "could not determine account home with HOME unset for Path.home() fallback test"
fi

# Live repo root and live registered sibling worktree root.
git -C "$REPO" worktree add -q -b feat/hyg-wt "$WORK/hyg-sibling-wt" main
printf 'Primary at %s\n' "$REPO" > "$WORK/leak-repo.md"
hygiene_refuses "hygiene refuses live repository root" "$WORK/leak-repo.md" 'live repo/worktree'

printf 'Sibling wt at %s/file.txt\n' "$WORK/hyg-sibling-wt" > "$WORK/leak-wt.md"
hygiene_refuses "hygiene refuses live registered sibling worktree root" \
  "$WORK/leak-wt.md" 'live repo/worktree'
git -C "$REPO" worktree remove --force "$WORK/hyg-sibling-wt"
git -C "$REPO" branch -q -D feat/hyg-wt

# Agent scratch paths (plain, backticked, straight-quoted).
printf 'Scratch: `~/.gemini/antigravity-cli/brain/id/scratch/v.md`\n' > "$WORK/leak-gemini.md"
hygiene_refuses "hygiene refuses ~/.gemini/ scratch path" "$WORK/leak-gemini.md" 'agent scratch path'

printf 'Scratch: "/other/user/.claude/projects/foo/session.jsonl"\n' > "$WORK/leak-claude.md"
hygiene_refuses "hygiene refuses /.claude/ scratch path" "$WORK/leak-claude.md" 'agent scratch path'

printf 'Saved `~/projects/acme/.claude/scratch/verdict.md`\n' > "$WORK/leak-nested-tilde-claude.md"
hygiene_refuses "hygiene refuses nested tilde-relative ~/.claude scratch path" \
  "$WORK/leak-nested-tilde-claude.md" 'agent scratch path'

printf 'Saved "~/work/.gemini/brain/task/scratch/review.md"\n' > "$WORK/leak-nested-tilde-gemini.md"
hygiene_refuses "hygiene refuses nested tilde-relative ~/.gemini scratch path" \
  "$WORK/leak-nested-tilde-gemini.md" 'agent scratch path'

printf 'Hidden scratch: /.gemini/.env\n' > "$WORK/leak-hidden-gemini.md"
hygiene_refuses "hygiene refuses bare /.gemini/.env hidden scratch file" \
  "$WORK/leak-hidden-gemini.md" 'agent scratch path'

# Temporary sinan-branch-review filenames under /tmp, /var/folders, and live $TMPDIR.
printf 'Verdict at /tmp/sinan-branch-review-feat-x.md\n' > "$WORK/leak-tmp-verdict.md"
hygiene_refuses "hygiene refuses /tmp/sinan-branch-review-* path" \
  "$WORK/leak-tmp-verdict.md" 'scratch verdict path'

printf 'Verdict at /var/folders/ab/cd/T/sinan-branch-review-v.md\n' > "$WORK/leak-varfolders.md"
hygiene_refuses "hygiene refuses /var/folders/.../sinan-branch-review-* path" \
  "$WORK/leak-varfolders.md" 'scratch verdict path'

# Use a synthetic TMPDIR outside /tmp, /private/tmp, /var/tmp, /var/folders,
# and /private/var/folders so static temp roots cannot mask live $TMPDIR.
printf 'Verdict at /opt/sinan-test-scratch/sinan-branch-review-v.md\n' > "$WORK/leak-tmpdir.md"
hygiene_refuses "hygiene refuses live \$TMPDIR sinan-branch-review filename outside static temp roots" \
  "$WORK/leak-tmpdir.md" 'scratch verdict path' TMPDIR="/opt/sinan-test-scratch"

# Expanded --message-file absolute flag (plain, non-ASCII, and separately quoted).
printf 'Ran `sinan-land feat/x --message-file /var/custom/verdict.md`\n' > "$WORK/leak-mf-flag.md"
hygiene_refuses "hygiene refuses expanded --message-file /... flag" \
  "$WORK/leak-mf-flag.md" 'expanded --message-file path'

printf 'Ran `sinan-land feat/x --message-file /資料/評語.md`\n' > "$WORK/leak-mf-nonascii.md"
hygiene_refuses "hygiene refuses non-ASCII expanded --message-file flag" \
  "$WORK/leak-mf-nonascii.md" 'expanded --message-file path'

printf 'Ran `sinan-land feat/review "--message-file" "/var/notes/review.md"`\n' > "$WORK/leak-mf-quoted.md"
hygiene_refuses "hygiene refuses separately quoted \"--message-file\" flag" \
  "$WORK/leak-mf-quoted.md" 'expanded --message-file path'

printf 'See [verdict](/tmp/sinan-branch-review-task.md)\n' > "$WORK/leak-md-link-tmp.md"
hygiene_refuses "hygiene refuses Markdown link carrying /tmp/sinan-branch-review-* path" \
  "$WORK/leak-md-link-tmp.md" 'scratch verdict path'

# Standard single-line metadata lines (Primary checkout, Worktree, Verdict file).
printf '> - **Primary checkout:** "/other/host/repo"\n' > "$WORK/leak-meta-primary.md"
hygiene_refuses "hygiene refuses Primary checkout absolute-path metadata line" \
  "$WORK/leak-meta-primary.md" 'host-local metadata path'

printf 'Verdict file: '\''/other/host/verdict.md'\''\n' > "$WORK/leak-meta-verdict.md"
hygiene_refuses "hygiene refuses Verdict file absolute-path metadata line" \
  "$WORK/leak-meta-verdict.md" 'host-local metadata path'

for meta_line in \
  "1) Worktree: /srv/project/staging" \
  "__Primary checkout:__ /opt/team/project" \
  "__Primary checkout__: /opt/team/project" \
  "Worktree: /資料/專案"; do
  printf '%s\n' "$meta_line" > "$WORK/leak-meta-extra.md"
  hygiene_refuses "hygiene refuses metadata line ($meta_line)" \
    "$WORK/leak-meta-extra.md" 'host-local metadata path'
done

# Explicitly labeled local session UUIDs across supported labels.
uuid="00000000-0000-4000-8000-000000000001"  # synthetic fixture, also printed in CI
for case_line in \
  "- **Child orchestrator:** \`$uuid\` (\`agy\`)" \
  "Continuation orchestrator: $uuid" \
  "Supervisor conversation: $uuid" \
  "Session UUID: $uuid" \
  "\"session_uuid\": \"$uuid\"" \
  "session_uuid=$uuid" \
  "\`Session UUID:\` \`$uuid\`" \
  "\`Child orchestrator:\` $uuid" \
  "\"Session UUID:\" \"$uuid\"" \
  "Session ID: $uuid" \
  "\"session_id\": \"$uuid\"" \
  "Child session: $uuid" \
  "Local session: $uuid" \
  "Local session UUID: $uuid" \
  "\"local_session_uuid\": \"$uuid\"" \
  "local_session_uuid=$uuid" \
  "Conversation UUID: $uuid" \
  "\"conversation_uuid\": \"$uuid\"" \
  "conversation_uuid=$uuid" \
  "Conversation ID: $uuid" \
  "Link conversation://$uuid" \
  "\"conversation_id\": \"$uuid\"" \
  "Approved in conversation \`$uuid\`" \
  "Approved \`in conversation\` \`$uuid\`" \
  "Resumed \`child\` \`$uuid\`" \
  "Instructed child \`$uuid\` to finalize"; do
  printf '%s\n' "$case_line" > "$WORK/leak-uuid.md"
  hygiene_refuses "hygiene refuses session UUID ($case_line)" \
    "$WORK/leak-uuid.md" 'local session UUID'
done

# Fail-closed on git worktree discovery failure (no raw traceback).
REAL_GIT="$(command -v git)"
mkdir -p "$WORK/fake-git-bin"
cat > "$WORK/fake-git-bin/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [[ "\$arg" == "worktree" ]]; then
    echo "fatal: simulated worktree failure" >&2
    exit 128
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$WORK/fake-git-bin/git"
hygiene_refuses "hygiene fails closed when git worktree list --porcelain fails" \
  "$WORK/clean-batch.md" 'git worktree list --porcelain failed' PATH="$WORK/fake-git-bin:$PATH"

# Relative --file resolves against repository toplevel even when --repo names a
# subdirectory (including via a symlinked shortcut), and --show-prefix fails closed.
mkdir -p "$REPO/src/docs" "$REPO/docs"
ln -s "$REPO" "$WORK/hyg-shortcut"
printf 'Clean subdir copy\n' > "$REPO/src/docs/batch.md"
printf 'Leaked shortcut: %s/hyg-shortcut/README.md\n' "$WORK" > "$REPO/docs/batch.md"
status=0
"$CMD" hygiene --repo "$WORK/hyg-shortcut/src" --file docs/batch.md \
  >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'live repo/worktree' "$WORK/hyg.err"; then
  ok "hygiene resolves relative --file against repo toplevel and catches symlinked --repo <shortcut>/src root"
else
  bad "hygiene relative --file via symlinked subdir wrong (exit $status): $(cat "$WORK/hyg.err")"
fi

rm -f "$REPO/src/docs/batch.md"
printf 'Leaked primary: %s/README.md\n' "$REPO" > "$REPO/docs/batch.md"
status=0
"$CMD" hygiene --repo "$REPO/src" --file docs/batch.md \
  >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'live repo/worktree' "$WORK/hyg.err"; then
  ok "hygiene resolves relative --file against repo toplevel when subdir copy is absent"
else
  bad "hygiene relative --file with absent subdir copy wrong (exit $status): $(cat "$WORK/hyg.err")"
fi

printf 'Leaked shortcut: %s/hyg-shortcut/README.md\n' "$WORK" > "$REPO/docs/batch.md"
mkdir -p "$WORK/fake-prefix-git-bin"
cat > "$WORK/fake-prefix-git-bin/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [[ "\$arg" == "--show-prefix" ]]; then
    echo "fatal: simulated show-prefix failure" >&2
    exit 128
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$WORK/fake-prefix-git-bin/git"
status=0
PATH="$WORK/fake-prefix-git-bin:$PATH" "$CMD" hygiene --repo "$WORK/hyg-shortcut/src" \
  --file docs/batch.md >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'git rev-parse --show-prefix failed' "$WORK/hyg.err"; then
  ok "hygiene fails closed when git rev-parse --show-prefix fails"
else
  bad "hygiene --show-prefix fail-closed wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
rm -rf "$REPO/src" "$REPO/docs" "$WORK/hyg-shortcut"

# check refuses a finalized committed report that leaks a host path or session UUID,
# and accepts a finalized report carrying clean generic fixture examples.
git -C "$REPO" checkout -q -b feat/hyg-check main
mkdir -p "$REPO/.sinan/runs"
cat > "$REPO/.sinan/runs/hyg.md" <<EOF
# sinan-run — feat/hyg-check

**Status:** clean pass — MERGEABLE, zero actionable findings

## Notes
- \`Session UUID:\` \`$uuid\`
EOF
git -C "$REPO" add -A && commit "docs: finalized report with backticked session UUID" "1/1" orchestrator
status=0
"$CMD" check --repo "$REPO" --branch feat/hyg-check \
  --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'local session UUID' "$WORK/hyg.err"; then
  ok "check refuses a finalized committed report carrying a backticked local session UUID"
else
  bad "check hygiene refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi

# check refuses a nested tilde-relative scratch path in a committed report.
cat > "$REPO/.sinan/runs/hyg.md" <<'EOF'
# sinan-run — feat/hyg-check

**Status:** clean pass — MERGEABLE, zero actionable findings

## Notes
- Saved `~/projects/acme/.claude/scratch/verdict.md`
EOF
git -C "$REPO" add -A && commit "docs: finalized report with nested tilde scratch path" "1/1" orchestrator
status=0
"$CMD" check --repo "$REPO" --branch feat/hyg-check \
  --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'agent scratch path' "$WORK/hyg.err"; then
  ok "check refuses a finalized committed report carrying a nested tilde scratch path"
else
  bad "check nested tilde refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi

# Single-violation --tree symlink alias: only unresolved args.tree catches it.
ln -s "$REPO" "$WORK/check-tree-sym"
cat > "$REPO/.sinan/runs/hyg.md" <<EOF
# sinan-run — feat/hyg-check

**Status:** clean pass — MERGEABLE, zero actionable findings

## Notes
- Tree alias: $WORK/check-tree-sym/file.txt
EOF
git -C "$REPO" add -A && commit "docs: finalized report with symlinked --tree alias" "1/1" orchestrator
status=0
"$CMD" check --repo "$REPO" --branch feat/hyg-check \
  --report .sinan/runs/hyg.md --tree "$WORK/check-tree-sym" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'live repo/worktree' "$WORK/hyg.err"; then
  ok "check refuses single-violation unresolved symlinked --tree alias"
else
  bad "check symlinked --tree refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
rm -f "$WORK/check-tree-sym"

sed 's/\*\*Status:\*\* in progress.*/\*\*Status:\*\* clean pass — MERGEABLE/' \
  "$WORK/clean-batch.md" > "$REPO/.sinan/runs/hyg.md"
git -C "$REPO" add -A && commit "docs: clean finalized report" "1/1" orchestrator
if "$CMD" check --repo "$REPO" --branch feat/hyg-check \
     --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "check accepts a clean finalized committed report with generic fixture prose"
else
  bad "check falsely refused clean finalized report: $(cat "$WORK/hyg.err")"
fi

# Finalized report committed with CRLF endings under core.autocrlf=false and
# unchanged on disk must pass check (while uncommitted disk edits still fail).
git -C "$REPO" config core.autocrlf false
printf '# sinan-run - feat/hyg-check\r\n\r\n**Status:** clean pass - MERGEABLE\r\n' \
  > "$REPO/.sinan/runs/hyg.md"
git -C "$REPO" add -A && commit "docs: clean finalized CRLF report" "1/1" orchestrator
eol_line="$(git -C "$REPO" ls-files --eol -- .sinan/runs/hyg.md)"
if printf '%s\n' "$eol_line" | grep -q 'i/crlf' \
   && printf '%s\n' "$eol_line" | grep -q 'w/crlf' \
   && "$CMD" check --repo "$REPO" --branch feat/hyg-check \
        --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "check accepts an unchanged finalized report committed with CRLF endings"
else
  bad "check CRLF finalized report failed ($eol_line): $(cat "$WORK/hyg.err")"
fi
printf 'uncommitted edit\r\n' >> "$REPO/.sinan/runs/hyg.md"
status=0
"$CMD" check --repo "$REPO" --branch feat/hyg-check \
  --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && grep -q 'differs from the copy committed' "$WORK/hyg.err"; then
  ok "check still refuses uncommitted edits to a CRLF report on disk"
else
  bad "check modified CRLF report refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
git -C "$REPO" checkout -- .sinan/runs/hyg.md

# Finalized report committed under core.autocrlf=true (i/lf w/crlf, clean
# status, non-ASCII text) must pass check under both default and C locales
# while uncommitted edits on disk still fail.
git -C "$REPO" config core.autocrlf true
printf '# sinan-run — feat/hyg-check\r\n\r\n**Status:** clean pass — MERGEABLE\r\n' \
  > "$REPO/.sinan/runs/hyg-crlf-auto.md"
git -C "$REPO" -c core.safecrlf=false add -- .sinan/runs/hyg-crlf-auto.md \
  && commit "docs: clean finalized Git-normalized CRLF report" "1/1" orchestrator
eol_line="$(git -C "$REPO" ls-files --eol -- .sinan/runs/hyg-crlf-auto.md)"
status_line="$(git -C "$REPO" status --porcelain)"
if printf '%s\n' "$eol_line" | grep -q 'i/lf' \
   && printf '%s\n' "$eol_line" | grep -q 'w/crlf' \
   && [[ -z "$status_line" ]] \
   && "$CMD" check --repo "$REPO" --branch feat/hyg-check \
        --report .sinan/runs/hyg-crlf-auto.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" \
   && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$CMD" check --repo "$REPO" \
        --branch feat/hyg-check --report .sinan/runs/hyg-crlf-auto.md --tree "$REPO" \
        >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "check accepts a clean Git-normalized CRLF report (core.autocrlf=true, i/lf w/crlf) under default and C locales"
else
  bad "check Git-normalized CRLF report failed ($eol_line, status='$status_line'): $(cat "$WORK/hyg.err")"
fi
printf 'uncommitted edit\r\n' >> "$REPO/.sinan/runs/hyg-crlf-auto.md"
status=0
"$CMD" check --repo "$REPO" --branch feat/hyg-check \
  --report .sinan/runs/hyg-crlf-auto.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && grep -q 'differs from the copy committed' "$WORK/hyg.err"; then
  ok "check still refuses uncommitted edits to a Git-normalized CRLF report on disk"
else
  bad "check modified Git-normalized CRLF report refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
git -C "$REPO" checkout -- .sinan/runs/hyg-crlf-auto.md
git -C "$REPO" config --unset core.autocrlf

# C-locale (LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0): a registered non-ASCII
# sibling worktree must not crash hygiene/check on a clean ASCII report, relative
# --file inside a non-ASCII worktree resolves via os.fsdecode(), --repo
# <shortcut>/données derives the <shortcut> root, and a non-ASCII $HOME must
# still match its UTF-8 spelling in Markdown reports.
NONASCII_WT="$WORK/hyg-wt-$(printf 'caf\303\251')"
NONASCII_HOME="$WORK/home-$(printf 'caf\303\251')"
DONNEES="$(printf 'donn\303\251es')"
mkdir -p "$NONASCII_HOME"
git -C "$REPO" worktree add -q -b feat/hyg-cafe "$NONASCII_WT" main
printf '# Clean example\n\nAll repo-relative notes.\n' > "$NONASCII_WT/example.md"
if LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$CMD" hygiene \
     --repo "$NONASCII_WT" --file example.md >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "hygiene resolves relative --file inside a non-ASCII worktree under C locale"
else
  bad "hygiene relative --file in non-ASCII worktree under C locale failed: $(cat "$WORK/hyg.err")"
fi
cat > "$REPO/.sinan/runs/hyg.md" <<'EOF'
# sinan-run - feat/hyg-check

**Status:** clean pass - MERGEABLE
EOF
git -C "$REPO" add -A && commit "docs: clean ASCII report for C-locale check" "1/1" orchestrator
if LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$CMD" hygiene --repo "$REPO" \
     --file "$REPO/.sinan/runs/hyg.md" >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "hygiene passes clean ASCII report under C locale with non-ASCII sibling worktree"
else
  bad "hygiene failed under C locale with non-ASCII sibling worktree: $(cat "$WORK/hyg.err")"
fi
if LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$CMD" check --repo "$REPO" \
     --branch feat/hyg-check --report .sinan/runs/hyg.md --tree "$REPO" \
     >"$WORK/hyg.out" 2>"$WORK/hyg.err"; then
  ok "check passes clean ASCII report under C locale with non-ASCII sibling worktree"
else
  bad "check failed under C locale with non-ASCII sibling worktree: $(cat "$WORK/hyg.err")"
fi

mkdir -p "$REPO/$DONNEES"
ln -s "$REPO" "$WORK/hyg-cloc-shortcut"
printf '# sinan-run - feat/hyg-check\n\n**Status:** clean pass - MERGEABLE\n\nSee %s/hyg-cloc-shortcut/README.md\n' \
  "$WORK" > "$REPO/.sinan/runs/hyg.md"
status=0
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$CMD" hygiene \
  --repo "$WORK/hyg-cloc-shortcut/$DONNEES" --file .sinan/runs/hyg.md \
  >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'live repo/worktree' "$WORK/hyg.err"; then
  ok "hygiene derives <shortcut> root from --repo <shortcut>/données under C locale"
else
  bad "hygiene C-locale --repo <shortcut>/données refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
git -C "$REPO" add -A && commit "docs: leak shortcut root for C-locale check" "1/1" orchestrator
status=0
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$CMD" check \
  --repo "$WORK/hyg-cloc-shortcut/$DONNEES" --branch feat/hyg-check \
  --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'live repo/worktree' "$WORK/hyg.err"; then
  ok "check derives <shortcut> root from --repo <shortcut>/données under C locale"
else
  bad "check C-locale --repo <shortcut>/données refusal wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
rm -rf "$REPO/$DONNEES" "$WORK/hyg-cloc-shortcut"

printf '# sinan-run - feat/hyg-check\n\n**Status:** clean pass - MERGEABLE\n\nRan from %s/project\n' \
  "$NONASCII_HOME" > "$REPO/.sinan/runs/hyg.md"
hygiene_refuses "hygiene refuses non-ASCII \$HOME under C locale" \
  "$REPO/.sinan/runs/hyg.md" 'live \$HOME' \
  LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 HOME="$NONASCII_HOME"
git -C "$REPO" add -A && commit "docs: leak non-ASCII HOME under C locale" "1/1" orchestrator
status=0
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 HOME="$NONASCII_HOME" \
  "$CMD" check --repo "$REPO" --branch feat/hyg-check \
  --report .sinan/runs/hyg.md --tree "$REPO" >"$WORK/hyg.out" 2>"$WORK/hyg.err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/hyg.err" \
   && tail -1 "$WORK/hyg.err" | grep -q '^sinan-report: ' \
   && grep -q 'live \$HOME' "$WORK/hyg.err"; then
  ok "check refuses non-ASCII \$HOME under C locale"
else
  bad "check non-ASCII HOME refusal under C locale wrong (exit $status): $(cat "$WORK/hyg.err")"
fi
git -C "$REPO" worktree remove --force "$NONASCII_WT"
git -C "$REPO" branch -q -D feat/hyg-cafe

git -C "$REPO" checkout -q main
git -C "$REPO" branch -q -D feat/hyg-check

# --- language and boundary ---------------------------------------------------
head_ "the judgement boundary"

# portability.sh checks syntax, permissions and import policy across bin/.
# Review any new operation or switch against the no-judgement boundary.
# Adding one fails this check until someone changes the list deliberately —
# which is the moment to ask whether the new input carries judgement the
# entry forbids. Read from argparse itself, not from the source text, so a
# switch added by any route is seen.
# "Every input" means every one: short flags and positionals are extracted
# too, so the pin's coverage matches what this comment claims. No
# argparse-parsed bin/ script has either today — `grep -n 'add_argument('
# bin/sinan-preflight bin/sinan-agent-run bin/sinan-report` returns long options
# only, while the bash scripts' positionals reach no parser — which is why the
# pinned lines below carry only long options: the extractor is wider than the
# current surface on purpose.
# PYTHONDONTWRITEBYTECODE, not the script's own sys.dont_write_bytecode: the
# module is cached as it is loaded, before any line inside it has run, and a
# .pyc left in bin/ fails the static pass that scans every file there.
run_report_probe() {
  PYTHONDONTWRITEBYTECODE=1 python3 - "$CMD" <<'PY'
import argparse, importlib.util, sys
from importlib.machinery import SourceFileLoader
# sinan-report has no .py suffix, so the loader is named explicitly.
spec = importlib.util.spec_from_loader(
    "sinan_report", SourceFileLoader("sinan_report", sys.argv[1]))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
subparsers = next(a for a in module.build_parser()._actions
                  if isinstance(a, argparse._SubParsersAction))
for name in sorted(subparsers.choices):
    inputs = []
    for action in subparsers.choices[name]._actions:
        if action.option_strings:
            # -h/--help is argparse's own, not an input this script accepts.
            inputs += [f for f in action.option_strings if f not in ("-h", "--help")]
        else:
            inputs.append(f"<{action.dest}>")
    print(f"{name}: {' '.join(sorted(inputs))}")
PY
}
inventory="$(run_report_probe)"
read -r -d '' expected_inventory <<'EOF'
check: --branch --repo --report --tree
hygiene: --file --repo
provenance: --default-branch --expect-file --range --repo --trailers-only
round: --base --default-branch --entry-files --from --previous-files --repo --report --tag --to
EOF
[[ "$inventory" == "$expected_inventory" ]] \
  && ok "sinan-report's operations and input switches are exactly the pinned inventory" \
  || bad "sinan-report's CLI surface changed — a new operation or switch must be reviewed against the no-judgment bound:
$inventory"

# --- Non-ASCII and invalid-UTF-8 commit subjects under C locale / ASCII stdio ---
SUBJ_REPO="$WORK/subj-repo"
mkdir -p "$SUBJ_REPO"
( cd "$SUBJ_REPO" && git init -q && git symbolic-ref HEAD refs/heads/main \
  && git config user.email test@example.invalid && git config user.name test \
  && echo base > f.txt && git add f.txt && git commit -qm "base" \
  && git checkout -q -b feat/subj \
  && echo a > f.txt && git commit -qam 'ascii\path subject' \
  && echo b > f.txt && git commit -qam "utf8 caf$(printf '\xc3\xa9') subject" \
  && echo c > f.txt && git -c i18n.commitEncoding=ISO-8859-1 commit -qam "raw caf$(printf '\xe9') subject" \
  && git config i18n.logOutputEncoding ISO-8859-1 )
SUBJ_BASE="$(git -C "$SUBJ_REPO" rev-parse main)"
SUBJ_HEAD="$(git -C "$SUBJ_REPO" rev-parse HEAD)"
if env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
     "$REPORT" round --repo "$SUBJ_REPO" --from "$SUBJ_BASE" --to "$SUBJ_HEAD" --default-branch main \
     >"$WORK/subj.out" 2>"$WORK/subj.err"; then
  grep -q 'commits          3' "$WORK/subj.out" \
    && grep -qF 'ascii\path subject' "$WORK/subj.out" \
    && grep -qF 'raw caf\xe9 subject' "$WORK/subj.out" \
    && grep -qF 'utf8 caf\xe9 subject' "$WORK/subj.out" \
    && git -C "$SUBJ_REPO" config --unset i18n.logOutputEncoding \
    && env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
         "$REPORT" round --repo "$SUBJ_REPO" --from "$SUBJ_BASE" --to "$SUBJ_HEAD" --default-branch main \
         >"$WORK/subj-utf8.out" 2>"$WORK/subj-utf8.err" \
    && grep -qF 'utf8 caf\u00e9 subject' "$WORK/subj-utf8.out" \
    && ok "sinan-report round handles ASCII, UTF-8, and invalid-UTF-8 commit subjects under C locale + ASCII stdio" \
    || bad "sinan-report round subject rendering mismatch: $(cat "$WORK/subj.out") / $(cat "$WORK/subj-utf8.out" 2>/dev/null)"
else
  bad "sinan-report round crashed on non-ASCII/invalid-UTF-8 commit subjects under C locale: $(cat "$WORK/subj.err")"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
