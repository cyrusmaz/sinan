#!/usr/bin/env bash
# sinan verification gate — a pure function of a commit.
#
# A gate on a live tree mixed pre-edit portability and post-edit mutation
# results in run 20260824T1713Z and again in PR #24. Always commit first.
#
# Stage 1 resolves refs, clones the target and forwards the exit status.
# It reads live status only for the tree annotation, without an index lock.
# Stage 2 is the target commit's own driver. It verifies the checkout and
# owns the suite list, quick eligibility and stamps. See tests/gate-driver.sh
# for snapshot isolation, status propagation and interrupt coverage.
#
# Usage: tests/gate.sh <ref>                full gate, e.g. tests/gate.sh HEAD
#        tests/gate.sh --quick <base> <ref> static checks for docs/tracker edits

set -uo pipefail

# portability.sh compares this list with the suites on disk. The live
# scenario needs an agent. Mutation runs last so its detectors have passed.
SUITES=(portability runner config preflight clone todo land land-squash report verify uninstall gate-driver mutation-dispatch mutation)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Clear verdict-changing controls, including any added in future suites.
# PORTABILITY_STATIC_ONLY skips installs, DIFFERENTIAL adds scope checks,
# SINAN_FAKE_ROOT_IS_MOUNT changes the shipped preflight's conclusion, and
# SINAN_FAIL_FAST truncates a failing suite after its first check (used only
# inside non-differential tests/mutation.sh slots).
# Set static mode explicitly only for quick checks. The envclean fixture
# in tests/gate-driver.sh exercises this list.
#
# JOBS controls machine load without changing a completed verdict. A killed
# worker exits 143 and yields ABORTED at any concurrency. This is a targeted
# guard. Locale, BASH_ENV and fake CLI settings (FAKE_MODE and FAKE_GH)
# can still affect test execution.
unset PORTABILITY_STATIC_ONLY DIFFERENTIAL SINAN_FAKE_ROOT_IS_MOUNT SINAN_FAIL_FAST

# --- stage 2: the driver, running inside the snapshot ------------------------
if [[ "${1:-}" == --in-snapshot ]]; then
  # Stage 1's private handoff, not a second usage: the guard below is what
  # keeps it from becoming the live-tree mode this script exists to refuse.
  if (( $# != 4 && $# != 5 )); then
    printf 'gate: --in-snapshot is internal to tests/gate.sh\n' >&2
    exit 2
  fi
  SHA="$2"; REF="$3"; TREE="$4"
  if [[ ! "$TREE" =~ ^(clean|dirty:[0-9]+)$ ]]; then
    printf 'gate: %s is not a tree annotation\n' "$TREE" >&2
    exit 2
  fi
  if [[ "$(git -C "$ROOT" rev-parse --verify --quiet HEAD)" != "$SHA" ]] \
     || [[ -n "$(git -C "$ROOT" --no-optional-locks status --porcelain 2>/dev/null)" ]]; then
    printf 'gate: refusing to stamp %s — %s is not a clean checkout of it\n' \
      "$SHA" "$ROOT" >&2
    exit 2
  fi

  # Only a quick invocation supplies a base. Require base to be an ancestor of
  # SHA, exclude repository instruction files at any path, and compare both
  # trees in the snapshot. With renames disabled, moving code into docs still
  # deletes code. Never share a stamp or a success label with the full gate.
  if (( $# == 5 )); then
    cd "$ROOT" || exit 2
    base="$5"
    if [[ ! "$base" =~ ^[0-9a-f]+$ ]] \
       || ! git merge-base --is-ancestor "$base" "$SHA" 2>/dev/null \
       || ! git diff --quiet --no-renames --ignore-submodules=none "$base" "$SHA" -- \
        ':(glob)**/AGENTS.md' ':(glob)**/CLAUDE.md' \
       || ! git diff --quiet --no-renames --ignore-submodules=none "$base" "$SHA" -- . \
        ':(exclude,literal)README.md' ':(exclude,glob)docs/*.md' \
        ':(exclude,glob)docs/lessons/*.md' ':(exclude,glob).sinan/todo/**/*.md'; then
      printf 'quick: cannot establish a docs/tracker-only change. Run tests/gate.sh %s\n' "$REF" >&2
      exit 2
    fi
    PORTABILITY_STATIC_ONLY=1 bash tests/portability.sh
    st=$?
    if (( st == 0 )); then result=OK
    elif (( st > 128 )); then result=ABORTED
    else result=FAIL; fi
    printf 'quick-stamp: %s %s base:%s portability:static tree:%s\n' "$result" "$SHA" "$base" "$TREE"
    exit "$st"
  fi

  results=()
  verdict=PASS
  failed=
  signal=0
  for suite in "${SUITES[@]}"; do
    printf '\n\033[1m--- tests/%s.sh ---\033[0m\n' "$suite"
    started=$SECONDS
    ( cd "$ROOT" && bash "tests/$suite.sh" )
    st=$?
    if (( st == 0 )); then
      results+=("$suite:ok")
      printf '  \033[32mok\033[0m   tests/%s.sh (%ds)\n' "$suite" "$((SECONDS - started))"
      continue
    fi
    failed="$suite"
    if (( st > 128 )); then
      # A suite killed by a signal is a fact about the machine, not about the
      # commit: the gate concurrent with two reviewers took mutation.sh's
      # Terminated (.sinan/todo/done/20260824-shared-worktree-exclusivity.md).
      # Calling that FAIL would blame a commit for a scheduler event, and the
      # stamp is quoted verbatim into run reports.
      results+=("$suite:ABORTED($st)")
      verdict=ABORTED
      signal=$st
      printf '\n  \033[33mtests/%s.sh was killed by a signal after %ds (exit %d) — not a verdict on the commit\033[0m\n' \
        "$suite" "$((SECONDS - started))" "$st"
    else
      results+=("$suite:FAIL")
      verdict=FAIL
      printf '\n  \033[31mtests/%s.sh failed after %ds — stopping, as the gate does\033[0m\n' \
        "$suite" "$((SECONDS - started))"
    fi
    break
  done

  SUBJECT="$(git -C "$ROOT" log -1 --format=%s "$SHA")"
  printf '\n\033[1mGate summary\033[0m\n'
  printf '  ref       %s\n' "$REF"
  printf '  commit    %s  %s\n' "$SHA" "$SUBJECT"
  printf '  suites    %s\n' "$(IFS=' '; printf '%s' "${results[*]}")"
  printf '  elapsed   %ds\n' "$SECONDS"
  case "$verdict" in
    PASS) printf '  verdict   \033[32mPASS\033[0m — %s passes the offline gate\n' "$SHA" ;;
    FAIL) printf '  verdict   \033[31mFAIL\033[0m — %s fails the offline gate at tests/%s.sh\n' \
            "$SHA" "$failed" ;;
    *)    printf '  verdict   \033[33mABORTED\033[0m — tests/%s.sh was killed; %s was not judged\n' \
            "$failed" "$SHA" ;;
  esac
  if [[ "$TREE" != clean ]]; then
    printf '  \033[33mtree\033[0m      %s — this verdict does not describe your working tree; commit and re-gate before reporting it\n' \
      "$TREE"
  fi
  # One machine-readable line: the verdict bound to the SHA it was measured
  # on, plus the tree annotation, which says what the verdict does NOT cover
  # and is deliberately no part of it. tests/gate-driver.sh asserts this
  # format.
  printf '\ngate-stamp: %s %s %s tree:%s\n\n' \
    "$verdict" "$SHA" "$(IFS=,; printf '%s' "${results[*]}")" "$TREE"

  case "$verdict" in
    PASS) exit 0 ;;
    FAIL) exit 1 ;;
    *)    exit "$signal" ;;
  esac
fi

# --- stage 1: resolve, snapshot, hand off ------------------------------------
base=
if (( $# == 3 )) && [[ "$1" == --quick && "$2" != -* ]]; then
  base="$(git -C "$ROOT" rev-parse --verify --quiet "$2^{commit}")" || {
    printf 'quick: %s does not name a base commit\n' "$2" >&2
    exit 2
  }
  shift 2
fi
if (( $# != 1 )) || [[ "$1" == -* ]]; then
  printf 'usage: tests/gate.sh <ref> | tests/gate.sh --quick <base> <ref>\n' >&2
  printf 'Commit first. Each check takes a ref and excludes the working tree.\n' >&2
  exit 2
fi
REF="$1"
SRC="$ROOT"

SHA="$(git -C "$SRC" rev-parse --verify --quiet "${REF}^{commit}")"
if [[ -z "$SHA" ]]; then
  printf 'gate: %s does not name a commit in %s\n' "$REF" "$SRC" >&2
  exit 2
fi
SUBJECT="$(git -C "$SRC" log -1 --format=%s "$SHA")"

SNAP="$(mktemp -d "${TMPDIR:-/tmp}/sinan-gate.XXXXXX")" || exit 1
driver_pid=
# Run the driver as a job so an interrupt can break wait immediately.
# Kill its whole group before removing the snapshot. Otherwise suites and
# parallel mutation workers can outlive the driver and keep writing to it.
set -m
cleanup () {
  if [[ -n "$driver_pid" ]]; then
    kill -TERM -"$driver_pid" 2>/dev/null || kill -TERM "$driver_pid" 2>/dev/null
    wait "$driver_pid" 2>/dev/null
    driver_pid=
  fi
  [[ -n "$SNAP" ]] && rm -rf "$SNAP"
  SNAP=
  return 0
}
trap 'cleanup' EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM HUP

if [[ -n "$base" ]]; then
  printf '\nQuick check %s (%s) against %s — full gate excluded\n' "$SHA" "$REF" "$base"
else
  printf '\n\033[1mGate\033[0m %s  (%s)\n' "$SHA" "$REF"
fi
printf '  %s\n' "$SUBJECT"

# --local --no-hardlinks copies the object store directly without hardlinks, so
# this works even when $TMPDIR and $SRC sit on different filesystems (where
# plain --local fails with EXDEV) and the checkout below can name any commit
# the source already holds.
if ! git clone --quiet --local --no-hardlinks --no-checkout "$SRC" "$SNAP/repo"; then
  printf 'gate: could not clone %s\n' "$SRC" >&2
  exit 1
fi
if ! git -C "$SNAP/repo" checkout --quiet --detach "$SHA"; then
  printf 'gate: %s is not in the snapshot — is it reachable from a branch?\n' "$SHA" >&2
  exit 1
fi

# --no-optional-locks: plain `git status` refreshes and rewrites .git/index,
# which takes .git/index.lock and kills a concurrent `git add` in the same
# worktree with `Another git process seems to be running`. The gate must not
# write to the tree it is reporting on.
DIRT="$(git -C "$SRC" --no-optional-locks status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$DIRT" == "0" ]]; then
  TREE=clean
else
  TREE="dirty:$DIRT"
  printf '  \033[33mnote\033[0m %s uncommitted path(s) in %s are NOT in this snapshot\n' \
    "$DIRT" "$SRC"
fi
printf '  snapshot %s\n' "$SNAP/repo"

bash "$SNAP/repo/tests/gate.sh" --in-snapshot "$SHA" "$REF" "$TREE" ${base:+"$base"} </dev/null &
driver_pid=$!
wait "$driver_pid"
status=$?
driver_pid=
exit "$status"
