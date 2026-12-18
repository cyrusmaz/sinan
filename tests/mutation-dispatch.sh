#!/usr/bin/env bash
# Offline contract tests for tests/mutation.sh's dispatch-and-reduce layer.
#
# The mutation harness checks the offline suites, and its mutant blocks
# are covered by construction: a broken block prints SURVIVED or FAIL. The
# layer *around* them was not covered by anything. When the harness went
# parallel it grew a dispatcher — a child process per mutant, a per-slot
# result record, a reduction in list order — and twenty injected defects in
# that layer were tried against the whole gate: twelve were caught by no
# committed check, and four gave a wrong verdict at exit 0 (iteration 1
# review, M6). A dispatcher that records a signal-killed slot as `0 0 0 0`
# reports its full kill count — `152 killed, 0 survived` on the tree that was
# measured, one more than the slot that never ran should have allowed — and
# exits 0, so a gate run beside a reviewer stamps PASS on a commit one mutant
# never ran against.
#
# Every check runs against a fixture built from the REAL tests/mutation.sh
# with only its mutant blocks and its dispatch list replaced by stubs, and its
# baselines and runners overridden. What is under test is the dispatcher as
# committed — the same relationship tests/gate-driver.sh has to tests/gate.sh —
# never a copy of it that could drift.
#
# It is cheap: no fixture runs tests/portability.sh, and every stub returns in
# milliseconds. Measured 2026-08-26 on Linux at 56 checks, three consecutive
# runs alone at 0.40s, 0.41s and 0.41s:
#
#   /usr/bin/time -f '%e s' bash tests/mutation-dispatch.sh > /dev/null
#
# It is a gate entry, so a gate run executes it inside the snapshot against
# the snapshot's own tests/mutation.sh. There is no recursion: the fixture's
# mutant blocks are stubs, so no fixture ever forks the portability harness.

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-mutdispatch.$$"
HARNESS="$SRC/tests/mutation.sh"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok() { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

# A fixture harness: the real tests/mutation.sh with its mutant blocks and its
# dispatch list swapped for the ones named here, and its baselines and runners
# neutered. The two regions are cut on the same anchors the file's own section
# comments provide, so a fixture that stops resembling the harness fails to
# build rather than silently testing nothing.
#
# $1: fixture name
# $2: shell text defining the stub mutant functions
# $3: the dispatch list's contents (function names, whitespace-separated)
#
# The harness lands at $WORK/$1/tests/mutation.sh: it re-executes itself by a
# path it derives from its own location, so the fixture has to keep the
# tests/ layout.
fixture() {
  local dir="$WORK/$1" body="$2" list="$3"
  mkdir -p "$dir/tests"
  STUB_BODY="$body" awk -v list="$list" '
    /^# 1\. leaked provenance in a skill body$/ && phase == 0 {
      print "# --- fixture stubs, in place of the mutant blocks ---"
      print ENVIRON["STUB_BODY"]
      phase = 1
    }
    phase == 1 && /^# --- the dispatch list/ { phase = 2 }
    phase == 2 && /^MUTANTS=\(/ {
      print "MUTANTS=(" list ")"
      phase = 3
      next
    }
    phase == 3 && /^\)$/ { phase = 4; next }
    phase == 3 { next }
    phase == 1 { next }
    { print }
    END { if (phase != 4) exit 1 }
  ' "$HARNESS" > "$dir/tests/mutation.sh" \
    || { bad "could not build the $1 fixture from tests/mutation.sh"; return 1; }
  # Override the real baselines and runners before inserting the stubs.
  cat >> "$dir/prelude.sh" <<'PRELUDE'
fresh_copy() { :; }
# A failing runner that names a check, because differential mode reads the
# check names a runner reported rather than its status: a runner that only
# returns 1 reports nothing and every verdict is SURVIVED.
stub_runner()   { printf '  FAIL stub check\n'; return 1; }
run_portability() { stub_runner; }
run_static()    { stub_runner; }
run_runner()    { stub_runner; }
run_preflight() { stub_runner; }
run_clone()     { stub_runner; }
run_todo()      { stub_runner; }
run_land()      { stub_runner; }
parent_prologue() { :; }
PRELUDE
  # Insert the prelude immediately before the stub block, so it overrides the
  # real definitions and the stubs can still override it.
  STUB_PRE="$(cat "$dir/prelude.sh")" awk '
    /^# --- fixture stubs, in place of the mutant blocks ---$/ { print ENVIRON["STUB_PRE"] }
    { print }
  ' "$dir/tests/mutation.sh" > "$dir/mutation.tmp" \
    && mv "$dir/mutation.tmp" "$dir/tests/mutation.sh"
  return 0
}

# Run a fixture harness; leaves output in $WORK/out, status in $st.
run_h() {  # $1: fixture name, $2...: extra args
  local name="$1"; shift
  # DIFFERENTIAL is set on every invocation, never inherited: the harness reads
  # it, so a caller's value silently turns every fixture below into a scoping
  # report and half these checks fail for a reason that is not the tree.
  # tests/mutation.sh's own `unset` guard in tests/gate.sh covers the gate
  # path; this covers a run by hand. $DIFF is the value the case under test
  # wants — empty everywhere but the differential block.
  # JOBS is pinned too, and for a sharper reason than DIFFERENTIAL. A run
  # whose slot dies by a signal is the one case whose *output* legitimately
  # varies with JOBS: xargs stops dispatching after a signalled child, so how
  # much of the tail went unrecorded depends on the slot count (the claim
  # tests/gate.sh's unset comment makes, narrowed to exactly this). The
  # signalled fixture below is such a run, so leaving JOBS to the host's core
  # count would make this suite's check names — and any DIFFERENTIAL=1 output
  # quoting them — vary by machine.
  # A fixture that means to vary JOBS sets it itself.
  TMPDIR="$WORK/tmp" DIFFERENTIAL="${DIFF:-}" JOBS="${FIXJOBS:-2}" \
    bash "$WORK/$name/tests/mutation.sh" "$@" > "$WORK/raw" 2>&1
  st=$?
  # The harness colours its live output; every check below reads plain text.
  sed $'s/\033\\[[0-9;]*m//g' "$WORK/raw" > "$WORK/out"
}

mkdir -p "$WORK" "$WORK/tmp"

printf 'mutation dispatcher contract tests\n'

# The stub bodies every fixture below starts from: three blocks that kill,
# using the harness's own expect_fail against a runner that always fails.
THREE='
mutant_a01() { expect_fail "stub kill a" run_static; }
mutant_a02() { expect_fail "stub kill b" run_static; }
mutant_a03() { expect_fail "stub kill c" run_static; }
'

# --- the happy path, and that it does not vary with JOBS --------------------
fixture three "$THREE" 'mutant_a01 mutant_a02 mutant_a03' || true
run_h three
check "three stub mutants are three kills" grep -q '3 killed, 0 survived' "$WORK/out"
check "a clean run exits 0" [ "$st" = 0 ]
run_h three -v
check "-v reaches the child: every kill is printed" \
  [ "$(grep -c 'killed  ' "$WORK/out")" = 3 ]
check "and in dispatch-list order" \
  bash -c "grep 'killed  ' '$WORK/out' | sed 's/.*killed  *//' | tr -d '\\r' | paste -sd, - | grep -qx 'stub kill a,stub kill b,stub kill c'"
verbose_serial="$(grep 'killed  ' "$WORK/out")"
FIXJOBS=3 run_h three -v
check "the same output at JOBS=3 as at JOBS=2" \
  [ "$(grep 'killed  ' "$WORK/out")" = "$verbose_serial" ]

# --- a signal-killed slot is not judged, and the run is ABORTED -------------
# The mutant this kills: drop the child's `trap 'how=143; exit 143' TERM HUP`
# and a slot killed by a signal records `0 0 0 0` — a judged, clean slot. The
# run then says one fewer kill and exits 0, and tests/gate.sh stamps PASS on a
# commit that mutant never ran against.
#
# The signaller is the LAST slot in the list, and that placement is the check.
# With it in the middle, `1 not judged` was supplied by the *tail* slot GNU
# xargs never dispatched after a child died — so the check named for the
# signalled slot stayed green against the very defect it exists to catch, and
# the kill rested on the two collateral checks beside it (iteration 2 review,
# N2). Last, nothing follows it, so the one unjudged slot can only be the
# signalled one.
fixture signalled '
mutant_a01() { expect_fail "stub kill a" run_static; }
mutant_a02() { expect_fail "stub kill b" run_static; }
mutant_a03() { kill -TERM $$; sleep 5; }
' 'mutant_a01 mutant_a02 mutant_a03' || true
run_h signalled
check "the signalled slot itself is the one reported as not judged" \
  bash -c "grep -q '1 not judged' '$WORK/out' \
           && grep -A2 'not judged' '$WORK/out' | grep -q 'mutant_a03'"
check "a signalled slot is not counted as a kill" grep -q '2 killed, 0 survived' "$WORK/out"
check "a run with an unjudged slot exits 143, so the gate stamps ABORTED" \
  [ "$st" = 143 ]

# --- ...and a trapped slot's 143 is a normal exit, so xargs keeps going ------
# The property the design above rests on, and the one tests/gate.sh's unset
# comment states: the child traps TERM and *exits* 143, so xargs sees a normal
# nonzero exit and dispatches the slot after it. Only a slot that dies BY the
# signal — SIGKILL, or a signal with no trap — halts xargs, which is why the
# fixture above puts its signaller last and this one does not. Without this,
# nothing distinguishes "the trap records the slot" from "the trap stops the
# run here", and the check above would pass on a design that silently dropped
# every slot after the first signal.
fixture signalled_mid '
mutant_a01() { expect_fail "stub kill a" run_static; }
mutant_a02() { kill -TERM $$; sleep 5; }
mutant_a03() { expect_fail "stub kill c" run_static; }
' 'mutant_a01 mutant_a02 mutant_a03' || true
run_h signalled_mid
check "a trapped slot exits normally, so the slot after it is still judged" \
  grep -q '2 killed, 0 survived' "$WORK/out"
check "and only the signalled slot is unjudged" \
  bash -c "grep -q '1 not judged' '$WORK/out' \
           && grep -A2 'not judged' '$WORK/out' | grep -q 'mutant_a02' \
           && ! { grep -A2 'not judged' '$WORK/out' | grep -q 'mutant_a03'; }"

# --- a slot that died mid-block is named, uncounted, and fails the run ------
# The mutant this kills: sum a mid-block death's partial counters in and report
# nothing. The block below kills once and then dies on `set -u`, so summing
# would print its partial kill among the figures and exit 0.
fixture midblock '
mutant_a01() { expect_fail "stub kill a" run_static; }
mutant_a02() { expect_fail "stub kill b" run_static; printf "%s\n" "$no_such_variable"; }
mutant_a03() { expect_fail "stub kill c" run_static; }
' 'mutant_a01 mutant_a02 mutant_a03' || true
run_h midblock
check "a mid-block death is named in the summary under its own heading" \
  grep -q 'died mid-block' "$WORK/out"
check "and names the slot" grep -q 'mutant_a02' "$WORK/out"
check "its partial counters are not summed into the printed counts" \
  grep -q '2 killed, 0 survived' "$WORK/out"
check "a mid-block death fails the run" [ "$st" = 1 ]
check "it is a defect, not a scheduler event: not ABORTED" [ "$st" -le 128 ]

# --- a survivor is a survivor -----------------------------------------------
fixture survivor '
mutant_a01() { expect_fail "stub kill a" run_static; }
mutant_a02() { expect_fail "stub survivor" run_green; }
mutant_a03() { expect_fail "stub kill c" run_static; }
run_green() { return 0; }
' 'mutant_a01 mutant_a02 mutant_a03' || true
run_h survivor
check "a survivor is counted and the run fails" grep -q '2 killed, 1 survived' "$WORK/out"
check "a survivor exits 1" [ "$st" = 1 ]
check "the SURVIVED line reaches the parent's replay of the slot" \
  grep -q 'SURVIVED' "$WORK/out"

# --- the dispatch list is asserted against the defined functions ------------
# The mutant this kills: dispatch without comparing the two. A block deleted
# from the list is then silently never run, and a mistyped name dispatches
# nothing — the child's `set -u` without `-e` discarded the 127 and recorded a
# clean slot, so both read as a green run (iteration 1 review, M1).
fixture unlisted "$THREE" 'mutant_a01 mutant_a02' || true
run_h unlisted
check "a defined mutant missing from the list is refused" [ "$st" = 1 ]
check "and named as defined but unlisted" \
  grep -q 'defined but not in MUTANTS: mutant_a03' "$WORK/out"
check "the refusal is a harness defect, not a verdict on the tree" \
  grep -q 'harness defect' "$WORK/out"
check "nothing was dispatched" \
  bash -c "! grep -q 'killed' '$WORK/out'"

fixture mistyped "$THREE" 'mutant_a01 mutant_a0 mutant_a02 mutant_a03' || true
run_h mistyped
check "a name in the list that no function defines is refused" [ "$st" = 1 ]
check "and named as listed but undefined" \
  grep -q 'in MUTANTS but not defined: mutant_a0' "$WORK/out"

fixture duplicate "$THREE" 'mutant_a01 mutant_a02 mutant_a03 mutant_a03' || true
run_h duplicate
check "the same function listed twice is refused" [ "$st" = 1 ]
check "and says so, naming the duplicate" \
  bash -c "grep -q 'the same function twice' '$WORK/out' && grep -q 'listed twice: mutant_a03' '$WORK/out'"

# --- a child whose dispatch names no function records as a defect -----------
# The parent's list assertion is one half of M1; this is the other. A child
# dispatched at a name no function defines must record a harness defect, not
# the clean slot `set -u` without `-e` used to leave behind. The fixture lists
# a fourth name it never defines, so the parent's assertion is bypassed by
# calling the child directly.
fixture ghost "$THREE" 'mutant_a01 mutant_a02 mutant_a03 mutant_ghost' || true
mkdir -p "$WORK/ghost/out"
TMPDIR="$WORK/tmp" DIFFERENTIAL= bash "$WORK/ghost/tests/mutation.sh" --mutant 4 "$WORK/ghost/out" "" \
  > "$WORK/out" 2>&1
check "a child dispatched at an undefined name exits nonzero" [ "$?" != 0 ]
check "and says which name" grep -q 'is not a defined mutant function' "$WORK/out"
check "and records the slot, so the parent sees a defect and not a clean slot" \
  [ -f "$WORK/ghost/out/4.res" ]
check "the record says it did not run to the end" \
  bash -c "read -r p f b how < '$WORK/ghost/out/4.res'; [ \"\$how\" != 0 ] && [ \"\$how\" -le 128 ]"

# A normal direct dispatch, so the checks above are not vacuous.
mkdir -p "$WORK/three/out"
TMPDIR="$WORK/tmp" DIFFERENTIAL= bash "$WORK/three/tests/mutation.sh" --mutant 3 "$WORK/three/out" "" \
  > "$WORK/out" 2>&1
check "a direct --mutant dispatch of a defined name exits 0" [ "$?" = 0 ]
check "and records one kill, run to the end" \
  bash -c "read -r p f b how < '$WORK/three/out/3.res'; [ \"\$how\" = 0 ] && [ \"\$p\" = 1 ]"

# --- --mutant is internal: arity and index guards ---------------------------
# The mutant this kills: delete the arity guard and `set -u` kills the child on
# $3 before it records anything — every slot is then unjudged and the harness
# defect stamps ABORTED rather than exiting 2 with its message.
TMPDIR="$WORK/tmp" DIFFERENTIAL= bash "$WORK/three/tests/mutation.sh" --mutant 1 > "$WORK/out" 2>&1
check "--mutant with the wrong arity exits 2" [ "$?" = 2 ]
check "and says it is internal, rather than dying on an unbound argument" \
  grep -qF 'mutation: --mutant is internal to tests/mutation.sh' "$WORK/out"
TMPDIR="$WORK/tmp" DIFFERENTIAL= bash "$WORK/three/tests/mutation.sh" --mutant 99 "$WORK/tmp" "" \
  > "$WORK/out" 2>&1
check "--mutant with an index past the list exits 2" [ "$?" = 2 ]
check "and says the index is not a mutant index" \
  grep -qF 'is not a mutant index' "$WORK/out"
TMPDIR="$WORK/tmp" DIFFERENTIAL= bash "$WORK/three/tests/mutation.sh" --mutant nine "$WORK/tmp" "" \
  > "$WORK/out" 2>&1
check "--mutant with a non-numeric index exits 2" [ "$?" = 2 ]

# --- JOBS: a caller's value is validated, an auto-detected one falls back ---
# The mutant this kills: drop the validator and JOBS=0 is unbounded
# parallelism (`xargs -P 0`). And the M4 half: `|| echo 1` fires only on a
# nonzero exit, so a getconf that prints `undefined` at status 0 — POSIX's
# shape for a recognised-but-unsupported variable — made the whole gate exit 2
# on a fine commit.
for badjobs in 0 -1 abc 2.5; do
  FIXJOBS="$badjobs" run_h three
  check "an explicit JOBS=$badjobs is refused with exit 2" [ "$st" = 2 ]
  check "and the refusal names what the caller set" \
    grep -qF "mutation: JOBS must be a positive integer, got $badjobs" "$WORK/out"
done
# An empty JOBS is the unset case, so it cannot go through run_h — which
# substitutes its own default for an empty FIXJOBS.
TMPDIR="$WORK/tmp" DIFFERENTIAL= JOBS= bash "$WORK/three/tests/mutation.sh" \
  > "$WORK/out" 2>&1
check "an empty JOBS is the unset case, not a refusal" [ "$?" = 0 ]

mkdir -p "$WORK/shim"
printf '#!/usr/bin/env bash\nprintf "undefined\\n"\nexit 0\n' > "$WORK/shim/getconf"
chmod +x "$WORK/shim/getconf"
env -u JOBS -u DIFFERENTIAL PATH="$WORK/shim:$PATH" TMPDIR="$WORK/tmp" \
  bash "$WORK/three/tests/mutation.sh" > "$WORK/out" 2>&1
gst=$?
check "a getconf printing 'undefined' at exit 0 falls back to 1, it does not refuse" \
  [ "$gst" = 0 ]
check "and the run is a normal run" grep -q '3 killed, 0 survived' "$WORK/out"
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/shim/getconf"
env -u JOBS -u DIFFERENTIAL PATH="$WORK/shim:$PATH" TMPDIR="$WORK/tmp" \
  bash "$WORK/three/tests/mutation.sh" > "$WORK/out" 2>&1
check "a getconf that fails outright also falls back to 1" [ "$?" = 0 ]

# --- DIFFERENTIAL: the per-slot verdict count is reduced --------------------
# The mutant this kills: reduce pass and fail but not blocks, and the record's
# summary reads `0 scoping verdicts above, 0 flagged` at exit 0 while every
# verdict block above it is present.
# Each sibling contributes a distinct failure. Dropping any one from
# run_reference must break containment, even when portability itself fails.
fixture diff '
run_runner()    { echo "FAIL runner"; return 1; }
run_preflight() { echo "FAIL preflight"; return 1; }
run_clone()     { echo "FAIL clone"; return 1; }
run_todo()      { echo "FAIL todo"; return 1; }
mutant_a01() { expect_fail "stub scoped a" run_static; }
mutant_a02() { expect_fail "stub scoped b" run_runner; }
mutant_a03() { expect_fail "stub scoped c" run_preflight; }
mutant_a04() { expect_fail "stub scoped d" run_clone; }
mutant_a05() { expect_fail "stub scoped e" run_todo; }
' 'mutant_a01 mutant_a02 mutant_a03 mutant_a04 mutant_a05' || true
DIFF=1 run_h diff
check "differential mode reduces the per-slot verdict count" \
  grep -q '5 scoping verdicts above, 0 flagged' "$WORK/out"
check "the reference covers portability and all four sibling suites" \
  [ "$(grep -c 'EQUAL .*stub scoped' "$WORK/out")" = 5 ]
check "differential mode exits 0 on a clean run" [ "$st" = 0 ]

# An independent suite may be the only detector. If the reference also
# fails, different check names must remain a mismatch.
fixture mismatch '
run_land() { echo "FAIL different"; return 1; }
mutant_a01() { expect_fail "independent" run_land; }
' 'mutant_a01' || true
DIFF=1 run_h mismatch
check "a different independent failure is flagged" grep -q 'MISMATCH .*independent' "$WORK/out"
check "differential mismatch fails the run" [ "$st" = 1 ]

# --- one tree per run -------------------------------------------------------
# The mutants this kills, both of them a directory per slot where the serial
# harness left one at a time: give each child a $WORK beside the parent's
# rather than inside it (iteration 1 review, M5), or leave $TMPDIR pointing at the
# caller's so the trees the slot's *runner* mints land beside the parent's
# $WORK too (iteration 2 review, N1).
#
# Each stub therefore does what a real slot does: creates its own $WORK, and
# then runs something that mints a runner-style sinan-<suite>.<pid> tree
# under $TMPDIR — which is what tests/preflight.sh, tests/land.sh,
# tests/gate-driver.sh and tests/mutation-dispatch.sh each do on the first
# line of their own bodies. Stubbing only the $WORK half is how the check
# below passed against the un-nested runner trees.
fixture slow '
slot_tree() { mkdir -p "${TMPDIR:-/tmp}/sinan-stubsuite.$$"; sleep 10; }
mutant_a01() { fresh_copy; slot_tree; }
mutant_a02() { fresh_copy; slot_tree; }
mutant_a03() { fresh_copy; slot_tree; }
mutant_a04() { fresh_copy; slot_tree; }
' 'mutant_a01 mutant_a02 mutant_a03 mutant_a04' || true
# fresh_copy is a no-op in a fixture, so each child must still create its own
# $WORK: the harness's own `mkdir -p "$WORK"` in the child does that.
rm -rf "$WORK/tmp"; mkdir -p "$WORK/tmp"
# `set -m` puts the run in a process group of its own, so the kill below
# reaches its children too — the same mechanism tests/gate.sh's cleanup uses,
# and POSIX job control rather than setsid, which is util-linux and not on the
# macOS CI leg.
set -m
JOBS=4 DIFFERENTIAL= TMPDIR="$WORK/tmp" bash "$WORK/slow/tests/mutation.sh" > "$WORK/slowout" 2>&1 &
spid=$!
set +m
waited=0
# Wait for all four slots' runner trees, not just their $WORKs: the runner
# tree is minted after the slot's own, so waiting on the deeper name waits for
# both halves and the sample below is never taken mid-startup.
while (( $(find "$WORK/tmp" -name 'sinan-stubsuite.*' 2>/dev/null | wc -l) < 4 )) \
      && (( waited < 100 )); do
  command sleep 0.1; waited=$((waited + 1))
done
nested="$(find "$WORK/tmp" -mindepth 2 -maxdepth 2 -name 'sinan-mutation.*' | wc -l)"
check "every slot's directory nests under the parent's one \$WORK" [ "$nested" -ge 4 ]
# and the same for what the slot *runs*: the runner tree must sit inside the
# slot's $WORK, which is one level deeper again.
nested_runner="$(find "$WORK/tmp" -mindepth 3 -maxdepth 3 -name 'sinan-stubsuite.*' | wc -l)"
check "every tree a slot's runner mints nests under that slot's \$WORK" \
  [ "$nested_runner" -ge 4 ]
kill -KILL -"$spid" 2>/dev/null || kill -KILL "$spid" 2>/dev/null
wait "$spid" 2>/dev/null
# Every sinan-* name, not sinan-mutation.* alone: the footprint claim is
# about what the run leaves behind, and a runner tree beside the parent's is
# as much a leak as a slot's $WORK beside it. The fixture starts from an empty
# $TMPDIR and runs no parent baseline, so 1 is exactly the parent's own tree —
# a real run also leaves whatever its baseline minted under the caller's
# $TMPDIR before dispatch, as the serial harness did.
toplevel="$(find "$WORK/tmp" -mindepth 1 -maxdepth 1 -name 'sinan-*' | wc -l)"
check "a hard-killed run leaves the one tree the serial harness left" \
  [ "$toplevel" -eq 1 ]
rm -rf "$WORK/tmp"; mkdir -p "$WORK/tmp"
run_h three
check "a completed run leaves no tree behind" \
  [ "$(find "$WORK/tmp" -maxdepth 1 -name 'sinan-*' | wc -l)" -eq 0 ]

# --- SINAN_FAIL_FAST: exported for normal kills, unset in baselines and diff -
fixture failfast '
probe_ext_ff() { printenv SINAN_FAIL_FAST 2>/dev/null || true; }
run_baseline_probe() {
  [[ -z "$(probe_ext_ff)" ]] && return 0
  printf "  FAIL leaked fail-fast into baseline\n"
  return 1
}
run_reference() {
  if [[ -z "$MUTANT" ]]; then
    run_baseline_probe
    return $?
  fi
  run_portability
}
run_static() {
  if [[ -z "$MUTANT" ]]; then
    run_baseline_probe
    return $?
  fi
  local seen
  seen="$(probe_ext_ff)"
  if [[ -n "$DIFFERENTIAL" ]]; then
    if [[ -n "$seen" ]]; then
      printf "  FAIL leaked fail-fast\n"
      return 1
    fi
    printf "  FAIL diff check\n"
    return 1
  fi
  [[ "$seen" == "1" ]] && return 1
  return 0
}
run_portability() { run_static; }
run_runner()    { return 0; }
run_preflight() { return 0; }
run_clone()     { return 0; }
run_todo()      { return 0; }
mutant_a01() { expect_fail "fail-fast normal" run_static; }
' 'mutant_a01' || true
# Retain production parent_prologue so inherited SINAN_FAIL_FAST is tested on baselines.
sed -i.bak '/^parent_prologue() { :; }$/d' "$WORK/failfast/tests/mutation.sh"
rm -f "$WORK/failfast/tests/mutation.sh.bak"
# Stub build_copy only so parent_prologue runs cheaply without copying the repo.
awk '
  /^# --- fixture stubs, in place of the mutant blocks ---$/ {
    print "build_copy() { mkdir -p \"$1\"; }"
  }
  { print }
' "$WORK/failfast/tests/mutation.sh" > "$WORK/failfast/mutation.tmp" \
  && mv "$WORK/failfast/mutation.tmp" "$WORK/failfast/tests/mutation.sh"
SINAN_FAIL_FAST=1 run_h failfast
check "normal expect_fail exports SINAN_FAIL_FAST=1 to child processes while parent baselines stay clean" \
  bash -c "[ '$st' = 0 ] && grep -q '1 killed, 0 survived' '$WORK/out'"
SINAN_FAIL_FAST=1 DIFF=1 run_h failfast
check "differential mode clears inherited SINAN_FAIL_FAST for both baselines and child checks" \
  bash -c "[ '$st' = 0 ] && grep -q '1 scoping verdicts above, 0 flagged' '$WORK/out' && ! grep -q 'leaked fail-fast' '$WORK/out'"

# --- fresh_copy reuses the production parent template and fails closed -------
fixture template_reuse '
build_copy() {
  local dest="$1"
  mkdir -p "$dest"
  printf "pristine\n" > "$dest/sentinel.txt"
  printf "1\n" >> "'"$WORK"'/build_copy.calls"
}
run_reference() { [[ "$(cat "$WORK/copy/sentinel.txt")" == "pristine" ]]; }
run_static()    { [[ "$(cat "$WORK/copy/sentinel.txt")" == "pristine" ]]; }
run_check_copy() {
  [[ "$(cat "$WORK/copy/sentinel.txt")" == "pristine" ]] || return 0
  printf "mutated\n" > "$WORK/copy/sentinel.txt"
  return 1
}
mutant_a01() { fresh_copy; expect_fail "copy a" run_check_copy; }
mutant_a02() { fresh_copy; expect_fail "copy b" run_check_copy; }
' 'mutant_a01 mutant_a02' || true
# Retain BOTH production parent_prologue() and fresh_copy() from tests/mutation.sh.
sed -i.bak '/^fresh_copy() { :; }$/d; /^parent_prologue() { :; }$/d' "$WORK/template_reuse/tests/mutation.sh"
rm -f "$WORK/template_reuse/tests/mutation.sh.bak"
rm -f "$WORK/build_copy.calls"
run_h template_reuse
check "template-backed fresh_copy gives parent baseline and each slot an isolated pristine copy" \
  bash -c "[ '$st' = 0 ] && grep -q '2 killed, 0 survived' '$WORK/out'"
check "production parent_prologue runs build_copy once across baseline and all slots" \
  [ "$(wc -l < "$WORK/build_copy.calls" | tr -d ' ')" = "1" ]

# Direct --mutant invocation without a parent template falls back to build_copy.
rm -rf "$WORK/direct_out" "$WORK/build_copy.calls"
mkdir -p "$WORK/direct_out"
TMPDIR="$WORK/tmp" DIFFERENTIAL= bash "$WORK/template_reuse/tests/mutation.sh" \
  --mutant 1 "$WORK/direct_out" "" > "$WORK/out" 2>&1
check "direct --mutant dispatch without a parent template falls back to build_copy" \
  bash -c "[ '$?' = 0 ] && [ \"\$(wc -l < '$WORK/build_copy.calls' | tr -d ' ')\" = '1' ] && [ \"\$(cat '$WORK/direct_out/1.res')\" = '1 0 0 0' ]"

# A failed template copy terminates the slot as a harness error, never a false kill.
fixture copy_fail '
build_copy() {
  mkdir -p "$1"
  printf "pristine\n" > "$1/sentinel.txt"
}
run_reference() { return 0; }
run_static()    { return 0; }
cp() {
  if [[ -n "$MUTANT" ]]; then return 1; fi
  command cp "$@"
}
run_always_fail() { return 1; }
mutant_a01() { fresh_copy; expect_fail "must not false-kill" run_always_fail; }
' 'mutant_a01' || true
sed -i.bak '/^fresh_copy() { :; }$/d; /^parent_prologue() { :; }$/d' "$WORK/copy_fail/tests/mutation.sh"
rm -f "$WORK/copy_fail/tests/mutation.sh.bak"
run_h copy_fail
check "a failed template copy exits as a slot harness defect, never a false kill" \
  bash -c "[ '$st' = 1 ] && grep -q 'died mid-block' '$WORK/out' && grep -q '0 killed, 0 survived' '$WORK/out'"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
