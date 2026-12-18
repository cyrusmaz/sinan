#!/usr/bin/env bash
# Live two-clone offline contract tests for bin/sinan-land-squash:
# bare remote + primary checkout (with loop worktree) + second "forge" clone
# performing squash merges and pushing to the remote.

set -uo pipefail

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-landsquash.$$"
LSQ="$SRC/bin/sinan-land-squash"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok()  { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }

mkdir -p "$WORK"

# Build a two-clone fixture:
#   $WORK/<name>-origin  bare remote
#   $WORK/<name>         primary checkout on main, with tracking origin/main
#   $WORK/<name>-wt      linked worktree on feat/loop (2 commits pushed to origin)
#   $WORK/<name>-forge   second clone simulating a forge squash-merging onto main
new_two_clone() {
  local name="$1"
  local bare="$WORK/${name}-origin"
  local pri="$WORK/${name}"
  local wt="$WORK/${name}-wt"
  local forge="$WORK/${name}-forge"
  rm -rf "$bare" "$pri" "$wt" "$forge"
  git init -q --bare -b main "$bare" >/dev/null 2>&1
  git clone -q "$bare" "$pri" >/dev/null 2>&1
  (
    cd "$pri"
    git config user.email loop@example.invalid
    git config user.name  "Loop"
    printf 'base-a\n' > a.txt
    printf 'base-b\n' > b.txt
    git add -A && git commit -qm init
    git push -q -u origin main
    git worktree add -q -b feat/loop "$wt" main
  )
  (
    cd "$wt"
    printf 'feature-1\n' >> a.txt
    git add a.txt && git commit -qm "feat: part 1"
    printf 'feature-2\n' >> a.txt
    git add a.txt && git commit -qm "feat: part 2"
    git push -q -u origin feat/loop
  )
  git clone -q "$bare" "$forge"
  (
    cd "$forge"
    git config user.email forge@example.invalid
    git config user.name  "Forge"
  )
}

# Helper: squash origin/feat/loop onto current main in forge clone and push.
forge_squash() {
  local name="$1"
  local forge="$WORK/${name}-forge"
  (
    cd "$forge"
    git fetch -q origin >/dev/null 2>&1
    git merge --squash -q origin/feat/loop >/dev/null 2>&1
    git commit -qm "feat: squashed loop branch" >/dev/null 2>&1
    git push -q origin main >/dev/null 2>&1
  )
}

# --- Pass 1: normal forge shape (main moved C1 before squash S) --------------
new_two_clone normal
(
  cd "$WORK/normal-forge"
  printf 'unrelated-before\n' >> b.txt
  git add b.txt && git commit -qm "chore: C1 on main before squash"
  git push -q origin main
)
forge_squash normal
# Exercise the older merge-tree interface even on newer Git. A second base
# makes the implicit merge unsafe, even if the first one is the expected SHA.
mkdir -p "$WORK/old-git"
cat > "$WORK/old-git/git" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == merge-tree && " $* " == *" --merge-base="* ]]; then
  exit 129
fi
if [[ "$1" == merge-base && "$2" == --all && "$EXTRA_BASE" == yes ]]; then
  "$REAL_GIT" "$@" && "$REAL_GIT" rev-parse "$3"
  exit $?
fi
exec "$REAL_GIT" "$@"
EOF
chmod +x "$WORK/old-git/git"
old_git_cleanup() (
  cd "$WORK/normal" || exit 1
  REAL_GIT="$(command -v git)" EXTRA_BASE="$1" PATH="$WORK/old-git:$PATH" \
    "$LSQ" feat/loop --worktree "$WORK/normal-wt"
)
out="$(old_git_cleanup yes 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"requires git merge-tree --merge-base"* && -d "$WORK/normal-wt" ]] \
  && git -C "$WORK/normal" show-ref --verify --quiet refs/heads/feat/loop \
  && ok "older Git refuses ambiguous implicit merge bases before cleanup" \
  || bad "ambiguous base on older Git: rc=$rc $out"
out="$(old_git_cleanup no 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"cleaned up squashed feat/loop against main"* ]] \
  && ok "normal forge squash (main moved before squash) proves, fast-forwards, and cleans up" \
  || bad "normal forge squash failed: rc=$rc $out"
[[ ! -e "$WORK/normal-wt" ]] \
  && ! git -C "$WORK/normal" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && [[ "$(git -C "$WORK/normal" rev-parse main)" == "$(git -C "$WORK/normal-forge" rev-parse main)" ]] \
  && ok "normal forge squash removed worktree, deleted local branch, and fast-forwarded main" \
  || bad "normal forge squash left inconsistent state"

# --- Pass 2: forge squash + follow-up commit C2 on unrelated file ------------
new_two_clone followup
forge_squash followup
(
  cd "$WORK/followup-forge"
  printf 'unrelated-after\n' >> b.txt
  git add b.txt && git commit -qm "chore: C2 after squash"
  git push -q origin main
)
out="$(cd "$WORK/followup" && "$LSQ" feat/loop --worktree "$WORK/followup-wt" 2>&1)"; rc=$?
(( rc == 0 )) && [[ ! -e "$WORK/followup-wt" ]] \
  && [[ "$(git -C "$WORK/followup" rev-parse main)" == "$(git -C "$WORK/followup-forge" rev-parse main)" ]] \
  && ok "forge squash followed by unrelated commit on main proves and cleans up" \
  || bad "followup commit failed: rc=$rc $out"

# --- Pass 3: follow-up commit C2 edits the EXACT lines the squash added ------
# Without --squash-commit (patch-id + merge-tree fallback)
new_two_clone overlap
forge_squash overlap
(
  cd "$WORK/overlap-forge"
  sed -i.bak 's/feature-2/feature-2-edited-later/' a.txt && rm -f a.txt.bak
  git add a.txt && git commit -qm "chore: edit lines squash added"
  git push -q origin main
)
out="$(cd "$WORK/overlap" && "$LSQ" feat/loop --worktree "$WORK/overlap-wt" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"matched squash commit"* ]] && [[ ! -e "$WORK/overlap-wt" ]] \
  && ok "follow-up commit editing squashed lines proves via patch-id + merge-tree fallback" \
  || bad "overlap fallback failed: rc=$rc $out"

# With explicit --squash-commit <S>
new_two_clone overlapflag
forge_squash overlapflag
squash_sha="$(git -C "$WORK/overlapflag-forge" rev-parse HEAD)"
(
  cd "$WORK/overlapflag-forge"
  sed -i.bak 's/feature-2/feature-2-edited-again/' a.txt && rm -f a.txt.bak
  git add a.txt && git commit -qm "chore: edit after squash"
  git push -q origin main
)
out="$(cd "$WORK/overlapflag" && "$LSQ" feat/loop --worktree "$WORK/overlapflag-wt" \
  --squash-commit "$squash_sha" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"squash commit ${squash_sha:0:12}"* ]] \
  && ok "explicit --squash-commit proves and cleans up even after overlapping edits" \
  || bad "explicit --squash-commit failed: rc=$rc $out"

# --- Pass 4: local-only squash (no upstream configured) ----------------------
new_two_clone localonly
git -C "$WORK/localonly" branch --unset-upstream main
(
  cd "$WORK/localonly"
  git merge --squash -q feat/loop >/dev/null 2>&1
  git commit -qm "feat: local squash"
)
out="$(cd "$WORK/localonly" && "$LSQ" feat/loop --worktree "$WORK/localonly-wt" 2>&1)"; rc=$?
(( rc == 0 )) && [[ ! -e "$WORK/localonly-wt" ]] \
  && ok "local-only squash with no upstream proves and cleans up" \
  || bad "local-only squash failed: rc=$rc $out"

# --- Pass 5: --repo from outside checkout with caller-relative --worktree ----
new_two_clone repoflag
forge_squash repoflag
mkdir -p "$WORK/caller"
out="$(cd "$WORK/caller" && "$LSQ" feat/loop --repo "$WORK/repoflag" \
  --worktree ../repoflag-wt 2>&1)"; rc=$?
(( rc == 0 )) && [[ ! -e "$WORK/repoflag-wt" ]] \
  && ok "--repo works from non-repo cwd with caller-relative --worktree" \
  || bad "--repo failed: rc=$rc $out"

# --- Pass 6: Default branch from .sinan/bindings.md + no __pycache__ -------
new_two_clone bound
(
  cd "$WORK/bound"
  git checkout -qb develop
  mkdir -p .sinan
  printf -- '- **Default branch:** `develop`\n' > .sinan/bindings.md
  git add .sinan/bindings.md && git commit -qm "bind develop"
  git merge --squash -q feat/loop >/dev/null 2>&1
  git commit -qm "feat: squashed into develop"
)
mkdir -p "$WORK/cache-bin"
cp "$SRC/bin/sinan-land-squash" "$SRC/bin/sinan_defs.py" "$WORK/cache-bin/"
chmod +x "$WORK/cache-bin/sinan-land-squash"
out="$(cd "$WORK/bound" && "$WORK/cache-bin/sinan-land-squash" feat/loop \
  --worktree "$WORK/bound-wt" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"against develop"* ]] && [[ ! -e "$WORK/cache-bin/__pycache__" ]] \
  && ok "resolves Default branch from .sinan/bindings.md without writing __pycache__" \
  || bad "bound default branch or pycache failed: rc=$rc $out"

# --- Pass 7: idempotent cleanup when worktree already removed ----------------
new_two_clone alreadygone
forge_squash alreadygone
git -C "$WORK/alreadygone" worktree remove "$WORK/alreadygone-wt"
out="$(cd "$WORK/alreadygone" && "$LSQ" feat/loop --worktree "$WORK/alreadygone-wt" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"already removed"* ]] \
  && ! git -C "$WORK/alreadygone" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "idempotent cleanup succeeds when --worktree was already removed" \
  || bad "idempotent cleanup failed: rc=$rc $out"

# --- Refusal 1: unmerged branch (never squashed; main moved on unrelated) ----
new_two_clone unmerged
(
  cd "$WORK/unmerged-forge"
  printf 'only-on-main\n' >> b.txt
  git add b.txt && git commit -qm "unrelated main commit"
  git push -q origin main
)
out="$(cd "$WORK/unmerged" && "$LSQ" feat/loop --worktree "$WORK/unmerged-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"cannot prove feat/loop was squashed"* ]] \
  && git -C "$WORK/unmerged" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && [[ -d "$WORK/unmerged-wt" ]] \
  && ok "refuses unmerged branch and keeps branch and worktree intact" \
  || bad "unmerged branch was not refused cleanly: rc=$rc $out"

# --- Refusal 2: extra un-squashed commit added after squash ------------------
new_two_clone extra
forge_squash extra
(
  cd "$WORK/extra-wt"
  printf 'extra-unmerged-work\n' >> a.txt
  git add a.txt && git commit -qm "feat: extra unsquashed commit"
)
out="$(cd "$WORK/extra" && "$LSQ" feat/loop --worktree "$WORK/extra-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"cannot prove feat/loop was squashed"* ]] \
  && git -C "$WORK/extra" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses branch carrying an extra un-squashed commit" \
  || bad "extra commit was not refused: rc=$rc $out"

# --- Refusal 3: wrong --squash-commit (pre-squash or post-squash commit) -----
new_two_clone wrongsq
forge_squash wrongsq
(
  cd "$WORK/wrongsq-forge"
  printf 'after\n' >> b.txt
  git add b.txt && git commit -qm "post-squash commit"
  git push -q origin main
)
post_sha="$(git -C "$WORK/wrongsq-forge" rev-parse HEAD)"
out="$(cd "$WORK/wrongsq" && "$LSQ" feat/loop --worktree "$WORK/wrongsq-wt" \
  --squash-commit "$post_sha" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"did not introduce"* ]] \
  && ok "refuses --squash-commit pointing to a post-squash commit" \
  || bad "post-squash --squash-commit not refused: rc=$rc $out"

# --- Refusal 4: dirty worktree -----------------------------------------------
new_two_clone dirtywt
forge_squash dirtywt
printf 'untracked\n' > "$WORK/dirtywt-wt/scratch.txt"
out="$(cd "$WORK/dirtywt" && "$LSQ" feat/loop --worktree "$WORK/dirtywt-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"is not clean"* ]] \
  && git -C "$WORK/dirtywt" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses dirty worktree before mutating default or deleting branch" \
  || bad "dirty worktree not refused: rc=$rc $out"

# --- Refusal 5: dirty primary checkout when fast-forward is needed -----------
new_two_clone dirtypri
forge_squash dirtypri
printf 'local-edit\n' >> "$WORK/dirtypri/a.txt"
out="$(cd "$WORK/dirtypri" && "$LSQ" feat/loop --worktree "$WORK/dirtypri-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"primary checkout"* && "$out" == *"is not clean"* ]] \
  && git -C "$WORK/dirtypri" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses dirty primary checkout before fast-forwarding default" \
  || bad "dirty primary not refused: rc=$rc $out"

# --- Refusal 6: invoked from inside linked worktree --------------------------
new_two_clone inwt
forge_squash inwt
out="$(cd "$WORK/inwt-wt" && "$LSQ" feat/loop --worktree "$WORK/inwt-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"not the primary checkout"* ]] \
  && git -C "$WORK/inwt" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses invocation from inside a linked worktree" \
  || bad "linked worktree invocation not refused: rc=$rc $out"

# --- Refusal 7: wrong --worktree (primary path) ------------------------------
new_two_clone wrongwt
forge_squash wrongwt
out="$(cd "$WORK/wrongwt" && "$LSQ" feat/loop --worktree "$WORK/wrongwt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"names the primary checkout"* ]] \
  && ok "refuses --worktree naming the primary checkout" \
  || bad "primary --worktree not refused: rc=$rc $out"

# --- Refusal 8: unreachable remote (fetch failure before proving) ------------
new_two_clone unreach
forge_squash unreach
rm -rf "$WORK/unreach-origin"
out="$(cd "$WORK/unreach" && "$LSQ" feat/loop --worktree "$WORK/unreach-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"git fetch origin failed"* ]] \
  && git -C "$WORK/unreach" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses unreachable remote before attempting proof" \
  || bad "unreachable remote not refused: rc=$rc $out"

# --- Refusal 9: diverged local default vs upstream ---------------------------
new_two_clone diverged
forge_squash diverged
(
  cd "$WORK/diverged"
  printf 'local-only\n' >> b.txt
  git add b.txt && git commit -qm "local divergence"
)
out="$(cd "$WORK/diverged" && "$LSQ" feat/loop --worktree "$WORK/diverged-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"have diverged"* ]] \
  && git -C "$WORK/diverged" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses diverged local default vs upstream" \
  || bad "diverged default not refused: rc=$rc $out"

# --- Refusal 10: empty net-diff branch not an ancestor of default ------------
new_two_clone emptydiff
(
  cd "$WORK/emptydiff-wt"
  git checkout -q main -- a.txt
  git add a.txt && git commit -qm "revert branch back to base tree"
)
out="$(cd "$WORK/emptydiff" && "$LSQ" feat/loop --worktree "$WORK/emptydiff-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"no net tree diff"* ]] \
  && git -C "$WORK/emptydiff" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "refuses empty net-diff branch that is not an ancestor of default" \
  || bad "empty net-diff branch not refused: rc=$rc $out"

# --- Refusal 11: rebase in progress on branch --------------------------------
new_two_clone rebasing
forge_squash rebasing
mkdir -p "$WORK/rebasing/.git/rebase-merge"
printf 'refs/heads/feat/loop\n' > "$WORK/rebasing/.git/rebase-merge/head-name"
out="$(cd "$WORK/rebasing" && "$LSQ" feat/loop --worktree "$WORK/rebasing-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"rebase of feat/loop is in progress"* ]] \
  && ok "refuses branch with a rebase in progress" \
  || bad "rebase in progress not refused: rc=$rc $out"

# --- Refusal 12: step-8 sinan-todo check duplicate ID on committed default ----
new_two_clone tododupe
(
  cd "$WORK/tododupe-forge"
  mkdir -p .sinan/todo/done
  printf 'open\n' > .sinan/todo/20260101-dupe.md
  printf 'closed\n' > .sinan/todo/done/20260101-dupe.md
  git add .sinan/todo && git commit -qm "seed duplicate tracker ID"
  git push -q origin main
)
forge_squash tododupe
out="$(cd "$WORK/tododupe" && "$LSQ" feat/loop --worktree "$WORK/tododupe-wt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"sinan-todo check refuses on main"* && "$out" == *"20260101-dupe"* ]] \
  && ! git -C "$WORK/tododupe" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
  && ok "step 8 sinan-todo check refuses on duplicate ID after cleanup completes" \
  || bad "step 8 sinan-todo check did not fire cleanly: rc=$rc $out"

# --- Trailer check on proven squash commit (non-blocking note on stderr) -----
new_two_clone sqnotr
forge_squash sqnotr
( cd "$WORK/sqnotr" && "$LSQ" feat/loop --worktree "$WORK/sqnotr-wt" ) >"$WORK/sqnotr.out" 2>"$WORK/sqnotr.err"; rc=$?
(( rc == 0 )) && grep -q 'missing Sinan-\* actor trailers' "$WORK/sqnotr.err" \
  && grep -q -- '--trailers-only' "$WORK/sqnotr.err" \
  && ! grep -q 'missing Sinan-\* actor trailers' "$WORK/sqnotr.out" \
  && ok "notes missing Sinan-* actor trailers on stderr without blocking cleanup" \
  || bad "missing-trailers squash note wrong: rc=$rc out=$(cat "$WORK/sqnotr.out") err=$(cat "$WORK/sqnotr.err")"

# Partial trailers (10 of 11 present, missing Sinan-Reviewer-Effort) must warn
# on stderr naming the missing field.
new_two_clone sqpartial
(
  cd "$WORK/sqpartial-forge"
  git checkout -q main
  git merge --quiet --squash origin/feat/loop
  git commit -qm "feat: squashed with 10 of 11 trailers

Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5-5
Sinan-Orchestrator-Effort: xhigh
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-6.2-astra"
  git push -q origin main
)
( cd "$WORK/sqpartial" && "$LSQ" feat/loop --worktree "$WORK/sqpartial-wt" ) >"$WORK/sqpartial.out" 2>"$WORK/sqpartial.err"; rc=$?
(( rc == 0 )) && grep -q 'missing Sinan-\* actor trailers (Sinan-Reviewer-Effort)' "$WORK/sqpartial.err" \
  && ! grep -q 'missing Sinan-\* actor trailers' "$WORK/sqpartial.out" \
  && ok "warns on stderr when even a single Sinan-* actor trailer is missing" \
  || bad "partial-trailers squash warning wrong: rc=$rc out=$(cat "$WORK/sqpartial.out") err=$(cat "$WORK/sqpartial.err")"

# Stamped squash followed by an unrelated unstamped commit on main must check
# the squash commit itself (not the unrelated follow-up tip) and stay quiet.
new_two_clone sqwithtr
(
  cd "$WORK/sqwithtr-forge"
  git checkout -q main
  git merge --quiet --squash origin/feat/loop
  git commit -qm "feat: squashed with actor trailers

Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5-5
Sinan-Orchestrator-Effort: xhigh
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Codex
Sinan-Reviewer-Launch: adapter
Sinan-Reviewer-Model: gpt-6.2-astra
Sinan-Reviewer-Effort: xhigh"
  printf 'unrelated follow-up\n' > unrelated-followup.txt
  git add unrelated-followup.txt && git commit -qm "chore: unrelated unstamped follow-up"
  git push -q origin main
)
( cd "$WORK/sqwithtr" && "$LSQ" feat/loop --worktree "$WORK/sqwithtr-wt" ) >"$WORK/sqwithtr.out" 2>"$WORK/sqwithtr.err"; rc=$?
(( rc == 0 )) && ! grep -q 'missing Sinan-\* actor trailers' "$WORK/sqwithtr.err" \
  && ! grep -q 'missing Sinan-\* actor trailers' "$WORK/sqwithtr.out" \
  && ok "stays quiet on a stamped squash even after an unrelated unstamped follow-up on main" \
  || bad "false missing-trailers warning after unstamped follow-up: rc=$rc out=$(cat "$WORK/sqwithtr.out") err=$(cat "$WORK/sqwithtr.err")"

# --- Refusal 13 (F11): sinan_defs default-branch validation (S7, S12, S13) ---
# Each case squashes feat/loop onto main first: on S7 and S13 a fallback to
# `main` on BindingError succeeds and removes the worktree; on S12 (where
# `origin/main` was deleted) a fallback to `main` stops at the upstream check
# instead, and the exact-message assertion below is what catches it.
assert_squash_def_refusal() {  # $1 label, $2 name, $3 expected exact payload (no prefix), $4.. optional env
  local label="$1" name="$2" want="$3"
  shift 3
  local rc=0
  ( cd "$WORK/$name" && env "$@" "$LSQ" feat/loop --worktree "$WORK/${name}-wt" ) \
    >"$WORK/${name}.out" 2>"$WORK/${name}.err" || rc=$?
  if (( rc == 1 )) \
     && [[ ! -s "$WORK/${name}.out" ]] \
     && [[ -d "$WORK/${name}-wt" ]] \
     && git -C "$WORK/$name" rev-parse --verify --quiet refs/heads/feat/loop >/dev/null \
     && python3 - "$WORK/${name}.err" "$want" <<'PY'
import sys
from pathlib import Path
raw = Path(sys.argv[1]).read_bytes()
want = ("sinan-land-squash: " + sys.argv[2]).encode("utf-8")
lines = raw.splitlines()
if len(lines) != 1 or lines[0] != want:
    sys.stderr.write(f"expected sole line {want!r}, got {lines!r}\n")
    raise SystemExit(1)
PY
  then
    ok "$label"
  else
    bad "$label (rc=$rc out=$(cat "$WORK/${name}.out") err=$(cat "$WORK/${name}.err"))"
  fi
}

# S7: nonexistent bound default branch
new_two_clone sqs7
(
  cd "$WORK/sqs7"
  mkdir -p .sinan
  printf -- '- **Default branch:** `nosuchbranch`\n' > .sinan/bindings.md
  git add .sinan/bindings.md && git commit -qm "bind nonexistent default"
  git push -q origin main
)
( cd "$WORK/sqs7-forge" && git pull -q --ff-only origin main )
forge_squash sqs7
assert_squash_def_refusal \
  "F11 S7: refuses nonexistent Default branch binding through sinan_defs and preserves worktree" \
  sqs7 \
  "the Default branch binding in .sinan/bindings.md names 'nosuchbranch', which exists nowhere on this host (neither refs/heads/nosuchbranch nor refs/remotes/origin/nosuchbranch) — repair it with the user"

# S12 (F1): origin/HEAD naming deleted ref even though local main survives
new_two_clone sqs12
forge_squash sqs12
(
  cd "$WORK/sqs12"
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  git branch -dr origin/main >/dev/null 2>&1
)
assert_squash_def_refusal \
  "F11 S12: refuses deleted origin/HEAD target (with local main surviving) and preserves worktree" \
  sqs12 \
  "origin/HEAD points to refs/remotes/origin/main, which does not exist on this host — repair it (for example \`git fetch origin && git remote set-head origin -a\`) or bind Default branch in .sinan/bindings.md"

# S13 + F3 (ASCII stdio): binding written as origin/<name> refused cleanly under ASCII stdio
new_two_clone sqs13
(
  cd "$WORK/sqs13"
  mkdir -p .sinan
  printf -- '- **Default branch:** `origin/main`\n' > .sinan/bindings.md
  git add .sinan/bindings.md && git commit -qm "bind origin/main"
  git push -q origin main
)
( cd "$WORK/sqs13-forge" && git pull -q --ff-only origin main )
forge_squash sqs13
assert_squash_def_refusal \
  "F11 S13 (F3): refuses origin/<name> binding under PYTHONIOENCODING=ascii without escaping UTF-8 and preserves worktree" \
  sqs13 \
  "the Default branch binding in .sinan/bindings.md is 'origin/main', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user" \
  PYTHONIOENCODING=ascii

# --- Exact ref validation for --default-branch (20261209-land-default-branch-exact-ref) ---
new_two_clone sqexact
forge_squash sqexact
( cd "$WORK/sqexact" && git pull -q --ff-only origin main )
# Verify refs/heads/main@{1} actually resolves under rev-parse so the test kills the old bug.
git -C "$WORK/sqexact" rev-parse --verify --quiet 'refs/heads/main@{1}' >/dev/null \
  || bad "sqexact setup did not create a resolvable main@{1} reflog entry"
out="$(cd "$WORK/sqexact" && "$LSQ" feat/loop --worktree "$WORK/sqexact-wt" --default-branch 'main@{1}' 2>&1)"; rc=$?
(( rc == 1 )) && printf '%s' "$out" | grep -q "is not a local branch" \
  && git -C "$WORK/sqexact" show-ref --verify --quiet refs/heads/feat/loop \
  && ok "sinan-land-squash refuses --default-branch main@{1} and preserves loop branch" \
  || bad "sinan-land-squash --default-branch main@{1}: rc=$rc $out"

# --- Non-ASCII repo path + non-ASCII branch under C locale / ASCII stdio (F17 + F26) ---
SQ_UTF8_NAME="sq-r$(printf '\xc3\xa9')po"
UTF8_SQ_BRANCH="feat/d$(printf '\xc3\xa9')ve"
bare="$WORK/${SQ_UTF8_NAME}-origin"
pri="$WORK/${SQ_UTF8_NAME}"
wt="$WORK/${SQ_UTF8_NAME}-wt"
forge="$WORK/${SQ_UTF8_NAME}-forge"
git init -q --bare -b main "$bare" >/dev/null 2>&1
git clone -q "$bare" "$pri" >/dev/null 2>&1
( cd "$pri" && git config user.email loop@example.invalid && git config user.name "Loop" \
  && printf 'base\n' > a.txt && git add -A && git commit -qm init && git push -q -u origin main \
  && git worktree add -q -b "$UTF8_SQ_BRANCH" "$wt" main )
( cd "$wt" && printf 'change\n' >> a.txt && git add a.txt && git commit -qm "feat: utf8" \
  && git push -q -u origin "$UTF8_SQ_BRANCH" )
git clone -q "$bare" "$forge" >/dev/null 2>&1
( cd "$forge" && git config user.email forge@example.invalid && git config user.name "Forge" \
  && git checkout -q main && git merge -q --squash "origin/$UTF8_SQ_BRANCH" \
  && git commit -qm "squashed utf8" && git push -q origin main )
if ( cd "$pri" && env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii \
       "$LSQ" "$UTF8_SQ_BRANCH" --worktree "$wt" ) >"$WORK/sq_utf8.out" 2>"$WORK/sq_utf8.err"; then
  ! git -C "$pri" show-ref --verify --quiet "refs/heads/$UTF8_SQ_BRANCH" \
    && ok "sinan-land-squash handles non-ASCII repo path and branch under C locale + ASCII stdio" \
    || bad "sinan-land-squash did not delete non-ASCII branch"
else
  bad "sinan-land-squash failed under C locale + ASCII stdio: $(cat "$WORK/sq_utf8.err")"
fi

# --- Usage errors (exit 2) ---------------------------------------------------
out="$(cd "$WORK" && "$LSQ" feat/loop --repo "$WORK/no-such-dir" 2>&1)"; rc=$?
(( rc == 2 )) && ok "--repo nonexistent dir exits 2" || bad "--repo missing: rc=$rc $out"
out="$(cd "$WORK" && "$LSQ" feat/loop --repo "$WORK" 2>&1)"; rc=$?
(( rc == 2 )) && ok "--repo non-git dir exits 2" || bad "--repo non-git: rc=$rc $out"

printf '\n  %d passed, %d failed\n\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
