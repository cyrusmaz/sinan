#!/usr/bin/env bash
# Offline contract tests for bin/sinan-land: the deterministic landing sequence
# of sinan-run §4 — primary-checkout proof, default-branch sync, --no-ff merge
# with the verdict as the commit body, worktree and branch cleanup only after
# the merge provably landed. One mode: every unsanctioned state must refuse by
# name and change nothing.

set -uo pipefail

# Hermetic against the host: a global commit.gpgsign or hook path would fail
# every fixture commit, and a non-English locale breaks the greps on git's
# own messages (the rationale tests/todo.sh states for the same exports).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null LC_ALL=C

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-land.$$"
LAND="$SRC/bin/sinan-land"
pass=0; fail=0
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

ok() { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
# A case this host cannot stage. It counts as neither a pass nor a failure and
# always prints why: a skip that vanishes silently is a case that stopped
# running without anyone noticing.
skip() { printf '  \033[33mskip\033[0m %s\n' "$1"; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

# sinan-land names every stop on one line of stderr, `sinan-land: <reason>`, and
# it is the last line — a child process's own stderr passes through ahead of
# it. An unanchored grep for a phrase cannot tell that line from a python3
# traceback carrying the same words: measured on this branch, checking out
# bin/loop-land at 64ccb29 (the re-encoding `sys.stdout.write` boundary the
# encstop case exists to reject) gave `ok the em-dashed refusal crosses an
# ASCII stdio encoding intact` — the traceback matched, not the refusal. So
# every stop below is asserted through this helper, which pins whose line it
# is as well as what it says.
#
#   shape `sole`     — nothing but sinan-land's own line reaches stderr. That
#                      is the pristine tree for the binding relay: a
#                      traceback, a warning, anything at all fails it.
#   shape `trailing` — the child wrote first and its output passes through
#                      (the interpreter-failure arms), so only the last line
#                      is sinan-land's.
LAND_BIN=""  # a fixture running a deliberately broken install points this at it
land_refuses() { # $1 label, $2 host, $3 stderr fragment, $4 sole|trailing; rest: env
  local label="$1" name="$2" want="$3" shape="$4" status=0
  shift 4
  ( cd "$WORK/$name" && env "$@" "${LAND_BIN:-$LAND}" feat/loop --worktree "$WORK/$name-wt" ) \
    >"$WORK/out" 2>"$WORK/err" || status=$?
  if (( status == 0 )); then
    bad "$label — sinan-land exited 0: $(cat "$WORK/out")"
  elif [[ "$shape" == sole && "$(wc -l < "$WORK/err")" -ne 1 ]]; then
    bad "$label — stderr carries more than sinan-land's own refusal: $(head -3 "$WORK/err")"
  elif tail -1 "$WORK/err" | grep -q "^sinan-land: .*$want"; then
    ok "$label"
  else
    bad "$label — the last stderr line is not sinan-land naming it: $(tail -1 "$WORK/err")"
  fi
}

# a primary checkout at $WORK/<name> on main, with the loop's branch feat/loop
# in a worktree at $WORK/<name>-wt carrying one committed change
new_host() {
  local name="$1"
  ( set -e
    cd "$WORK" && git init -q "$name" && cd "$name"
    git symbolic-ref HEAD refs/heads/main
    git config user.email sinan@example.invalid
    git config user.name  sinan-land
    echo base > file.txt && git add -A && git commit -qm base
    git worktree add -q -b feat/loop "$WORK/$name-wt"
    cd "$WORK/$name-wt" && echo change >> file.txt && git commit -qam "loop change"
  ) || bad "could not build fixture $name"
}

# give <name> a bare origin at <name>-origin with upstream tracking for main,
# and a pusher clone at <name>-pusher that can move origin's main
add_origin() {
  local name="$1"
  ( set -e
    git clone -q --bare "$WORK/$name" "$WORK/$name-origin"
    cd "$WORK/$name"
    git remote add origin "$WORK/$name-origin"
    git fetch -q origin
    git branch -q --set-upstream-to=origin/main main
    git clone -q "$WORK/$name-origin" "$WORK/$name-pusher"
    cd "$WORK/$name-pusher"
    git config user.email sinan@example.invalid
    git config user.name  sinan-land
  ) || bad "could not add an origin to fixture $name"
}

move_origin() {  # one non-conflicting commit on origin's main
  ( set -e
    cd "$WORK/$1-pusher" \
    && echo upstream > other.txt && git add other.txt && git commit -qm upstream \
    && git push -q origin main ) || bad "could not move origin for fixture $1"
}

land_by_hand() {  # merge feat/loop into <name>'s main outside the script,
                  # simulating an earlier landing whose cleanup never ran
  git -C "$WORK/$1" merge -q --no-ff --no-edit feat/loop \
    || bad "could not hand-merge fixture $1"
}

mkdir -p "$WORK" "$WORK/fake-home" || { echo "cannot create $WORK" >&2; exit 1; }
# Synthetic HOME distinct from /tmp and /home/my user/repo so caller HOME=/tmp
# never breaks clean host-path hygiene fixtures.
export HOME="$WORK/fake-home"

# the happy path: no upstream — land locally, verdict in the merge body,
# worktree removed, branch deleted only after the merge landed
new_host plain
printf 'Land feat/loop\n\nMERGEABLE: verdict body rides in the merge commit.\n' > "$WORK/verdict"
tip="$(git -C "$WORK/plain-wt" rev-parse HEAD)"
if ( cd "$WORK/plain" && "$LAND" feat/loop --worktree "$WORK/plain-wt" \
      --message-file "$WORK/verdict" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "sinan-land lands a clean branch"
else
  bad "sinan-land failed on a clean branch: $(cat "$WORK/err")"
fi
check "the landing is announced on stdout" grep -q 'landed feat/loop into main' "$WORK/out"
check "an upstreamless default is landed on locally, and said" grep -q 'no upstream' "$WORK/err"
check "the merge is --no-ff with the branch as second parent" \
  [ "$(git -C "$WORK/plain" rev-parse HEAD^2)" = "$tip" ]
check "the verdict file is the merge commit body" \
  sh -c "git -C '$WORK/plain' log -1 --format=%B | grep -q 'verdict body'"
check "the merge keeps a Merge branch subject, so the verdict is the body" \
  sh -c "[ \"\$(git -C '$WORK/plain' log -1 --format=%s)\" = \"Merge branch 'feat/loop'\" ]"
check "the worktree is removed" [ ! -e "$WORK/plain-wt" ]
check "the branch is deleted after landing" \
  sh -c "! git -C '$WORK/plain' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# A tag can name a descendant of the reviewed tip. An ancestry check would
# happily accept both, even though the extra commit was never reviewed.
new_host same_tag
tip="$(git -C "$WORK/same_tag-wt" rev-parse HEAD)"
if ( cd "$WORK/same_tag" && git switch -q --detach "$tip" &&
     echo unreviewed > extra && git add extra && git commit -qm unreviewed &&
     git tag feat/loop && git switch -q main &&
     "$LAND" feat/loop --worktree "$WORK/same_tag-wt" --message-file "$WORK/verdict" &&
     test "$(git rev-parse HEAD^2)" = "$tip" && test ! -e extra &&
     git show-ref --verify --quiet refs/tags/feat/loop ) >"$WORK/out" 2>"$WORK/err"; then
  ok "the merge uses the reviewed commit even when a same-named tag points beyond it"
else
  bad "tag collision did not land exactly the reviewed commit: $(cat "$WORK/err")"
fi

# A clean merge can combine a new constraint on main with a violating
# branch change. Both parents pass in isolation. Keep main and the worktree
# intact until the caller certifies the actual combined result.
new_host combined
( cd "$WORK/combined" && echo 1 > limit && git add limit && git commit -qm constraint )
before="$(git -C "$WORK/combined" rev-parse HEAD)"
branch_tree="$(git -C "$WORK/combined-wt" rev-parse 'HEAD^{tree}')"
land_combined() {
  ( cd "$WORK/combined" && "$LAND" feat/loop --worktree "$WORK/combined-wt" \
    --message-file "$WORK/verdict" "$@" ) >"$WORK/out" 2>"$WORK/err"
}
if land_combined || ! grep -q 'prospective merge' "$WORK/err" ||
   [[ "$(git -C "$WORK/combined" rev-parse HEAD)" != "$before" || ! -d "$WORK/combined-wt" ]]; then
  bad "branch-only verdict accepted a different prospective tree or wrong refusal: $(cat "$WORK/err")"
else
  ok "a branch-only verdict cannot certify a different prospective merge"
fi
# Relax the constraint and certify the passing combined tree.
( cd "$WORK/combined" && echo 2 > limit && git commit -qam relaxed )
candidate="$("$SRC/bin/sinan-verify" merge-candidate --repo "$WORK/combined" \
  --default refs/heads/main --branch refs/heads/feat/loop)" || bad "could not prepare candidate"
combined_tree="$(sed -n 's/^gate_tree=//p' <<< "$candidate")"
default_tree="$(sed -n 's/^default_tree=//p' <<< "$candidate")"
if land_combined --expected-default-tree "$default_tree" --expected-merge-tree "$branch_tree" ||
   ! grep -q 'prospective merge' "$WORK/err"; then
  bad "land accepted a stale merge tree or wrong refusal: $(cat "$WORK/err")"
else
  ok "a matching default tree alone cannot hide a wrong certified merge tree"
fi
# A configured "ours" merge would record both parents yet discard the task.
git -C "$WORK/combined" config branch.main.mergeOptions "-s ours"
before="$(git -C "$WORK/combined" rev-parse HEAD)"
if land_combined --expected-default-tree "$default_tree" --expected-merge-tree "$combined_tree" ||
   ! grep -q 'branch.main.mergeOptions' "$WORK/err" ||
   [[ "$(git -C "$WORK/combined" rev-parse HEAD)" != "$before" ]]; then
  bad "custom merge strategy did not stop before landing: $(cat "$WORK/err")"
else
  ok "a configured ours strategy cannot silently discard the reviewed changes"
fi
git -C "$WORK/combined" config --unset branch.main.mergeOptions
if land_combined --expected-default-tree "$default_tree" --expected-merge-tree "$combined_tree" &&
   [[ "$(git -C "$WORK/combined" rev-parse 'HEAD^{tree}')" == "$combined_tree" ]]; then
  ok "a certified combined tree lands without importing the temporary gate commit"
else
  bad "certified merge did not land: $(cat "$WORK/err")"
fi

# A host hook can still change the actual committed tree after prediction.
new_host hooktree
printf '#!/bin/sh\necho generated > extra\ngit add extra && git commit -qm generated\n' > "$WORK/hooktree/.git/hooks/post-merge"
chmod +x "$WORK/hooktree/.git/hooks/post-merge"
if ( cd "$WORK/hooktree" && "$LAND" feat/loop --worktree "$WORK/hooktree-wt" \
     --message-file "$WORK/verdict" ) >"$WORK/out" 2>"$WORK/err"; then
  bad "cleanup accepted a hook-modified merge"
else
  grep -q 'differs from predicted tree' "$WORK/err" &&
    git -C "$WORK/hooktree" cat-file -e HEAD:extra &&
    git -C "$WORK/hooktree" show-ref --verify --quiet refs/heads/feat/loop &&
    [[ -d "$WORK/hooktree-wt" ]] &&
    ok "a hook-modified merge stops before worktree and branch cleanup" ||
    bad "hook-modified merge missing clear refusal or lost branch: $(cat "$WORK/err")"
fi

# the incident class the script exists for: run from inside the worktree and
# the merge would merge the branch into itself while reporting success
new_host inwt
before="$(git -C "$WORK/inwt" rev-parse main)"
check "a worktree invocation is refused up front" \
  sh -c "! ( cd '$WORK/inwt-wt' && '$LAND' feat/loop ) 2>'$WORK/err' && grep -q 'not the primary checkout' '$WORK/err'"
check "the refused landing left the default untouched" \
  [ "$(git -C "$WORK/inwt" rev-parse main)" = "$before" ]
check "a missing branch is a named failure" \
  sh -c "! ( cd '$WORK/inwt' && '$LAND' feat/nope ) 2>'$WORK/err' && grep -q 'no local branch' '$WORK/err'"
check "landing the default branch itself is refused" \
  sh -c "! ( cd '$WORK/inwt' && '$LAND' main ) 2>'$WORK/err' && grep -q 'is the default branch' '$WORK/err'"

# uncommitted tracked changes in the primary are the user's state; untracked
# files neither block a landing nor get cleaned up by one
echo dirty >> "$WORK/inwt/file.txt"
check "a dirty primary checkout is refused" \
  sh -c "! ( cd '$WORK/inwt' && '$LAND' feat/loop ) 2>'$WORK/err' && grep -q 'uncommitted changes' '$WORK/err'"
git -C "$WORK/inwt" checkout -q -- file.txt
echo scratch > "$WORK/inwt/untracked.tmp"
check "untracked files in the primary do not block a landing" \
  sh -c "( cd '$WORK/inwt' && '$LAND' feat/loop --worktree '$WORK/inwt-wt' ) >/dev/null 2>&1"
check "the untracked file survived the landing untouched" \
  sh -c "[ -e '$WORK/inwt/untracked.tmp' ] && grep -q scratch '$WORK/inwt/untracked.tmp'"

# a default behind its upstream fast-forwards before the merge
new_host behind; add_origin behind; move_origin behind
if ( cd "$WORK/behind" && "$LAND" feat/loop --worktree "$WORK/behind-wt" ) \
     >/dev/null 2>"$WORK/err"; then
  ok "sinan-land lands over a moved upstream"
else
  bad "sinan-land failed with a moved upstream: $(cat "$WORK/err")"
fi
check "the default fast-forwarded from the upstream first" grep -q 'fast-forwarded' "$WORK/err"
check "the upstream commit is in the landed history" \
  git -C "$WORK/behind" cat-file -e main:other.txt

# a default already in sync with its upstream must not be claimed
# fast-forwarded — a claimed action that never happened, on the most common
# online state
new_host insync; add_origin insync
if ( cd "$WORK/insync" && "$LAND" feat/loop --worktree "$WORK/insync-wt" ) \
     >/dev/null 2>"$WORK/err"; then
  ok "sinan-land lands with the default in sync with its upstream"
else
  bad "sinan-land failed on an in-sync upstream: $(cat "$WORK/err")"
fi
check "an in-sync default is said in sync, not fast-forwarded" \
  sh -c "grep -q 'is in sync with' '$WORK/err' && ! grep -q 'fast-forwarded' '$WORK/err'"

# a true divergence — origin moved, local commits, branch without the
# upstream — is the stop-and-report case
new_host div; add_origin div; move_origin div
( cd "$WORK/div" && echo local > local.txt && git add local.txt && git commit -qm local )
before="$(git -C "$WORK/div" rev-parse main)"
check "an unsanctioned divergence stops the landing" \
  sh -c "! ( cd '$WORK/div' && '$LAND' feat/loop ) 2>'$WORK/err' && grep -q 'diverged' '$WORK/err'"
check "the stopped landing merged nothing" [ "$(git -C "$WORK/div" rev-parse main)" = "$before" ]
check "the stopped landing kept the branch" \
  sh -c "git -C '$WORK/div' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# the one sanctioned divergence shape: the branch absorbed the upstream in a
# mid-run sync, so the --no-ff merge is the resolution
new_host sanc; add_origin sanc; move_origin sanc
( cd "$WORK/sanc" && echo local > local.txt && git add local.txt && git commit -qm local )
( cd "$WORK/sanc-wt" && git fetch -q origin && git merge -q --no-edit origin/main )
if ( cd "$WORK/sanc" && "$LAND" feat/loop --worktree "$WORK/sanc-wt" ) \
     >/dev/null 2>"$WORK/err"; then
  ok "sinan-land resolves the sanctioned divergence shape"
else
  bad "sinan-land refused the sanctioned divergence: $(cat "$WORK/err")"
fi
check "the sanctioned shape is named, not pulled" grep -q 'the merge is the resolution' "$WORK/err"
check "the landed default contains the upstream" \
  sh -c "git -C '$WORK/sanc' merge-base --is-ancestor origin/main main"
check "the landed default contains the local commit" \
  git -C "$WORK/sanc" cat-file -e main:local.txt

# a conflicting merge is aborted: pre-merge state restored, branch intact
new_host con
( cd "$WORK/con" && echo mainline > file.txt && git commit -qam mainline )
before="$(git -C "$WORK/con" rev-parse main)"
check "a conflicting merge is a named failure" \
  sh -c "! ( cd '$WORK/con' && '$LAND' feat/loop ) >/dev/null 2>'$WORK/err' && grep -q 'conflicts' '$WORK/err'"
check "the conflicted merge was aborted" \
  sh -c "[ -z \"\$(git -C '$WORK/con' status --porcelain)\" ] && [ \"\$(git -C '$WORK/con' rev-parse main)\" = '$before' ]"
check "the aborted landing kept the branch" \
  sh -c "git -C '$WORK/con' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# an unreachable remote: a fetch failure is a stop naming git's own error and
# sending the remedy to the user — never a silent landing onto a default that
# could not be refreshed, and never a bypass flag
new_host off; add_origin off
rm -rf "$WORK/off-origin"
before="$(git -C "$WORK/off" rev-parse main)"
check "an unreachable remote stops the landing" \
  sh -c "! ( cd '$WORK/off' && '$LAND' feat/loop --worktree '$WORK/off-wt' ) 2>'$WORK/err'"
check "the stop quotes git's own fetch error" \
  grep -q "does not appear to be a git repository" "$WORK/err"
check "the stop's remedy is the user, not a bypass flag" \
  sh -c "grep -q 'repair the remote with the user' '$WORK/err' && ! grep -q -- '--offline' '$WORK/err'"
check "the stopped landing merged nothing" [ "$(git -C "$WORK/off" rev-parse main)" = "$before" ]

# a stale upstream config — the remote branch renamed or deleted — is its own
# diagnosis: merge-base exits 128 there, which must never read as a divergence
new_host stale; add_origin stale
git -C "$WORK/stale" config remote.origin.prune true
git -C "$WORK/stale-origin" branch -m main renamed
check "an upstream ref that no longer resolves is named, not called a divergence" \
  sh -c "! ( cd '$WORK/stale' && '$LAND' feat/loop --worktree '$WORK/stale-wt' ) 2>'$WORK/err' \
    && grep -q 'does not resolve' '$WORK/err' && ! grep -q 'diverged' '$WORK/err'"

# cleanup still gates: an unremovable worktree stops before branch deletion,
# with the merge already landed and the branch (still checked out there) kept.
# a lock is the unremovable shape the pre-merge cleanliness gate cannot see —
# the worktree is clean, and only `git worktree remove` refuses it
new_host cg
git -C "$WORK/cg" worktree lock "$WORK/cg-wt"
check "an unremovable worktree is a named failure after the merge" \
  sh -c "! ( cd '$WORK/cg' && '$LAND' feat/loop --worktree '$WORK/cg-wt' ) >/dev/null 2>'$WORK/err' && grep -q 'worktree remove' '$WORK/err'"
check "that merge did land" \
  sh -c "git -C '$WORK/cg' merge-base --is-ancestor feat/loop main"
check "the branch was not deleted under the surviving worktree" \
  sh -c "git -C '$WORK/cg' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
# and the trap's second outcome arm, which this state is exactly: merged, not
# cleaned up, so the stop is about cleanup and the re-run chained off this
# fixture below is the recovery. Both halves are asserted, as the third arm's
# are at the end of this file — setting `cleanup_done` before the cleanup
# instead of after it prints the third arm's contradicting line here, and
# every other assertion in this block still passes.
check "the trap says the merge landed and the cleanup did not" \
  grep -q 'still owes any push' "$WORK/err"
check "the trap does not report a cleanup that refused as complete" \
  sh -c "! grep -q 'the cleanup is complete' '$WORK/err'"

# --worktree is optional, and omitting it must not turn a landed merge into a
# report that the merge did not land: the branch is still checked out in the
# loop's worktree, and that is what the deletion is refusing
new_host nowt
check "a landing without --worktree stops on the live worktree, not on the merge" \
  sh -c "! ( cd '$WORK/nowt' && '$LAND' feat/loop ) >/dev/null 2>'$WORK/err' \
    && grep -q 'still checked out in the worktree' '$WORK/err' \
    && ! grep -q 'the merge did not land' '$WORK/err'"
check "that landing did merge" \
  sh -c "git -C '$WORK/nowt' merge-base --is-ancestor feat/loop main"
check "the refusal names the worktree to pass" grep -q "$WORK/nowt-wt" "$WORK/err"
check "the named re-run completes the cleanup" \
  sh -c "( cd '$WORK/nowt' && '$LAND' feat/loop --worktree '$WORK/nowt-wt' ) >/dev/null 2>&1 \
    && [ ! -e '$WORK/nowt-wt' ] \
    && ! git -C '$WORK/nowt' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# the cleanup re-run has to survive a worktree that is already gone — the
# caller who resolves the cleanup gate by removing it must not be left with a
# branch nothing can delete. cg above is exactly that stopped state, so the
# re-run chains off it.
git -C "$WORK/cg" worktree unlock "$WORK/cg-wt"
git -C "$WORK/cg" worktree remove --force "$WORK/cg-wt"
if ( cd "$WORK/cg" && "$LAND" feat/loop --worktree "$WORK/cg-wt" ) \
     >/dev/null 2>"$WORK/err"; then
  ok "the cleanup re-run succeeds once the worktree is gone"
else
  bad "the cleanup re-run failed on an absent worktree: $(cat "$WORK/err")"
fi
check "an absent worktree is reported as already removed" \
  grep -q 'already removed' "$WORK/err"
check "the re-run deleted the branch" \
  sh -c "! git -C '$WORK/cg' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# a landing whose cleanup never ran, with origin since moved by the forge:
# the default already contains the branch, so the re-run is a pure cleanup —
# proven by ref name, never refused as a divergence
new_host prot; add_origin prot
git -C "$WORK/prot" push -q origin feat/loop
land_by_hand prot
( cd "$WORK/prot-pusher" && git fetch -q origin \
  && git merge -q --no-ff --no-edit origin/feat/loop -m "Merge pull request #1" \
  && git push -q origin main ) >/dev/null 2>&1
if ( cd "$WORK/prot" && "$LAND" feat/loop --worktree "$WORK/prot-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "the cleanup re-run survives a default the forge has moved"
else
  bad "the cleanup re-run was refused after a forge merge: $(cat "$WORK/err")"
fi
check "the cleanup re-run merged nothing again" grep -q 'already contains' "$WORK/err"
check "the cleanup re-run cleaned up" \
  sh -c "[ ! -e '$WORK/prot-wt' ] \
    && ! git -C '$WORK/prot' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# the default branch resolves the way sinan-preflight resolves it: the host's
# binding first, or a forgotten --default-branch lands work on a stale main
new_host bind
( cd "$WORK/bind" && mkdir -p .sinan \
  && printf '## Repository facts\n\n- **Default branch:** `develop`\n\n## sinan settings\n' \
       > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
tip="$(git -C "$WORK/bind-wt" rev-parse HEAD)"
if ( cd "$WORK/bind" && "$LAND" feat/loop --worktree "$WORK/bind-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "sinan-land lands on the branch .sinan/bindings.md binds"
else
  bad "sinan-land failed on a bound default: $(cat "$WORK/err")"
fi
check "the landing named the bound default" grep -q 'into develop' "$WORK/out"
check "the move off the user's branch is said out loud" \
  grep -q 'moves to develop' "$WORK/err"
check "the bound default carries the merge" \
  sh -c "git -C '$WORK/bind' merge-base --is-ancestor $tip develop"
check "the unbound main was left alone" \
  sh -c "! git -C '$WORK/bind' merge-base --is-ancestor $tip main"
# sinan_defs.read_bindings() keys its dict on the case-folded name, so a key
# this reader will not fold reads as no binding at all and the landing falls
# back to main
new_host fold
( cd "$WORK/fold" && mkdir -p .sinan \
  && printf -- '- **DEFAULT BRANCH:** `develop`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
tip="$(git -C "$WORK/fold-wt" rev-parse HEAD)"
if ( cd "$WORK/fold" && "$LAND" feat/loop --worktree "$WORK/fold-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a binding key resolves case-folded, the way sinan_defs keys it"
else
  bad "sinan-land failed on a case-folded binding key: $(cat "$WORK/err")"
fi
check "the case-folded binding named the branch, not the main fallback" \
  grep -q 'into develop' "$WORK/out"
check "the main fallback did not carry the merge" \
  sh -c "! git -C '$WORK/fold' merge-base --is-ancestor $tip main"

# a repeated binding resolves to the last line, because sinan_defs.read_bindings()
# builds a dict and the later line overwrites the earlier one
new_host dup
( cd "$WORK/dup" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `stale`\n- **Default branch:** `develop`\n' \
       > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop && git branch stale )
tip="$(git -C "$WORK/dup-wt" rev-parse HEAD)"
if ( cd "$WORK/dup" && "$LAND" feat/loop --worktree "$WORK/dup-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a repeated binding lands, resolving to one of the two"
else
  bad "sinan-land failed on a repeated binding: $(cat "$WORK/err")"
fi
check "the last of the repeated bindings wins, as the dict does" \
  grep -q 'into develop' "$WORK/out"
check "the overwritten binding did not carry the merge" \
  sh -c "! git -C '$WORK/dup' merge-base --is-ancestor $tip stale"

# a present-but-empty binding is a refusal, never a fall-through: the line
# exists to outrank origin/HEAD, so reading it as no binding at all would land
# the run on the branch the host bound away from. sinan-preflight refuses the
# same line, from the same sinan_defs function.
new_host emptybind
( cd "$WORK/emptybind" && mkdir -p .sinan \
  && printf -- '- **Default branch:**\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
before="$(git -C "$WORK/emptybind" rev-parse main)"
land_refuses "a present-but-empty binding is refused, not read as no binding" \
  emptybind 'present but empty' sole
check "the empty-binding stop merged nothing" \
  [ "$(git -C "$WORK/emptybind" rev-parse main)" = "$before" ]

# a backtick inside the value is one of the host's own characters, not markup:
# sinan_defs.strip_code() takes the leading and trailing backtick runs off and
# leaves the interior, so `release`-x resolves to release`-x — the text the
# host wrote minus the delimiter it opened with — and never a rewritten
# release-x that also exists.
new_host tickbind
( cd "$WORK/tickbind" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `release`-x\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings \
  && git branch 'release`-x' && git branch release-x )
tip="$(git -C "$WORK/tickbind-wt" rev-parse HEAD)"
if ( cd "$WORK/tickbind" && "$LAND" feat/loop --worktree "$WORK/tickbind-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "an interior backtick is kept, not stripped out of the value"
else
  bad "sinan-land failed on an interior backtick: $(cat "$WORK/err")"
fi
check "the branch the host wrote carried the merge" \
  sh -c "git -C '$WORK/tickbind' merge-base --is-ancestor $tip 'release\`-x'"
check "the backtick-stripped name did not carry the merge" \
  sh -c "! git -C '$WORK/tickbind' merge-base --is-ancestor $tip release-x"

# install.sh seeds .sinan/bindings.md with its two headings and no binding
# lines, so every host between install.sh and /sinan-setup is in this state:
# the file is there, it binds no default branch, and the resolution must walk
# on to origin/HEAD (here, the local main fallback) instead of stopping.
new_host seed
( cd "$WORK/seed" && mkdir -p .sinan \
  && printf '## Repository facts\n\n## sinan settings\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
tip="$(git -C "$WORK/seed-wt" rev-parse HEAD)"
if ( cd "$WORK/seed" && "$LAND" feat/loop --worktree "$WORK/seed-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a bindings.md with no Default branch line walks on to the git fallback"
else
  bad "sinan-land refused a bindings.md that binds no default branch: $(cat "$WORK/err")"
fi
check "the git fallback carried the merge" \
  sh -c "git -C '$WORK/seed' merge-base --is-ancestor $tip main"

# a NUL cannot name a branch, and it is the one byte a command substitution
# silently drops — the boundary sinan-land reads the binding through is one.
# Unrefused, sinan-land lands on the shortened name while sinan-preflight keeps
# the long one: two branches off one line, and the short one can exist.
new_host nulbind
( cd "$WORK/nulbind" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `dev\000el`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch devel )
tip="$(git -C "$WORK/nulbind-wt" rev-parse HEAD)"
land_refuses "a NUL byte in the binding is refused by name" \
  nulbind 'NUL byte' sole
check "the shortened name the substitution would leave carried nothing" \
  sh -c "! git -C '$WORK/nulbind' merge-base --is-ancestor $tip devel"

# a bindings.md that is a dangling symlink is a broken binding source, not an
# absent one: `-e` alone follows the link, finds nothing, and would walk past
# a binding the host plainly wrote onto whatever origin/HEAD names.
new_host dangle
( cd "$WORK/dangle" && mkdir -p .sinan \
  && ln -s no-such-bindings.md .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
before="$(git -C "$WORK/dangle" rev-parse main)"
land_refuses "a dangling bindings.md symlink stops, it does not fall through" \
  dangle 'could not be read' sole
check "the dangling-symlink stop merged nothing" \
  [ "$(git -C "$WORK/dangle" rev-parse main)" = "$before" ]

# a bindings.md the host cannot read is the same broken source an empty
# binding is — a mode, an ACL or an SELinux label, and the fall-through lands
# the work on the branch the host bound away from. Root can read a mode-000
# file, so the case says it is skipping rather than passing vacuously.
#
# The file is left UNTRACKED here, and that is load-bearing: chmod 000 on a
# tracked file changes its ctime, git can no longer hash it, and `git status
# --porcelain` reports ` M .sinan/bindings.md`. sinan-land would then stop at
# "the primary checkout has uncommitted changes" whatever the binding step
# did, and this case would prove nothing about the binding step. Untracked, the
# primary's own guard (`--untracked-files=no`) does not see it, so the stop
# below is the binding one or none at all — and a host that has not yet
# committed its bindings.md, or ignores .sinan/, is in exactly this state.
new_host unread
( cd "$WORK/unread" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git branch develop )
chmod 000 "$WORK/unread/.sinan/bindings.md"
if [[ -r "$WORK/unread/.sinan/bindings.md" ]]; then
  skip "an unreadable bindings.md stops — this user can read a mode-000 file (running as root)"
else
  check "the unreadable-bindings host is otherwise clean, so the stop is the binding's" \
    sh -c "[ -z \"\$(git -C '$WORK/unread' status --porcelain --untracked-files=no)\" ]"
  before="$(git -C "$WORK/unread" rev-parse main)"
  land_refuses "an unreadable bindings.md stops, it does not fall through to main" \
    unread 'could not be read' sole
  check "the unreadable-bindings stop merged nothing" \
    [ "$(git -C "$WORK/unread" rev-parse main)" = "$before" ]
fi
chmod 644 "$WORK/unread/.sinan/bindings.md"

# the same broken source one level up. A .sinan/ without its search bit
# fails the stat of everything inside it, so `-e` on the binding answers false
# for a file that is plainly there — ENOENT and EACCES are one answer to it.
# Read as absent, the run lands on whatever origin/HEAD names: reproduced at
# 576b87f, this branch's own tip before the fix, this host printed `landed
# feat/loop into main`, exit 0, and develop received nothing. `.sinan`
# itself stats fine, its own parent being searchable, which is what lets
# sinan-land tell the two apart one level up.
#
# Untracked for the reason the unread case above states, and skipped where the
# user can search a mode-000 directory for the reason it states too — the
# probe is the mirror of that one: a stat of the file inside.
new_host unsearch
( cd "$WORK/unsearch" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git branch develop )
chmod 000 "$WORK/unsearch/.sinan"
if [[ -e "$WORK/unsearch/.sinan/bindings.md" ]]; then
  skip "an unsearchable .sinan/ stops — this user can search a mode-000 directory (running as root)"
else
  check "the unsearchable-.sinan host is otherwise clean, so the stop is the binding's" \
    sh -c "[ -z \"\$(git -C '$WORK/unsearch' status --porcelain --untracked-files=no)\" ]"
  before="$(git -C "$WORK/unsearch" rev-parse main)"
  tip="$(git -C "$WORK/unsearch-wt" rev-parse HEAD)"
  land_refuses "an unsearchable .sinan/ stops, it does not fall through to main" \
    unsearch 'could not be read' sole
  check "the unsearchable-.sinan stop merged nothing into the git fallback" \
    [ "$(git -C "$WORK/unsearch" rev-parse main)" = "$before" ]
  check "the unsearchable-.sinan stop merged nothing into the bound branch either" \
    sh -c "! git -C '$WORK/unsearch' merge-base --is-ancestor $tip develop"
fi
chmod 755 "$WORK/unsearch/.sinan"

# sinan-land imports sinan_defs from its own directory, and an import caches
# bytecode beside the module unless the script sets sys.dont_write_bytecode =
# True. On a host that module sits in .sinan/bin/, the namespace install.sh
# owns, so the first landing would leave an untracked .sinan/bin/__pycache__/
# behind it. The run below uses a bin/ of its own, so what the assertion sees
# is this landing's doing and nothing else's.
mkdir -p "$WORK/cache-bin"
cp "$LAND" "$SRC/bin/sinan_defs.py" "$WORK/cache-bin/"
new_host cache
( cd "$WORK/cache" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
tip="$(git -C "$WORK/cache-wt" rev-parse HEAD)"
if ( cd "$WORK/cache" && "$WORK/cache-bin/sinan-land" feat/loop \
       --worktree "$WORK/cache-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "a landing from a bin/ of its own resolves the binding"
else
  bad "sinan-land failed from a copied bin/: $(cat "$WORK/err")"
fi
check "the binding carried the merge, so sinan_defs was really imported" \
  sh -c "git -C '$WORK/cache' merge-base --is-ancestor $tip develop"
check "the binding step wrote no __pycache__ beside sinan_defs.py" \
  [ ! -e "$WORK/cache-bin/__pycache__" ]

# the payload crosses the python3 boundary as UTF-8 bytes, not through the
# interpreter's text stream: that stream re-encodes with the interpreter's
# stdio codec, and a non-UTF-8 one mangles a non-ASCII bound name and dies
# outright on the em dash every sinan_defs refusal carries. PYTHONIOENCODING is
# what these cases set it with — a C locale does not, since PEP 538 coerces
# that to UTF-8 (`LC_ALL=C python3 -c 'import sys; print(sys.stdout.encoding)'`
# prints utf-8 on python3 3.12.3; it takes PYTHONUTF8=0 PYTHONCOERCECLOCALE=0
# beside it to print ascii), and a real *.ISO-8859-1 locale is not installed
# on every host that runs this suite.
UTF8_BRANCH="$(printf 'd\303\251ve')"
new_host enc
( cd "$WORK/enc" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `%s`\n' "$UTF8_BRANCH" > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch "$UTF8_BRANCH" )
tip="$(git -C "$WORK/enc-wt" rev-parse HEAD)"
if ( cd "$WORK/enc" && PYTHONIOENCODING=ascii "$LAND" feat/loop --worktree "$WORK/enc-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "an ASCII stdio encoding leaves the bound branch name alone"
else
  bad "sinan-land failed under PYTHONIOENCODING=ascii: $(cat "$WORK/err")"
fi
check "the non-ASCII name the host bound carried the merge" \
  sh -c "git -C '$WORK/enc' merge-base --is-ancestor $tip '$UTF8_BRANCH'"
check "the unbound main was left alone under an ASCII stdio encoding" \
  sh -c "! git -C '$WORK/enc' merge-base --is-ancestor $tip main"

new_host encstop
( cd "$WORK/encstop" && mkdir -p .sinan \
  && printf -- '- **Default branch:**\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
before="$(git -C "$WORK/encstop" rev-parse main)"
land_refuses "the em-dashed refusal crosses an ASCII stdio encoding intact" \
  encstop 'present but empty —' sole PYTHONIOENCODING=ascii
check "the refusal under an ASCII stdio encoding merged nothing" \
  [ "$(git -C "$WORK/encstop" rev-parse main)" = "$before" ]

# --- interpreter and sibling-module failure arms ------------------------------
# sinan-land is stdlib Python 3.11+ importing sinan_defs.py from its own
# directory (design decision 12, amended 2026-12-08). A missing sinan_defs.py,
# a missing python3 on PATH, or a python3 older than 3.11 must each fail closed
# before touching the repository or falling back to main.

# partial install: .sinan/bin/ shipped without sinan_defs.py.
mkdir -p "$WORK/partial-bin"
cp "$LAND" "$WORK/partial-bin/sinan-land"   # sinan_defs.py deliberately left out
new_host partial
( cd "$WORK/partial" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
before="$(git -C "$WORK/partial" rev-parse main)"
tip="$(git -C "$WORK/partial-wt" rev-parse HEAD)"
LAND_BIN="$WORK/partial-bin/sinan-land"
land_refuses "sinan_defs.py missing beside sinan-land is a named stop" \
  partial 'must ship whole' sole
LAND_BIN=""
check "the partial-install stop merged nothing into the git fallback" \
  [ "$(git -C "$WORK/partial" rev-parse main)" = "$before" ]
check "the partial-install stop merged nothing into the bound branch either" \
  sh -c "! git -C '$WORK/partial' merge-base --is-ancestor $tip develop"

# `127`: no python3 on PATH. The PATH here holds symlinks to the commands
# git and the test harness need and nothing else, so the interpreter is
# genuinely absent rather than shadowed by a shim.
SHIM_NOPY="$WORK/shim-nopy"; mkdir -p "$SHIM_NOPY"
for tool in git bash sh cat sed grep wc tr cut head tail diff cmp rm mv cp \
            chmod mkdir env sort ln dirname basename mktemp; do
  real="$(command -v "$tool" 2>/dev/null)" || continue
  [[ "$real" == /* ]] && ln -s "$real" "$SHIM_NOPY/$tool"
done
check "the no-python3 PATH really has no python3 on it" \
  sh -c "! PATH='$SHIM_NOPY' command -v python3 >/dev/null 2>&1"
new_host nopy
( cd "$WORK/nopy" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
before="$(git -C "$WORK/nopy" rev-parse main)"
tip="$(git -C "$WORK/nopy-wt" rev-parse HEAD)"
( cd "$WORK/nopy" && env PATH="$SHIM_NOPY" "$LAND" feat/loop --worktree "$WORK/nopy-wt" ) \
  >"$WORK/out" 2>"$WORK/err"; nopy_rc=$?
check "a host with no python3 fails closed with exit 127, not a fall-through" \
  sh -c "[ '$nopy_rc' -eq 127 ] && grep -qi 'python3' '$WORK/err'"
check "the no-python3 stop merged nothing into the git fallback" \
  [ "$(git -C "$WORK/nopy" rev-parse main)" = "$before" ]
check "the no-python3 stop merged nothing into the bound branch either" \
  sh -c "! git -C '$WORK/nopy' merge-base --is-ancestor $tip develop"

# `2`: a system python3 older than 3.11. Simulated via PYTHONPATH sitecustomize
# (matching tests/preflight.sh) so sinan-land's own top-level version guard
# actually executes and proves it refuses with exit 2.
SHIM_OLDPY="$WORK/shim-oldpy"; mkdir -p "$SHIM_OLDPY"
cat > "$SHIM_OLDPY/sitecustomize.py" <<'OLD310'
import sys
sys.version_info = (3, 10, 14, "final", 0)
OLD310
new_host oldpy
( cd "$WORK/oldpy" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
before="$(git -C "$WORK/oldpy" rev-parse main)"
tip="$(git -C "$WORK/oldpy-wt" rev-parse HEAD)"
( cd "$WORK/oldpy" && env PYTHONPATH="$SHIM_OLDPY" "$LAND" feat/loop --worktree "$WORK/oldpy-wt" ) \
  >"$WORK/out" 2>"$WORK/err"; oldpy_rc=$?
check "a python3 older than 3.11 executes sinan-land's version guard and exits 2" \
  sh -c "[ '$oldpy_rc' -eq 2 ] && grep -q '^sinan-land: .*older than 3.11' '$WORK/err'"
check "the old-python3 stop merged nothing into the git fallback" \
  [ "$(git -C "$WORK/oldpy" rev-parse main)" = "$before" ]
check "the old-python3 stop merged nothing into the bound branch either" \
  sh -c "! git -C '$WORK/oldpy' merge-base --is-ancestor $tip develop"

# the read failure crosses the boundary as bytes too, and its text is a path —
# whatever bytes the host's filesystem carries. Under an ASCII stdio codec a
# text-stream write of it dies, turning the named exit 5 into an exit 1 that
# reads here as a broken install, so the non-ASCII host directory is the point
# of this case: on an all-ASCII one the reverted write would survive.
ENCREAD="$(printf 'encread-d\303\251ve')"
new_host "$ENCREAD"
( cd "$WORK/$ENCREAD" && mkdir -p .sinan \
  && ln -s no-such-bindings.md .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
before="$(git -C "$WORK/$ENCREAD" rev-parse main)"
land_refuses "an unreadable bindings.md names its path under an ASCII stdio encoding" \
  "$ENCREAD" "$ENCREAD/.*could not be read" sole PYTHONIOENCODING=ascii
check "the ASCII-encoded read failure merged nothing" \
  [ "$(git -C "$WORK/$ENCREAD" rev-parse main)" = "$before" ]

new_host over
( cd "$WORK/over" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch develop )
tip="$(git -C "$WORK/over-wt" rev-parse HEAD)"
check "--default-branch outranks the binding" \
  sh -c "( cd '$WORK/over' && '$LAND' feat/loop --worktree '$WORK/over-wt' --default-branch main ) >/dev/null 2>&1 \
    && git -C '$WORK/over' merge-base --is-ancestor $tip main"

# the branch the checkout was on is the user's state exactly as its uncommitted
# files are: a stop must not leave the user somewhere else
new_host head
( cd "$WORK/head" && echo mainline > file.txt && git commit -qam mainline \
  && git switch -q -c users-own-work )
check "a stopped landing restores the branch the checkout was on" \
  sh -c "! ( cd '$WORK/head' && '$LAND' feat/loop --worktree '$WORK/head-wt' ) >/dev/null 2>&1; \
    [ \"\$(git -C '$WORK/head' branch --show-current)\" = users-own-work ]"

# an unreadable --message-file is an argument error, before anything is touched
new_host msg
before="$(git -C "$WORK/msg" rev-parse main)"
( cd "$WORK/msg" && "$LAND" feat/loop --worktree "$WORK/msg-wt" --message-file "$WORK/no-such-verdict" ) \
  >/dev/null 2>"$WORK/err"
status=$?
check "an unreadable --message-file exits 2" [ "$status" = 2 ]
check "the unreadable --message-file was named" \
  grep -q 'message file is not a readable file' "$WORK/err"
check "nothing was merged for an unreadable --message-file" \
  [ "$(git -C "$WORK/msg" rev-parse main)" = "$before" ]

check "wrong arity is a usage error" sh -c "! '$LAND' >/dev/null 2>&1"

# an empty option value is flag-absent to every downstream [[ -n … ]] gate —
# an unset caller variable must be an argument error, never a mode change
check "an empty option value is an argument error" \
  sh -c "( cd '$WORK/msg' && '$LAND' feat/loop --worktree '' ) >/dev/null 2>&1; [ \$? = 2 ]"
check "an empty --message-file value is an argument error" \
  sh -c "( cd '$WORK/msg' && '$LAND' feat/loop --message-file '' ) >/dev/null 2>&1; [ \$? = 2 ]"

# --worktree must name the worktree of the branch being landed: `git worktree
# remove` takes any path, and the wrong one is an innocent worktree removed
# wholesale — refused before anything is merged
new_host wrong
( cd "$WORK/wrong" && git worktree add -q -b feat/other "$WORK/wrong-other" )
before="$(git -C "$WORK/wrong" rev-parse main)"
check "a --worktree holding another branch is refused" \
  sh -c "! ( cd '$WORK/wrong' && '$LAND' feat/loop --worktree '$WORK/wrong-other' ) 2>'$WORK/err' \
    && grep -q 'holds feat/other, not feat/loop' '$WORK/err'"
check "the innocent worktree survived, registration and all" \
  sh -c "[ -d '$WORK/wrong-other' ] && git -C '$WORK/wrong' worktree list --porcelain | grep -q 'wrong-other'"
check "the wrong-worktree stop merged nothing" \
  [ "$(git -C "$WORK/wrong" rev-parse main)" = "$before" ]

# a worktree-registry read that fails must stop the run — fail() inside a
# command substitution exits only the subshell, and a transient porcelain
# failure reading as "unregistered" is how an innocent worktree gets removed
mkdir -p "$WORK/shim"
REAL_GIT="$(command -v git)"
printf '#!/bin/sh\nif [ "$1" = worktree ] && [ "$2" = list ]; then\n  echo "fatal: injected registry failure" >&2\n  exit 129\nfi\nexec "%s" "$@"\n' \
  "$REAL_GIT" > "$WORK/shim/git"
chmod +x "$WORK/shim/git"
new_host reg
before="$(git -C "$WORK/reg" rev-parse main)"
check "a failed registry read is a stop, not an unregistered worktree" \
  sh -c "! ( cd '$WORK/reg' && PATH='$WORK/shim':\"\$PATH\" '$LAND' feat/loop --worktree '$WORK/reg-wt' ) 2>'$WORK/err' \
    && grep -q 'cannot read the worktree registry' '$WORK/err'"
check "the registry-failure stop merged nothing" \
  [ "$(git -C "$WORK/reg" rev-parse main)" = "$before" ]
check "the registry-failure stop removed nothing" [ -d "$WORK/reg-wt" ]

# a rebase of the branch in progress: the worktree reports detached, so no
# holder guard can see it — merging or deleting a branch mid-rewrite is
# refused by the rebase state git itself records
new_host rb
( cd "$WORK/rb" && echo mainline > file.txt && git commit -qam mainline )
( cd "$WORK/rb-wt" && git rebase -q main ) >/dev/null 2>&1
before="$(git -C "$WORK/rb" rev-parse main)"
check "a rebase of the branch in progress is refused" \
  sh -c "! ( cd '$WORK/rb' && '$LAND' feat/loop ) 2>'$WORK/err' \
    && grep -q 'rebase of feat/loop is in progress' '$WORK/err'"
check "the mid-rebase stop merged nothing" \
  [ "$(git -C "$WORK/rb" rev-parse main)" = "$before" ]
check "the rebase state was left for the user to finish or abort" \
  sh -c "ls -d '$WORK'/rb/.git/worktrees/*/rebase-* >/dev/null 2>&1"

# a verdict file inside the worktree the cleanup will remove: the removal
# would refuse after the merge already landed — refused before the merge
new_host mfwt
echo MERGEABLE > "$WORK/mfwt-wt/verdict.md"
before="$(git -C "$WORK/mfwt" rev-parse main)"
check "a verdict file inside the worktree is refused before the merge" \
  sh -c "! ( cd '$WORK/mfwt' && '$LAND' feat/loop --worktree '$WORK/mfwt-wt' --message-file '$WORK/mfwt-wt/verdict.md' ) 2>'$WORK/err' \
    && grep -q 'inside the worktree' '$WORK/err'"
check "the contained-verdict stop merged nothing" \
  [ "$(git -C "$WORK/mfwt" rev-parse main)" = "$before" ]

# the same containment without --worktree: the flag is optional, and the
# flagless form must not merge first and then strand the instructed cleanup
# re-run on the removal the verdict file refuses
new_host mfnf
echo MERGEABLE > "$WORK/mfnf-wt/verdict.md"
before="$(git -C "$WORK/mfnf" rev-parse main)"
check "a verdict inside the branch's worktree is refused without --worktree" \
  sh -c "! ( cd '$WORK/mfnf' && '$LAND' feat/loop --message-file '$WORK/mfnf-wt/verdict.md' ) 2>'$WORK/err' \
    && grep -q 'inside the worktree' '$WORK/err'"
check "the flagless contained-verdict stop merged nothing" \
  [ "$(git -C "$WORK/mfnf" rev-parse main)" = "$before" ]

# uncommitted or untracked state in the loop's worktree is refused before the
# merge: discovered after, `git worktree remove` refuses and strands the
# cleanup with the merge already landed
new_host dw
echo scratch > "$WORK/dw-wt/scratch.tmp"
before="$(git -C "$WORK/dw" rev-parse main)"
check "a dirty loop worktree is refused before the merge" \
  sh -c "! ( cd '$WORK/dw' && '$LAND' feat/loop --worktree '$WORK/dw-wt' ) 2>'$WORK/err' \
    && grep -q 'uncommitted or untracked state' '$WORK/err'"
check "the dirty-worktree stop merged nothing" \
  [ "$(git -C "$WORK/dw" rev-parse main)" = "$before" ]

# a tree git could not look at is not a clean tree. `git status --porcelain`
# reports a path it cannot open on stderr and still exits 0 with an empty
# record, so a guard reading only the output calls an unreadable checkout
# clean and merges over uncommitted changes it never saw. Both guards read
# through sinan-land's read_status_record, so both are staged below.
#
# The staging is checked, never assumed: as root, and on a filesystem that
# does not enforce the mode, `chmod 000` makes nothing unreadable and the case
# would pass over a git that saw everything. The probe is git's own answer —
# empty record, something on stderr, exit 0 — and a host that cannot produce
# it skips loudly instead.
eacces_staged() {  # $1: the checkout; rest: the flags its own guard passes
  local dir="$1" out status=0
  shift
  # The flags are the guard's, not a convenience: the worktree guard reads
  # untracked state and the primary's does not, so a probe asking a different
  # question than the guard proves a different state than the case is about.
  out="$( cd "$dir" && git status --porcelain "$@" 2>"$WORK/eacces-err" )" \
    || status=$?
  (( status == 0 )) && [[ -z "$out" ]] && [[ -s "$WORK/eacces-err" ]]
}
unreadable_reason='chmod 000 does not bite here — running as root, or a filesystem that ignores the mode'

new_host eacp
mkdir "$WORK/eacp/sub" && echo base > "$WORK/eacp/sub/f.txt"
( cd "$WORK/eacp" && git add -A && git commit -qm sub ) >/dev/null \
  || bad "could not stage the eacp fixture"
printf 'MODIFIED\n' > "$WORK/eacp/sub/f.txt"
chmod 000 "$WORK/eacp/sub"
before="$(git -C "$WORK/eacp" rev-parse main)"
if eacces_staged "$WORK/eacp" --untracked-files=no; then
  land_refuses "an unreadable primary checkout is refused, not read as clean" \
    eacp 'git status could not read' sole
  check "the unreadable-primary stop merged nothing" \
    [ "$(git -C "$WORK/eacp" rev-parse main)" = "$before" ]
else
  skip "an unreadable primary checkout — $unreadable_reason"
fi
chmod 755 "$WORK/eacp/sub"

new_host eacw
mkdir "$WORK/eacw-wt/sub" && echo base > "$WORK/eacw-wt/sub/f.txt"
( cd "$WORK/eacw-wt" && git add -A && git commit -qm sub ) >/dev/null \
  || bad "could not stage the eacw fixture"
printf 'MODIFIED\n' > "$WORK/eacw-wt/sub/f.txt"
chmod 000 "$WORK/eacw-wt/sub"
before="$(git -C "$WORK/eacw" rev-parse main)"
if eacces_staged "$WORK/eacw-wt"; then
  land_refuses "an unreadable loop worktree is refused, not read as removable" \
    eacw 'git status could not read' sole
  check "the unreadable-worktree stop merged nothing" \
    [ "$(git -C "$WORK/eacw" rev-parse main)" = "$before" ]
else
  skip "an unreadable loop worktree — $unreadable_reason"
fi
chmod 755 "$WORK/eacw-wt/sub"

# the same defect one level down, where the path on the line cannot be the key
# to it: perror writes `ce->name`, and inside a submodule that name is
# relative to the submodule — `sub/f.txt` is nothing the superproject has, in
# its worktree or in its index, while the superproject's own record for the
# submodule (` M mod` with the directory readable) is gone. The reason is what
# says git could not look. (`protocol.file.allow`: git refuses a local-path
# submodule clone without it.)
new_host eacs
if ( set -e
     cd "$WORK" && git init -q eacs-sub && cd eacs-sub
     git symbolic-ref HEAD refs/heads/main
     git config user.email sinan@example.invalid
     git config user.name  sinan-land
     mkdir sub && echo base > sub/f.txt && git add -A && git commit -qm base
     cd "$WORK/eacs"
     git -c protocol.file.allow=always submodule add -q "$WORK/eacs-sub" mod
     git commit -qm addsub ) >/dev/null 2>&1; then
  printf 'MODIFIED\n' > "$WORK/eacs/mod/sub/f.txt"
  chmod 000 "$WORK/eacs/mod/sub"
  before="$(git -C "$WORK/eacs" rev-parse main)"
  if eacces_staged "$WORK/eacs" --untracked-files=no; then
    land_refuses "an unreadable path inside a submodule is refused too" \
      eacs 'git status could not read' sole
    check "the submodule stop quotes the submodule-relative line git wrote" \
      grep -q 'sub/f.txt: Permission denied' "$WORK/err"
    check "the unreadable-submodule stop merged nothing" \
      [ "$(git -C "$WORK/eacs" rev-parse main)" = "$before" ]
  else
    skip "an unreadable path inside a submodule — $unreadable_reason"
  fi
  chmod 755 "$WORK/eacs/mod/sub"
else
  skip "an unreadable path inside a submodule — this host would not build one"
fi

# and one level up from that, the state git reports nothing at all about: a
# submodule whose *root* git cannot enter is skipped in silence, so the
# superproject's own ` M mod` for it disappears and no classifier of git's
# stderr can reach it. sinan-land's second observer is the index — the gitlinks
# it names, probed for the search bit git needs to enter one. Five of its
# decisions are pinned by a fixture each: this one and eacx for the bit it
# tests, eacc for the direction it must not over-refuse in, eacq for the `-z`
# that keeps a c-quoted name out of the probe, eact for where a record's path
# starts and for the backslash the rendering escapes first, eacd for the
# directory test that keeps the probe off the states git records itself. The
# probe's own `160000` test is a decision no fixture here pins: `-d` follows
# symlinks, so without it a tracked symlink to a directory that cannot be
# entered is refused as a submodule root, and a tracked path replaced on disk
# by such a directory draws that note beside git's own ` D`. Both are trees
# git answered for; the fixtures here make submodule roots unenterable, not
# symlink targets.
#
# The signature is not eacces_staged's and cannot share its probe: empty
# record, empty stderr, exit 0, where that one requires something on stderr.
# The control is the same status with the root still enterable, which must
# print ` M mod` first.
srs_out="" srs_status=0
submodule_root_silent() {  # $1: the checkout, read with the primary guard's flags
  local dir="$1"
  srs_status=0
  srs_out="$( cd "$dir" && git status --porcelain --untracked-files=no 2>"$WORK/eacces-err" )" \
    || srs_status=$?
  (( srs_status == 0 )) && [[ -z "$srs_out" ]] && [[ ! -s "$WORK/eacces-err" ]]
}
# A host can fail to stage that signature for three different reasons, and they
# are three different repairs, so the skip names the one this run actually saw
# — one branch per conjunct above, tested in that order, which is why the exit
# status is kept rather than discarded: a status that failed writes a
# diagnostic too, so a stderr-first test would report every failure as
# chatter and never reach the failure itself.
silent_reason() {
  if (( srs_status != 0 )); then
    printf '%s' 'git status itself failed here'
  elif [[ -n "$srs_out" ]]; then
    printf '%s' 'the mode does not bite here — running as root, or a filesystem that ignores it'
  else  # the only conjunct left: git wrote to stderr. An unreadable
        # core.excludesFile is one such host, the class the excl and noisy
        # cases stage, where the mode did bite and the record did go empty.
    printf '%s' 'git writes to stderr on every status here, so an empty record with an empty stderr cannot be staged'
  fi
}
# a superproject at $WORK/<name> carrying one submodule at `mod`, cloned from a
# fresh repo with a single tracked f.txt, everything committed and clean; 1
# where this host will not build one. (`protocol.file.allow`: git refuses a
# local-path submodule clone without it.)
add_submodule() {  # $1: a host name new_host has already built
  local name="$1"
  ( set -e
    cd "$WORK" && git init -q "$name-sub" && cd "$name-sub"
    git symbolic-ref HEAD refs/heads/main
    git config user.email sinan@example.invalid
    git config user.name  sinan-land
    echo base > f.txt && git add -A && git commit -qm base
    cd "$WORK/$name"
    git -c protocol.file.allow=always submodule add -q "$WORK/$name-sub" mod
    git commit -qm addsub ) >/dev/null 2>&1
}

new_host eacr
if add_submodule eacr; then
  printf 'MODIFIED\n' > "$WORK/eacr/mod/f.txt"
  control="$( cd "$WORK/eacr" && git status --porcelain --untracked-files=no 2>/dev/null )"
  chmod 000 "$WORK/eacr/mod"
  before="$(git -C "$WORK/eacr" rev-parse main)"
  if [[ "$control" != *' M mod'* ]]; then
    skip "an unreadable submodule root — the readable control never printed ' M mod', so a modified submodule is not what this host staged"
  elif ! submodule_root_silent "$WORK/eacr"; then
    skip "an unreadable submodule root — $(silent_reason)"
  else
    land_refuses "an unreadable submodule root is refused, not read as clean" \
      eacr 'git status could not read' sole
    check "the silent-submodule stop names the root the index gave it" \
      grep -q 'the submodule root mod cannot be entered' "$WORK/err"
    check "the unreadable-submodule-root stop merged nothing" \
      [ "$(git -C "$WORK/eacr" rev-parse main)" = "$before" ]
  fi
  chmod 755 "$WORK/eacr/mod"
else
  skip "an unreadable submodule root — this host would not build a submodule"
fi

# the same silence one bit finer, and the bit is the whole point: measured on
# git 2.55, a modified submodule prints ` M mod` at 100, 111, 300, 700 and 755
# and nothing at all — neither stream, exit 0 — at 000, 200, 400, 444 and 600,
# so the blindness tracks the search bit and not readability. A root at 400
# opens and still cannot be entered, and a probe asking whether it is readable
# lands over exactly this tree.
new_host eacx
if add_submodule eacx; then
  printf 'MODIFIED\n' > "$WORK/eacx/mod/f.txt"
  control="$( cd "$WORK/eacx" && git status --porcelain --untracked-files=no 2>/dev/null )"
  chmod 400 "$WORK/eacx/mod"
  before="$(git -C "$WORK/eacx" rev-parse main)"
  if [[ "$control" != *' M mod'* ]]; then
    skip "a submodule root that opens but cannot be entered — the readable control never printed ' M mod', so a modified submodule is not what this host staged"
  elif ! submodule_root_silent "$WORK/eacx"; then
    skip "a submodule root that opens but cannot be entered — $(silent_reason)"
  else
    land_refuses "a submodule root that opens but cannot be entered is refused too" \
      eacx 'git status could not read' sole
    check "the unsearchable-root stop says what was seen, not that the root was unreadable" \
      grep -q 'the submodule root mod cannot be entered' "$WORK/err"
    check "the unsearchable-root stop merged nothing" \
      [ "$(git -C "$WORK/eacx" rev-parse main)" = "$before" ]
  fi
  chmod 755 "$WORK/eacx/mod"
else
  skip "a submodule root that opens but cannot be entered — this host would not build a submodule"
fi

# the direction no refusal fixture can prove, and the one this observer was
# shipped erring in: a root at 111 cannot be listed and git enters it and
# reports on the submodule in full — staged here by watching ` M mod` survive
# the chmod — so a clean submodule behind one is a clean tree and the landing
# must go through. A probe that asked for readability too would refuse it.
new_host eacc
if add_submodule eacc; then
  printf 'MODIFIED\n' > "$WORK/eacc/mod/f.txt"
  chmod 111 "$WORK/eacc/mod"
  seen="$( cd "$WORK/eacc" && git status --porcelain --untracked-files=no 2>/dev/null )"
  chmod 700 "$WORK/eacc/mod"
  git -C "$WORK/eacc/mod" checkout -q -- f.txt
  chmod 111 "$WORK/eacc/mod"
  if [[ -r "$WORK/eacc/mod" ]]; then
    skip "a clean submodule behind a root git read in full — the mode does not bite here — running as root, or a filesystem that ignores it"
  elif [[ "$seen" != *' M mod'* ]]; then
    skip "a clean submodule behind a root git read in full — git did not read through a root at 111 on this host"
  # git's record, with stderr apart — as the `seen` read above already takes
  # it. Folded in with 2>&1, a host that warns on every status (an unreadable
  # core.excludesFile is one, the class the excl case stages) reads its own
  # warning as a record and skips claiming a clean tree was dirty, taking
  # mutation 203's only killer with it.
  elif [[ -n "$( cd "$WORK/eacc" && git status --porcelain --untracked-files=no 2>/dev/null )" ]]; then
    skip "a clean submodule behind a root git read in full — the restored submodule did not read back clean here"
  else
    if ( cd "$WORK/eacc" && "$LAND" feat/loop --worktree "$WORK/eacc-wt" ) \
         >"$WORK/out" 2>"$WORK/err"; then
      ok "a clean submodule behind a root git read in full still lands"
    else
      bad "a root git read in full was refused: $(cat "$WORK/err")"
    fi
    check "the clean-submodule landing merged and cleaned up" \
      sh -c "grep -q 'landed feat/loop into main' '$WORK/out' \
        && ! git -C '$WORK/eacc' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
  fi
  chmod 755 "$WORK/eacc/mod"
else
  skip "a clean submodule behind a root git read in full — this host would not build a submodule"
fi

# the third decision: the listing is read NUL-delimited, because a path the
# index can name is not bounded to one line either. `git update-index
# --cacheinfo` stages a gitlink called `sub<LF>mod` — `git submodule add`
# will not, the name is a config key — and `git ls-files` without -z c-quotes
# it, which the probe's `-d` test then misses. The refusal itself is the other
# half: land_refuses' `sole` shape fails if the raw name splits it in two.
new_host eacq
nl_mod="$(printf 'sub\nmod')"
if ( set -e
     cd "$WORK" && git init -q eacq-sub && cd eacq-sub
     git symbolic-ref HEAD refs/heads/main
     git config user.email sinan@example.invalid
     git config user.name  sinan-land
     echo base > f.txt && git add -A && git commit -qm base
     cd "$WORK/eacq"
     git clone -q "$WORK/eacq-sub" "$nl_mod"
     git update-index --add \
       --cacheinfo "160000,$(git -C "$WORK/eacq-sub" rev-parse HEAD),$nl_mod"
     git commit -qm addnlsub ) >/dev/null 2>&1; then
  printf 'MODIFIED\n' > "$WORK/eacq/$nl_mod/f.txt"
  control="$( cd "$WORK/eacq" && git status --porcelain --untracked-files=no 2>/dev/null )"
  chmod 000 "$WORK/eacq/$nl_mod"
  before="$(git -C "$WORK/eacq" rev-parse main)"
  if [[ "$control" != *'M "sub\nmod"'* ]]; then
    skip "a gitlink whose name holds a newline — the readable control never printed it modified, so that is not what this host staged"
  elif ! submodule_root_silent "$WORK/eacq"; then
    skip "a gitlink whose name holds a newline — $(silent_reason)"
  else
    land_refuses "a gitlink whose name holds a newline is refused, on one line" \
      eacq 'git status could not read' sole
    check "the stop renders the newline instead of carrying it" \
      grep -q 'the submodule root sub\\nmod cannot be entered' "$WORK/err"
    check "the newline-gitlink stop merged nothing" \
      [ "$(git -C "$WORK/eacq" rev-parse main)" = "$before" ]
  fi
  chmod 755 "$WORK/eacq/$nl_mod"
else
  skip "a gitlink whose name holds a newline — this host would not stage one"
fi

# two more decisions in one name, `subB\<TAB>modB` — a backslash, then a tab.
# The record `git ls-files --stage` writes is `<mode> <sha> <stage><TAB><path>`,
# so the path begins at the *first* tab: taking it from the last would leave
# `modB`, a directory that is not there, and the root at 000 under it would
# land. And rendering has to escape the backslash the name carries before it
# introduces any of its own, or the two are the same byte on the line and
# `subB\tmodB` — backslash, t — reads back as this name. git's own porcelain
# quotes it ` M "subB\\\tmodB"`, which is the shape the stop is held to.
new_host eact
tb_mod="$(printf 'subB\\\tmodB')"
if ( set -e
     cd "$WORK" && git init -q eact-sub && cd eact-sub
     git symbolic-ref HEAD refs/heads/main
     git config user.email sinan@example.invalid
     git config user.name  sinan-land
     echo base > f.txt && git add -A && git commit -qm base
     cd "$WORK/eact"
     git clone -q "$WORK/eact-sub" "$tb_mod"
     git update-index --add \
       --cacheinfo "160000,$(git -C "$WORK/eact-sub" rev-parse HEAD),$tb_mod"
     git commit -qm addtbsub ) >/dev/null 2>&1; then
  printf 'MODIFIED\n' > "$WORK/eact/$tb_mod/f.txt"
  control="$( cd "$WORK/eact" && git status --porcelain --untracked-files=no 2>/dev/null )"
  chmod 000 "$WORK/eact/$tb_mod"
  before="$(git -C "$WORK/eact" rev-parse main)"
  if [[ "$control" != *'M "subB\\\tmodB"'* ]]; then
    skip "a gitlink whose name holds a tab and a backslash — the readable control never printed it modified, so that is not what this host staged"
  elif ! submodule_root_silent "$WORK/eact"; then
    skip "a gitlink whose name holds a tab and a backslash — $(silent_reason)"
  else
    land_refuses "a gitlink whose name holds a tab and a backslash is refused, on one line" \
      eact 'git status could not read' sole
    check "the stop takes the path from the record's first tab and escapes the backslash" \
      grep -qF 'the submodule root subB\\\tmodB cannot be entered' "$WORK/err"
    check "the tab-and-backslash stop merged nothing" \
      [ "$(git -C "$WORK/eact" rev-parse main)" = "$before" ]
  fi
  chmod 755 "$WORK/eact/$tb_mod"
else
  skip "a gitlink whose name holds a tab and a backslash — this host would not stage one"
fi

# and the decision that keeps the probe off the states git records itself:
# only a gitlink standing as a directory is probed. Remove the submodule's
# directory and git writes ` D mod` — its own record of that same fact — so
# the ordinary dirty stop is the whole answer. A probe reaching an absent
# directory would mint "could not read all of" beside it, and land_refuses'
# `sole` shape is what says one line, not two.
new_host eacd
if add_submodule eacd; then
  rm -rf "$WORK/eacd/mod"
  control="$( cd "$WORK/eacd" && git status --porcelain --untracked-files=no 2>/dev/null )"
  before="$(git -C "$WORK/eacd" rev-parse main)"
  if [[ "$control" != *' D mod'* ]]; then
    skip "a submodule directory that is simply gone — git did not record it deleted on this host"
  else
    land_refuses "a submodule directory that is simply gone is git's own record, and only that" \
      eacd 'has uncommitted changes' sole
    check "the removed-submodule stop merged nothing" \
      [ "$(git -C "$WORK/eacd" rev-parse main)" = "$before" ]
  fi
else
  skip "a submodule directory that is simply gone — this host would not build a submodule"
fi

# and the shape where one record is not one line: perror writes the raw name,
# so a tracked path holding a newline arrives split in two — `sub/a`, then
# `b.txt: Permission denied`. The half that says git could not look is the
# second, which makes this the state a guard classifying only the first line
# lands over.
new_host eacn
nl_path="$WORK/eacn/sub/$(printf 'a\nb.txt')"
mkdir "$WORK/eacn/sub"
if echo base > "$nl_path" 2>/dev/null \
   && ( cd "$WORK/eacn" && git add -A && git commit -qm sub ) >/dev/null 2>&1; then
  printf 'MODIFIED\n' > "$nl_path"
  chmod 000 "$WORK/eacn/sub"
  before="$(git -C "$WORK/eacn" rev-parse main)"
  if eacces_staged "$WORK/eacn" --untracked-files=no; then
    land_refuses "a record split across two lines by a newline in the path is refused" \
      eacn 'git status could not read' sole
    check "the split record's second line is the one named" \
      grep -q 'b.txt: Permission denied' "$WORK/err"
    check "the newline-path stop merged nothing" \
      [ "$(git -C "$WORK/eacn" rev-parse main)" = "$before" ]
  else
    skip "a tracked path holding a newline — $unreadable_reason"
  fi
  chmod 755 "$WORK/eacn/sub"
else
  skip "a tracked path holding a newline — this host would not commit one"
fi

# the other reason, and no chmod in it: a tracked path behind a symlink loop
# is a path git could not look at on a host running as root too. The fsmonitor
# hook staged beside it puts a benign line *ahead* of the fatal one — the
# realistic host, and the second state a first-line-only guard lands over.
new_host eacl
mkdir "$WORK/eacl/sub" && echo base > "$WORK/eacl/sub/f.txt"
( cd "$WORK/eacl" && git add -A && git commit -qm sub ) >/dev/null \
  || bad "could not stage the eacl fixture"
printf '#!/bin/sh\necho "open2: exec of watchman -j --no-pretty failed at hook line 39." >&2\nexit 1\n' \
  > "$WORK/eacl/fsmonitor-hook"
chmod +x "$WORK/eacl/fsmonitor-hook"
git -C "$WORK/eacl" config core.fsmonitor "$WORK/eacl/fsmonitor-hook"
rm -rf "$WORK/eacl/sub" && ln -s sub "$WORK/eacl/sub"
before="$(git -C "$WORK/eacl" rev-parse main)"
if eacces_staged "$WORK/eacl" --untracked-files=no \
   && grep -q 'Too many levels of symbolic links' "$WORK/eacces-err" \
   && [[ "$(head -1 "$WORK/eacces-err")" != *'Too many levels of symbolic links'* ]]; then
  land_refuses "a tracked path behind a symlink loop is refused, past a benign line" \
    eacl 'git status could not read' sole
  check "the symlink-loop stop names the reason, not the hook's chatter" \
    grep -q 'Too many levels of symbolic links' "$WORK/err"
  check "the symlink-loop stop merged nothing" \
    [ "$(git -C "$WORK/eacl" rev-parse main)" = "$before" ]
else
  skip "a tracked path behind a symlink loop, with a benign line ahead of it — this host staged no loop, or no line ahead of it"
fi

# the untracked scan's own message, and the only guard that can decide on it:
# the primary's status passes --untracked-files=no, so a directory holding
# nothing but untracked files is the worktree guard's business alone. Read as
# clean, the merge lands and the run then strands on a `git worktree remove`
# that refuses the state nobody saw.
new_host eacu
mkdir "$WORK/eacu-wt/junk" && echo scratch > "$WORK/eacu-wt/junk/x.txt"
chmod 000 "$WORK/eacu-wt/junk"
before="$(git -C "$WORK/eacu" rev-parse main)"
if eacces_staged "$WORK/eacu-wt" \
   && grep -q "^warning: could not open directory " "$WORK/eacces-err"; then
  land_refuses "a worktree directory git could not open is refused, not read as removable" \
    eacu 'git status could not read' sole
  check "the untracked-scan stop names git's own warning" \
    grep -q 'could not open directory' "$WORK/err"
  check "the unopenable-directory stop merged nothing" \
    [ "$(git -C "$WORK/eacu" rev-parse main)" = "$before" ]
else
  skip "a worktree directory git could not open — $unreadable_reason"
fi
chmod 755 "$WORK/eacu-wt/junk"

# the prefix decides a git-prefixed line, never its tail: an unreadable
# core.excludesFile warns `warning: unable to access '<file>': Permission
# denied` — git's own diagnostic, ending in the very strerror reason that
# stops a run when an unprefixed path carries it, about a tree git went on to
# answer for in full. It lands.
new_host excl
printf 'ignored\n' > "$WORK/excl/exclude-file"
chmod 000 "$WORK/excl/exclude-file"
git -C "$WORK/excl" config core.excludesFile "$WORK/excl/exclude-file"
if ( cd "$WORK/excl" && git status --porcelain --untracked-files=no 2>"$WORK/excl-err" ) >/dev/null \
   && grep -q "^warning: unable to access .*: Permission denied$" "$WORK/excl-err"; then
  if ( cd "$WORK/excl" && "$LAND" feat/loop --worktree "$WORK/excl-wt" ) >"$WORK/out" 2>"$WORK/err"; then
    ok "a git warning ending in a strerror reason is still git's own, and lands"
  else
    bad "an unreadable core.excludesFile refused a tree git answered for in full: $(cat "$WORK/err")"
  fi
  check "the unreadable-excludes landing merged and cleaned up" \
    sh -c "grep -q 'landed feat/loop into main' '$WORK/out' \
      && ! git -C '$WORK/excl' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
else
  skip "an unreadable core.excludesFile — $unreadable_reason"
fi
chmod 644 "$WORK/excl/exclude-file"

# the same rule for the second of that arm's three prefixes. `fatal:` is git's
# word for a hook it could not exec, and a core.fsmonitor it cannot exec is
# not a tree it could not read: git says so, exits 0, and answers the
# porcelain in full. Without the `fatal:*` alternative that line falls through
# to the reason arm — the strerror tail is the whole tail — and a clean
# checkout is refused. No chmod is in this one: the hook path is a symlink
# loop, which is ELOOP for root too.
new_host fatx
ln -s hookloop "$WORK/fatx/hookloop"
git -C "$WORK/fatx" config core.fsmonitor "$WORK/fatx/hookloop"
if ( cd "$WORK/fatx" && git status --porcelain --untracked-files=no 2>"$WORK/fatx-err" ) >/dev/null \
   && grep -q "^fatal: cannot exec .*: Too many levels of symbolic links$" "$WORK/fatx-err"; then
  if ( cd "$WORK/fatx" && "$LAND" feat/loop --worktree "$WORK/fatx-wt" ) >"$WORK/out" 2>"$WORK/err"; then
    ok "a git fatal about a hook it could not exec is still git's own, and lands"
  else
    bad "an unexecutable fsmonitor hook refused a tree git answered for in full: $(cat "$WORK/err")"
  fi
  check "the unexecutable-hook landing merged and cleaned up" \
    sh -c "grep -q 'landed feat/loop into main' '$WORK/out' \
      && ! git -C '$WORK/fatx' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
else
  skip "a git fatal about a hook it could not exec — this git spawned no fsmonitor hook, or said something else about it"
fi

# and the third prefix, pinned on the shape rather than on a diagnostic of
# git's own: git's stderr carries whatever the helpers git spawns write there,
# and the fsmonitor hook staged here writes a line in git's error shape that
# ends in a strerror reason. The prefix arm lands it; the reason arm below
# would refuse it. Deleting `error:*` is deleting that landing — a clean
# checkout refused over a helper's chatter, the direction the classifier's
# header rejects.
new_host errx
printf '#!/bin/sh\necho "error: watchman: unable to open '"'"'/run/watchman/sock'"'"': Permission denied" >&2\nexit 1\n' \
  > "$WORK/errx/fsmonitor-hook"
chmod +x "$WORK/errx/fsmonitor-hook"
git -C "$WORK/errx" config core.fsmonitor "$WORK/errx/fsmonitor-hook"
if ( cd "$WORK/errx" && git status --porcelain --untracked-files=no 2>"$WORK/errx-err" ) >/dev/null \
   && grep -q "^error: .*: Permission denied$" "$WORK/errx-err"; then
  if ( cd "$WORK/errx" && "$LAND" feat/loop --worktree "$WORK/errx-wt" ) >"$WORK/out" 2>"$WORK/err"; then
    ok "a line in git's error shape ending in a strerror reason lands"
  else
    bad "a helper's error-shaped line refused a tree git answered for in full: $(cat "$WORK/err")"
  fi
  check "the error-shaped-chatter landing merged and cleaned up" \
    sh -c "grep -q 'landed feat/loop into main' '$WORK/out' \
      && ! git -C '$WORK/errx' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
else
  skip "a line in git's error shape on git status' stderr — this git ran no fsmonitor hook, or swallowed what it wrote"
fi

# LC_ALL=C on the guard's own status call is load-bearing: the untracked-scan
# warning is two translated pieces, not one — git's own text from git's
# catalog, and the strerror reason it ends in from libc's — and only a line
# with both translated matches neither arm of unreadable_line. Translating
# git's half alone is a different state, not a weaker one: the line still ends
# in `: Permission denied`, the reason arm still stops the run, and a build
# with the LC_ALL=C deleted answers exactly as the shipped one does, so
# nothing staged that way could tell them apart. The probe below therefore
# gates on both halves, and each skip names which half this host did not
# translate.
#
# That gate is also why no tests/mutation.sh mutant deletes lc_all_c=True: this
# is the only case in this file that would kill one — removing lc_all_c=True
# leaves tests/land.sh green wherever this case skips — and a mutant must die
# on every host the gate runs on, while a catalog is not something every host has.
new_host loc
mkdir "$WORK/loc-wt/junk" && echo scratch > "$WORK/loc-wt/junk/x.txt"
chmod 000 "$WORK/loc-wt/junk"
( cd "$WORK/loc-wt" && env LANGUAGE=de LC_ALL=en_US.UTF-8 \
    git status --porcelain 2>"$WORK/loc-err" ) >/dev/null
before="$(git -C "$WORK/loc" rev-parse main)"
if ! eacces_staged "$WORK/loc-wt"; then
  skip "a translated git diagnostic — $unreadable_reason"
elif [[ ! -s "$WORK/loc-err" ]] || grep -q "could not open directory" "$WORK/loc-err"; then
  skip "a translated git diagnostic — this host has no de translation of git's untracked-scan warning"
elif grep -q ": Permission denied$" "$WORK/loc-err"; then
  skip "a translated git diagnostic — this host translated git's own text but not the strerror reason it ends in, which the reason arm stops on either way"
else
  land_refuses "the guard reads git in C, so a translated diagnostic still stops it" \
    loc 'git status could not read' sole LANGUAGE=de LC_ALL=en_US.UTF-8
  check "the translated-diagnostic stop merged nothing" \
    [ "$(git -C "$WORK/loc" rev-parse main)" = "$before" ]
fi
chmod 755 "$WORK/loc-wt/junk"

# the other direction, and the one a guard that stopped on any stderr at all
# got wrong: git diagnoses plenty beside the tree there and still answers the
# porcelain in full, and every such tree landed before the guard existed. The
# hazard is the shape — the fsmonitor helper's line staged here is
# `<word>: <text>`, the shape git also uses for a tracked path it could not
# open (git's own fsmonitor-watchman sample prints `open2: exec of watchman
# ... failed`), so a guard matching that by text refuses a clean checkout. The
# attributes line adds the `warning:` class beside it. Both are staged in the
# primary, the hook through the .git/config the worktree shares.
new_host noisy
attrline=""; while (( ${#attrline} < 3000 )); do attrline+="aaaaaaaaaa"; done
printf '*.txt %s\n' "$attrline" > "$WORK/noisy/.gitattributes"
( cd "$WORK/noisy" && git add .gitattributes && git commit -qm attrs ) >/dev/null 2>&1 \
  || bad "could not stage the noisy fixture"
printf '#!/bin/sh\necho "open2: exec of watchman -j --no-pretty failed at hook line 39." >&2\nexit 1\n' \
  > "$WORK/noisy/fsmonitor-hook"
chmod +x "$WORK/noisy/fsmonitor-hook"
git -C "$WORK/noisy" config core.fsmonitor "$WORK/noisy/fsmonitor-hook"
# staged, not assumed, the same way the unreadable cases are: a git that says
# none of this writes nothing to stderr, and the case would pass vacuously.
if ( cd "$WORK/noisy" && git status --porcelain --untracked-files=no 2>"$WORK/noisy-err" ) >/dev/null \
   && [[ -s "$WORK/noisy-err" ]]; then
  if ( cd "$WORK/noisy" && "$LAND" feat/loop --worktree "$WORK/noisy-wt" ) >"$WORK/out" 2>"$WORK/err"; then
    ok "a clean tree git diagnosed on stderr still lands"
  else
    bad "git's stderr about something beside the tree refused a clean checkout: $(cat "$WORK/err")"
  fi
  check "the noisy-stderr landing merged and cleaned up" \
    sh -c "grep -q 'landed feat/loop into main' '$WORK/out' \
      && ! git -C '$WORK/noisy' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
else
  skip "a clean tree git diagnosed on stderr — this git wrote nothing to stderr for the state staged"
fi

# an unreadable path and a visible modification at once. The record is not
# empty, so the accurate stop is the one about the user's own uncommitted
# state — the stop this host would get with no unreadable path at all — and
# nothing displaces it with a claim about an empty record.
new_host eacm
mkdir "$WORK/eacm/sub" && echo base > "$WORK/eacm/sub/f.txt"
( cd "$WORK/eacm" && git add -A && git commit -qm sub ) >/dev/null \
  || bad "could not stage the eacm fixture"
printf 'MODIFIED\n' > "$WORK/eacm/sub/f.txt"
printf 'VISIBLE\n' >> "$WORK/eacm/file.txt"
chmod 000 "$WORK/eacm/sub"
before="$(git -C "$WORK/eacm" rev-parse main)"
if ( cd "$WORK/eacm" && git status --porcelain --untracked-files=no 2>"$WORK/eacces-err" ) >/dev/null \
   && [[ -s "$WORK/eacces-err" ]]; then
  land_refuses "an unreadable path beside a visible change stops on the change" \
    eacm 'uncommitted changes' trailing
  check "the unreadable path is said out loud beside that stop" \
    grep -q 'could not read all of' "$WORK/err"
  check "no empty record is claimed where the record is not empty" \
    sh -c "! grep -q 'empty record' '$WORK/err'"
  check "the mixed-state stop merged nothing" \
    [ "$(git -C "$WORK/eacm" rev-parse main)" = "$before" ]
else
  skip "an unreadable path beside a visible change — $unreadable_reason"
fi
chmod 755 "$WORK/eacm/sub"

# Python captures git status' stdout and stderr over subprocess pipes with no
# temporary file, so a broken TMPDIR neither blocks a clean landing nor blinds
# the unreadable-tree guard.
new_host notmp
if ( cd "$WORK/notmp" && env TMPDIR="$WORK/no-such-tmpdir" "$LAND" feat/loop --worktree "$WORK/notmp-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a clean checkout lands over pipes even when TMPDIR does not exist"
else
  bad "sinan-land needed TMPDIR for a clean checkout: $(cat "$WORK/err")"
fi
new_host notmp_unr
mkdir "$WORK/notmp_unr/sub" && echo base > "$WORK/notmp_unr/sub/f.txt"
( cd "$WORK/notmp_unr" && git add -A && git commit -qm sub ) >/dev/null \
  || bad "could not stage the notmp_unr fixture"
printf 'MODIFIED\n' > "$WORK/notmp_unr/sub/f.txt"
chmod 000 "$WORK/notmp_unr/sub"
before="$(git -C "$WORK/notmp_unr" rev-parse main)"
if eacces_staged "$WORK/notmp_unr" --untracked-files=no; then
  land_refuses "an unreadable primary still refuses when TMPDIR does not exist" \
    notmp_unr 'git status could not read' sole TMPDIR="$WORK/no-such-tmpdir"
  check "the unreadable-primary stop with broken TMPDIR merged nothing" \
    [ "$(git -C "$WORK/notmp_unr" rev-parse main)" = "$before" ]
else
  skip "an unreadable primary with broken TMPDIR — $unreadable_reason"
fi
chmod 755 "$WORK/notmp_unr/sub"

# the verdict body is permanent provenance: a host `commit.cleanup=strip`
# would silently delete every line of it that starts with '#'
new_host strip
git -C "$WORK/strip" config commit.cleanup strip
printf '## Verdict\n\nMERGEABLE.\n\n## Findings\n\n- none\n' > "$WORK/verdict-md"
check "verdict headings survive a host commit.cleanup=strip" \
  sh -c "( cd '$WORK/strip' && '$LAND' feat/loop --worktree '$WORK/strip-wt' --message-file '$WORK/verdict-md' ) >/dev/null 2>&1 \
    && git -C '$WORK/strip' log -1 --format=%B | grep -q '## Findings'"

# a relative --worktree whose directory is already gone must still match the
# registered entry — porcelain paths are absolute, and a raw relative argument
# would be misreported as already removed while the stale entry dead-ends the
# branch deletion
new_host rel
rm -rf "$WORK/rel-wt"
if ( cd "$WORK/rel" && "$LAND" feat/loop --worktree ../rel-wt ) >/dev/null 2>"$WORK/err"; then
  ok "a relative --worktree resolves after its directory is gone"
else
  bad "a relative --worktree dead-ended on a gone directory: $(cat "$WORK/err")"
fi
check "the gone worktree's stale entry is deregistered" \
  sh -c "! git -C '$WORK/rel' worktree list --porcelain | grep -q 'rel-wt'"
check "the relative cleanup deleted the branch" \
  sh -c "! git -C '$WORK/rel' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# a pure cleanup is proven by ref name: the checkout is not switched, and the
# branch deletes on the re-checked landing proof even though `git branch -d`
# would measure against a HEAD that never saw the merge
new_host parked
land_by_hand parked
( cd "$WORK/parked" && git switch -qc users-own-work main~1 )
if ( cd "$WORK/parked" && "$LAND" feat/loop --worktree "$WORK/parked-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a pure cleanup completes with the checkout parked elsewhere"
else
  bad "the parked cleanup failed: $(cat "$WORK/err")"
fi
check "the parked cleanup removed the worktree and branch" \
  sh -c "[ ! -e '$WORK/parked-wt' ] \
    && ! git -C '$WORK/parked' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
check "the parked cleanup left the checkout where it was — the proof is by ref" \
  sh -c "[ \"\$(git -C '$WORK/parked' branch --show-current)\" = users-own-work ]"
check "the parked cleanup merged nothing and said so" grep -q 'already contains' "$WORK/err"

# a pure cleanup touches neither the checkout nor uncommitted state, so a
# dirty primary must not block it — the guard protects the merge path only
new_host dirtyc
land_by_hand dirtyc
echo dirty >> "$WORK/dirtyc/file.txt"
check "a pure cleanup proceeds over a dirty primary — it touches nothing there" \
  sh -c "( cd '$WORK/dirtyc' && '$LAND' feat/loop --worktree '$WORK/dirtyc-wt' ) >/dev/null 2>&1 \
    && ! git -C '$WORK/dirtyc' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
check "the dirty file survived the cleanup untouched" \
  grep -q dirty "$WORK/dirtyc/file.txt"

# recovering one absent worktree must not deregister every other prunable
# worktree in the repository: `git worktree prune` is repo-global, and the
# locked entry itself stays, as prune's own rules would leave it
new_host lock
( cd "$WORK/lock" && git worktree add -q -b feat/other "$WORK/lock-other" )
git -C "$WORK/lock" worktree lock "$WORK/lock-wt"
rm -rf "$WORK/lock-wt" "$WORK/lock-other"
check "a locked absent worktree still stops the cleanup" \
  sh -c "! ( cd '$WORK/lock' && '$LAND' feat/loop --worktree '$WORK/lock-wt' ) >/dev/null 2>'$WORK/err' \
    && grep -q 'worktree remove' '$WORK/err'"
check "the other loop's prunable registration survived" \
  sh -c "git -C '$WORK/lock' worktree list --porcelain | grep -q 'lock-other'"
check "the locked registration survived too" \
  sh -c "git -C '$WORK/lock' worktree list --porcelain | grep -q 'lock-wt'"

# a merge that fails without a conflict must quote git's own diagnosis —
# merge.verifySignatures is such a failure: no MERGE_HEAD, nothing to abort
new_host sig
git -C "$WORK/sig" config merge.verifySignatures true
before="$(git -C "$WORK/sig" rev-parse main)"
check "a non-conflict merge failure quotes git's diagnosis" \
  sh -c "! ( cd '$WORK/sig' && '$LAND' feat/loop --worktree '$WORK/sig-wt' ) 2>'$WORK/err' \
    && grep -q 'failed: .*GPG signature' '$WORK/err' && ! grep -q 'conflicts' '$WORK/err'"
check "the failed merge merged nothing" \
  [ "$(git -C "$WORK/sig" rev-parse main)" = "$before" ]

# the forge race: an earlier landing was pushed and the PR merged remotely —
# the sync brings the branch in, so nothing is merged this run and stdout
# must not claim the forge's merge commit as this run's own
new_host race; add_origin race
git -C "$WORK/race" push -q origin feat/loop
( cd "$WORK/race-pusher" && git fetch -q origin \
  && git merge -q --no-ff --no-edit origin/feat/loop -m "Merge pull request #9" \
  && git push -q origin main ) >/dev/null 2>&1
printf 'MERGEABLE.\n' > "$WORK/race-verdict"
if ( cd "$WORK/race" && "$LAND" feat/loop --worktree "$WORK/race-wt" \
      --message-file "$WORK/race-verdict" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "a forge-landed branch is cleaned up, not re-merged"
else
  bad "the forge race failed: $(cat "$WORK/err")"
fi
check "the sync-brought-in landing is named, not claimed" \
  sh -c "grep -q 'nothing was merged this run' '$WORK/err' && ! grep -q '^landed' '$WORK/out'"
check "the unrecorded verdict is said out loud" \
  grep -q 'verdict was recorded nowhere' "$WORK/err"
check "the forge race still cleaned up" \
  sh -c "[ ! -e '$WORK/race-wt' ] \
    && ! git -C '$WORK/race' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# a zero-commit branch: the default already contains its tip, so a landing
# claim or a silently dropped verdict would both be lies
new_host zero
git -C "$WORK/zero" worktree remove --force "$WORK/zero-wt"
git -C "$WORK/zero" branch -qD feat/loop
git -C "$WORK/zero" worktree add -q -b feat/loop "$WORK/zero-wt" >/dev/null 2>&1
printf 'MERGEABLE.\n' > "$WORK/zero-verdict"
check "a zero-commit branch reports already-contains, not landed" \
  sh -c "( cd '$WORK/zero' && '$LAND' feat/loop --worktree '$WORK/zero-wt' --message-file '$WORK/zero-verdict' ) >'$WORK/out' 2>'$WORK/err' \
    && grep -q 'already contains' '$WORK/out' && ! grep -q '^landed' '$WORK/out' \
    && grep -q 'verdict was recorded nowhere' '$WORK/err'"

# a typo'd --worktree while a real worktree holds the branch must stop before
# the merge — an unregistered path sailing through is the half-landing the
# pre-merge gate exists to prevent
new_host typo
before="$(git -C "$WORK/typo" rev-parse main)"
check "an unregistered --worktree is refused while the branch is held" \
  sh -c "! ( cd '$WORK/typo' && '$LAND' feat/loop --worktree '$WORK/no-such-wt' ) 2>'$WORK/err' \
    && grep -q 'not a registered worktree' '$WORK/err'"
check "the typo'd path stop merged nothing" \
  [ "$(git -C "$WORK/typo" rev-parse main)" = "$before" ]
check "the typo'd path stop names the real worktree" grep -q "$WORK/typo-wt" "$WORK/err"

# the primary checkout parked on the branch: the advice must be a switch,
# never a --worktree pointing at the primary — that re-run could never finish
new_host park
land_by_hand park
git -C "$WORK/park" worktree remove "$WORK/park-wt"
git -C "$WORK/park" switch -q feat/loop
check "a primary checkout holding the branch is told to switch, not --worktree" \
  sh -c "! ( cd '$WORK/park' && '$LAND' feat/loop ) 2>'$WORK/err' \
    && grep -q 'primary checkout itself' '$WORK/err' \
    && grep -q 'switch it off the branch' '$WORK/err' \
    && ! grep -q -- '--worktree' '$WORK/err'"
git -C "$WORK/park" switch -q main
check "--worktree naming the primary checkout is refused up front" \
  sh -c "! ( cd '$WORK/park' && '$LAND' feat/loop --worktree '$WORK/park' ) 2>'$WORK/err' \
    && grep -q 'names the primary checkout' '$WORK/err'"

# a merge stopped by a hook leaves MERGE_HEAD with zero conflicted files:
# that is not a content conflict, and git's own diagnosis must survive
new_host hook
mkdir -p "$WORK/hook/.git/hooks"
printf '#!/bin/sh\necho "custom-hook-diagnosis-xyzzy" >&2\nexit 1\n' > "$WORK/hook/.git/hooks/pre-merge-commit"
chmod +x "$WORK/hook/.git/hooks/pre-merge-commit"
before="$(git -C "$WORK/hook" rev-parse main)"
check "a hook-stopped merge is not reported as a content conflict" \
  sh -c "! ( cd '$WORK/hook' && '$LAND' feat/loop --worktree '$WORK/hook-wt' ) 2>'$WORK/err' \
    && grep -q 'without a content conflict' '$WORK/err' \
    && grep -q 'custom-hook-diagnosis-xyzzy' '$WORK/err' \
    && ! grep -q 'conflicts (' '$WORK/err'"
check "the hook-stopped merge was aborted cleanly" \
  sh -c "[ -z \"\$(git -C '$WORK/hook' status --porcelain)\" ] && [ \"\$(git -C '$WORK/hook' rev-parse main)\" = '$before' ]"

# a --default-branch that names no local branch is a named stop citing its
# source, not merge-base plumbing noise
new_host dtypo
check "a default branch with no local ref names its source" \
  sh -c "! ( cd '$WORK/dtypo' && '$LAND' feat/loop --default-branch develpo ) 2>'$WORK/err' \
    && grep -q 'no local branch named develpo' '$WORK/err' \
    && grep -q -- '--default-branch' '$WORK/err'"

# an upstream configured but resolving to no remote-tracking ref (a narrowed
# fetch refspec) is a stop — never "no upstream" plus a fetchless landing.
# Git >= 2.48 creates refs/remotes/origin/HEAD during add_origin's `git fetch`,
# so drop it alongside origin/main to stage a narrowed refspec rather than a
# dangling origin/HEAD (which S12 refuses before step 4).
new_host narrow; add_origin narrow
git -C "$WORK/narrow" config remote.origin.fetch '+refs/heads/nope:refs/remotes/origin/nope'
git -C "$WORK/narrow" symbolic-ref -d refs/remotes/origin/HEAD 2>/dev/null || true
git -C "$WORK/narrow" update-ref -d refs/remotes/origin/main
before="$(git -C "$WORK/narrow" rev-parse main)"
check "a narrowed refspec is a stop, not a silent local landing" \
  sh -c "! ( cd '$WORK/narrow' && '$LAND' feat/loop --worktree '$WORK/narrow-wt' ) 2>'$WORK/err' \
    && grep -q 'resolves to no remote-tracking ref' '$WORK/err' \
    && ! grep -q 'no upstream' '$WORK/err'"
check "the narrowed-refspec stop merged nothing" \
  [ "$(git -C "$WORK/narrow" rev-parse main)" = "$before" ]

# --message-file must be a file: a directory dies mid-sequence as raw cat
# noise unless refused up front
new_host mdir
check "a directory --message-file is refused before anything runs" \
  sh -c "( cd '$WORK/mdir' && '$LAND' feat/loop --message-file '$WORK/mdir' ) 2>'$WORK/err' >/dev/null; \
    [ \$? = 2 ] && grep -q 'not a readable file' '$WORK/err'"

# --- the post-landing tracker check (step 7) ----------------------------------
# The landing is the moment a same-ID entry filed on one branch and closed on
# another becomes open and closed at once: the open path and the closed path
# differ, so git merges both in clean and nothing about the merge looks wrong.
# `sinan-todo check` is what sees that, and sinan-land runs it last, against
# `refs/heads/<default>` as committed. The fixture files the ID open on the
# default and closed on the branch, which is the shape the merge cannot catch.
file_entry() {  # $1: host or worktree path, $2: repo-relative path, $3: subject
  ( set -e
    cd "$1"
    mkdir -p "$(dirname "$2")"
    printf -- '---\nadded: 2026-01-01\n---\n\n**What.** %s\n' "$3" > "$2"
    git add -A && git commit -qm "$3" ) || bad "could not file $2 in $1"
}
new_host dupe
file_entry "$WORK/dupe"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/dupe-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
tip="$(git -C "$WORK/dupe-wt" rev-parse HEAD)"
if ( cd "$WORK/dupe" && "$LAND" feat/loop --worktree "$WORK/dupe-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "sinan-land exited 0 with 20260101-dupe left open and closed at once"
else
  ok "a landing that leaves an ID open and closed at once refuses"
fi
# whose line the stop is, and that it says the landing happened, in one
# assertion: sinan-todo's own refusal is on this stderr too, prefixed
# `sinan-todo:`, and the exit trap's notes come after sinan-land's line — so
# neither the `sole` nor the `trailing` shape land_refuses() pins applies here
check "the refusal is sinan-land's own line, and says the landing happened" \
  grep -q '^sinan-land: the merge landed and the cleanup is done, but .*sinan-todo check refuses' "$WORK/err"
check "the refusal names the branch it measured, and that it measured commits" \
  grep -q 'refuses on main as committed' "$WORK/err"
check "the duplicate ID itself is relayed, not summarised away" \
  grep -q '20260101-dupe' "$WORK/err"
# The phrase read 'Neither copy wins' until sinan-todo learned four states:
# `check` can now name an ID in three or four of them, and `neither` means two.
# What this pins is unchanged — a distinctive clause of sinan-todo's own
# refusal, present here only because sinan-land relayed it rather than writing
# its own.
check "the reconciliation procedure is sinan-todo's own wording, not a copy" \
  grep -q 'No copy wins' "$WORK/err"
check "the refusal claimed no landing on stdout" [ ! -s "$WORK/out" ]
check "the merge survived the refusal" \
  sh -c "git -C '$WORK/dupe' merge-base --is-ancestor $tip main"
check "the cleanup ran before the check, so the refusal strands neither half" \
  sh -c "[ ! -e '$WORK/dupe-wt' ] \
    && ! git -C '$WORK/dupe' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"
# the third outcome class, in the trap's own note: the merge landed *and* the
# cleanup completed, so the pre-existing "the stop above is about cleanup"
# sentence would send this caller to a sinan-land re-run that answers "no local
# branch named feat/loop". Both halves are asserted — a grep for the true half
# alone cannot fail when the false half is on the same line.
check "the trap says the merge and the cleanup are both complete" \
  grep -q 'the cleanup is complete — the stop above is neither' "$WORK/err"
check "the trap does not classify the tracker stop as a cleanup stop" \
  sh -c "! grep -q 'the stop above is about cleanup' '$WORK/err'"

# the control: a landing that touches the tracker without creating the pair
# lands silently — the check must have something to say only when it refuses
new_host todook
file_entry "$WORK/todook-wt" .sinan/todo/20260102-fine.md "open, and only open"
tip="$(git -C "$WORK/todook-wt" rev-parse HEAD)"
if ( cd "$WORK/todook" && "$LAND" feat/loop --worktree "$WORK/todook-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a landing that leaves the tracker consistent still lands"
else
  bad "sinan-land refused a consistent tracker: $(cat "$WORK/err")"
fi
check "the passing check said nothing at all" \
  sh -c "! grep -q 'sinan-todo' '$WORK/err'"
# arithmetic, not string: BSD `wc` right-aligns its count in a fixed-width
# field, so `[ "$(wc -l < f)" = 1 ]` is false on macOS for a one-line file —
# the comparison at the top of this file is `-ne`, for the same reason
check "stdout is still the landing line and nothing else" \
  sh -c "[ \"\$(wc -l < '$WORK/out')\" -eq 1 ] && grep -q '^landed' '$WORK/out'"

# the same control against a repository-level defect in the *bindings* file:
# sinan-todo reads a `Tags` binding out of it, and the value below is malformed
# (design decision 17). Only `check`'s exit 1 fails an intact landing, and it
# means one thing — the tracker as committed is inconsistent, which re-running
# sinan-land recovers nothing from. A binding defect is not that, so `check`
# never resolves the vocabulary and this landing stands; the guidance the exit
# 1 arm prints could not repair a bindings file anyway. The file is left
# untracked, for the reason the unreadable-bindings case above states.
new_host todobind
file_entry "$WORK/todobind-wt" .sinan/todo/20260103-fine.md "open, and only open"
mkdir -p "$WORK/todobind/.sinan"
printf -- '- **Tags:** `bin ops`\n' > "$WORK/todobind/.sinan/bindings.md"
tip="$(git -C "$WORK/todobind-wt" rev-parse HEAD)"
if ( cd "$WORK/todobind" && "$LAND" feat/loop --worktree "$WORK/todobind-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a malformed Tags binding does not fail an intact landing"
else
  bad "sinan-land failed an intact landing over a malformed Tags binding: $(cat "$WORK/err")"
fi
check "the merge landed with the malformed binding in place" \
  sh -c "git -C '$WORK/todobind' merge-base --is-ancestor $tip main"
check "no tracker refusal was reported over a bindings defect" \
  sh -c "! grep -q 'sinan-todo' '$WORK/err'"

# a .sinan/bin/ shipped before the tracker script ever existed: the check
# cannot run, and that is a note over an intact landing rather than a stop.
# The alternative the missing-python3 arms stop for is a wrong answer — a
# landing on the wrong branch; the alternative here is no answer, said out
# loud, and failing the landing over it would report the landing as broken.
mkdir -p "$WORK/notodo-bin"
cp "$LAND" "$SRC/bin/sinan_defs.py" "$WORK/notodo-bin/"   # sinan-todo deliberately left out
new_host notodo
file_entry "$WORK/notodo"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/notodo-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
tip="$(git -C "$WORK/notodo-wt" rev-parse HEAD)"
if ( cd "$WORK/notodo" && "$WORK/notodo-bin/sinan-land" feat/loop \
       --worktree "$WORK/notodo-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "no sinan-todo beside sinan-land lands anyway"
else
  bad "sinan-land refused an intact landing over a missing sinan-todo: $(cat "$WORK/err")"
fi
check "the check that did not run is named, not passed over in silence" \
  grep -q 'no executable sinan-todo beside' "$WORK/err"
check "the landing went through on the stale install" \
  sh -c "git -C '$WORK/notodo' merge-base --is-ancestor $tip main"

# a sinan-todo that is present but not executable is the same no-answer: the
# guard is `-x`, not `-e`, because sinan-land would otherwise execute a file it
# cannot and relay "Permission denied" as a tracker refusal over an intact
# landing. The pair below is real, so an `-e` guard fails this landing.
mkdir -p "$WORK/notexec-bin"
cp "$LAND" "$SRC/bin/sinan_defs.py" "$WORK/notexec-bin/"
cp "$SRC/bin/sinan-todo" "$WORK/notexec-bin/sinan-todo"
chmod a-x "$WORK/notexec-bin/sinan-todo"
new_host notexec
file_entry "$WORK/notexec"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/notexec-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
tip="$(git -C "$WORK/notexec-wt" rev-parse HEAD)"
if ( cd "$WORK/notexec" && "$WORK/notexec-bin/sinan-land" feat/loop \
       --worktree "$WORK/notexec-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "a sinan-todo that is not executable lands anyway, as an absent one does"
else
  bad "sinan-land refused an intact landing over a non-executable sinan-todo: $(cat "$WORK/err")"
fi
check "the unrunnable check is named too" \
  grep -q 'no executable sinan-todo beside' "$WORK/err"
check "the landing went through past the unrunnable check" \
  sh -c "git -C '$WORK/notexec' merge-base --is-ancestor $tip main"

# a sinan-todo old enough to predate `check <rev>` answers the usage error its
# own header publishes as exit 2 — not the exit 1 that means a tracker
# refusal. Folded together, a stale install reports a usage error as an
# unreconciled tracker over an intact landing — the divergence `is_ancestor`
# keeps apart at sinan-land's nearest precedent, the same capture-and-`case`
# over a child's exit status, and `read_bound_default` at the other such
# boundary. The pair below is real, so a fold fails this landing.
mkdir -p "$WORK/oldtodo-bin"
cp "$LAND" "$SRC/bin/sinan_defs.py" "$WORK/oldtodo-bin/"
cat > "$WORK/oldtodo-bin/sinan-todo" <<'OLDTODO'
#!/usr/bin/env bash
printf 'sinan-todo: check takes no arguments\n' >&2
exit 2
OLDTODO
chmod +x "$WORK/oldtodo-bin/sinan-todo"
new_host oldtodo
file_entry "$WORK/oldtodo"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/oldtodo-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
tip="$(git -C "$WORK/oldtodo-wt" rev-parse HEAD)"
if ( cd "$WORK/oldtodo" && "$WORK/oldtodo-bin/sinan-land" feat/loop \
       --worktree "$WORK/oldtodo-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "a usage error from sinan-todo is not reported as a tracker refusal"
else
  bad "sinan-land failed an intact landing over sinan-todo's usage error: $(cat "$WORK/err")"
fi
check "the answer that was not one is named, with the exit that said so" \
  grep -q 'answered neither pass nor refusal .*exit 2' "$WORK/err"
check "sinan-todo's own output is relayed rather than swallowed" \
  grep -q 'check takes no arguments' "$WORK/err"
check "the landing went through past the answer that was not one" \
  sh -c "git -C '$WORK/oldtodo' merge-base --is-ancestor $tip main"
check "stdout still claims the landing it made" grep -q '^landed' "$WORK/out"

# --- which tree step 7 measures -----------------------------------------------
# It is `refs/heads/<default>` as committed, and the three fixtures below are
# the three ways that differs from the working tree on disk. A pure cleanup
# reaches step 7 without ever switching the checkout (step 3's proof is by ref
# name), so on that path the tree on disk is whatever branch the primary was
# parked on — a different branch from the one every message here names.

# the miss: the pair is on the default this run cleaned up onto, and the parked
# checkout does not carry it. Read from disk, the run exits 0 and says nothing.
new_host dupepark
file_entry "$WORK/dupepark"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/dupepark-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
land_by_hand dupepark
( cd "$WORK/dupepark" && git switch -qc users-own-work main~1 )
if ( cd "$WORK/dupepark" && "$LAND" feat/loop --worktree "$WORK/dupepark-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "a pure cleanup passed over the pair its own default carries: $(cat "$WORK/out")"
else
  ok "a pure cleanup sees the pair on the default it landed onto"
fi
check "the parked checkout does not carry that pair — the tree on disk would have missed it" \
  sh -c "[ ! -e '$WORK/dupepark/.sinan/todo/done/20260101-dupe.md' ] \
    && [ -f '$WORK/dupepark/.sinan/todo/20260101-dupe.md' ]"
check "the pure cleanup's refusal names the default, which is what it measured" \
  grep -q 'refuses on main as committed' "$WORK/err"
check "the pure cleanup left the checkout parked, refusal and all" \
  sh -c "[ \"\$(git -C '$WORK/dupepark' branch --show-current)\" = users-own-work ]"
check "the pure cleanup still removed the worktree and the branch" \
  sh -c "[ ! -e '$WORK/dupepark-wt' ] \
    && ! git -C '$WORK/dupepark' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# the same miss with no branch at all on the checkout: a detached HEAD has no
# name for a refusal to have named by accident
new_host dupedet
file_entry "$WORK/dupedet"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/dupedet-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
land_by_hand dupedet
det="$(git -C "$WORK/dupedet" rev-parse main~1)"
( cd "$WORK/dupedet" && git switch -q --detach main~1 )
if ( cd "$WORK/dupedet" && "$LAND" feat/loop --worktree "$WORK/dupedet-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "a pure cleanup from a detached HEAD passed over the pair on its default"
else
  ok "a pure cleanup from a detached HEAD still sees the pair on the default"
fi
check "the detached refusal names the default branch, not the commit HEAD sat on" \
  grep -q 'refuses on main as committed' "$WORK/err"
check "the detached checkout is where it was" \
  sh -c "[ \"\$(git -C '$WORK/dupedet' rev-parse HEAD)\" = $det ] \
    && [ -z \"\$(git -C '$WORK/dupedet' branch --show-current)\" ]"

# the false refusal: the pair is on the parked branch and not on the default.
# Read from disk this refuses — naming a default that is in fact consistent,
# with the branch already deleted and no re-run left to recover with.
new_host parkonly
file_entry "$WORK/parkonly" .sinan/todo/20260101-dupe.md "open on the default"
land_by_hand parkonly
( cd "$WORK/parkonly" && git switch -qc users-own-work )
file_entry "$WORK/parkonly" .sinan/todo/done/20260101-dupe.md "closed on the parked branch only"
if ( cd "$WORK/parkonly" && "$LAND" feat/loop --worktree "$WORK/parkonly-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a pure cleanup is not failed by a pair that is not on the default"
else
  bad "the parked branch's own pair failed a clean cleanup: $(cat "$WORK/err")"
fi
check "the parked branch really does carry the pair — the tree on disk would have refused" \
  sh -c "[ -f '$WORK/parkonly/.sinan/todo/20260101-dupe.md' ] \
    && [ -f '$WORK/parkonly/.sinan/todo/done/20260101-dupe.md' ]"
check "the tracker said nothing about a default it had nothing to say about" \
  sh -c "! grep -q 'sinan-todo' '$WORK/err'"

# the untracked draft: the pre-merge guard is `--untracked-files=no`, so a
# landing carries untracked state through by design. A draft under done/ is
# not a committed closure and must not fail the landing that runs beside it.
new_host draft
file_entry "$WORK/draft" .sinan/todo/20260103-draft.md "open on the default, and only open"
mkdir -p "$WORK/draft/.sinan/todo/done"
printf -- '---\nadded: 2026-01-03\n---\n\n**What.** an unsaved closure\n' \
  > "$WORK/draft/.sinan/todo/done/20260103-draft.md"
tip="$(git -C "$WORK/draft-wt" rev-parse HEAD)"
if ( cd "$WORK/draft" && "$LAND" feat/loop --worktree "$WORK/draft-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "an untracked draft under done/ does not fail an intact landing"
else
  bad "an untracked draft failed the landing: $(cat "$WORK/err")"
fi
check "the draft was untracked throughout — the state the landing carries through" \
  sh -c "git -C '$WORK/draft' status --porcelain | grep -q '^?? .sinan/todo/done/'"
check "the untracked draft survived the landing untouched" \
  grep -q 'unsaved closure' "$WORK/draft/.sinan/todo/done/20260103-draft.md"
check "the landing landed" \
  sh -c "git -C '$WORK/draft' merge-base --is-ancestor $tip main"

# what step 7 does not ask: whether this landing touched .sinan/todo at all.
# The pair here predates the branch and the merge changes nothing under the
# tracker — the check is over the default's state, not over this run's diff.
new_host preexist
file_entry "$WORK/preexist" .sinan/todo/20260104-old.md      "open on the default"
file_entry "$WORK/preexist" .sinan/todo/done/20260104-old.md "and closed on it too"
tip="$(git -C "$WORK/preexist-wt" rev-parse HEAD)"
if ( cd "$WORK/preexist" && "$LAND" feat/loop --worktree "$WORK/preexist-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "a landing onto a default already carrying a pair reported success"
else
  ok "a pair the landing never touched still stops the run"
fi
check "the merge really did leave .sinan/todo alone" \
  sh -c "git -C '$WORK/preexist' diff --quiet main^ main -- .sinan/todo"
check "the landing and the cleanup both stand under that refusal" \
  sh -c "git -C '$WORK/preexist' merge-base --is-ancestor $tip main \
    && [ ! -e '$WORK/preexist-wt' ] \
    && ! git -C '$WORK/preexist' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# --- where a step-7 refusal leaves the caller ---------------------------------
# The exit trap returns the checkout to the branch it was found on, so the
# reconciliation the message names does not happen where the caller is left.
# The message has to say that, because there is no recovery re-run: the branch
# is deleted, and `sinan-land feat/loop` now answers "no local branch named".
new_host dupeoff
file_entry "$WORK/dupeoff"    .sinan/todo/20260101-dupe.md      "open on the default"
( cd "$WORK/dupeoff" && git switch -qc feat/other )
file_entry "$WORK/dupeoff-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
if ( cd "$WORK/dupeoff" && "$LAND" feat/loop --worktree "$WORK/dupeoff-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "the landing from another branch passed over the pair it created"
else
  ok "a landing run from another branch still refuses on the default's pair"
fi
check "the trap moved the caller off the default the refusal names" \
  sh -c "[ \"\$(git -C '$WORK/dupeoff' branch --show-current)\" = feat/other ]"
check "the remedy names a checkout of the default, not wherever the caller is" \
  grep -q 'reconcile the tracker in a checkout of main' "$WORK/err"
check "the message says a re-run is not the recovery, and why" \
  grep -q 're-running sinan-land recovers nothing, feat/loop is already deleted' "$WORK/err"
check "the pair really is on the default the message sends the caller to" \
  sh -c "git -C '$WORK/dupeoff' cat-file -e main:.sinan/todo/20260101-dupe.md \
    && git -C '$WORK/dupeoff' cat-file -e main:.sinan/todo/done/20260101-dupe.md"

# --- --repo ------------------------------------------------------------------
# Uniform --repo <dir> so callers never rely on cwd to select the host checkout.
# Caller-relative --worktree and --message-file must resolve against the
# caller's original cwd BEFORE cd into --repo.
new_host repoarg
mkdir -p "$WORK/caller-cwd"
printf 'MERGEABLE: Verdict from outside repo.\n' > "$WORK/caller-cwd/verdict.txt"
tip="$(git -C "$WORK/repoarg-wt" rev-parse HEAD)"
if ( cd "$WORK/caller-cwd" && "$LAND" feat/loop --repo "$WORK/repoarg" \
       --worktree ../repoarg-wt --message-file ./verdict.txt ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "--repo lands cleanly from a non-repo cwd with caller-relative --worktree and --message-file"
else
  bad "--repo happy path failed: $(cat "$WORK/err")"
fi
check "--repo landing announced on stdout" grep -q 'landed feat/loop into main' "$WORK/out"
check "--repo landing recorded the caller-relative verdict body" \
  sh -c "git -C '$WORK/repoarg' log -1 --format=%b main | grep -q 'Verdict from outside repo.'"
check "--repo landing removed the caller-relative worktree and branch" \
  sh -c "[ ! -e '$WORK/repoarg-wt' ] \
    && git -C '$WORK/repoarg' merge-base --is-ancestor $tip main \
    && ! git -C '$WORK/repoarg' rev-parse --verify --quiet refs/heads/feat/loop >/dev/null"

# Caller-relative --message-file that points inside the loop worktree is still
# caught and refused before merge when --repo is passed.
new_host repomsgin
printf 'Inside worktree verdict.\n' > "$WORK/repomsgin-wt/verdict.md"
if ( cd "$WORK/caller-cwd" && "$LAND" feat/loop --repo="$WORK/repomsgin" \
       --worktree ../repomsgin-wt --message-file ../repomsgin-wt/verdict.md ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "--repo allowed a caller-relative --message-file inside the worktree"
else
  ok "--repo refuses a caller-relative --message-file inside the worktree"
fi
check "the --repo inside-worktree refusal names the worktree" \
  grep -q 'inside the worktree' "$WORK/err"

# Step 7 sinan-todo check runs against the --repo target even when invoked from
# outside any git repo.
new_host repodupe
file_entry "$WORK/repodupe"    .sinan/todo/20260101-dupe.md      "open on the default"
file_entry "$WORK/repodupe-wt" .sinan/todo/done/20260101-dupe.md "closed on the branch"
if ( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/repodupe" \
       --worktree "$WORK/repodupe-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--repo missed a step-7 duplicate-ID refusal"
else
  ok "step 7 sinan-todo check sees the --repo target from a non-repo cwd"
fi
check "step 7 --repo refusal names the duplicate ID" grep -q '20260101-dupe' "$WORK/err"

# --repo pointing to a subdirectory of the primary checkout lands cleanly.
new_host reposub
mkdir -p "$WORK/reposub/nested/dir"
if ( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/reposub/nested/dir" \
       --worktree "$WORK/reposub-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--repo pointing to a subdirectory of the primary checkout lands cleanly"
else
  bad "--repo subdir failed: $(cat "$WORK/err")"
fi

# --repo pointing to a linked worktree is refused by step 1 with exit 1.
new_host repowt
( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/repowt-wt" ) >"$WORK/out" 2>"$WORK/err"; rc=$?
if (( rc == 1 )) && grep -q 'not the primary checkout' "$WORK/err"; then
  ok "--repo pointing to a linked worktree is refused with exit 1"
else
  bad "--repo linked worktree: rc=$rc $(cat "$WORK/err")"
fi

# --repo validation errors all exit 2.
git init -q --bare "$WORK/land-bare.git"
for bad_case in \
  "missing:$WORK/no-such-repo" \
  "file:$WORK/caller-cwd/verdict.txt" \
  "nongit:$WORK" \
  "bare:$WORK/land-bare.git"; do
  label="${bad_case%%:*}"
  arg="${bad_case#*:}"
  ( cd "$WORK" && "$LAND" feat/loop --repo "$arg" ) >"$WORK/out" 2>"$WORK/err"; rc=$?
  if (( rc == 2 )); then
    ok "--repo rejects $label with exit 2"
  else
    bad "--repo $label exited $rc instead of 2: $(cat "$WORK/err")"
  fi
done
for empty_case in "empty-arg:--repo" "empty-eq:--repo="; do
  label="${empty_case%%:*}"
  if [[ "$label" == "empty-arg" ]]; then
    ( cd "$WORK" && "$LAND" feat/loop --repo "" ) >"$WORK/out" 2>"$WORK/err"; rc=$?
  else
    ( cd "$WORK" && "$LAND" feat/loop --repo= ) >"$WORK/out" 2>"$WORK/err"; rc=$?
  fi
  (( rc == 2 )) && ok "--repo ($label) exits 2" || bad "--repo ($label) exited $rc"
done
( cd "$WORK" && "$LAND" feat/loop --repo ) >"$WORK/out" 2>"$WORK/err"; rc=$?
(( rc == 2 )) && ok "dangling --repo exits 2" || bad "dangling --repo exited $rc"

# --- --message-file MERGEABLE verdict guard ----------------------------------
# sinan-land mechanically refuses non-MERGEABLE verdict files before touching
# the primary checkout or merging (pure bash, zero python3 dependency).
for bad_v in \
  "not-mergeable:**Verdict: NOT MERGEABLE**" \
  "plain-not:NOT MERGEABLE — failing suite" \
  "placeholder:**Verdict: MERGEABLE | NOT MERGEABLE**" \
  "missing-token:Looks good to me, ship it." \
  "empty:" \
  "fenced-only:\`\`\`markdown\n**Verdict: MERGEABLE**\n\`\`\`" \
  "nested-fence:\`\`\`\`markdown\n\`\`\`markdown\n**Verdict: MERGEABLE**\n\`\`\`\n\`\`\`\`" \
  "mixed-verdicts:**Verdict: MERGEABLE**\n**Verdict: NOT MERGEABLE**" \
  "contradictory-standalone:**Verdict: MERGEABLE**\n\nNOT MERGEABLE — required tests failed."; do
  label="${bad_v%%:*}"
  body="${bad_v#*:}"
  new_host "vbad-$label"
  before="$(git -C "$WORK/vbad-$label" rev-parse main)"
  printf '%b\n' "$body" > "$WORK/verdict-$label.md"
  if [[ "$label" == "empty" ]]; then : > "$WORK/verdict-$label.md"; fi
  if ( cd "$WORK/vbad-$label" && "$LAND" feat/loop --worktree "$WORK/vbad-$label-wt" \
        --message-file "$WORK/verdict-$label.md" ) >"$WORK/out" 2>"$WORK/err"; then
    bad "--message-file ($label) was accepted instead of refused"
  else
    grep -q 'does not state a MERGEABLE verdict' "$WORK/err" \
      && [ "$(git -C "$WORK/vbad-$label" rev-parse main)" = "$before" ] \
      && ok "--message-file ($label) refused before merge" \
      || bad "--message-file ($label) wrong refusal or mutated main: $(cat "$WORK/err")"
  fi
done

# Explicit `**Verdict: MERGEABLE**` passes even when a later note mentions a
# resolved `NOT MERGEABLE` blocker, and CRLF + `**Verdict:** MERGEABLE` passes.
new_host voknote
cat > "$WORK/verdict-oknote.md" <<'EOF'
## branch-review: feat/loop -> main

**Verdict: MERGEABLE**

**Notes (non-blocking)**
- Resolved earlier NOT MERGEABLE blocker from round 1.
EOF
if ( cd "$WORK/voknote" && "$LAND" feat/loop --worktree "$WORK/voknote-wt" \
      --message-file "$WORK/verdict-oknote.md" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--message-file accepts explicit MERGEABLE even when notes mention prior NOT MERGEABLE"
else
  bad "--message-file falsely refused explicit MERGEABLE with notes: $(cat "$WORK/err")"
fi

new_host vokcrlf
printf '**Verdict:** MERGEABLE\r\n\r\nAll checks passed.\r\n' > "$WORK/verdict-crlf.md"
if ( cd "$WORK/vokcrlf" && "$LAND" feat/loop --worktree "$WORK/vokcrlf-wt" \
      --message-file "$WORK/verdict-crlf.md" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--message-file accepts CRLF '**Verdict:** MERGEABLE'"
else
  bad "--message-file rejected CRLF verdict: $(cat "$WORK/err")"
fi

# --- --report pre-land mechanical gate ---------------------------------------
# Argument validation for --report: empty or absolute path exits 2.
new_host reparg
for bad_r in "empty-arg" "empty-eq" "dangling" "abs"; do
  case "$bad_r" in
    empty-arg) ( cd "$WORK/reparg" && "$LAND" feat/loop --report "" ) >"$WORK/out" 2>"$WORK/err"; rc=$? ;;
    empty-eq)  ( cd "$WORK/reparg" && "$LAND" feat/loop --report= ) >"$WORK/out" 2>"$WORK/err"; rc=$? ;;
    dangling)  ( cd "$WORK/reparg" && "$LAND" feat/loop --report ) >"$WORK/out" 2>"$WORK/err"; rc=$? ;;
    abs)       ( cd "$WORK/reparg" && "$LAND" feat/loop --report /tmp/run.md ) >"$WORK/out" 2>"$WORK/err"; rc=$? ;;
  esac
  (( rc == 2 )) && ok "--report ($bad_r) exits 2" || bad "--report ($bad_r) exited $rc: $(cat "$WORK/err")"
done

land_trailers() { # $1 iteration, $2 role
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
Sinan-Reviewer-Model: gpt-6-astra
Sinan-Reviewer-Effort: high
EOF
}

# Build a realistic loop host whose feat/loop branch carries valid Sinan-*
# trailers, a finalized report at .sinan/runs/run.md, and a valid prose citation.
new_loop_host() {
  local name="$1"
  ( set -e
    cd "$WORK" && git init -q "$name" && cd "$name"
    git symbolic-ref HEAD refs/heads/main
    git config user.email sinan@example.invalid
    git config user.name  sinan-land
    printf 'line1\nline2\nline3\n' > file.txt
    git add -A && git commit -qm base
    git worktree add -q -b feat/loop "$WORK/$name-wt"
    cd "$WORK/$name-wt"
    mkdir -p .sinan/runs
    cat > .sinan/runs/run.md <<'EOF'
# sinan-run — feat/loop

**Status:** in progress
EOF
    git add -A && git commit -q -m "docs: skeleton" -m "$(land_trailers 1/2 orchestrator)"
    printf 'line4\n' >> file.txt
    printf 'See file.txt:1-4 for details.\n' > notes.md
    git add -A && git commit -q -m "feat: add change and doc" -m "$(land_trailers 1/2 worker)"
    cat > .sinan/runs/run.md <<'EOF'
# sinan-run — feat/loop

**Status:** clean pass — MERGEABLE, zero actionable findings

## Iterations
- Round 1 clean pass.
EOF
    git add -A && git commit -q -m "docs: finalize run report" -m "$(land_trailers 1/2 orchestrator)"
  ) || bad "could not build loop fixture $name"
}

# Happy path: --report + --message-file passes all three pre-land checks and lands.
new_loop_host plok
printf '**Verdict: MERGEABLE**\n' > "$WORK/plok-verdict.md"
if ( cd "$WORK/plok" && "$LAND" feat/loop --worktree "$WORK/plok-wt" \
      --report .sinan/runs/run.md --message-file "$WORK/plok-verdict.md" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--report pre-land gate passes and lands a valid loop branch"
else
  bad "--report happy path failed: $(cat "$WORK/err")"
fi
check "--report happy path merged and cleaned up" \
  sh -c "[ ! -e '$WORK/plok-wt' ] && grep -q 'landed feat/loop into main' '$WORK/out'"

# The merge commit carries all 11 validated Sinan-* actor trailers at the bottom
# (parseable by git's native %(trailers) format), alongside the verdict body.
plok_trailers="$(git -C "$WORK/plok" log -1 --format='%(trailers:only,unfold)' main)"
grep -qx 'Sinan-Orchestrator-Runtime: Claude Code' <<< "$plok_trailers" \
  && grep -qx 'Sinan-Orchestrator-Model: claude-fable-5' <<< "$plok_trailers" \
  && grep -qx 'Sinan-Orchestrator-Effort: xhigh' <<< "$plok_trailers" \
  && grep -qx 'Sinan-Builder-Model: claude-opus-5' <<< "$plok_trailers" \
  && grep -qx 'Sinan-Builder-Effort: high' <<< "$plok_trailers" \
  && grep -qx 'Sinan-Reviewer-Model: gpt-6-astra' <<< "$plok_trailers" \
  && grep -qx 'Sinan-Reviewer-Effort: high' <<< "$plok_trailers" \
  && [[ "$(printf '%s\n' "$plok_trailers" | grep -c '^Sinan-')" == "11" ]] \
  && git -C "$WORK/plok" log -1 --format='%B' main | grep -q 'Verdict: MERGEABLE' \
  && ok "merge commit carries verdict body and all 11 git-parseable Sinan-* actor trailers" \
  || bad "merge commit missing expected trailers or verdict: $plok_trailers"

# Without --message-file (and even without --report), a stamped loop branch
# still carries its 11 Sinan-* actor trailers on the merge commit; and a
# verdict file lacking a trailing newline still yields cleanly parsed trailers.
new_loop_host plnomsg
if ( cd "$WORK/plnomsg" && "$LAND" feat/loop --worktree "$WORK/plnomsg-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  plnomsg_trailers="$(git -C "$WORK/plnomsg" log -1 --format='%(trailers:only,unfold)' main)"
  [[ "$(printf '%s\n' "$plnomsg_trailers" | grep -c '^Sinan-')" == "11" ]] \
    && grep -qx 'Sinan-Reviewer-Model: gpt-6-astra' <<< "$plnomsg_trailers" \
    && ok "stamped branch without --message-file or --report still stamps merge commit trailers" \
    || bad "merge commit without --message-file missing trailers: $plnomsg_trailers"
else
  bad "stamped branch without --message-file failed: $(cat "$WORK/err")"
fi

new_loop_host plnonl
printf '**Verdict: MERGEABLE**' > "$WORK/plnonl-verdict.md"   # no trailing newline
if ( cd "$WORK/plnonl" && "$LAND" feat/loop --worktree "$WORK/plnonl-wt" \
      --report .sinan/runs/run.md --message-file "$WORK/plnonl-verdict.md" ) >"$WORK/out" 2>"$WORK/err"; then
  plnonl_trailers="$(git -C "$WORK/plnonl" log -1 --format='%(trailers:only,unfold)' main)"
  [[ "$(printf '%s\n' "$plnonl_trailers" | grep -c '^Sinan-')" == "11" ]] \
    && ok "verdict file without trailing newline still produces git-parseable merge trailers" \
    || bad "no-newline verdict broke merge trailers: $plnonl_trailers"
else
  bad "no-newline verdict landing failed: $(cat "$WORK/err")"
fi

# merge.log=true must not append a shortlog after the Sinan-* trailer paragraph.
new_loop_host plmlog
git -C "$WORK/plmlog" config merge.log true
printf '**Verdict: MERGEABLE**\n' > "$WORK/plmlog-verdict.md"
if ( cd "$WORK/plmlog" && "$LAND" feat/loop --worktree "$WORK/plmlog-wt" \
      --report .sinan/runs/run.md --message-file "$WORK/plmlog-verdict.md" ) >"$WORK/out" 2>"$WORK/err"; then
  plmlog_trailers="$(git -C "$WORK/plmlog" log -1 --format='%(trailers:only,unfold)' main)"
  [[ "$(printf '%s\n' "$plmlog_trailers" | grep -c '^Sinan-')" == "11" ]] \
    && ok "merge.log=true does not hide Sinan-* merge trailers" \
    || bad "merge.log=true broke merge trailers: $plmlog_trailers"
else
  bad "merge.log=true landing failed: $(cat "$WORK/err")"
fi

# Existing trailers (e.g. Co-authored-by) in --message-file stay parseable
# alongside the 11 Sinan-* actor trailers.
new_loop_host plcoauth
printf '**Verdict: MERGEABLE**\n\nCo-authored-by: Example <author@example.org>\n' > "$WORK/plcoauth-verdict.md"
if ( cd "$WORK/plcoauth" && "$LAND" feat/loop --worktree "$WORK/plcoauth-wt" \
      --report .sinan/runs/run.md --message-file "$WORK/plcoauth-verdict.md" ) >"$WORK/out" 2>"$WORK/err"; then
  plcoauth_trailers="$(git -C "$WORK/plcoauth" log -1 --format='%(trailers:only,unfold)' main)"
  grep -qx 'Co-authored-by: Example <author@example.org>' <<< "$plcoauth_trailers" \
    && [[ "$(printf '%s\n' "$plcoauth_trailers" | grep -c '^Sinan-')" == "11" ]] \
    && ok "existing trailers in --message-file remain parseable beside Sinan-* trailers" \
    || bad "existing trailer dropped or Sinan-* missing: $plcoauth_trailers"
else
  bad "co-author verdict landing failed: $(cat "$WORK/err")"
fi

# A git scissors line in --message-file must not hide the Sinan-* trailers.
new_loop_host plscis
printf '**Verdict: MERGEABLE**\n\n# ------------------------ >8 ------------------------\nignored below\n' > "$WORK/plscis-verdict.md"
if ( cd "$WORK/plscis" && "$LAND" feat/loop --worktree "$WORK/plscis-wt" \
      --report .sinan/runs/run.md --message-file "$WORK/plscis-verdict.md" ) >"$WORK/out" 2>"$WORK/err"; then
  plscis_trailers="$(git -C "$WORK/plscis" log -1 --format='%(trailers:only,unfold)' main)"
  [[ "$(printf '%s\n' "$plscis_trailers" | grep -c '^Sinan-')" == "11" ]] \
    && ok "git scissors line in --message-file does not hide Sinan-* merge trailers" \
    || bad "scissors line hid merge trailers: $plscis_trailers"
else
  bad "scissors verdict landing failed: $(cat "$WORK/err")"
fi

# Branch tip moving between validation and merge (e.g. during step 4's fetch)
# is refused before merging unvalidated commits.
new_loop_host plrace
add_origin plrace
mkdir -p "$WORK/race-bin"
cat > "$WORK/race-bin/git" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "fetch" ]]; then
  printf 'raced\\n' >> "$WORK/plrace-wt/file.txt"
  "$(command -v git)" -C "$WORK/plrace-wt" add -A
  "$(command -v git)" -C "$WORK/plrace-wt" commit -q -m "fix: raced during fetch"
fi
exec "$(command -v git)" "\$@"
EOF
chmod +x "$WORK/race-bin/git"
before="$(git -C "$WORK/plrace" rev-parse main)"
if ( cd "$WORK/plrace" && PATH="$WORK/race-bin:$PATH" "$LAND" feat/loop --worktree "$WORK/plrace-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "sinan-land merged commits added to the branch after pre-land validation"
else
  grep -q 'moved during landing' "$WORK/err" \
    && [ "$(git -C "$WORK/plrace" rev-parse main)" = "$before" ] \
    && ok "branch tip moving between validation and merge is refused before merge" \
    || bad "tip-race refusal wrong: $(cat "$WORK/err")"
fi

# Missing report file on branch is refused before merge.
new_loop_host plmiss
before="$(git -C "$WORK/plmiss" rev-parse main)"
if ( cd "$WORK/plmiss" && "$LAND" feat/loop --worktree "$WORK/plmiss-wt" \
      --report .sinan/runs/absent.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--report allowed a missing report file to land"
else
  grep -q 'pre-land report check failed' "$WORK/err" \
    && [ "$(git -C "$WORK/plmiss" rev-parse main)" = "$before" ] \
    && ok "--report refuses a branch missing the named report before merge" \
    || bad "--report missing-report refusal wrong: $(cat "$WORK/err")"
fi

# Mid-run checkpoint still marked `**Status:** in progress` is refused before merge.
new_loop_host plinprog
before="$(git -C "$WORK/plinprog" rev-parse main)"
cat > "$WORK/plinprog-wt/.sinan/runs/run.md" <<'EOF'
# sinan-run — feat/loop

**Status:** in progress — round 1/2 adjudicated
EOF
git -C "$WORK/plinprog-wt" add -A
git -C "$WORK/plinprog-wt" commit -q -m "docs: checkpoint" -m "$(land_trailers 1/2 orchestrator)"
if ( cd "$WORK/plinprog" && "$LAND" feat/loop --worktree "$WORK/plinprog-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--report allowed an in-progress checkpoint report to land"
else
  grep -q 'pre-land report check failed' "$WORK/err" \
    && grep -q "Status 'in progress'" "$WORK/err" \
    && [ "$(git -C "$WORK/plinprog" rev-parse main)" = "$before" ] \
    && ok "--report refuses a checkpoint still marked 'in progress' before merge" \
    || bad "--report in-progress refusal wrong: $(cat "$WORK/err")"
fi

# Missing Sinan-* trailers on a branch-own commit are refused before merge.
new_loop_host plnoprov
before="$(git -C "$WORK/plnoprov" rev-parse main)"
printf 'untrailered\n' >> "$WORK/plnoprov-wt/file.txt"
git -C "$WORK/plnoprov-wt" add -A
git -C "$WORK/plnoprov-wt" commit -q -m "fix: forgot trailers"
if ( cd "$WORK/plnoprov" && "$LAND" feat/loop --worktree "$WORK/plnoprov-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--report allowed an untrailered branch commit to land"
else
  grep -q 'pre-land provenance check failed' "$WORK/err" \
    && [ "$(git -C "$WORK/plnoprov" rev-parse main)" = "$before" ] \
    && ok "--report refuses an untrailered branch commit before merge" \
    || bad "--report provenance refusal wrong: $(cat "$WORK/err")"
fi

# Broken file:line citation in added prose is refused before merge.
new_loop_host plbadcite
before="$(git -C "$WORK/plbadcite" rev-parse main)"
printf 'Broken ref file.txt:999 here.\n' >> "$WORK/plbadcite-wt/notes.md"
git -C "$WORK/plbadcite-wt" add -A
git -C "$WORK/plbadcite-wt" commit -q -m "docs: bad citation" -m "$(land_trailers 2/2 fixer)"
if ( cd "$WORK/plbadcite" && "$LAND" feat/loop --worktree "$WORK/plbadcite-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--report allowed a broken file:line citation to land"
else
  grep -q 'pre-land citation check failed' "$WORK/err" \
    && [ "$(git -C "$WORK/plbadcite" rev-parse main)" = "$before" ] \
    && ok "--report refuses a broken prose citation before merge" \
    || bad "--report citation refusal wrong: $(cat "$WORK/err")"
fi

# Synced branch carrying an untrailered upstream commit passes provenance and citations.
new_loop_host plsync
add_origin plsync
move_origin plsync
git -C "$WORK/plsync-wt" fetch -q origin
git -C "$WORK/plsync-wt" merge -q --no-edit origin/main
if ( cd "$WORK/plsync" && "$LAND" feat/loop --worktree "$WORK/plsync-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--report lands a branch synced with an ahead origin/main"
else
  bad "--report failed on a synced branch: $(cat "$WORK/err")"
fi

# Primary-checkout landing (no linked worktree) with an unrelated untracked file
# still passes --report, while an in-progress report with no worktree is refused.
new_loop_host plnowt
git -C "$WORK/plnowt" worktree remove "$WORK/plnowt-wt"
git -C "$WORK/plnowt" switch -q feat/loop
printf 'scratch\n' > "$WORK/plnowt/untracked.tmp"
if ( cd "$WORK/plnowt" && "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--report lands without a linked worktree even with an untracked file in primary"
else
  bad "--report no-worktree happy path failed: $(cat "$WORK/err")"
fi

new_loop_host plnowtbad
cat > "$WORK/plnowtbad-wt/.sinan/runs/run.md" <<'EOF'
# sinan-run — feat/loop

````text
```
````
**Status:** in progress
EOF
git -C "$WORK/plnowtbad-wt" add -A
git -C "$WORK/plnowtbad-wt" commit -q -m "docs: back to in progress" -m "$(land_trailers 1/2 orchestrator)"
git -C "$WORK/plnowtbad" worktree remove "$WORK/plnowtbad-wt"
before="$(git -C "$WORK/plnowtbad" rev-parse main)"
if ( cd "$WORK/plnowtbad" && "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--report without a worktree allowed an in-progress report to land"
else
  grep -q "Status 'in progress'" "$WORK/err" \
    && [ "$(git -C "$WORK/plnowtbad" rev-parse main)" = "$before" ] \
    && ok "--report without a worktree still refuses Status 'in progress'" \
    || bad "--report no-worktree in-progress refusal wrong: $(cat "$WORK/err")"
fi

# Missing sibling scripts beside sinan-land fail closed when --report is passed.
new_loop_host plnobin
mkdir -p "$WORK/solo-bin"
cp "$LAND" "$SRC/bin/sinan_defs.py" "$WORK/solo-bin/"
chmod +x "$WORK/solo-bin/sinan-land"
before="$(git -C "$WORK/plnobin" rev-parse main)"
if ( cd "$WORK/plnobin" && "$WORK/solo-bin/sinan-land" feat/loop --worktree "$WORK/plnobin-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  bad "--report passed without sibling sinan-report/sinan-verify"
else
  grep -q 'no executable sinan-report beside this script' "$WORK/err" \
    && [ "$(git -C "$WORK/plnobin" rev-parse main)" = "$before" ] \
    && ok "--report refuses when sibling sinan-report is missing beside sinan-land" \
    || bad "--report missing-sibling refusal wrong: $(cat "$WORK/err")"
fi

# Pure cleanup (branch already landed) skips --report pre-land checks and says so.
new_host plalready
land_by_hand plalready
if ( cd "$WORK/plalready" && "$LAND" feat/loop --worktree "$WORK/plalready-wt" \
      --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  grep -q 'pre-land checks were skipped' "$WORK/err" \
    && ok "--report skips pre-land checks on an already-landed pure cleanup" \
    || bad "--report pure cleanup did not note skipped pre-land checks: $(cat "$WORK/err")"
else
  bad "--report failed on an already-landed pure cleanup: $(cat "$WORK/err")"
fi

# --- --report host-path & local session UUID hygiene -------------------------
mkdir -p "$WORK/custom-verdicts"

# Clean report containing accepted generic fixture examples lands via --repo <primary>/src.
new_loop_host plsubdir
mkdir -p "$WORK/plsubdir/src"
cat > "$WORK/plsubdir-wt/.sinan/runs/run.md" <<'EOF'
# sinan-run — feat/loop

**Status:** clean pass — MERGEABLE, zero actionable findings

## Notes
- Generic paths: `/home/my user/repo`, `/tmp`, `tests/fixtures/.gemini/a.json`, `tests/fixtures/[id]/.gemini/sample.json`, `.claude/agents/x.md`, `skills/sinan-branch-review/SKILL.md`.
- Portable non-ASCII and symbol agent paths: Updated `tests/café/.gemini/a.json` and `tests/C++/.gemini/fixture.json`.
- Bare pattern mentions at end of sentence: Reject paths under /.gemini/ and /.claude/.
- URLs: https://example.com/.gemini/docs, http://[::1]/.claude/docs, http://[::1]/tmp/sinan-branch-review-task.md.
- Generic UUID: `12345678-1234-1234-1234-123456789abc` (request_id=12345678-1234-1234-1234-123456789abc)
- Worktree: /
- Worktree: /<path>
EOF
printf -- '- IPv6 URL masking live HOME: http://[::1]%s/docs\n' "$HOME" >> "$WORK/plsubdir-wt/.sinan/runs/run.md"
( cd "$WORK/plsubdir-wt" && git add -A \
  && git commit -q -m "docs: clean portable report" -m "$(land_trailers 1/2 orchestrator)" )
printf '**Verdict: MERGEABLE**\n' > "$WORK/custom-verdicts/subdir-v.md"
if ( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/plsubdir/src" \
      --worktree "$WORK/plsubdir-wt" --report .sinan/runs/run.md \
      --message-file "$WORK/custom-verdicts/subdir-v.md" ) >"$WORK/out" 2>"$WORK/err"; then
  [ ! -e "$WORK/plsubdir-wt" ] && grep -q 'landed feat/loop into main' "$WORK/out" \
    && ok "--report clean portable report lands via --repo <primary>/src" \
    || bad "--report --repo <primary>/src landing state wrong: $(cat "$WORK/out")"
else
  bad "--report --repo <primary>/src clean landing failed: $(cat "$WORK/err")"
fi

# Worktree path: single-violation --message-file path leak (not caught by
# sinan-report check, caught specifically by sinan-land's own hygiene check).
new_loop_host plhygmf
printf '**Verdict: MERGEABLE**\n' > "$WORK/custom-verdicts/secret-verdict.md"
printf '\nVerdict saved at %s/custom-verdicts/secret-verdict.md\n' "$WORK" \
  >> "$WORK/plhygmf-wt/.sinan/runs/run.md"
( cd "$WORK/plhygmf-wt" && git add -A \
  && git commit -q -m "docs: leak message-file path" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhygmf" rev-parse main)"
status=0
( cd "$WORK/plhygmf" && "$LAND" feat/loop --worktree "$WORK/plhygmf-wt" \
    --report .sinan/runs/run.md \
    --message-file "$WORK/custom-verdicts/secret-verdict.md" ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q -- '--message-file' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygmf" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plhygmf-wt" ]; then
  ok "--report worktree path refuses single-violation --message-file path leak before merge"
else
  bad "--report worktree --message-file refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Worktree path: single-violation unresolved symlinked --repo leak.
new_loop_host plhyglnk
ln -s "$WORK/plhyglnk" "$WORK/plhyglnk-sym"
printf '\nCheckout symlink %s/plhyglnk-sym/file.txt\n' "$WORK" \
  >> "$WORK/plhyglnk-wt/.sinan/runs/run.md"
( cd "$WORK/plhyglnk-wt" && git add -A \
  && git commit -q -m "docs: leak symlinked repo" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhyglnk" rev-parse main)"
status=0
( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/plhyglnk-sym" \
    --worktree "$WORK/plhyglnk-wt" --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live repo/worktree' "$WORK/err" \
   && [ "$(git -C "$WORK/plhyglnk" rev-parse main)" = "$before" ]; then
  ok "--report worktree path refuses unresolved symlinked --repo path leak before merge"
else
  bad "--report worktree symlinked --repo refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# No-worktree path: single-violation live $HOME leak refused cleanly before merge.
new_loop_host plhygnowt
printf '\nRan under %s/projects/demo\n' "$HOME" >> "$WORK/plhygnowt-wt/.sinan/runs/run.md"
( cd "$WORK/plhygnowt-wt" && git add -A \
  && git commit -q -m "docs: leak live HOME" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plhygnowt" worktree remove "$WORK/plhygnowt-wt"
before="$(git -C "$WORK/plhygnowt" rev-parse main)"
status=0
( cd "$WORK/plhygnowt" && "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live \$HOME' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygnowt" rev-parse main)" = "$before" ]; then
  ok "--report no-worktree path refuses single-violation live \$HOME leak before merge"
else
  bad "--report no-worktree live HOME refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# No-worktree path: single-violation --message-file leak refused cleanly before merge.
new_loop_host plhygnowtmf
printf '**Verdict: MERGEABLE**\n' > "$WORK/custom-verdicts/nowt-verdict.md"
printf '\nVerdict at %s/custom-verdicts/nowt-verdict.md\n' "$WORK" \
  >> "$WORK/plhygnowtmf-wt/.sinan/runs/run.md"
( cd "$WORK/plhygnowtmf-wt" && git add -A \
  && git commit -q -m "docs: leak no-wt message-file" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plhygnowtmf" worktree remove "$WORK/plhygnowtmf-wt"
before="$(git -C "$WORK/plhygnowtmf" rev-parse main)"
status=0
( cd "$WORK/plhygnowtmf" && "$LAND" feat/loop --report .sinan/runs/run.md \
    --message-file "$WORK/custom-verdicts/nowt-verdict.md" ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q -- '--message-file' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygnowtmf" rev-parse main)" = "$before" ]; then
  ok "--report no-worktree path refuses single-violation --message-file leak before merge"
else
  bad "--report no-worktree --message-file refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Worktree path: single-violation unresolved symlinked --worktree alias (caught
# specifically by sinan-land's raw_worktree extra root after check passes on the
# resolved worktree path).
new_loop_host plhygwtsym
ln -s "$WORK/plhygwtsym-wt" "$WORK/plhygwtsym-link"
printf '\nWorktree symlink %s/plhygwtsym-link/file.txt\n' "$WORK" \
  >> "$WORK/plhygwtsym-wt/.sinan/runs/run.md"
( cd "$WORK/plhygwtsym-wt" && git add -A \
  && git commit -q -m "docs: leak symlinked worktree" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhygwtsym" rev-parse main)"
status=0
( cd "$WORK/plhygwtsym" && "$LAND" feat/loop --worktree "$WORK/plhygwtsym-link" \
    --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live repo/worktree' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygwtsym" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plhygwtsym-wt" ]; then
  ok "--report worktree path refuses single-violation unresolved symlinked --worktree alias before merge"
else
  bad "--report worktree symlinked --worktree refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Single-violation symlinked --message-file whose resolved physical target
# (distinct from the symlink path and not a static temp verdict name) leaks in
# the report — fails if Path(text).resolve() is dropped from _add_exact_path.
new_loop_host plhygmfsym
printf '**Verdict: MERGEABLE**\n' > "$WORK/custom-verdicts/physical-verdict-target.md"
ln -s "$WORK/custom-verdicts/physical-verdict-target.md" "$WORK/custom-verdicts/verdict-alias.md"
printf '\nSaved notes at %s/custom-verdicts/physical-verdict-target.md\n' "$WORK" \
  >> "$WORK/plhygmfsym-wt/.sinan/runs/run.md"
( cd "$WORK/plhygmfsym-wt" && git add -A \
  && git commit -q -m "docs: leak resolved message-file target" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhygmfsym" rev-parse main)"
status=0
( cd "$WORK/plhygmfsym" && "$LAND" feat/loop --worktree "$WORK/plhygmfsym-wt" \
    --report .sinan/runs/run.md \
    --message-file "$WORK/custom-verdicts/verdict-alias.md" ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q -- '--message-file' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygmfsym" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plhygmfsym-wt" ]; then
  ok "--report worktree path refuses single-violation resolved physical target of symlinked --message-file"
else
  bad "--report symlinked --message-file physical target refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Nested tilde scratch path and backticked session label refusal in sinan-land.
new_loop_host plhygtilde
printf '\nSaved `~/projects/acme/.claude/scratch/verdict.md`\n' \
  >> "$WORK/plhygtilde-wt/.sinan/runs/run.md"
( cd "$WORK/plhygtilde-wt" && git add -A \
  && git commit -q -m "docs: leak nested tilde scratch" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plhygtilde" worktree remove "$WORK/plhygtilde-wt"
before="$(git -C "$WORK/plhygtilde" rev-parse main)"
status=0
( cd "$WORK/plhygtilde" && "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'agent scratch path' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygtilde" rev-parse main)" = "$before" ]; then
  ok "--report refuses nested tilde-relative scratch path before merge"
else
  bad "--report nested tilde refusal wrong (exit $status): $(cat "$WORK/err")"
fi

new_loop_host plhygbtuuid
printf '\n`Session UUID:` `00000000-0000-4000-8000-000000000002`\n' \
  >> "$WORK/plhygbtuuid-wt/.sinan/runs/run.md"
( cd "$WORK/plhygbtuuid-wt" && git add -A \
  && git commit -q -m "docs: leak backticked session UUID" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plhygbtuuid" worktree remove "$WORK/plhygbtuuid-wt"
before="$(git -C "$WORK/plhygbtuuid" rev-parse main)"
status=0
( cd "$WORK/plhygbtuuid" && "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'local session UUID' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygbtuuid" rev-parse main)" = "$before" ]; then
  ok "--report refuses backticked session UUID label before merge"
else
  bad "--report backticked session UUID refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Fail-closed on git rev-parse --show-prefix failure for both worktree and
# no-worktree --repo <shortcut>/src paths (failing specifically on the shortcut
# subdir so sinan-land's own --show-prefix discovery is exercised directly).
REAL_GIT="$(command -v git)"
mkdir -p "$WORK/fake-prefix-git"
cat > "$WORK/fake-prefix-git/git" <<EOF
#!/usr/bin/env bash
has_prefix=0
for arg in "\$@"; do
  [[ "\$arg" == "--show-prefix" ]] && has_prefix=1
done
case "\$(pwd -P)" in
  */src)
    if (( has_prefix )); then
      echo "fatal: simulated show-prefix failure" >&2
      exit 128
    fi
    ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$WORK/fake-prefix-git/git"

new_loop_host plhygprefwt
mkdir -p "$WORK/plhygprefwt/src"
ln -s "$WORK/plhygprefwt" "$WORK/plhygprefwt-shortcut"
printf '\nShortcut path %s/plhygprefwt-shortcut/README.md\n' "$WORK" \
  >> "$WORK/plhygprefwt-wt/.sinan/runs/run.md"
( cd "$WORK/plhygprefwt-wt" && git add -A \
  && git commit -q -m "docs: leak shortcut readme" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhygprefwt" rev-parse main)"
status=0
( cd "$WORK" && PATH="$WORK/fake-prefix-git:$PATH" "$LAND" feat/loop \
    --repo "$WORK/plhygprefwt-shortcut/src" --worktree "$WORK/plhygprefwt-wt" \
    --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed: git rev-parse --show-prefix failed' \
   && [ "$(git -C "$WORK/plhygprefwt" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plhygprefwt-wt" ]; then
  ok "--report worktree path fails closed when git rev-parse --show-prefix fails"
else
  bad "--report worktree --show-prefix fail-closed wrong (exit $status): $(cat "$WORK/err")"
fi

new_loop_host plhygprefnowt
mkdir -p "$WORK/plhygprefnowt/src"
ln -s "$WORK/plhygprefnowt" "$WORK/plhygprefnowt-shortcut"
printf '\nShortcut path %s/plhygprefnowt-shortcut/README.md\n' "$WORK" \
  >> "$WORK/plhygprefnowt-wt/.sinan/runs/run.md"
( cd "$WORK/plhygprefnowt-wt" && git add -A \
  && git commit -q -m "docs: leak shortcut readme" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plhygprefnowt" worktree remove "$WORK/plhygprefnowt-wt"
before="$(git -C "$WORK/plhygprefnowt" rev-parse main)"
status=0
( cd "$WORK" && PATH="$WORK/fake-prefix-git:$PATH" "$LAND" feat/loop \
    --repo "$WORK/plhygprefnowt-shortcut/src" \
    --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed: git rev-parse --show-prefix failed' \
   && [ "$(git -C "$WORK/plhygprefnowt" rev-parse main)" = "$before" ]; then
  ok "--report no-worktree path fails closed when git rev-parse --show-prefix fails"
else
  bad "--report no-worktree --show-prefix fail-closed wrong (exit $status): $(cat "$WORK/err")"
fi

# Single-violation --repo <shortcut>/src shortcut-root derivation (both worktree
# and no-worktree paths): leaking ONLY <shortcut>/README.md must be refused.
new_loop_host plhygshortwt
mkdir -p "$WORK/plhygshortwt/src"
ln -s "$WORK/plhygshortwt" "$WORK/plhygshortwt-shortcut"
printf '\nShortcut file: %s/plhygshortwt-shortcut/README.md\n' "$WORK" \
  >> "$WORK/plhygshortwt-wt/.sinan/runs/run.md"
( cd "$WORK/plhygshortwt-wt" && git add -A \
  && git commit -q -m "docs: leak shortcut root only" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhygshortwt" rev-parse main)"
status=0
( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/plhygshortwt-shortcut/src" \
    --worktree "$WORK/plhygshortwt-wt" --report .sinan/runs/run.md ) \
    >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live repo/worktree' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygshortwt" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plhygshortwt-wt" ]; then
  ok "--report worktree path refuses single-violation --repo <shortcut>/src root leak"
else
  bad "--report worktree shortcut-root leak refusal wrong (exit $status): $(cat "$WORK/err")"
fi

new_loop_host plhygshortnowt
mkdir -p "$WORK/plhygshortnowt/src"
ln -s "$WORK/plhygshortnowt" "$WORK/plhygshortnowt-shortcut"
printf '\nShortcut file: %s/plhygshortnowt-shortcut/README.md\n' "$WORK" \
  >> "$WORK/plhygshortnowt-wt/.sinan/runs/run.md"
( cd "$WORK/plhygshortnowt-wt" && git add -A \
  && git commit -q -m "docs: leak shortcut root only" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plhygshortnowt" worktree remove "$WORK/plhygshortnowt-wt"
before="$(git -C "$WORK/plhygshortnowt" rev-parse main)"
status=0
( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/plhygshortnowt-shortcut/src" \
    --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live repo/worktree' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygshortnowt" rev-parse main)" = "$before" ]; then
  ok "--report no-worktree path refuses single-violation --repo <shortcut>/src root leak"
else
  bad "--report no-worktree shortcut-root leak refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Single-violation unresolved --message-file spelling through a symlinked parent
# directory (kills dropping raw_message_file registration in sinan-land).
new_loop_host plhygmfraw
printf '**Verdict: MERGEABLE**\n' > "$WORK/custom-verdicts/verdict.txt"
ln -s "$WORK/custom-verdicts" "$WORK/verdict-parent-link"
printf '\nSaved verdict at %s/verdict-parent-link/verdict.txt\n' "$WORK" \
  >> "$WORK/plhygmfraw-wt/.sinan/runs/run.md"
( cd "$WORK/plhygmfraw-wt" && git add -A \
  && git commit -q -m "docs: leak unresolved symlink-parent message-file" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plhygmfraw" rev-parse main)"
status=0
( cd "$WORK/plhygmfraw" && "$LAND" feat/loop --worktree "$WORK/plhygmfraw-wt" \
    --report .sinan/runs/run.md \
    --message-file "$WORK/verdict-parent-link/verdict.txt" ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q -- '--message-file' "$WORK/err" \
   && [ "$(git -C "$WORK/plhygmfraw" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plhygmfraw-wt" ]; then
  ok "--report refuses single-violation unresolved symlink-parent --message-file path"
else
  bad "--report unresolved symlink-parent --message-file refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Finalized report committed with CRLF endings under core.autocrlf=false and
# unchanged on disk must pass worktree sinan-land --report cleanly.
new_loop_host plcrlf
git -C "$WORK/plcrlf-wt" config core.autocrlf false
printf '# sinan-run - feat/loop\r\n\r\n**Status:** clean pass - MERGEABLE\r\n' \
  > "$WORK/plcrlf-wt/.sinan/runs/run.md"
( cd "$WORK/plcrlf-wt" && git add -A \
  && git commit -q -m "docs: clean finalized CRLF report" -m "$(land_trailers 1/2 orchestrator)" )
eol_line="$(git -C "$WORK/plcrlf-wt" ls-files --eol -- .sinan/runs/run.md)"
if printf '%s\n' "$eol_line" | grep -q 'i/crlf' \
   && printf '%s\n' "$eol_line" | grep -q 'w/crlf' \
   && ( cd "$WORK/plcrlf" && "$LAND" feat/loop --worktree "$WORK/plcrlf-wt" \
        --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  [ ! -e "$WORK/plcrlf-wt" ] && grep -q 'landed feat/loop into main' "$WORK/out" \
    && ok "--report worktree path lands an unchanged finalized CRLF report" \
    || bad "--report worktree CRLF landing state wrong: $(cat "$WORK/out")"
else
  bad "--report worktree CRLF landing failed ($eol_line): $(cat "$WORK/err")"
fi

# Finalized report committed under core.autocrlf=true (i/lf w/crlf, clean
# status, non-ASCII text) must also pass worktree sinan-land --report cleanly.
new_loop_host plcrlfauto
git -C "$WORK/plcrlfauto-wt" config core.autocrlf true
printf '# sinan-run — feat/loop\r\n\r\n**Status:** clean pass — MERGEABLE\r\n' \
  > "$WORK/plcrlfauto-wt/.sinan/runs/run.md"
( cd "$WORK/plcrlfauto-wt" && git -c core.safecrlf=false add -A \
  && git commit -q -m "docs: clean finalized Git-normalized CRLF report" -m "$(land_trailers 1/2 orchestrator)" )
eol_line="$(git -C "$WORK/plcrlfauto-wt" ls-files --eol -- .sinan/runs/run.md)"
status_line="$(git -C "$WORK/plcrlfauto-wt" status --porcelain)"
if printf '%s\n' "$eol_line" | grep -q 'i/lf' \
   && printf '%s\n' "$eol_line" | grep -q 'w/crlf' \
   && [[ -z "$status_line" ]] \
   && ( cd "$WORK/plcrlfauto" && "$LAND" feat/loop --worktree "$WORK/plcrlfauto-wt" \
        --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  [ ! -e "$WORK/plcrlfauto-wt" ] && grep -q 'landed feat/loop into main' "$WORK/out" \
    && ok "--report worktree path lands a clean Git-normalized CRLF report (core.autocrlf=true, i/lf w/crlf)" \
    || bad "--report worktree Git-normalized CRLF landing state wrong: $(cat "$WORK/out")"
else
  bad "--report worktree Git-normalized CRLF landing failed ($eol_line, status='$status_line'): $(cat "$WORK/err")"
fi

# C-locale (LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0): non-ASCII sibling
# worktree must not crash worktree or no-worktree landing on a clean ASCII report,
# --repo <shortcut>/données must still derive <shortcut> in both modes, and
# non-ASCII $HOME must still match its UTF-8 spelling in Markdown reports.
LAND_CAFE="$(printf 'caf\303\251')"
LAND_DONNEES="$(printf 'donn\303\251es')"
new_loop_host plclocwt
git -C "$WORK/plclocwt" worktree add -q -b feat/other-cafe "$WORK/plclocwt-$LAND_CAFE" main
cat > "$WORK/plclocwt-wt/.sinan/runs/run.md" <<'EOF'
# sinan-run - feat/loop

**Status:** clean pass - MERGEABLE
EOF
( cd "$WORK/plclocwt-wt" && git add -A \
  && git commit -q -m "docs: clean ASCII report" -m "$(land_trailers 1/2 orchestrator)" )
if ( cd "$WORK/plclocwt" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
      "$LAND" feat/loop --worktree "$WORK/plclocwt-wt" --report .sinan/runs/run.md ) \
      >"$WORK/out" 2>"$WORK/err"; then
  ok "--report worktree path lands clean ASCII report under C locale with non-ASCII sibling worktree"
else
  bad "--report worktree C-locale non-ASCII sibling worktree failed: $(cat "$WORK/err")"
fi

new_loop_host plclocnowt
git -C "$WORK/plclocnowt" worktree add -q -b feat/other-cafe "$WORK/plclocnowt-$LAND_CAFE" main
cat > "$WORK/plclocnowt-wt/.sinan/runs/run.md" <<'EOF'
# sinan-run - feat/loop

**Status:** clean pass - MERGEABLE
EOF
( cd "$WORK/plclocnowt-wt" && git add -A \
  && git commit -q -m "docs: clean ASCII report" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plclocnowt" worktree remove "$WORK/plclocnowt-wt"
if ( cd "$WORK/plclocnowt" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
      "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err"; then
  ok "--report no-worktree path lands clean ASCII report under C locale with non-ASCII sibling worktree"
else
  bad "--report no-worktree C-locale non-ASCII sibling worktree failed: $(cat "$WORK/err")"
fi

LAND_CAFE_HOME="$WORK/land-home-$LAND_CAFE"
mkdir -p "$LAND_CAFE_HOME"
new_loop_host plclochome
printf '\nRan from %s/project\n' "$LAND_CAFE_HOME" >> "$WORK/plclochome-wt/.sinan/runs/run.md"
( cd "$WORK/plclochome-wt" && git add -A \
  && git commit -q -m "docs: leak non-ASCII HOME" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plclochome" worktree remove "$WORK/plclochome-wt"
before="$(git -C "$WORK/plclochome" rev-parse main)"
status=0
( cd "$WORK/plclochome" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 HOME="$LAND_CAFE_HOME" \
    "$LAND" feat/loop --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live \$HOME' "$WORK/err" \
   && [ "$(git -C "$WORK/plclochome" rev-parse main)" = "$before" ]; then
  ok "--report refuses non-ASCII \$HOME under C locale before merge"
else
  bad "--report C-locale non-ASCII HOME refusal wrong (exit $status): $(cat "$WORK/err")"
fi

new_loop_host plclocshortwt
mkdir -p "$WORK/plclocshortwt/$LAND_DONNEES"
ln -s "$WORK/plclocshortwt" "$WORK/plclocshortwt-shortcut"
printf '\nSee %s/plclocshortwt-shortcut/README.md\n' "$WORK" \
  >> "$WORK/plclocshortwt-wt/.sinan/runs/run.md"
( cd "$WORK/plclocshortwt-wt" && git add -A \
  && git commit -q -m "docs: leak shortcut root under C locale" -m "$(land_trailers 1/2 orchestrator)" )
before="$(git -C "$WORK/plclocshortwt" rev-parse main)"
status=0
( cd "$WORK" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
    "$LAND" feat/loop --repo "$WORK/plclocshortwt-shortcut/$LAND_DONNEES" \
    --worktree "$WORK/plclocshortwt-wt" --report .sinan/runs/run.md ) \
    >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live repo/worktree' "$WORK/err" \
   && [ "$(git -C "$WORK/plclocshortwt" rev-parse main)" = "$before" ] \
   && [ -d "$WORK/plclocshortwt-wt" ]; then
  ok "--report worktree path derives <shortcut> root from --repo <shortcut>/données under C locale"
else
  bad "--report worktree C-locale shortcut-root refusal wrong (exit $status): $(cat "$WORK/err")"
fi

new_loop_host plclocshortnowt
mkdir -p "$WORK/plclocshortnowt/$LAND_DONNEES"
ln -s "$WORK/plclocshortnowt" "$WORK/plclocshortnowt-shortcut"
printf '\nSee %s/plclocshortnowt-shortcut/README.md\n' "$WORK" \
  >> "$WORK/plclocshortnowt-wt/.sinan/runs/run.md"
( cd "$WORK/plclocshortnowt-wt" && git add -A \
  && git commit -q -m "docs: leak shortcut root under C locale" -m "$(land_trailers 1/2 orchestrator)" )
git -C "$WORK/plclocshortnowt" worktree remove "$WORK/plclocshortnowt-wt"
before="$(git -C "$WORK/plclocshortnowt" rev-parse main)"
status=0
( cd "$WORK" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
    "$LAND" feat/loop --repo "$WORK/plclocshortnowt-shortcut/$LAND_DONNEES" \
    --report .sinan/runs/run.md ) >"$WORK/out" 2>"$WORK/err" || status=$?
if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
   && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
   && grep -q 'live repo/worktree' "$WORK/err" \
   && [ "$(git -C "$WORK/plclocshortnowt" rev-parse main)" = "$before" ]; then
  ok "--report no-worktree path derives <shortcut> root from --repo <shortcut>/données under C locale"
else
  bad "--report no-worktree C-locale shortcut-root refusal wrong (exit $status): $(cat "$WORK/err")"
fi

# Additional pattern refusals in sinan-land: 1) ordered-list, __bold__, non-ASCII
# metadata/--message-file, quoted "--message-file", and backticked `child` UUID.
land_hyg_pattern() { # $1 name, $2 line, $3 want_label
  local name="$1" leak="$2" want="$3" before status=0
  new_loop_host "$name"
  printf '\n%s\n' "$leak" >> "$WORK/$name-wt/.sinan/runs/run.md"
  ( cd "$WORK/$name-wt" && git add -A \
    && git commit -q -m "docs: leak pattern" -m "$(land_trailers 1/2 orchestrator)" )
  git -C "$WORK/$name" worktree remove "$WORK/$name-wt"
  before="$(git -C "$WORK/$name" rev-parse main)"
  ( cd "$WORK/$name" && "$LAND" feat/loop --report .sinan/runs/run.md ) \
    >"$WORK/out" 2>"$WORK/err" || status=$?
  if (( status == 1 )) && ! grep -q 'Traceback' "$WORK/err" \
     && tail -1 "$WORK/err" | grep -q '^sinan-land: pre-land report hygiene check failed' \
     && grep -qF "$want" "$WORK/err" \
     && [ "$(git -C "$WORK/$name" rev-parse main)" = "$before" ]; then
    ok "--report refuses pattern ($want: $leak)"
  else
    bad "--report pattern refusal wrong for $name (exit $status): $(cat "$WORK/err")"
  fi
}
land_hyg_pattern plhygord   '1) Worktree: /srv/project/staging' 'host-local metadata path'
land_hyg_pattern plhygbold  '__Primary checkout:__ /opt/team/project' 'host-local metadata path'
land_hyg_pattern plhygna1   'Worktree: /資料/專案' 'host-local metadata path'
land_hyg_pattern plhygna2   'Ran `sinan-land feat/x --message-file /資料/評語.md`' 'expanded --message-file path'
land_hyg_pattern plhygqmf   'Ran `sinan-land feat/review "--message-file" "/var/notes/review.md"`' 'expanded --message-file path'
land_hyg_pattern plhygchild 'Resumed `child` `00000000-0000-4000-8000-000000000002`' 'local session UUID'
land_hyg_pattern plhygconvu 'Conversation UUID: 00000000-0000-4000-8000-000000000002' 'local session UUID'
land_hyg_pattern plhyglocs  'Local session: 00000000-0000-4000-8000-000000000002' 'local session UUID'
land_hyg_pattern plhygsid   '"session_id": "00000000-0000-4000-8000-000000000002"' 'local session UUID'

# --- Python port edge-case regressions (2026-12-08 review findings) ----------

# Trailing space in a repository path must not be stripped by git_out().
new_host "spproj"
new_host "spproj "
sp_before="$(git -C "$WORK/spproj" rev-parse main)"
sp_tip="$(git -C "$WORK/spproj -wt" rev-parse HEAD)"
if ( cd "$WORK" && "$LAND" feat/loop --repo "$WORK/spproj " --worktree "$WORK/spproj -wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "a checkout path ending in a trailing space lands cleanly"
else
  bad "trailing-space checkout failed: $(cat "$WORK/err")"
fi
check "the trailing-space repo received the merge, not its trimmed sibling" \
  sh -c "git -C '$WORK/spproj ' merge-base --is-ancestor $sp_tip main \
    && [ \"\$(git -C '$WORK/spproj' rev-parse main)\" = '$sp_before' ]"

# U+2028 inside a branch name must not split porcelain lines in parse_worktrees().
new_host u2028
U2028_BRANCH="$(printf 'topic\342\200\250review')"
( cd "$WORK/u2028" && git branch topic feat/loop \
  && git worktree add -q -b "$U2028_BRANCH" "$WORK/u2028-other" main )
if ( cd "$WORK/u2028" && "$LAND" topic --worktree "$WORK/u2028-other" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "parse_worktrees split U+2028 and removed another branch's worktree"
else
  grep -q 'holds .*not topic' "$WORK/err" && [ -d "$WORK/u2028-other" ] \
    && ok "a worktree holding a branch with U+2028 is not confused with a prefix branch" \
    || bad "U+2028 worktree refusal wrong: $(cat "$WORK/err")"
fi

# Verdict file tracked only on the starting branch survives git switch because
# sinan-land retains the exact bytes validated in step 3b.
new_host vswitch
( cd "$WORK/vswitch" && git switch -qc starting \
  && printf '**Verdict: MERGEABLE**\n\nFrom starting branch.\n' > verdict-only-here.md \
  && git add verdict-only-here.md && git commit -qm "add verdict on starting branch" )
if ( cd "$WORK/vswitch" && "$LAND" feat/loop --worktree "$WORK/vswitch-wt" \
       --message-file verdict-only-here.md ) >"$WORK/out" 2>"$WORK/err"; then
  git -C "$WORK/vswitch" log -1 --format=%B main | grep -q 'From starting branch.' \
    && ok "a verdict file present only on the starting branch lands intact across git switch" \
    || bad "verdict body missing after switch: $(git -C "$WORK/vswitch" log -1 --format=%B main)"
else
  bad "verdict file vanishing across git switch failed: $(cat "$WORK/err")"
fi

# An executable sinan-todo with a missing shebang interpreter must not crash
# after merge and branch deletion; it degrades to a note like an absent check.
mkdir -p "$WORK/badsheb-bin"
cp "$LAND" "$SRC/bin/sinan_defs.py" "$WORK/badsheb-bin/"
printf '#!/no/such/interpreter-sinan-test\n' > "$WORK/badsheb-bin/sinan-todo"
chmod +x "$WORK/badsheb-bin/sinan-todo"
new_host badsheb
tip="$(git -C "$WORK/badsheb-wt" rev-parse HEAD)"
if ( cd "$WORK/badsheb" && "$WORK/badsheb-bin/sinan-land" feat/loop \
       --worktree "$WORK/badsheb-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  grep -q 'could not be executed' "$WORK/err" \
    && git -C "$WORK/badsheb" merge-base --is-ancestor "$tip" main \
    && ok "a broken-shebang sinan-todo degrades to a note over an intact landing" \
    || bad "broken-shebang sinan-todo note or merge missing: $(cat "$WORK/err")"
else
  bad "broken-shebang sinan-todo crashed an intact landing: $(cat "$WORK/err")"
fi

# Form feed (`\x0c`) and NUL bytes in --message-file must not bypass verdict check.
new_host vff
printf 'Verdict: MERGEABLE\014| pending\n' > "$WORK/verdict-ff.md"
if ( cd "$WORK/vff" && "$LAND" feat/loop --worktree "$WORK/vff-wt" \
       --message-file "$WORK/verdict-ff.md" ) >"$WORK/out" 2>"$WORK/err"; then
  bad "verdict with form-feed before '|' placeholder was accepted"
else
  grep -q 'does not state a MERGEABLE verdict' "$WORK/err" \
    && ok "form-feed before '|' placeholder in --message-file is refused" \
    || bad "form-feed verdict refusal wrong: $(cat "$WORK/err")"
fi
new_host vnul
printf 'MERGEABLE\nNOT MERGE\000ABLE\n' > "$WORK/verdict-nul.md"
if ( cd "$WORK/vnul" && "$LAND" feat/loop --worktree "$WORK/vnul-wt" \
       --message-file "$WORK/verdict-nul.md" ) >"$WORK/out" 2>"$WORK/err"; then
  bad "verdict containing a NUL byte was accepted"
else
  grep -q 'does not state a MERGEABLE verdict' "$WORK/err" \
    && ok "NUL byte in --message-file is refused" \
    || bad "NUL verdict refusal wrong: $(cat "$WORK/err")"
fi

# Symlink to /dev/null at .sinan/bindings.md must refuse as non-regular file.
new_host devnullb
( cd "$WORK/devnullb" && mkdir -p .sinan && ln -s /dev/null .sinan/bindings.md )
land_refuses "a bindings.md symlinked to /dev/null refuses instead of falling through" \
  devnullb 'could not be read' sole

# Unexpected refs/remotes/origin/HEAD target must fail closed naming origin/HEAD.
new_host badorighead
git -C "$WORK/badorighead" symbolic-ref refs/remotes/origin/HEAD refs/heads/develop
land_refuses "an unexpected origin/HEAD target fails closed naming origin/HEAD" \
  badorighead 'came from origin/HEAD' sole

# Byte-exact refusal parity helper (F3, F6a): asserts sinan-land, sinan-preflight,
# and sinan-land-squash emit byte-identical refusal payloads after stripping each
# script's own prefix, with empty preflight stdout and no ASCII backslash escapes.
refusal_parity_3() {  # $1 label, $2 host, $3.. optional env VAR=VAL pairs
  local label="$1" host="$2"
  shift 2
  local land_rc=0 pf_rc=0 sq_rc=0
  ( cd "$WORK/$host" && env "$@" "$LAND" feat/loop --worktree "$WORK/$host-wt" ) \
    >"$WORK/par-land.out" 2>"$WORK/par-land.err" || land_rc=$?
  ( cd "$WORK/$host" && env "$@" "$SRC/bin/sinan-preflight" --repo "$WORK/$host" \
    --orchestrator-runtime claude --orchestrator-model claude-opus-5 \
    --orchestrator-effort high --branch loop/parity-probe ) \
    >"$WORK/par-pf.out" 2>"$WORK/par-pf.err" || pf_rc=$?
  ( cd "$WORK/$host" && env "$@" "$SRC/bin/sinan-land-squash" feat/loop --worktree "$WORK/$host-wt" ) \
    >"$WORK/par-sq.out" 2>"$WORK/par-sq.err" || sq_rc=$?
  if python3 - "$WORK/par-land.err" "$WORK/par-pf.err" "$WORK/par-pf.out" \
       "$WORK/par-sq.err" "$land_rc" "$pf_rc" "$sq_rc" <<'PY'
import sys
from pathlib import Path
land_err = Path(sys.argv[1]).read_bytes()
pf_err = Path(sys.argv[2]).read_bytes()
pf_out = Path(sys.argv[3]).read_bytes()
sq_err = Path(sys.argv[4]).read_bytes()
land_rc, pf_rc, sq_rc = int(sys.argv[5]), int(sys.argv[6]), int(sys.argv[7])
if (land_rc, pf_rc, sq_rc) != (1, 1, 1):
    sys.stderr.write(f"exit codes land={land_rc} preflight={pf_rc} squash={sq_rc}\n")
    raise SystemExit(1)
if pf_out != b"":
    sys.stderr.write(f"preflight printed stdout: {pf_out!r}\n")
    raise SystemExit(1)
land_lines = land_err.splitlines()
if len(land_lines) != 1 or not land_lines[0].startswith(b"sinan-land: "):
    sys.stderr.write(f"unexpected land stderr: {land_err!r}\n")
    raise SystemExit(1)
pf_lines = [ln for ln in pf_err.splitlines() if ln.strip()]
if any(not ln.startswith(b"sinan-preflight: ") for ln in pf_lines):
    sys.stderr.write(f"unexpected preflight stderr: {pf_err!r}\n")
    raise SystemExit(1)
pf_fails = [ln for ln in pf_lines if ln.startswith(b"sinan-preflight: FAIL ")]
if len(pf_fails) != 1 or pf_lines[-1] != pf_fails[0]:
    sys.stderr.write(f"unexpected preflight FAIL lines: {pf_lines!r}\n")
    raise SystemExit(1)
sq_lines = sq_err.splitlines()
if len(sq_lines) != 1 or not sq_lines[0].startswith(b"sinan-land-squash: "):
    sys.stderr.write(f"unexpected land-squash stderr: {sq_err!r}\n")
    raise SystemExit(1)
p_land = land_lines[0][len(b"sinan-land: "):]
p_pf = pf_fails[0][len(b"sinan-preflight: FAIL "):]
p_sq = sq_lines[0][len(b"sinan-land-squash: "):]
if not (p_land == p_pf == p_sq):
    sys.stderr.write(f"payload mismatch:\n  land:   {p_land!r}\n  pf:     {p_pf!r}\n  squash: {p_sq!r}\n")
    raise SystemExit(1)
if b"\\u2014" in p_land or b"\\xe9" in p_land or b"\xe2\x80\x94" not in p_land:
    sys.stderr.write(f"bad UTF-8/ASCII encoding in payload: {p_land!r}\n")
    raise SystemExit(1)
PY
  then
    ok "$label"
  else
    bad "$label"
  fi
}

# S7: a Default branch binding whose branch exists nowhere on the host is
# refused through sinan_defs with the same words sinan-preflight emits, even
# when a tag and another remote's tracking ref share the name.
new_host s7missing
( cd "$WORK/s7missing" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `nosuchbranch`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings \
  && git tag nosuchbranch \
  && git update-ref refs/remotes/upstream/nosuchbranch HEAD )
before="$(git -C "$WORK/s7missing" rev-parse main)"
land_refuses "S7: a bound default that exists nowhere is refused through sinan_defs" \
  s7missing "the Default branch binding in \.sinan/bindings\.md names 'nosuchbranch', which exists nowhere on this host (neither refs/heads/nosuchbranch nor refs/remotes/origin/nosuchbranch) — repair it with the user" sole
refusal_parity_3 "S7: sinan-land, sinan-preflight, and sinan-land-squash emit byte-identical refusal payloads" s7missing
check "S7: the nonexistent-binding refusal merged nothing" \
  [ "$(git -C "$WORK/s7missing" rev-parse main)" = "$before" ]

# S7 boundary: a rev-parse expression (`main~0`) does not pass existence check.
new_host s7revexpr
( cd "$WORK/s7revexpr" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `main~0`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
land_refuses "S7: a rev-parse expression is refused through sinan_defs" \
  s7revexpr "names 'main~0', which exists nowhere on this host" sole

# S12: an origin/HEAD naming a deleted ref fails closed through sinan_defs with
# the same words sinan-preflight emits (never falling through to main or a tag).
new_host s12gone
( cd "$WORK/s12gone" && git tag gone \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone )
before="$(git -C "$WORK/s12gone" rev-parse main)"
land_refuses "S12: an origin/HEAD naming a deleted ref is refused through sinan_defs" \
  s12gone "origin/HEAD points to refs/remotes/origin/gone, which does not exist on this host — repair it" sole
check "S12: the broken origin/HEAD refusal merged nothing" \
  [ "$(git -C "$WORK/s12gone" rev-parse main)" = "$before" ]
( cd "$WORK/s12gone" && mkdir -p .sinan && printf '# sinan bindings\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
before_par="$(git -C "$WORK/s12gone" rev-parse main)"
refusal_parity_3 "S12: sinan-land, sinan-preflight, and sinan-land-squash emit byte-identical refusal payloads" s12gone
refusal_parity_3 "S12 (F3): byte-identical refusal payloads under PYTHONIOENCODING=ascii" s12gone PYTHONIOENCODING=ascii
check "S12: the parity-run refusal merged nothing" \
  [ "$(git -C "$WORK/s12gone" rev-parse main)" = "$before_par" ]

# F1: a surviving local branch (`refs/heads/main`) must NOT mask a deleted
# `origin/HEAD` target (`refs/remotes/origin/main` removed via `git branch -dr`).
new_host s12local
( cd "$WORK/s12local" && mkdir -p .sinan && printf '# sinan bindings\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings \
  && git update-ref refs/remotes/origin/main HEAD \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main \
  && git branch -dr origin/main >/dev/null 2>&1 )
before="$(git -C "$WORK/s12local" rev-parse main)"
land_refuses "S12 (F1): deleted origin/HEAD target still refuses when local branch of same name survives" \
  s12local "origin/HEAD points to refs/remotes/origin/main, which does not exist on this host — repair it" sole
refusal_parity_3 "S12 (F1): surviving-local refusal payload matches byte-for-byte across all three scripts" s12local
check "S12 (F1): the surviving-local refusal merged nothing" \
  [ "$(git -C "$WORK/s12local" rev-parse main)" = "$before" ]

# S13: a Default branch binding written as origin/<name> is refused as not a
# branch name through sinan_defs, even when trunk and origin/trunk exist.
new_host s13origin
( cd "$WORK/s13origin" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `origin/trunk`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings \
  && git branch trunk && git update-ref refs/remotes/origin/trunk HEAD )
before="$(git -C "$WORK/s13origin" rev-parse main)"
land_refuses "S13: a binding written as origin/<name> is refused as not a branch name" \
  s13origin "the Default branch binding in \.sinan/bindings\.md is 'origin/trunk', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user$" sole
refusal_parity_3 "S13: sinan-land, sinan-preflight, and sinan-land-squash emit byte-identical refusal payloads" s13origin
refusal_parity_3 "S13 (F3): byte-identical refusal payloads under PYTHONIOENCODING=ascii" s13origin PYTHONIOENCODING=ascii
check "S13: the origin/<name> refusal merged nothing" \
  [ "$(git -C "$WORK/s13origin" rev-parse main)" = "$before" ]

# F4/F14: S13 static message never recommends a concrete invalid binding.
new_host s13head
( cd "$WORK/s13head" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `origin/HEAD`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
land_refuses "S13 (F14): binding origin/HEAD uses static refusal without recommending HEAD" \
  s13head "the Default branch binding in \.sinan/bindings\.md is 'origin/HEAD', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user$" sole
refusal_parity_3 "S13 (F14): origin/HEAD refusal payload matches byte-for-byte across all three scripts" s13head
new_host s13nested
( cd "$WORK/s13nested" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `origin/origin/release`\n' > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
land_refuses "S13 (F14): binding origin/origin/release uses static refusal without recommending origin/release" \
  s13nested "the Default branch binding in \.sinan/bindings\.md is 'origin/origin/release', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user$" sole
refusal_parity_3 "S13 (F14): origin/origin/release refusal payload matches byte-for-byte across all three scripts" s13nested

# F3: byte-identical UTF-8 refusal payloads under PYTHONIOENCODING=ascii on a
# non-ASCII nonexistent bound branch (`déve`, carrying both `é` and `—`).
new_host s7ascii
( cd "$WORK/s7ascii" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `%s`\n' "$UTF8_BRANCH" > .sinan/bindings.md \
  && git add -A && git commit -qm bindings )
refusal_parity_3 "S7 (F3): non-ASCII bound branch refusal is byte-identical across all three scripts under PYTHONIOENCODING=ascii" \
  s7ascii PYTHONIOENCODING=ascii
check "S7 (F3): ASCII-stdio refusal preserves raw UTF-8 branch bytes" \
  python3 -c "from pathlib import Path; b = Path('$WORK/par-pf.err').read_bytes(); assert b'd\xc3\xa9ve' in b and b'\xe2\x80\x94' in b"

# Nonexistent parent in --worktree (/base/missing/../loop-wt) must not collapse
# onto the real registered worktree.
new_host dotdotwt
before="$(git -C "$WORK/dotdotwt" rev-parse main)"
if ( cd "$WORK/dotdotwt" && "$LAND" feat/loop --worktree "$WORK/no-such-dir/../dotdotwt-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "nonexistent parent with '..' collapsed onto the real worktree"
else
  grep -q 'not a registered worktree' "$WORK/err" \
    && [ "$(git -C "$WORK/dotdotwt" rev-parse main)" = "$before" ] \
    && [ -d "$WORK/dotdotwt-wt" ] \
    && ok "nonexistent parent with '..' in --worktree is refused, not collapsed" \
    || bad "dotdot --worktree refusal wrong: $(cat "$WORK/err")"
fi

# Non-ASCII UTF-8 bound branch under ASCII filesystem codec (LC_ALL=C +
# PYTHONUTF8=0 + PYTHONCOERCECLOCALE=0) must land without UnicodeEncodeError.
new_host encfs
( cd "$WORK/encfs" && mkdir -p .sinan \
  && printf -- '- **Default branch:** `%s`\n' "$UTF8_BRANCH" > .sinan/bindings.md \
  && git add -A && git commit -qm bindings && git branch "$UTF8_BRANCH" )
tip="$(git -C "$WORK/encfs-wt" rev-parse HEAD)"
if ( cd "$WORK/encfs" && env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
       "$LAND" feat/loop --worktree "$WORK/encfs-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  git -C "$WORK/encfs" merge-base --is-ancestor "$tip" "$UTF8_BRANCH" \
    && ok "UTF-8 bound branch lands under an ASCII filesystem codec" \
    || bad "UTF-8 bound branch did not receive merge under ASCII fs codec"
else
  bad "UTF-8 bound branch failed under ASCII fs codec: $(cat "$WORK/err")"
fi

# Failed git switch forwards git's actionable untracked-overwrite diagnostic.
new_host swerr
( cd "$WORK/swerr" && git switch -qc other \
  && git rm -q file.txt && git commit -qm "drop file on other" \
  && printf 'untracked-blocker\n' > file.txt )
if ( cd "$WORK/swerr" && "$LAND" feat/loop --worktree "$WORK/swerr-wt" ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "blocked git switch succeeded unexpectedly"
else
  grep -q 'file.txt' "$WORK/err" && grep -q 'could not switch to main' "$WORK/err" \
    && ok "a blocked git switch forwards git's diagnostic naming the blocking file" \
    || bad "blocked git switch dropped git's diagnostic: $(cat "$WORK/err")"
fi

# --- Exact ref validation for --default-branch (20261209-land-default-branch-exact-ref) ---
new_host exactref
( cd "$WORK/exactref" && echo second >> file.txt && git commit -qam "second on main" )
if ( cd "$WORK/exactref" && "$LAND" feat/loop --worktree "$WORK/exactref-wt" --default-branch 'main@{1}' ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "--default-branch main@{1} was accepted instead of refused"
else
  grep -q 'no local branch named main@{1}' "$WORK/err" \
    && git -C "$WORK/exactref" show-ref --verify --quiet refs/heads/feat/loop \
    && ok "--default-branch refuses revision expressions like main@{1} and preserves loop branch" \
    || bad "--default-branch main@{1} refusal wrong: $(cat "$WORK/err")"
fi

# --- Non-ASCII checkout path under C locale (20261209-ascii-locale-path-and-stdio-hardening F17) ---
UTF8_REPO="$WORK/r$(printf '\xc3\xa9')po"
( set -e
  mkdir -p "$UTF8_REPO" && cd "$UTF8_REPO" && git init -q
  git symbolic-ref HEAD refs/heads/main
  git config user.email sinan@example.invalid
  git config user.name  sinan-land
  echo base > file.txt && git add -A && git commit -qm base
  git worktree add -q -b feat/loop "${UTF8_REPO}-wt"
  cd "${UTF8_REPO}-wt" && echo change >> file.txt && git commit -qam "loop change"
) || bad "could not build non-ASCII repo fixture"
if ( cd "$UTF8_REPO" && env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
       "$LAND" feat/loop --worktree "${UTF8_REPO}-wt" ) >"$WORK/out" 2>"$WORK/err"; then
  ok "non-ASCII checkout path lands cleanly under C locale and ASCII stdio"
else
  bad "non-ASCII checkout path failed under C locale: $(cat "$WORK/err")"
fi

# --- Post-fetch upstream drift guard (20261217-sinan-land-post-fetch-upstream-drift-guard) ---
# 1. --ignore-dir without --expected-default-tree is a usage error (exit 2).
new_host driftusage
( cd "$WORK/driftusage" && "$LAND" feat/loop --ignore-dir .sinan/runs ) >"$WORK/out" 2>"$WORK/err"
rc=$?
[[ "$rc" -eq 2 ]] && grep -q -- '--ignore-dir requires --expected-default-tree' "$WORK/err" \
  && ok "--ignore-dir without --expected-default-tree exits 2" \
  || bad "--ignore-dir usage check failed (rc=$rc): $(cat "$WORK/err")"

# 2. Concurrent upstream non-ignored drift is refused BEFORE fast-forwarding or merging.
new_host driftrefuse
add_origin driftrefuse
cert_tree="$(git -C "$WORK/driftrefuse" rev-parse 'refs/heads/main^{tree}')"
orig_main="$(git -C "$WORK/driftrefuse" rev-parse refs/heads/main)"
# Have the task add the identical file, so even after upstream moves
# the predicted merge still equals the branch tree. Only the default guard
# can reject this change of input.
( cd "$WORK/driftrefuse-wt" && echo concurrent > other.txt && git add other.txt \
  && git commit -qm "same change on task" ) || bad "could not stage matching task change"
( cd "$WORK/driftrefuse-pusher" && echo concurrent > other.txt && git add -A \
  && git commit -qm "concurrent upstream code change" && git push -q origin main )
if ( cd "$WORK/driftrefuse" && "$LAND" feat/loop --worktree "$WORK/driftrefuse-wt" \
       --expected-default-tree "$cert_tree" --ignore-dir .sinan/runs ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "post-fetch non-ignored upstream drift was merged instead of refused"
else
  after_main="$(git -C "$WORK/driftrefuse" rev-parse refs/heads/main)"
  grep -q 'post-fetch default target .*drifted from certified tree' "$WORK/err" \
    && [[ "$after_main" == "$orig_main" ]] \
    && git -C "$WORK/driftrefuse" show-ref --verify --quiet refs/heads/feat/loop \
    && ok "post-fetch non-ignored upstream drift refuses without fast-forwarding or merging" \
    || bad "post-fetch drift refusal mutated default or wrong error (main $orig_main -> $after_main): $(cat "$WORK/err")"
fi

# 3. Concurrent upstream drift strictly inside --ignore-dir (.sinan/runs) is accepted.
new_host driftok
add_origin driftok
cert_tree="$(git -C "$WORK/driftok" rev-parse 'refs/heads/main^{tree}')"
( cd "$WORK/driftok-pusher" && mkdir -p .sinan/runs \
  && printf '# batch\n' > .sinan/runs/20261218T0000Z-batch.md \
  && git add -A && git commit -qm "report-only upstream commit" && git push -q origin main )
if ( cd "$WORK/driftok" && "$LAND" feat/loop --worktree "$WORK/driftok-wt" \
       --expected-default-tree "$cert_tree" --ignore-dir .sinan/runs ) \
     >"$WORK/out" 2>"$WORK/err"; then
  ok "post-fetch report-only upstream drift inside --ignore-dir is accepted and lands cleanly"
else
  bad "post-fetch report-only upstream drift was rejected: $(cat "$WORK/err")"
fi

# 4. Trailing newline in --expected-default-tree exits 2 (fullmatch, not match).
new_host driftnl
cert_tree="$(git -C "$WORK/driftnl" rev-parse 'refs/heads/main^{tree}')"
( cd "$WORK/driftnl" && "$LAND" feat/loop --expected-default-tree "${cert_tree}"$'\n' ) >"$WORK/out" 2>"$WORK/err"
rc=$?
[[ "$rc" -eq 2 ]] && grep -q -- '--expected-default-tree must be a full 40-character hex SHA' "$WORK/err" \
  && ok "--expected-default-tree with trailing newline exits 2" \
  || bad "--expected-default-tree trailing newline check failed (rc=$rc): $(cat "$WORK/err")"

# 5. Invalid --ignore-dir exits 2 AND restores the primary checkout's starting branch.
new_host driftrestore
cert_tree="$(git -C "$WORK/driftrestore" rev-parse 'refs/heads/main^{tree}')"
( cd "$WORK/driftrestore" && git checkout -qb topic )
( cd "$WORK/driftrestore" && "$LAND" feat/loop --worktree "$WORK/driftrestore-wt" \
    --expected-default-tree "$cert_tree" --ignore-dir ../reports ) >"$WORK/out" 2>"$WORK/err"
rc=$?
cur_br="$(git -C "$WORK/driftrestore" symbolic-ref --short HEAD)"
[[ "$rc" -eq 2 && "$cur_br" == "topic" ]] \
  && ok "invalid --ignore-dir exits 2 and restores starting branch on primary checkout" \
  || bad "invalid --ignore-dir failed to restore branch (rc=$rc, branch=$cur_br): $(cat "$WORK/err")"

# 6. Tag named origin/main on the certified commit cannot shadow real refs/remotes/origin/main drift.
new_host drifttag
add_origin drifttag
cert_tree="$(git -C "$WORK/drifttag" rev-parse 'refs/heads/main^{tree}')"
( cd "$WORK/drifttag-pusher" && git tag origin/main && git push -q origin refs/tags/origin/main \
  && echo real-drift > drift.txt && git add drift.txt && git commit -qm "real upstream drift" \
  && git push -q origin main )
if ( cd "$WORK/drifttag" && "$LAND" feat/loop --worktree "$WORK/drifttag-wt" \
       --expected-default-tree "$cert_tree" --ignore-dir .sinan/runs ) \
     >"$WORK/out" 2>"$WORK/err"; then
  bad "tag named origin/main shadowed real upstream drift"
else
  grep -q 'post-fetch default target .*drifted from certified tree' "$WORK/err" \
    && ok "a fetched tag named origin/main cannot conceal real refs/remotes/origin/main drift" \
    || bad "tag-shadowing drift refusal wrong message: $(cat "$WORK/err")"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
