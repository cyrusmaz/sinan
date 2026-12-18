#!/usr/bin/env bash
# Offline contract tests for the gate driver, tests/gate.sh.
#
# The gate is the only thing that certifies a commit, and nothing tested it:
# tests/portability.sh asserted it was executable and greped AGENTS.md, and
# the retired gate-differential harness — invoked by no suite — only ever
# compared two PASS runs. Two mutants therefore survived the whole gate: a truncated
# `SUITES=(portability)`, which stamps PASS in seven seconds having run an
# eighth of the gate, and a `FAIL) exit 1 ;;` flipped to `exit 0`, which
# leaves a FAIL stamp exiting 0 for `tests/gate.sh HEAD && git push` to read
# as success. The suite list is checked against the filesystem in
# tests/portability.sh. This suite checks the verdict and exit status.
#
# Every check runs against a fixture repository built in $TMPDIR whose suites
# are stubs: what is under test is the driver's own logic, never the suites it
# drives. The interrupt fixture waits for a descendant to reveal a leaked
# process group, which accounts for most of the suite's runtime.
#
# It is a gate entry, so a gate run executes it inside the snapshot, against
# the snapshot's copy of tests/gate.sh — the copy that produced the verdict,
# which is the copy worth testing. There is no recursion: the fixture is a
# fresh repository whose suite list is stubs, so the inner gate returns in
# milliseconds and never gates sinan.

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-gatedriver.$$"
GATE="$SRC/tests/gate.sh"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok() { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

# A fixture repository holding this repository's tests/gate.sh with its SUITES
# line replaced, plus one stub per named suite. Spec is name:ok, name:fail or
# name:signal.
fixture() {  # $1: fixture name, $2...: suite specs
  local dir="$WORK/$1" names=() spec name kind
  shift
  mkdir -p "$dir/tests"
  for spec in "$@"; do
    name="${spec%%:*}"; kind="${spec##*:}"
    names+=("$name")
    { printf '#!/usr/bin/env bash\n'
      case "$kind" in
        ok)     printf 'printf "stub %s ran\\n"\nexit 0\n' "$name" ;;
        fail)   printf 'printf "stub %s failed\\n"\nexit 1\n' "$name" ;;
        signal) printf 'printf "stub %s killed\\n"\nkill -TERM $$\nsleep 5\n' "$name" ;;
        # Two sleeps, two jobs. The forked one marks the filesystem after 2s,
        # so a descendant that outlived the group kill is visible inside the
        # observation window below. The foreground one blocks far past the 10s
        # bound, because that bound is the assertion about the job split: with
        # a 2s stub a foreground driver released the snapshot in 2s and the
        # check passed against the design it was written to reject (iteration 4
        # review, sweep).
        slow)   printf 'printf "stub %s running\\n"\nbash -c "sleep 2; : > %s/descendant-finished" &\nsleep 20\n' \
                  "$name" "$dir" ;;
        # fails unless JOBS reached it — the exemption tests/gate.sh's unset
        # line claims for JOBS, which is that it must reach the suite
        jobs)   printf '%s\n' \
                  'if [[ "${JOBS:-}" != 7 ]]; then' \
                  '  printf "stub saw JOBS=%s, not the 7 the caller exported\\n" "${JOBS:-<unset>}"' \
                  '  exit 1' \
                  'fi' \
                  'printf "stub saw JOBS=7\\n"' ;;
        # fails if a knob tests/gate.sh unsets reached it anyway — the stand-in
        # for a real suite reading its own environment
        env)    printf '%s\n' \
                  'for v in PORTABILITY_STATIC_ONLY DIFFERENTIAL SINAN_FAKE_ROOT_IS_MOUNT SINAN_FAIL_FAST; do' \
                  '  if [[ -n "${!v:-}" ]]; then' \
                  '    printf "stub saw %s=%s inherited from the caller\\n" "$v" "${!v}"' \
                  '    exit 1' \
                  '  fi' \
                  'done' \
                  'printf "stub ran with a clean environment\\n"' ;;
      esac
    } > "$dir/tests/$name.sh"
  done
  sed "s/^SUITES=(.*/SUITES=(${names[*]})/" "$GATE" > "$dir/tests/gate.sh"
  chmod +x "$dir/tests/gate.sh"
  ( cd "$dir" \
    && git init -q \
    && git symbolic-ref HEAD refs/heads/main \
    && git config user.email sinan@example.invalid \
    && git config user.name  sinan-gate-driver \
    && git add -A && git commit -qm "fixture" ) >/dev/null 2>&1 \
    || bad "could not build the $1 fixture"
}

run_gate() {  # fixture name, then gate arguments
  local driver="$WORK/$1/tests/gate.sh"
  shift
  bash "$driver" "$@" > "$WORK/out" 2>&1
  st=$?
}
stamp() { grep '^gate-stamp:' "$WORK/out" | tail -1; }

mkdir -p "$WORK"

printf 'gate driver contract tests\n'

# --- the suite list is the snapshotted commit's, not the invoked file's ------
# The mutant this kills: SUITES in the file you type decides what runs. It
# does not — the fixture below declares two suites this repository does not
# have, and the gate runs exactly those.
fixture two alpha:ok beta:ok
sha="$(git -C "$WORK/two" rev-parse HEAD)"
run_gate two HEAD
check "a clean fixture gates PASS" [ "$st" = 0 ]
check "the stamp names the commit, the suites the COMMIT declares, and a clean tree" \
  [ "$(stamp)" = "gate-stamp: PASS $sha alpha:ok,beta:ok tree:clean" ]

# The same ref, with the invoked copy edited to declare one suite instead of
# two. If the verdict were a property of the file you invoke, the stamp would
# now read alpha:ok. It reads what the commit declares, and says the tree it
# did not gate is dirty.
sed -i.bak 's/^SUITES=(.*/SUITES=(alpha)/' "$WORK/two/tests/gate.sh"
rm -f "$WORK/two/tests/gate.sh.bak"
run_gate two HEAD
check "editing the invoked copy's suite list does not change the verdict" \
  [ "$(stamp)" = "gate-stamp: PASS $sha alpha:ok,beta:ok tree:dirty:1" ]
check "an uncommitted edit is reported as excluded" \
  grep -q '1 uncommitted path(s)' "$WORK/out"
check "a dirty tree is told the verdict does not describe it" \
  grep -q 'does not describe your working tree' "$WORK/out"
check "the dirty-tree annotation does not move the exit status" [ "$st" = 0 ]
git -C "$WORK/two" checkout -q -- tests/gate.sh

# --- live edits to non-driver files before and during a run cannot leak ------
# The `two` fixture above only edits tests/gate.sh's SUITES line before launch:
# a regression that loaded the committed SUITES list but ran those suites
# against the live tree would pass it because both copies hold identical stubs.
# Here alpha mutates a live tracked file mid-run while another tracked file is
# already mutated before launch; beta reads both from its own working directory
# and fails if either is dirty.
fixture isolation alpha:ok beta:ok
printf 'clean\n' > "$WORK/isolation/payload-pre.txt"
printf 'clean\n' > "$WORK/isolation/payload-mid.txt"
cat > "$WORK/isolation/tests/alpha.sh" <<ALPHA
#!/usr/bin/env bash
if [[ -f "$WORK/isolation-arm-mid" ]]; then
  printf 'corrupt-mid\\n' > "$WORK/isolation/payload-mid.txt"
fi
printf 'stub alpha ran\\n'
exit 0
ALPHA
cat > "$WORK/isolation/tests/beta.sh" <<'BETA'
#!/usr/bin/env bash
for f in payload-pre.txt payload-mid.txt; do
  if [[ "$(cat "$f")" != "clean" ]]; then
    printf 'stub beta saw live edit in %s\n' "$f"
    exit 1
  fi
done
printf 'stub beta ran\n'
exit 0
BETA
chmod +x "$WORK/isolation/tests/alpha.sh" "$WORK/isolation/tests/beta.sh"
( cd "$WORK/isolation" && git add -A && git commit -qm "payload fixture" ) >/dev/null 2>&1 \
  || bad "could not commit isolation fixture"
isha="$(git -C "$WORK/isolation" rev-parse HEAD)"

# Potency control 1: pre-launch edit fails beta when run against the live tree.
printf 'corrupt-pre\n' > "$WORK/isolation/payload-pre.txt"
check "pre-launch live edit is potent against beta in the live tree" \
  bash -c "! ( cd '$WORK/isolation' && bash tests/beta.sh >/dev/null 2>&1 )"

# Launch gate with payload-pre.txt already dirty and alpha armed to corrupt
# live payload-mid.txt before beta runs inside the snapshot.
: > "$WORK/isolation-arm-mid"
run_gate isolation HEAD
rm -f "$WORK/isolation-arm-mid"
check "pre-launch and mid-run live edits do not change the snapshot verdict" \
  [ "$(stamp)" = "gate-stamp: PASS $isha alpha:ok,beta:ok tree:dirty:1" ]
check "the gate exited 0 despite potent pre-launch and mid-run live edits" [ "$st" = 0 ]
check "alpha actually applied the mid-run live edit during the gate" \
  [ "$(cat "$WORK/isolation/payload-mid.txt")" = "corrupt-mid" ]

# Potency control 2: the mid-run edit alone also fails beta in the live tree.
git -C "$WORK/isolation" checkout -q -- payload-pre.txt
check "mid-run live edit is potent against beta in the live tree" \
  bash -c "! ( cd '$WORK/isolation' && bash tests/beta.sh >/dev/null 2>&1 )"
git -C "$WORK/isolation" checkout -q -- payload-mid.txt

# --- the exit status is the stamped verdict ---------------------------------
# The mutant this kills: drop the final `[[ "$verdict" == PASS ]]` and a FAIL
# stamp exits 0, which every `gate && push` chain reads as success.
fixture failing alpha:ok beta:fail gamma:ok
fsha="$(git -C "$WORK/failing" rev-parse HEAD)"
run_gate failing HEAD
check "a failing suite exits nonzero" [ "$st" != 0 ]
check "a failing suite stamps FAIL for the commit, stopping at the failure" \
  [ "$(stamp)" = "gate-stamp: FAIL $fsha alpha:ok,beta:FAIL tree:clean" ]
check "the suite after the failure did not run" \
  bash -c "! grep -q 'stub gamma ran' '$WORK/out'"
check "the human summary agrees with the stamp" grep -q 'verdict.*FAIL' "$WORK/out"

# --- a killed suite is not a verdict on the commit --------------------------
# The gate concurrent with two reviewers took mutation.sh's Terminated
# (.sinan/todo/done/20260824-shared-worktree-exclusivity.md). A snapshot changes
# the inputs, not the contention, so that state is still reachable — and a
# stamp that called it FAIL would blame a commit for a scheduler event.
fixture aborted alpha:ok beta:signal
asha="$(git -C "$WORK/aborted" rev-parse HEAD)"
run_gate aborted HEAD
check "a signalled suite exits with the signal status" [ "$st" -gt 128 ]
check "a signalled suite stamps ABORTED, not FAIL" \
  [ "$(stamp)" = "gate-stamp: ABORTED $asha alpha:ok,beta:ABORTED($st) tree:clean" ]
check "the summary says the commit was not judged" grep -q 'was not judged' "$WORK/out"

# --- the driver refuses to stamp a tree that is not the commit --------------
# --in-snapshot is stage 1's handoff. Reached any other way it is the
# live-tree mode this script exists to refuse, so it checks its own footing.
fixture footing alpha:ok
gsha="$(git -C "$WORK/footing" rev-parse HEAD)"
check "the handoff refuses a tree that is not the SHA it would stamp" \
  bash -c "! bash '$WORK/footing/tests/gate.sh' --in-snapshot '$(printf '%040d' 0)' HEAD clean >'$WORK/out' 2>&1"
check "and says so" grep -q 'not a clean checkout of it' "$WORK/out"
# The only tracked files here are the driver and its stub, so the edit that
# dirties the tree lands in the stub. "Nonzero" does discriminate — the dirt
# follows the stub's `exit 0` and never runs, so a gate that proceeds stamps
# PASS — but only by that accident of stub layout. The message check does not
# depend on it.
printf 'dirt\n' >> "$WORK/footing/tests/alpha.sh"
check "the handoff refuses a dirty tree even at the right SHA" \
  bash -c "! bash '$WORK/footing/tests/gate.sh' --in-snapshot '$gsha' HEAD clean >'$WORK/out' 2>&1"
check "and refuses it as unstampable, not by running the tree it found" \
  grep -q 'not a clean checkout of it' "$WORK/out"
git -C "$WORK/footing" checkout -q -- tests/alpha.sh
check "the handoff refuses a tree annotation it did not mint" \
  bash -c "! bash '$WORK/footing/tests/gate.sh' --in-snapshot '$gsha' HEAD tree >/dev/null 2>&1"
# "nonzero" is not the assertion here: with the arity guard deleted, `set -u`
# kills the script on $3 anyway, so the exit status alone holds either way and
# the check passed against the code it names (iteration 4 review, F4a). The
# message is what distinguishes the guard from the crash.
check "the handoff refuses the wrong arity" \
  bash -c "! bash '$WORK/footing/tests/gate.sh' --in-snapshot '$gsha' >'$WORK/out' 2>&1"
check "and says so, rather than dying on an unbound argument" \
  grep -qF 'gate: --in-snapshot is internal to tests/gate.sh' "$WORK/out"

# --- usage: committed inputs only -------------------------------------------
# Each case names the message that discriminates it, because "exit 2" alone
# does not: delete the `|| [[ "$1" == -* ]]` clause and --live still exits 2,
# now as an unresolvable *ref* rather than as the live-tree flag this script
# exists to refuse (iteration 4 review, F4b/F4c). That clause is the refusal,
# and the message is the only place the difference is visible.
usage_case () {  # $1: args, may be empty; $2: the fragment that must appear
  local label="tests/gate.sh${1:+ $1}" st
  # shellcheck disable=SC2086
  bash "$WORK/footing/tests/gate.sh" $1 >"$WORK/out" 2>&1
  st=$?
  check "$label exits 2" [ "$st" = 2 ]
  check "$label says why" grep -qF "$2" "$WORK/out"
}
usage_case ""              'usage: tests/gate.sh <ref>'
usage_case "--live"         'takes a ref'
usage_case "--working-tree" 'takes a ref'
usage_case "nosuchref"      'does not name a commit'

usage_case "--quick HEAD" 'usage: tests/gate.sh'
usage_case "--quick missing HEAD" 'does not name a base commit'

# A quick check must use committed content and the snapshot's static suite.
# The full gate on this fixture always fails.
fixture quick portability:ok other:fail
q="$WORK/quick"
cat > "$q/tests/portability.sh" <<'STATIC'
[[ "$PORTABILITY_STATIC_ONLY" == 1 ]] && grep -qx good README.md
STATIC
git -C "$q" commit -qam "require static mode"
base="$(git -C "$q" rev-parse HEAD)"
mkdir -p "$q/docs/lessons" "$q/.sinan/todo/done"
echo good > "$q/README.md"
touch "$q/docs/lessons/example.md" "$q/.sinan/todo/done/item.md"
git -C "$q" add -A && git -C "$q" commit -qm "docs and tracker"
tip="$(git -C "$q" rev-parse HEAD)"
echo bad > "$q/README.md"
run_gate quick --quick "$base" HEAD
check "quick uses the committed docs and labels both commits and dirty tree" \
  grep -qx "quick-stamp: OK $tip base:$base portability:static tree:dirty:1" "$WORK/out"
check "quick success emits no full stamp" [ "$st:$(stamp)" = "0:" ]
git -C "$q" commit -qam "bad docs"
run_gate quick --quick "$base" HEAD
check "quick failure exits nonzero with no full stamp" [ "$st:$(stamp)" = "1:" ]
check "quick labels a failed static suite" grep -q '^quick-stamp: FAIL ' "$WORK/out"

# A docs-only tip cannot hide an earlier change to a shipped skill.
mkdir -p "$q/skills/example"
touch "$q/skills/example/SKILL.md"
git -C "$q" add -A && git -C "$q" commit -qm "skill change"
echo good > "$q/README.md"
git -C "$q" commit -qam "docs again"
run_gate quick --quick "$base" HEAD
check "quick refuses a mixed range without judging it" [ "$st:$(stamp)" = "2:" ]
check "refusal directs the caller to the full gate" grep -q 'Run tests/gate.sh HEAD' "$WORK/out"

# Standalone docs commit passes with HEAD~1; non-ancestor bases are refused
# even when endpoint trees differ only in allowlisted docs paths.
docs_parent="$(git -C "$q" rev-parse HEAD)"
echo note > "$q/docs/standalone.md"
git -C "$q" add -A && git -C "$q" commit -qm "standalone doc"
docs_tip="$(git -C "$q" rev-parse HEAD)"
run_gate quick --quick HEAD~1 HEAD
check "quick accepts HEAD~1 for a standalone docs commit" \
  grep -qx "quick-stamp: OK $docs_tip base:$docs_parent portability:static tree:clean" "$WORK/out"
check "standalone HEAD~1 quick check exits 0 with no full stamp" [ "$st:$(stamp)" = "0:" ]
run_gate quick --quick "$docs_tip" "$docs_parent"
check "quick refuses a descendant base on a docs-only diff" [ "$st:$(stamp)" = "2:" ]
git -C "$q" checkout -q -b sibling "$docs_parent"
echo sibling > "$q/docs/sibling.md"
git -C "$q" add -A && git -C "$q" commit -qm "sibling doc"
sibling_tip="$(git -C "$q" rev-parse HEAD)"
git -C "$q" checkout -q -
run_gate quick --quick "$sibling_tip" "$docs_tip"
check "quick refuses a non-ancestor sibling base on a docs-only diff" [ "$st:$(stamp)" = "2:" ]

# Repository instruction files inside allowlisted directories still require the full gate.
echo rules > "$q/docs/AGENTS.md"
git -C "$q" add -A && git -C "$q" commit -qm "nested AGENTS.md"
run_gate quick --quick HEAD~1 HEAD
check "quick refuses nested docs/AGENTS.md" [ "$st:$(stamp)" = "2:" ]
git -C "$q" rm -q docs/AGENTS.md && git -C "$q" commit -qm "remove nested AGENTS.md"
echo rules > "$q/.sinan/todo/CLAUDE.md"
git -C "$q" add -A && git -C "$q" commit -qm "nested tracker CLAUDE.md"
run_gate quick --quick HEAD~1 HEAD
check "quick refuses nested .sinan/todo/CLAUDE.md" [ "$st:$(stamp)" = "2:" ]

# --- the names tests/gate.sh unsets cannot reach a suite --------------------
# It unsets those, not every knob its suites read: FAKE_MODE and FAKE_GH stay
# deliberately unlisted, as tests/gate.sh's comment says. Both directions
# matter and both were unguarded in practice: PORTABILITY_STATIC_ONLY stops
# tests/portability.sh after Layer 1 and still prints a green summary, so an
# inherited value stamps PASS for less than the gate; DIFFERENTIAL turns
# tests/mutation.sh into a scoping report whose mismatches exit 1, so an
# inherited value stamped FAIL on a tree that passes. SINAN_FAKE_ROOT_IS_MOUNT
# is the third and the one a shipped script reads: it makes bin/sinan-preflight
# read the primary checkout as a mount point, so an inherited value would stamp
# a verdict on a `Worktrees` check the commit never had to pass. The unset line
# was stated as fact in tests/gate.sh and AGENTS.md and asserted nowhere —
# neutering it survived every suite (iteration 4 review, F1/F3). The fixture's
# stub suite reports the leak by name, so a removed unset fails here and says
# which knob.
fixture envclean alpha:env
esha="$(git -C "$WORK/envclean" rev-parse HEAD)"
env PORTABILITY_STATIC_ONLY=1 DIFFERENTIAL=1 SINAN_FAKE_ROOT_IS_MOUNT=1 SINAN_FAIL_FAST=1 \
  bash "$WORK/envclean/tests/gate.sh" HEAD > "$WORK/out" 2>&1
check "an inherited PORTABILITY_STATIC_ONLY, DIFFERENTIAL, SINAN_FAKE_ROOT_IS_MOUNT or SINAN_FAIL_FAST does not reach a suite" \
  [ "$(stamp)" = "gate-stamp: PASS $esha alpha:ok tree:clean" ]
check "the stub that probes for them ran, so the check above is not vacuous" \
  grep -qF 'stub ran with a clean environment' "$WORK/out"

# --- and the one knob it deliberately does not unset does reach a suite -----
# tests/gate.sh's comment argues JOBS is exempt because it cannot decide a
# verdict and must reach the suite — tests/mutation.sh is how a caller fits a
# gate run to the machine's load. The second half of that was asserted by prose
# alone (iteration 1 review, M6). The stub below fails unless it sees the value
# the caller exported.
fixture jobsthrough alpha:jobs
jsha="$(git -C "$WORK/jobsthrough" rev-parse HEAD)"
env JOBS=7 bash "$WORK/jobsthrough/tests/gate.sh" HEAD > "$WORK/out" 2>&1
check "an exported JOBS reaches a suite through the gate" \
  [ "$(stamp)" = "gate-stamp: PASS $jsha alpha:ok tree:clean" ]
check "the stub that probes for it ran, so the check above is not vacuous" \
  grep -qF 'stub saw JOBS=7' "$WORK/out"

# --- an interrupted run releases the snapshot promptly ----------------------
# bash defers a trap until the running foreground command returns, and that
# command can be a whole mutation run. A
# SIGTERM 15s in released the snapshot 283s later (measured on Linux). Hence
# the driver is a job of its own, waited on: the trap fires while the wait is
# interrupted, and the group kill reaches the suite and everything it forked.
fixture interrupted alpha:slow
bash "$WORK/interrupted/tests/gate.sh" HEAD > "$WORK/int" 2>&1 &
ipid=$!
waited=0
while ! grep -q '^  snapshot ' "$WORK/int" 2>/dev/null && (( waited < 300 )); do
  command sleep 0.1; waited=$((waited + 1))
done
isnap="$(grep -m1 '^  snapshot ' "$WORK/int" 2>/dev/null | sed 's#^  snapshot ##; s#/repo$##')"
check "the interrupted run reported a snapshot to release" [ -n "$isnap" ]
kill -TERM "$ipid" 2>/dev/null
waited=0
while [[ -d "$isnap" ]] && (( waited < 100 )); do command sleep 0.1; waited=$((waited + 1)); done
check "SIGTERM mid-suite releases the snapshot in under 10s" [ ! -d "$isnap" ]
wait "$ipid"; ist=$?
check "an interrupted run exits 143, not a verdict" [ "$ist" = 143 ]
command sleep 2
check "the killed suite's own descendants died with it" \
  [ ! -e "$WORK/interrupted/descendant-finished" ]

# --- the snapshot is released -----------------------------------------------
# Scoped to the snapshot this run reported: a sibling worktree's gate mints
# its own under the same $TMPDIR, and counting those would fail a correct run.
run_gate two HEAD
snap="$(grep -m1 '^  snapshot ' "$WORK/out" | sed 's#^  snapshot ##; s#/repo$##')"
check "a completed run reports the snapshot it minted" [ -n "$snap" ]
check "and releases it" [ ! -d "$snap" ]

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
