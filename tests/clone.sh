#!/usr/bin/env bash
# Offline contract tests for bin/sinan-clone: a disposable copy of a loop
# worktree that provably leaves the shared worktree untouched.

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-clone.$$"
PRIMARY="$WORK/primary"
WT="$WORK/worktrees/loop"
CLONE="$SRC/bin/sinan-clone"
pass=0; fail=0
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

ok() { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
skip() { printf '  \033[33mskip\033[0m %s\n' "$1"; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

mkdir -p "$WORK"
(
  cd "$WORK" && git init -q primary && cd primary
  git symbolic-ref HEAD refs/heads/main
  git config user.email sinan@example.invalid
  git config user.name  sinan-clone
  echo one > file.txt && git add -A && git commit -qm "one"
  git worktree add -q -b feat/loop "$WT"
  cd "$WT" && echo two >> file.txt && git commit -qam "two"
) || bad "could not build the primary checkout and worktree"
tip="$(git -C "$WT" rev-parse HEAD)"

# the shape reviewers use: clone, mutate freely in the copy, shared tree untouched
if "$CLONE" "$WT" "$WORK/copy" >"$WORK/out" 2>"$WORK/err"; then
  ok "sinan-clone makes a copy of a clean worktree"
else
  bad "sinan-clone failed on a clean worktree: $(cat "$WORK/err")"
fi
check "the copy's path is printed on stdout" grep -qx "$WORK/copy" "$WORK/out"
check "the copy sits on the worktree's HEAD" [ "$(git -C "$WORK/copy" rev-parse HEAD)" = "$tip" ]
check "the copy is a full clone, not a pointer file" [ -d "$WORK/copy/.git" ]
( cd "$WORK/copy" && git checkout -q -b mutant HEAD~1 && echo mutant >> file.txt && git commit -qam "mutant" )
check "a checkout and commit inside the copy leave the shared worktree's HEAD alone" \
  [ "$(git -C "$WT" rev-parse HEAD)" = "$tip" -a "$(git -C "$WT" symbolic-ref --short HEAD)" = "feat/loop" ]
check "the shared worktree is still clean" [ -z "$(git -C "$WT" status --porcelain)" ]

check "an existing destination is refused" \
  sh -c "! '$CLONE' '$WT' '$WORK/copy' 2>'$WORK/err' && grep -q 'refusing to overwrite' '$WORK/err'"
echo dirty >> "$WT/file.txt"
check "a worktree with uncommitted tracked changes is refused" \
  sh -c "! '$CLONE' '$WT' '$WORK/copy2' 2>'$WORK/err' && grep -q 'uncommitted changes' '$WORK/err' && [ ! -e '$WORK/copy2' ]"
git -C "$WT" checkout -q -- file.txt
echo scratch > "$WT/untracked.tmp"
check "untracked files in the worktree do not block a clone" "$CLONE" "$WT" "$WORK/copy3"
# the proof the script exists for: if anything touches the shared worktree
# while the copy is made, the clone fails and leaves no copy behind. A git
# wrapper tampers with the worktree during `clone` to stand in for the
# measured detachment.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/git" <<EOF
#!/usr/bin/env bash
if [[ "\${1-}" == clone ]]; then echo tamper >> "$WT/file.txt"; fi
exec "$(command -v git)" "\$@"
EOF
chmod +x "$WORK/bin/git"
if PATH="$WORK/bin:$PATH" "$CLONE" "$WT" "$WORK/copy5" >/dev/null 2>"$WORK/err"; then
  bad "sinan-clone reported success while the shared worktree changed under it"
else
  grep -q 'changed during the clone' "$WORK/err" \
    && ok "a shared worktree that changes during the clone fails the clone" \
    || bad "the failure did not name the changed worktree: $(cat "$WORK/err")"
fi
check "a failed clone leaves no copy behind" [ ! -e "$WORK/copy5" ]
git -C "$WT" checkout -q -- file.txt
check "a copy inside the worktree is refused up front" \
  sh -c "! '$CLONE' '$WT' '$WT/copy' 2>'$WORK/err' && grep -q 'inside the worktree' '$WORK/err' && [ ! -e '$WT/copy' ]"
check "a copy whose parent does not exist is refused" \
  sh -c "! '$CLONE' '$WT' '$WORK/nope/copy' 2>'$WORK/err' && grep -q 'parent directory does not exist' '$WORK/err'"
check "a non-repository source is refused" \
  sh -c "! '$CLONE' '$WORK' '$WORK/copy4' >/dev/null 2>&1"
check "wrong arity is a usage error" sh -c "! '$CLONE' '$WT' >/dev/null 2>&1"

# a tree git could not look at is not a clean tree. `git status --porcelain`
# reports a path it cannot open on stderr and still exits 0 with an empty
# record, so a read testing only the captured output calls an unreadable
# worktree clean — the guard clones over uncommitted work nobody saw, and the
# before/after untouched proof compares two empty strings. Both reads are
# staged below, and no case may rest on the prefix the two stops share:
# the pre-clone snapshot reads a superset of the guard's state and runs before
# `git clone`, so a guard reverted to the output-only test still refuses the
# unreadable tree here — the snapshot names it, under the same prefix. What
# tells the two apart is each stop's own tail, so every case that greps the
# prefix asserts its own stop's tail beside it.
#
# The staging is checked, never assumed: as root, and on a filesystem that
# does not enforce the mode, `chmod 000` makes nothing unreadable and the case
# would pass over a git that saw everything. The probe is git's own answer —
# empty record, something on stderr, exit 0 — and a host that cannot produce
# it skips loudly instead.
eacces_staged() {  # $@: the flags the read under test passes
  local out status=0
  out="$( cd "$WT" && git status --porcelain "$@" 2>"$WORK/eacces-err" )" || status=$?
  (( status == 0 )) && [ -z "$out" ] && [ -s "$WORK/eacces-err" ]
}
unreadable_reason='chmod 000 does not bite here — running as root, or a filesystem that ignores the mode'
rm -f "$WT/untracked.tmp"

# the guard's half: a tracked file modified under a directory git cannot open.
# The flags are the guard's own (--untracked-files=no), not a convenience: a
# probe asking a different question than the read proves a different state
# than the case is about.
mkdir "$WT/sub" && echo base > "$WT/sub/f.txt"
( cd "$WT" && git add -A && git commit -qm sub ) >/dev/null \
  || bad "could not stage the unreadable-tracked fixture"
tip="$(git -C "$WT" rev-parse HEAD)"
printf 'MODIFIED\n' > "$WT/sub/f.txt"
chmod 000 "$WT/sub"
if eacces_staged --untracked-files=no; then
  # the guard's own tail, not the shared prefix: with the guard reverted the
  # snapshot still refuses this tree, under "cannot be proven untouched".
  check "an unreadable worktree is refused by the guard, not read as clean" \
    sh -c "! '$CLONE' '$WT' '$WORK/copy6' 2>'$WORK/err' \
      && grep -q 'git status could not read' '$WORK/err' \
      && grep -q 'cannot prove the shared worktree clean' '$WORK/err' \
      && [ ! -e '$WORK/copy6' ]"
  # and the state the guard has its own accurate stop for: a tracked file
  # modified where git can read it, beside the directory it cannot. The record
  # is in hand, so the unreadable path is a note and the refusal is the
  # caller's own — a stop claiming an empty record here would state a fact the
  # run did not see.
  echo dirty >> "$WT/file.txt"
  check "a record in hand is refused on its own terms, the unreadable path noted" \
    sh -c "! '$CLONE' '$WT' '$WORK/copy9' 2>'$WORK/err' \
      && grep -q 'uncommitted changes' '$WORK/err' \
      && grep -q 'could not read all of' '$WORK/err' \
      && ! grep -q 'answers an empty record' '$WORK/err' \
      && [ ! -e '$WORK/copy9' ]"
  git -C "$WT" checkout -q -- file.txt
else
  skip "an unreadable worktree — $unreadable_reason"
fi
chmod 755 "$WT/sub"
git -C "$WT" checkout -q -- sub/f.txt

# the untouched proof's own half, and the reason the guard's fix does not
# cover it: the guard passes --untracked-files=no, so an unreadable *untracked*
# directory is a state it answers "clean" to in full honesty, while the
# snapshot's own porcelain — the one that must see anything appearing in the
# shared worktree during the clone — records nothing under it, before and
# after alike.
mkdir "$WT/utd" && chmod 000 "$WT/utd"
if eacces_staged; then
  # what the label says, and the guard now stops on classified stderr rather
  # than on an empty record: under the guard's own flags git says nothing at
  # all about this directory, so there is no line for the classifier to accept
  # and the guard's read does not stop. (eacces_staged left its own probe's
  # stderr behind; this one is the guard's flags, so it is taken again.)
  check "the guard's own read does not reach this state" \
    sh -c "cd '$WT' && git status --porcelain --untracked-files=no \
      >/dev/null 2>'$WORK/uno-err'; [ ! -s '$WORK/uno-err' ]"
  check "an unreadable untracked directory is refused by the untouched proof" \
    sh -c "! '$CLONE' '$WT' '$WORK/copy7' 2>'$WORK/err' \
      && grep -q 'git status could not read' '$WORK/err' \
      && grep -q 'cannot be proven untouched' '$WORK/err' \
      && [ ! -e '$WORK/copy7' ]"
else
  skip "an unreadable untracked directory — $unreadable_reason"
fi
chmod 755 "$WT/utd" && rmdir "$WT/utd"

# the one arm where the snapshot's `stop` and the guard's `note` differ, and
# the case above cannot reach it: there the snapshot's read answers an empty
# record, so both arguments leave through the empty-record stop and the
# argument decides nothing. Give that same read something to record — an
# untracked file git can see, beside the untracked directory it cannot — and
# only `stop` refuses. With `note` the run prints a note, exits 0, and leaves
# a copy whose before/after proof was a pair of partial records.
mkdir "$WT/utd" && echo s > "$WT/utd/x" && chmod 000 "$WT/utd"
if eacces_staged; then
  echo u > "$WT/loose.txt"
  check "a partial record from the untouched proof's read is refused, not noted" \
    sh -c "! '$CLONE' '$WT' '$WORK/copy10' 2>'$WORK/err' \
      && grep -q 'could not read all of' '$WORK/err' \
      && grep -q 'cannot be proven untouched' '$WORK/err' \
      && ! grep -q 'answers an empty record' '$WORK/err' \
      && [ ! -e '$WORK/copy10' ]"
  rm -f "$WT/loose.txt"
else
  skip "an unreadable untracked directory beside a readable untracked file — $unreadable_reason"
fi
chmod 755 "$WT/utd" && rm -rf "$WT/utd"

# the copy a failed post-clone proof must take with it. The clone is real and
# succeeds; what fails is the snapshot after it, so the copy exists on disk
# when the stop is made and only made_copy connects the two. A wrapper makes
# the shared worktree unreadable between the clone and that snapshot — the
# state no earlier read could have seen, which is the whole reason the proof
# is taken twice.
mkdir "$WT/blind" && : > "$WT/blind/x" && chmod 000 "$WT/blind"
if eacces_staged; then
  chmod 755 "$WT/blind" && rm -rf "$WT/blind"
  mkdir -p "$WORK/bin2"
  cat > "$WORK/bin2/git" <<EOF
#!/usr/bin/env bash
if [[ "\${1-}" == clone ]]; then
  "$(command -v git)" "\$@"; rc=\$?
  mkdir -p "$WT/blind" && : > "$WT/blind/x" && chmod 000 "$WT/blind"
  exit \$rc
fi
exec "$(command -v git)" "\$@"
EOF
  chmod +x "$WORK/bin2/git"
  if PATH="$WORK/bin2:$PATH" "$CLONE" "$WT" "$WORK/copy8" >/dev/null 2>"$WORK/err"; then
    bad "sinan-clone reported success while the shared worktree went unreadable under it"
  else
    grep -q 'cannot be proven untouched by the clone' "$WORK/err" \
      && ok "a shared worktree that goes unreadable during the clone fails the clone" \
      || bad "the failure did not name the post-clone proof: $(cat "$WORK/err")"
  fi
  check "a clone whose post-clone proof fails leaves no copy behind" [ ! -e "$WORK/copy8" ]
  chmod 755 "$WT/blind" 2>/dev/null; rm -rf "$WT/blind"
else
  chmod 755 "$WT/blind" && rm -rf "$WT/blind"
  skip "a worktree that goes unreadable during the clone — $unreadable_reason"
fi
check "the fixtures left the shared worktree on its own tip" \
  [ "$(git -C "$WT" rev-parse HEAD)" = "$tip" ]

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
