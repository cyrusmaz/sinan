#!/usr/bin/env bash
# sinan mutation harness.
#
# Inject one defect per fresh copy and require its designated suite to fail.
# The gate runs each suite on the unmodified snapshot first. For an audit
# of the scopes themselves run DIFFERENTIAL=1 tests/mutation.sh.

# Each mutant is one shell function, and the parent dispatches them as child
# processes through `xargs -P "$JOBS"`, re-executing this script in the
# internal --mutant mode. A child *process* rather than a background subshell
# is what keeps $WORK per slot without touching a single mutant body: $$ is
# the child's own PID, so a per-slot directory falls out of a name the blocks
# never mention, and failed_checks redacts it back to the same
# <tmp>/sinan-<suite> the serial record carried. Each slot's directory nests
# under the parent's one $WORK, and the child points $TMPDIR at it so the
# trees the slot's runner mints nest there too, so a hard-killed run's
# footprint is what the serial harness left: one sinan-mutation tree with
# everything the slots run inside it, beside whatever the parent's own
# baseline had minted under the caller's $TMPDIR at that instant. (The
# per-subshell PID variable, and the single-job form of `wait` a PID slot loop
# would want, are both bash 4 and off the table. `xargs -P 1` is the serial
# path, so there is no second code path whose verdict could drift.) The
# dispatch list below is the one place mutant order lives; the # N. labels are
# not it, and the parent asserts the list against the defined functions before
# dispatching.
#
# tests/mutation-dispatch.sh is this layer's own suite — a gate entry, testing
# the dispatcher through fixtures built from this very file with the mutant
# blocks replaced by stubs.
#
# Usage: tests/mutation.sh [-v]     JOBS=<n> caps the slots (default: cores)

set -uo pipefail
unset SINAN_FAIL_FAST
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELF="$SRC/tests/$(basename "${BASH_SOURCE[0]}")"

MUTANT=""; OUTDIR=""
if [[ "${1:-}" == --mutant ]]; then
  # The parent's private handoff, not a second usage.
  if (( $# != 4 )); then
    printf 'mutation: --mutant is internal to tests/mutation.sh\n' >&2
    exit 2
  fi
  MUTANT="$2"; OUTDIR="$3"; VERBOSE="$4"
  # the index is checked against the dispatch list at the bottom, once the
  # mutant functions exist
else
  VERBOSE="${1:-}"
fi

# Only a caller's explicit JOBS is refused. The auto-detected value falls back
# to 1 for anything that is not a positive integer, because `|| echo 1` covers
# only a nonzero exit: POSIX lets getconf print `undefined` at status 0 for a
# variable it recognises but does not support, and a host doing that would
# have made the whole gate exit 2 on a fine commit (iteration 1 review, M4).
if [[ -n "${JOBS:-}" ]]; then
  if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    printf 'mutation: JOBS must be a positive integer, got %s\n' "$JOBS" >&2
    exit 2
  fi
else
  JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
  [[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || JOBS=1
fi

WORK="${TMPDIR:-/tmp}/sinan-mutation.$$"
pass=0; fail=0; blocks=0
trap 'rm -rf "$WORK"' EXIT

# origin token, assembled so this file never contains it literally — the leak
# scan covers this script
ORG="2""brain"

build_copy() {  # $1: destination directory
  local dest="$1"
  rm -rf "$dest" && mkdir -p "$dest" || {
    printf 'mutation: failed to create copy directory %s\n' "$dest" >&2
    exit 1
  }
  # Include the current working tree (tracked plus new files) so the mutation
  # harness can validate a feature branch before it is committed. Omit tracked
  # paths deleted by the branch's source-layout migration.
  if ! ( cd "$SRC" && git ls-files -co --exclude-standard -z \
      | while IFS= read -r -d '' file; do
          # the self-host installed trees (issue #9) stay out of the copy:
          # with them present, every source mutation would be killed by the
          # deploy-sync identity check alone, masking the targeted check each
          # mutant exists to prove. Mutants 84/85 sync them back deliberately.
          case "$file" in .claude/*|.agents/*|.codex/*|.sinan/*) continue ;; esac
          if [[ -e "$file" ]]; then printf '%s\0' "$file"; fi
        done \
      | tar --null -T - -cf - ) | tar -C "$dest" -xf -; then
    printf 'mutation: failed to populate copy %s\n' "$dest" >&2
    exit 1
  fi
  if ! ( cd "$dest" \
    && git init -q \
    && git config user.email sinan@example.invalid \
    && git config user.name  sinan-mutation \
    && git add -A ) >/dev/null 2>&1; then
    printf 'mutation: failed to initialize git copy %s\n' "$dest" >&2
    exit 1
  fi
}

fresh_copy() {
  local template
  if [[ -n "$MUTANT" ]]; then
    template="$(dirname "$OUTDIR")/template"
  else
    template="$WORK/template"
  fi
  if [[ -d "$template" ]]; then
    if ! rm -rf "$WORK/copy" || ! cp -RpP "$template" "$WORK/copy"; then
      printf 'mutation: failed to copy template %s to %s/copy\n' "$template" "$WORK" >&2
      exit 1
    fi
  else
    build_copy "$WORK/copy"
  fi
}

# Installer mutations need real host installs. Other mutations name the
# narrowest runner that catches them. Keep the gate's suites independent.
run_portability() { ( cd "$WORK/copy" && bash tests/portability.sh 2>&1 ); }
run_static()    { ( cd "$WORK/copy" && PORTABILITY_STATIC_ONLY=1 bash tests/portability.sh 2>&1 ); }
run_runner()    { ( cd "$WORK/copy" && bash tests/runner.sh 2>&1 ); }
run_config()    { ( cd "$WORK/copy" && bash tests/config.sh 2>&1 ); }
run_preflight() { ( cd "$WORK/copy" && bash tests/preflight.sh 2>&1 ); }
run_clone()     { ( cd "$WORK/copy" && bash tests/clone.sh 2>&1 ); }
run_todo()      { ( cd "$WORK/copy" && bash tests/todo.sh 2>&1 ); }
run_land()      { ( cd "$WORK/copy" && bash tests/land.sh 2>&1 ); }
run_land_squash() { ( cd "$WORK/copy" && bash tests/land-squash.sh 2>&1 ); }
run_report()    { ( cd "$WORK/copy" && bash tests/report.sh 2>&1 ); }
run_verify()    { ( cd "$WORK/copy" && bash tests/verify.sh 2>&1 ); }
run_gate_driver() { ( cd "$WORK/copy" && bash tests/gate-driver.sh 2>&1 ); }
run_mutation_dispatch() { ( cd "$WORK/copy" && bash tests/mutation-dispatch.sh 2>&1 ); }

# Callers must guard on the result (`if require_target ...; then ... fi`): a
# bare call lets the no-op sed run and expect_fail report a misleading
# SURVIVED on top of this FAIL — one broken mutation, two contradictory lines.
require_target() {  # $1: pattern, $2: file, $3: mutant label
  grep -q -- "$1" "$2" && return 0
  fail=$((fail+1))
  printf '  \033[31mFAIL\033[0m %s — target gone, the sed is a no-op; retarget it\n' "$3"
  return 1
}

expect_fail() {  # $1: label, $2: runner (default run_portability); the mutation
                 # is already applied to $WORK/copy
  local runner="${2:-run_portability}"
  [[ -z "$DIFFERENTIAL" ]] || { differential "$1" "$runner"; return 0; }
  if ( export SINAN_FAIL_FAST=1; "$runner" ) >/dev/null; then
    fail=$((fail+1)); printf '  \033[31mSURVIVED\033[0m %s — %s stayed green\n' "$1" "$runner"
  else
    pass=$((pass+1)); [[ "$VERBOSE" == "-v" ]] && printf '  \033[32mkilled\033[0m   %s\n' "$1"
  fi
  return 0
}

# --- differential mode -------------------------------------------------------
#
# Compare named failures against the same five suites that historically
# ran together in portability.sh. Run all five even after a failure, on the
# same mutated copy as the declared runner. Normal mode only runs this
# combination once, as a control on the unmodified copy.
# EQUAL means containment (scoped ⊆ reference), not attribution to a specific
# check. SCOPED-ONLY is allowed only for suites outside that reference.
# A missing scoped failure (SURVIVED) or an extra one (MISMATCH) fails.
# For installer mutants probe Layer 1 instead: it must be green (UNSCOPED-OK)
# or the mutant needs a narrower scope (SCOPABLE?).
run_reference() {
  local suite status=0
  for suite in run_portability run_runner run_preflight run_clone run_todo; do
    "$suite" || status=1
  done
  return "$status"
}

DIFFERENTIAL="${DIFFERENTIAL:-}"
ESC=$'\033'
# Differential mode emits no escape sequences, and failed_checks redacts the
# per-run tokens its check names quote back — the origin token (the same reason
# this script never spells $ORG out), the per-run temporary directories, the
# minted IDs of the slugs the arms name, and fixture commit SHAs (`at <7-hex>`
# from sinan-land and `tip matches <12-hex>` from sinan-verify) — so runs on an
# unchanged tree diff cleanly for covered patterns.
# Every suite here builds a temporary directory as sinan-<suite>.<pid> under
# $TMPDIR, so an unredacted check name that quotes a path carries a live PID
# and the recording host's home directory — and, because failed_checks sorts, a
# new PID also reorders lines within a block. bin/sinan-todo stamps the day onto
# every ID it mints, so those differ across days; bin/sinan-land prints
# `... at <short sha>` and bin/sinan-verify prints `... tip matches <12-hex>`
# of fixture commits whose SHAs carry their own timestamps, so those differ on
# every run, same day or not.
# The ID arms are a whitelist of what the record quotes today, not a rule. They
# name six of the eighteen slug arguments tests/todo.sh hands `sinan-todo add`
# (two of which add refuses as slugs),
#
#   grep -oE '"\$LT" add [^)]*' tests/todo.sh | sed 's/"\$LT" add //;s/ .*//' | sort -u
#
# and none of the 40-hex tree objects `sinan-todo check` prints. So a mutant
# that first reaches a check name quoting another minted ID re-opens the
# cross-day churn and extends the arm; that gap, and the gate coverage this
# redaction has none of, are
# .sinan/todo/withdrawn/20260902-differential-redaction-whitelist-unchecked.md.
# A bare [0-9]{8}- is not the alternative: the dated IDs the tests write
# literally (20260801-x, 20260101-a b) are part of what their checks assert.
# The slug arm ends on a character outside [A-Za-z0-9-] or on end of line, so a
# longer real ID is not swallowed — tests/scenario.sh's fixture
# 20260818-cache-key-option-order passes through untouched. The a/b/c arm's
# `id=` prefix and end of line are position guards, not a test of provenance:
# they hold it to `sinan-todo add`'s own `id=<id>` line ending, the only place a
# minted single-letter ID reaches the record, and leave a bare 20260101-a
# elsewhere on a line alone — the same exposure the slug arm accepts.
B=$'\033[1m'; B0=$'\033[0m'
[[ -z "$DIFFERENTIAL" ]] || { B=""; B0=""; }

# LC_ALL=C here and on the comm below: the record must be byte-identical
# whatever locale it is re-recorded under, and comm's merge is only correct
# when it collates the same way its inputs were sorted.
failed_checks() {  # $1: runner — the check names it reported failed, sorted
  "$1" | sed "s/${ESC}\[[0-9;]*m//g" | sed -n -E 's/^ *FAIL:?  *//p' \
       | sed "s/$ORG/<origin-token>/g" \
       | sed -E -e 's#/[^ ]*/(sinan-[a-z]+)\.[0-9]+#<tmp>/\1#g' \
                -e 's/[0-9]{8}-(cache-key|host-tagged-two|host-tagged)([^A-Za-z0-9-]|$)/<date>-\1\2/g' \
                -e 's/ id=[0-9]{8}-([abc])$/ id=<date>-\1/' \
                -e 's/ at [0-9a-f]{7}$/ at <sha>/' \
                -e 's/ tip matches [0-9a-f]{12}$/ tip matches <sha>/' | LC_ALL=C sort -u
}

show_checks() {  # $1: newline-separated check names
  [[ -n "$1" ]] && printf '%s\n' "$1" | sed 's/^/        - /' || printf '        (none)\n'
}

differential() {  # $1: label, $2: declared runner
  local label="$1" runner="$2" probe="" scoped full extra verdict
  blocks=$((blocks+1))
  full="$(failed_checks run_reference)"
  if [[ "$runner" == run_portability ]]; then
    probe="$(failed_checks run_static)"
    # the green reference case first: expect_fail delegates here and returns
    # before its own SURVIVED check, so this branch is the only thing standing
    # between a mutant nothing detects and a verdict that passes
    if   [[ -z "$full"  ]]; then verdict=SURVIVED;    fail=$((fail+1))
    elif [[ -z "$probe" ]]; then verdict=UNSCOPED-OK; pass=$((pass+1))
    else                         verdict=SCOPABLE?;   fail=$((fail+1)); fi
    scoped="$probe"; runner="run_static (scoping probe)"
  else
    scoped="$(failed_checks "$runner")"
    extra="$(LC_ALL=C comm -23 <(printf '%s\n' "$scoped") <(printf '%s\n' "$full"))"
    if   [[ -z "$scoped" ]]; then verdict=SURVIVED;    fail=$((fail+1))
    elif [[ -z "$full"   ]]; then verdict=SCOPED-ONLY
         case "$runner" in
           run_config|run_land|run_land_squash|run_report|run_verify|run_gate_driver|run_mutation_dispatch) pass=$((pass+1)) ;;
           *) fail=$((fail+1)) ;;
         esac
    elif [[ -z "$extra"  ]]; then verdict=EQUAL;       pass=$((pass+1))
    else                          verdict=MISMATCH;    fail=$((fail+1))
    fi
  fi
  printf '\n  %-12s %s\n' "$verdict" "$label"
  printf '      %s reported failed:\n' "$runner"
  show_checks "$scoped"
  printf '      run_reference reported failed:\n'
  show_checks "$full"
}

parent_prologue() {
printf '%sMutation harness%s%s\n' "$B" "${DIFFERENTIAL:+ — differential mode}" "$B0"
[[ -z "$DIFFERENTIAL" ]] || printf '%s\n' \
  'Invocation: DIFFERENTIAL=1 tests/mutation.sh' \
  'Verdicts are defined in tests/mutation.sh, under "differential mode".'

# Unlike the gate snapshot, fresh_copy omits installed trees and history.
# Build the pristine copy once into $WORK/template so every mutant slot
# copies it instead of re-tarring and re-running git init 300+ times.
# Preserve the five-suite control so a failure caused by that layout cannot
# count as a kill for every mutant using the affected suite.
build_copy "$WORK/template"
fresh_copy
if run_reference >/dev/null; then
  [[ "$VERBOSE" == "-v" ]] && printf '  \033[32mok\033[0m       baseline copy passes\n'
else
  printf '  \033[31mFAIL\033[0m baseline copy does not pass — fix the harness before mutating\n'
  exit 1
fi
# Static-only mode is the one scope the full gate never runs independently.
if run_static >/dev/null; then
  [[ "$VERBOSE" == "-v" ]] && printf '  \033[32mok\033[0m       baseline copy passes Layer 1 alone\n'
else
  printf '  \033[31mFAIL\033[0m baseline copy fails PORTABILITY_STATIC_ONLY=1 — every run_static kill would be vacuous\n'
  exit 1
fi
}

# 1. leaked provenance in a skill body
mutant_001() {
fresh_copy
printf '\nSee the %s notes for details.\n' "$ORG" >> "$WORK/copy/skills/sinan-run/SKILL.md"
expect_fail "provenance token in a skill body" run_static
}

# 2. leaked provenance outside skills/ (the tracked-file-wide scan)
mutant_002() {
fresh_copy
printf '# from the %s pipeline\n' "$ORG" >> "$WORK/copy/install.sh"
expect_fail "provenance token in install.sh" run_static
}

# 3. cross-file reference, ../doc form
mutant_003() {
fresh_copy
printf '\nSee ../docs/shared-rules.md for the long form.\n' >> "$WORK/copy/skills/sinan-lessons/SKILL.md"
expect_fail "../doc.md cross-reference" run_static
}

# 4. cross-file reference, sinan-tree form (the widened check)
mutant_004() {
fresh_copy
printf '\nThe gate procedure lives in skills/sinan-branch-review/SKILL.md.\n' >> "$WORK/copy/skills/sinan-run/SKILL.md"
expect_fail "skills/<name>/SKILL.md cross-reference" run_static
}

# 5. reviewer effort weaker than builder
mutant_005() {
fresh_copy
sed -i.bak 's/^effort:.*/effort: low/' "$WORK/copy/agents/claude/sinan-agent-reviewer.md"
rm -f "$WORK/copy/agents/claude/sinan-agent-reviewer.md.bak"
expect_fail "reviewer effort weaker than builder" run_static
}

# 6. reviewer model weaker than builder
mutant_006() {
fresh_copy
sed -i.bak 's/^model:.*/model: haiku/' "$WORK/copy/agents/claude/sinan-agent-reviewer.md"
rm -f "$WORK/copy/agents/claude/sinan-agent-reviewer.md.bak"
expect_fail "reviewer model weaker than builder" run_static
}

# 7. unpinned builder model
mutant_007() {
fresh_copy
sed -i.bak '/^model:/d' "$WORK/copy/agents/claude/sinan-agent-builder.md"
rm -f "$WORK/copy/agents/claude/sinan-agent-builder.md.bak"
expect_fail "builder model unpinned" run_static
}

# 8. unterminated frontmatter
mutant_008() {
fresh_copy
awk 'NR>1 && /^---$/ && !done {done=1; next} {print}' \
  "$WORK/copy/skills/sinan-todo-add/SKILL.md" > "$WORK/fm.tmp" \
  && mv "$WORK/fm.tmp" "$WORK/copy/skills/sinan-todo-add/SKILL.md"
expect_fail "unterminated frontmatter" run_static
}

# 9. drifted gate-discovery sentence (the prose contract check). The target
#    fragment must sit on one line in the file — sed is line-oriented and a
#    wrapped phrase would make this mutation a silent no-op.
mutant_009() {
fresh_copy
grep -q 'failing that' "$WORK/copy/agents/claude/sinan-agent-builder.md" \
  || printf '  \033[31mFAIL\033[0m mutation 9 target fragment missing — retarget the sed\n'
sed -i.bak 's/failing that/failing which/' "$WORK/copy/agents/claude/sinan-agent-builder.md"
rm -f "$WORK/copy/agents/claude/sinan-agent-builder.md.bak"
expect_fail "gate-discovery sentence drift" run_static
}

# 10. Codex role definitions may not override explicit spawn settings
mutant_010() {
fresh_copy
printf '\nmodel = "gpt-5.6-sol"\n' >> "$WORK/copy/agents/codex/sinan_agent_builder.toml"
expect_fail "Codex agent pins a model" run_static
}

# 11. the duplicated native role contracts must remain equivalent
mutant_011() {
fresh_copy
sed -i.bak 's/^developer_instructions =/role_instructions =/' \
  "$WORK/copy/agents/codex/sinan_agent_reviewer.toml"
rm -f "$WORK/copy/agents/codex/sinan_agent_reviewer.toml.bak"
expect_fail "Codex agent loses developer_instructions" run_static
}

# 12. the complete installer must keep the conventional Codex skill target
mutant_012() {
fresh_copy
sed -i.bak 's/\.agents\/skills/.agents\/not-skills/' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh loses the Codex skill destination"
}

# 13. complete provenance must include each launch boundary
mutant_013() {
fresh_copy
sed -i.bak '/^Sinan-Reviewer-Launch:/d' "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses reviewer launch provenance" run_static
}

# 14. an ambient Claude model override must not displace the selected model
mutant_014() {
fresh_copy
sed -i.bak '/env\["CLAUDE_CODE_SUBAGENT_MODEL"\] = args.model/d' \
  "$WORK/copy/bin/sinan-agent-run"
rm -f "$WORK/copy/bin/sinan-agent-run.bak"
expect_fail "Claude adapter loses child-scoped model enforcement" run_runner
}

# 16. headless Claude must receive an explicit permission grant
mutant_015() {
fresh_copy
sed -i.bak '/CLAUDE_PERMISSION_MODE,/d' "$WORK/copy/bin/sinan-agent-run"
rm -f "$WORK/copy/bin/sinan-agent-run.bak"
expect_fail "Claude adapter loses non-interactive edit permission" run_runner
}

# 17. native Codex dispatch must provide the API's required task identifier
mutant_016() {
fresh_copy
grep -q '`task_name`' "$WORK/copy/skills/sinan-run/runtime-boundaries.md" \
  || printf '  \033[31mFAIL\033[0m mutation 17 target line missing — retarget the sed\n'
sed -i.bak 's/`task_name`/`task_label`/' "$WORK/copy/skills/sinan-run/runtime-boundaries.md"
rm -f "$WORK/copy/skills/sinan-run/runtime-boundaries.md.bak"
expect_fail "sinan-run loses native Codex task_name" run_static
}

# 18. cross-runtime calls must not create orchestrator handoff artifacts
mutant_017() {
fresh_copy
sed -i.bak 's/pass the self-contained role prompt only on stdin/pass the self-contained role prompt through a shared file/' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses artifact-free adapter handoffs" run_static
}

# 19. orchestrator provenance must come from the host, not self-description
mutant_018() {
fresh_copy
sed -i.bak 's/host-provided session metadata first/agent self-description/' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses authoritative orchestrator provenance" run_static
}

# 20. unavailable bound models must fail once before branch mutation
mutant_019() {
fresh_copy
sed -i.bak 's/one minimal, read-only/one optional/' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses pre-mutation model availability probe" run_static
}

# 21. a mutated run must not end before its report is committed
mutant_020() {
fresh_copy
sed -i.bak 's/the expected report file exists/the expected summary exists/' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses final committed-report verification" run_static
}

# 22. the report must exist durably before long-running agent dispatch
mutant_021() {
fresh_copy
sed -i.bak 's/commit the run report skeleton/write the run report later/' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses early durable report skeleton" run_static
}

# 23. a reviewer must not succeed while hiding its findings elsewhere
mutant_022() {
fresh_copy
sed -i.bak 's/details in the findings payload/details in an external payload/' \
  "$WORK/copy/bin/sinan-agent-run"
rm -f "$WORK/copy/bin/sinan-agent-run.bak"
expect_fail "adapters accept omitted findings payloads" run_runner
}

# 24. a successful Claude response must corroborate the requested model
mutant_023() {
fresh_copy
if require_target 'args\.model not in model_usage' "$WORK/copy/bin/sinan-agent-run" "mutation 24"; then
  sed -i.bak 's/args\.model not in model_usage/False/' "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "Claude adapter accepts the wrong reported model" run_runner
fi
}

# 27. sinan-setup must keep its never-writes-to-instruction-files rule (one
#     line, so a line-oriented delete is not a silent no-op)
mutant_026() {
fresh_copy
grep -q '^- sinan-setup never writes to CLAUDE\.md or AGENTS\.md\.$' "$WORK/copy/skills/sinan-setup/SKILL.md" \
  || printf '  \033[31mFAIL\033[0m mutation 27 target line missing — retarget the sed\n'
sed -i.bak '/^- sinan-setup never writes to CLAUDE\.md or AGENTS\.md\.$/d' \
  "$WORK/copy/skills/sinan-setup/SKILL.md"
rm -f "$WORK/copy/skills/sinan-setup/SKILL.md.bak"
expect_fail "sinan-setup loses its never-writes-to-instruction-files rule" run_static
}

# 28. sinan-run must resolve roles from the bindings file, not rediscover them
mutant_027() {
fresh_copy
sed -i.bak 's#\.sinan/bindings\.md#the host bindings#g' "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses its .sinan/bindings.md reference" run_static
}

# 29. install.sh must stamp .sinan/version, not the pre-2026-08-21 path
mutant_028() {
fresh_copy
sed -i.bak 's#\.sinan/version#.sinan-version#g' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh stamps the legacy .sinan-version path"
}

# 30. every skill that reads bindings names the file (a non-driver skill)
mutant_029() {
fresh_copy
sed -i.bak 's#\.sinan/bindings\.md#the bindings#g' "$WORK/copy/skills/sinan-todo-close/SKILL.md"
rm -f "$WORK/copy/skills/sinan-todo-close/SKILL.md.bak"
expect_fail "sinan-todo-close loses its .sinan/bindings.md reference" run_static
}

# 31. install.sh must seed the bindings file — it is never optional after install
mutant_030() {
fresh_copy
grep -q '^seed_bindings$' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 31 target line missing — retarget the sed\n'
sed -i.bak '/^seed_bindings$/d' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh leaves .sinan/bindings.md absent"
}

# 32. install.sh must never touch the host's instruction files
mutant_031() {
fresh_copy
printf '\nprintf "\\n@.sinan/bindings.md\\n" >> "$TARGET/CLAUDE.md"\n' >> "$WORK/copy/install.sh"
expect_fail "install.sh edits the host's CLAUDE.md"
}

# 34. publishing requested must never degrade to an unpublished "done" (one
#     line, so a line-oriented delete is not a silent no-op)
mutant_033() {
fresh_copy
grep -q 'Never run the loop unpublished and report it as done' "$WORK/copy/skills/sinan-run/SKILL.md" \
  || printf '  \033[31mFAIL\033[0m mutation 34 target line missing — retarget the sed\n'
sed -i.bak '/Never run the loop unpublished and report it as done/d' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses its no-silent-omission rule" run_static
}

# 35. publication preflight must verify gh authentication before any mutation.
#     The enumeration left SKILL.md when sinan-preflight absorbed it, so the
#     mutant is on the guard the script actually runs — tests/preflight.sh's
#     `FAKE_GH=fail fails_naming "unauthenticated gh fails"` is what catches it.
mutant_034() {
fresh_copy
disable bin/sinan-preflight '    if auth.returncode != 0:' \
  && expect_fail "sinan-preflight accepts an unauthenticated gh" run_preflight
}

# 36. the publish step's resource file must resolve from the skill that names it
mutant_035() {
fresh_copy
mv "$WORK/copy/skills/sinan-run/publication-pr.md" "$WORK/copy/skills/sinan-run/publish-step.md"
expect_fail "sinan-run's publication-pr.md reference dangles" run_static
}

# 37. publication is additive — the principle must stay stated
mutant_036() {
fresh_copy
sed -i.bak '/publishing is an extra step that never alters what the loop does/d' \
  "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses its additive-publication sentence" run_static
}

# 38. sinan-setup's template must carry the Publication binding
mutant_037() {
fresh_copy
sed -i.bak '/^- \*\*Publication:\*\*/d' "$WORK/copy/skills/sinan-setup/SKILL.md"
rm -f "$WORK/copy/skills/sinan-setup/SKILL.md.bak"
expect_fail "sinan-setup template loses the Publication line" run_static
}

# 39. a skill's resource file is held to D9 exactly like its SKILL.md
mutant_038() {
fresh_copy
printf '\nThe gate procedure lives in skills/sinan-branch-review/SKILL.md.\n' \
  >> "$WORK/copy/skills/sinan-run/publication-pr.md"
expect_fail "skill resource file references another sinan file" run_static
}

# 40. the runner is sinan state: it installs under .sinan/bin/, never into
#     the host's own bin/
mutant_039() {
fresh_copy
grep -q '"$TARGET/\.sinan/bin/$script"' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 40 target line missing — retarget the sed\n'
sed -i.bak 's#"$TARGET/\.sinan/bin/$script"#"$TARGET/bin/$script"#g' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh ships the runner into the host's bin/"
}

# 43. the sinan-run skill must name the runner where it is installed
mutant_042() {
fresh_copy
sed -i.bak 's#`\.sinan/bin/sinan-agent-run`#`bin/sinan-agent-run`#g' "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run names the runner at its pre-move path" run_static
}

# 44. run reports default into sinan's own directory, not the host's docs
mutant_043() {
fresh_copy
sed -i.bak 's#`\.sinan/runs/`#`docs/sinan-runs/`#g' "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run defaults run reports into the host's docs" run_static
}

# 45. the installer must refuse, not proceed, when a destination holds content
#     git does not
mutant_044() {
fresh_copy
#     (the refusal's exit is the installer's only `exit 1`; a one-line
#     substitution keeps this portable to BSD sed, which rejects `{n;s;}`)
grep -q '^  exit 1$' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 45 target line missing — retarget the sed\n'
sed -i.bak 's/^  exit 1$/  :/' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh warns but overwrites anyway"
}

# 46. an untracked destination is content git does not hold — never overwritten
mutant_045() {
fresh_copy
sed -i.bak "s/^  \[\[ -z \"\$state\" \]\] && continue/  [[ -z \"\$state\" || \"\${state:0:2}\" == '??' ]] \&\& continue/" "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
grep -q "== '??' ]] && continue" "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 46 target line missing — retarget the sed\n'
expect_fail "install.sh overwrites untracked destinations"
}

# 47. no .bak files: git is the backup
mutant_046() {
fresh_copy
sed -i.bak 's#^  cp "$source_file" "$destination"$#  [[ -f "$destination" ]] \&\& cp "$destination" "$destination.bak"; cp "$source_file" "$destination"#' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
grep -q 'destination.bak' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 47 target line missing — retarget the sed\n'
expect_fail "install.sh scatters .bak files again"
}

# 49. an ignored destination is reported as ignored, not mislabelled
mutant_048() {
fresh_copy
grep -q "'!!') why=ignored" "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 49 target line missing — retarget the sed\n'
sed -i.bak "s/'!!') why=ignored/'!!') why=modified/" "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh mislabels an ignored destination"
}

# 50. the runtime-boundaries resource must resolve from the skill that names it
mutant_049() {
fresh_copy
mv "$WORK/copy/skills/sinan-run/runtime-boundaries.md" "$WORK/copy/skills/sinan-run/runtime-detail.md"
expect_fail "sinan-run's runtime-boundaries.md reference dangles" run_static
}

# 51. the run report must carry the actor configuration in one fixed table.
#     §7 names the section; sinan-preflight renders it, so the mutant deletes
#     the header row from render() rather than the description from the prose.
mutant_050() {
fresh_copy
if require_target '"| Role | Runtime | Model | Effort | Launch |"' \
     "$WORK/copy/bin/sinan-preflight" "mutation 51"; then
  sed -i.bak '/"| Role | Runtime | Model | Effort | Launch |",/d' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight renders no Actors table header" run_preflight
fi
}

# 52. a re-install must never overwrite an existing bindings file
mutant_051() {
fresh_copy
grep -q 'kept existing .sinan/bindings.md' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 52 target line missing — retarget the sed\n'
sed -i.bak '/kept existing .sinan\/bindings.md/d' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh overwrites a filled-in .sinan/bindings.md"
}


# --- sinan-preflight and sinan-clone (issue #13): each check removed must go red.
# Python conditions are replaced by `if False:` so the script keeps parsing and
# only the guard disappears; the target line must exist, or the mutation is a
# silent no-op.
disable() { # $1 file (relative to the copy), $2 exact line to neutralize
  # the same contract as require_target: a missing target is one counted FAIL
  # and the caller skips the mutant, never a no-op sed under a SURVIVED
  grep -qF "$2" "$WORK/copy/$1" || {
    fail=$((fail+1))
    printf '  \033[31mFAIL\033[0m mutation target missing in %s: %s — retarget it\n' "$1" "$2"
    return 1
  }
  python3 - "$WORK/copy/$1" "$2" <<'PY'
import re, sys
path, target = sys.argv[1], sys.argv[2]
indent = re.match(r"\s*", target).group(0)
text = open(path, encoding="utf-8").read()
open(path, "w", encoding="utf-8").write(text.replace(target, f"{indent}if False:", 1))
PY
}

# 44. a family alias must not pass as a model id
mutant_052() {
fresh_copy
disable bin/sinan_defs.py '    if is_alias:' \
  && expect_fail "sinan-preflight accepts a family alias" run_preflight
}

# 45. frontmatter drift must stamp and stop, never pass silently
mutant_053() {
fresh_copy
disable bin/sinan-preflight '    if stamped:' \
  && expect_fail "sinan-preflight proceeds on stamped frontmatter" run_preflight
}

# 46. Codex TOMLs must not pin execution settings (the shared definition
#     module: one check, both scripts)
mutant_054() {
fresh_copy
disable bin/sinan_defs.py '        if forbidden in data:' \
  && expect_fail "sinan-preflight accepts execution settings in a Codex TOML" run_preflight
}

# 47. an ambient Claude override must not outrank a native binding
mutant_055() {
fresh_copy
disable bin/sinan-preflight '            if ambient != bound:' \
  && expect_fail "sinan-preflight ignores a conflicting ambient CLAUDE_CODE_* value" run_preflight
}

# 48. --sandbox applies only when a role is a Codex adapter launch
mutant_056() {
fresh_copy
disable bin/sinan-preflight '    if args.sandbox is not None and not has_codex_adapter:' \
  && expect_fail "sinan-preflight accepts --sandbox without a Codex adapter role" run_preflight
}

# 49. publication gh is reserved
mutant_057() {
fresh_copy
disable bin/sinan-preflight '    if value == "gh":' \
  && expect_fail "sinan-preflight treats publication gh as a value" run_preflight
}

# 50. push permission must be proven before any mutation
mutant_058() {
fresh_copy
disable bin/sinan-preflight '    if push.returncode != 0:' \
  && expect_fail "sinan-preflight ignores a failed push dry run" run_preflight
}

# 51. every unproven model gets its probe
mutant_059() {
fresh_copy
if python3 - "$WORK/copy/bin/sinan-preflight" <<'PY'
import ast, re, sys
path = sys.argv[1]
raw = open(path, "rb").read()
tree = ast.parse(raw)


def walk_in_scope(node):
    for child in ast.iter_child_nodes(node):
        if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            continue
        yield child
        yield from walk_in_scope(child)


matches = []
for fn in tree.body:
    if isinstance(fn, ast.FunctionDef) and fn.name == "preflight":
        for node in walk_in_scope(fn):
            if (
                isinstance(node, ast.Expr)
                and isinstance(node.value, ast.Call)
                and isinstance(node.value.func, ast.Name)
                and node.value.func.id == "probe"
            ):
                matches.append(node)
if len(matches) != 1:
    sys.exit(1)
node = matches[0]
line_starts = [3 if raw.startswith(b"\xef\xbb\xbf") else 0]
for m in re.finditer(rb"\r\n|\n|\r", raw):
    line_starts.append(m.end())
start = line_starts[node.lineno - 1] + node.col_offset
end = line_starts[node.end_lineno - 1] + node.end_col_offset
updated = raw[:start] + b"pass" + raw[end:]
if updated == raw:
    sys.exit(1)
ast.parse(updated)
open(path, "wb").write(updated)
PY
then
  expect_fail "sinan-preflight skips the availability probe" run_preflight
else
  fail=$((fail+1))
  printf '  \033[31mFAIL\033[0m mutation 51 — probe() target missing or ambiguous; retarget it\n'
fi
}

# 52. a Claude probe must be answered by the bound model
mutant_060() {
fresh_copy
disable bin/sinan-preflight '        if not isinstance(model_usage, dict) or model not in model_usage:' \
  && expect_fail "sinan-preflight accepts a probe answered by another model" run_preflight
}

# 53. sinan-clone must prove the shared worktree unchanged
mutant_061() {
fresh_copy
sed -i.bak 's/^if \[\[ "\$after" != "\$before" \]\]; then$/if false; then/' "$WORK/copy/bin/sinan-clone"
rm -f "$WORK/copy/bin/sinan-clone.bak"
grep -q '^if false; then$' "$WORK/copy/bin/sinan-clone" \
  || printf '  \033[31mFAIL\033[0m mutation 53 target line missing — retarget the sed\n'
expect_fail "sinan-clone loses its untouched-worktree proof" run_clone
}

# 54. sinan-clone must clone, never copy — the measured cp -a detachment
mutant_062() {
fresh_copy
sed -i.bak 's/^git clone --quiet --no-hardlinks "\$worktree" "\$copy"$/cp -a "$worktree" "$copy"/' "$WORK/copy/bin/sinan-clone"
rm -f "$WORK/copy/bin/sinan-clone.bak"
grep -q '^cp -a ' "$WORK/copy/bin/sinan-clone" \
  || printf '  \033[31mFAIL\033[0m mutation 54 target line missing — retarget the sed\n'
expect_fail "sinan-clone copies the worktree instead of cloning it" run_clone
}

# 55. a third-party import in a bin/ script (the stdlib-only rule)
mutant_063() {
fresh_copy
printf '\nimport requests  # mutation: not in the standard library\n' >> "$WORK/copy/bin/sinan-preflight"
expect_fail "bin/ script imports outside the standard library" run_static
}

# 56. a bin/ script in a runtime the product does not require
mutant_064() {
fresh_copy
printf '#!/usr/bin/env node\nconsole.log("hi")\n' > "$WORK/copy/bin/sinan-node"
chmod +x "$WORK/copy/bin/sinan-node"
expect_fail "bin/ script in a non-standard runtime" run_static
}

# 57. install.sh must project the bindings onto the Claude frontmatter (#12)
mutant_065() {
fresh_copy
sed -i.bak 's/^    0) claude_agents_src="\$PROJECTED"; projected=1$/    0) projected=1/' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
grep -q '^    0) projected=1$' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 57 target line missing — retarget the sed\n'
expect_fail "install.sh ships default frontmatter into a bound host"
}

# 60. without a projection, install.sh must leave existing definitions alone
mutant_066() {
fresh_copy
grep -q '^    continue   # unprojected' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 60 target line missing — retarget the sed\n'
sed -i.bak '/^    continue   # unprojected/d' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh overwrites a committed stamp when it cannot project"
}

# 61. a python3 that cannot run the projection (exit 2) is a note, never an abort
mutant_067() {
fresh_copy
grep -q '^    \*) echo "  python3 cannot run sinan-preflight' "$WORK/copy/install.sh" \
  || printf '  \033[31mFAIL\033[0m mutation 61 target line missing — retarget the sed\n'
sed -i.bak 's/^    \*) echo "  python3 cannot run sinan-preflight.*$/    *) exit 1 ;;/' "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
expect_fail "install.sh aborts on a python3 older than 3.11"
}

# 62. the probe must carry the bound effort, as sinan-agent-run does
mutant_068() {
fresh_copy
if require_target '"--print",' "$WORK/copy/bin/sinan-preflight" "mutation 62" \
   && require_target '^            "--effort",$' "$WORK/copy/bin/sinan-preflight" "mutation 62"; then
  sed -i.bak '/"--print",/,/"--tools",/ { /"--effort",/d; /^            effort,$/d; }' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight probes the model without its bound effort" run_preflight
fi
}

# 63. --gh must be a named failure, not an argparse usage error
mutant_069() {
fresh_copy
if python3 - "$WORK/copy/bin/sinan-preflight" <<'PY'
import ast, re, sys
path = sys.argv[1]
raw = open(path, "rb").read()
tree = ast.parse(raw)


def walk_in_scope(node):
    for child in ast.iter_child_nodes(node):
        if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            continue
        yield child
        yield from walk_in_scope(child)


matches = []
for fn in tree.body:
    if isinstance(fn, ast.FunctionDef) and fn.name == "parse_args":
        for node in walk_in_scope(fn):
            if (
                isinstance(node, ast.Expr)
                and isinstance(node.value, ast.Call)
                and isinstance(node.value.func, ast.Attribute)
                and node.value.func.attr == "add_argument"
                and any(
                    isinstance(arg, ast.Constant) and arg.value == "--gh"
                    for arg in node.value.args
                )
                and any(
                    kw.arg == "const"
                    and isinstance(kw.value, ast.Constant)
                    and kw.value.value == "gh"
                    for kw in node.value.keywords
                )
            ):
                matches.append(node)
if len(matches) != 1:
    sys.exit(1)
node = matches[0]
line_starts = [3 if raw.startswith(b"\xef\xbb\xbf") else 0]
for m in re.finditer(rb"\r\n|\n|\r", raw):
    line_starts.append(m.end())
start = line_starts[node.lineno - 1] + node.col_offset
end = line_starts[node.end_lineno - 1] + node.end_col_offset
updated = raw[:start] + b"pass" + raw[end:]
if updated == raw:
    sys.exit(1)
ast.parse(updated)
open(path, "wb").write(updated)
PY
then
  expect_fail "sinan-preflight drops --gh to a usage error" run_preflight
else
  fail=$((fail+1))
  printf '  \033[31mFAIL\033[0m mutation 63 — --gh add_argument target missing or ambiguous; retarget it\n'
fi
}

# 64. sinan-clone must refuse a copy inside the worktree
mutant_070() {
fresh_copy
sed -i.bak 's/^if \[\[ "\$copy_parent" == "\$top" || "\$copy_parent" == "\$top"\/\* \]\]; then$/if false; then/' "$WORK/copy/bin/sinan-clone"
rm -f "$WORK/copy/bin/sinan-clone.bak"
grep -c '^if false; then$' "$WORK/copy/bin/sinan-clone" | grep -qx 1 \
  || printf '  \033[31mFAIL\033[0m mutation 64 target line missing — retarget the sed\n'
expect_fail "sinan-clone clones inside the worktree" run_clone
}

# 58. sinan-run must run the preflight script, not a checklist
mutant_071() {
fresh_copy
sed -i.bak 's#\.sinan/bin/sinan-preflight#.sinan/bin/sinan-check#g' "$WORK/copy/skills/sinan-run/SKILL.md"
rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
expect_fail "sinan-run loses sinan-preflight" run_static
}

# 59. the reviewer contracts must send mutation work through sinan-clone
mutant_072() {
fresh_copy
for f in agents/claude/sinan-agent-reviewer.md agents/codex/sinan_agent_reviewer.toml; do
  sed -i.bak 's#\.sinan/bin/sinan-clone#git clone --no-hardlinks#g' "$WORK/copy/$f"
  rm -f "$WORK/copy/$f.bak"
done
expect_fail "reviewer contracts lose sinan-clone" run_static
}

# 65. sinan-setup must not choose models from memory: its catalogue must resolve
mutant_073() {
fresh_copy
mv "$WORK/copy/skills/sinan-setup/models.md" "$WORK/copy/skills/sinan-setup/model-list.md"
expect_fail "sinan-setup's models.md reference dangles" run_static
}

# 66. the installer must write nothing outside its own namespace — here by
#     creating a file the host does not have. Appending to .gitattributes is
#     the retired merge=union behaviour: the tracker is one file per item, so
#     there is nothing to append.
mutant_074() {
fresh_copy
printf '\nprintf "* text=auto\\n" >> "$TARGET/.gitattributes"\n' \
  >> "$WORK/copy/install.sh"
expect_fail "install.sh writes into the host's .gitattributes"
}

# 67. the same rule by the other route — appending to a file the host already
#     has, which an existence check on the filename cannot see
mutant_075() {
fresh_copy
printf '\nprintf ".sinan/\\n" >> "$TARGET/.gitignore"\n' \
  >> "$WORK/copy/install.sh"
expect_fail "install.sh appends to the host's own .gitignore"
}

# 68. the tracker's home is product contract, not one installer's detail: a
#     skill may not move it back to the retired root-level files
mutant_076() {
fresh_copy
if require_target '\.sinan/todo/' "$WORK/copy/skills/sinan-todo-add/SKILL.md" "mutation 68"; then
  sed -i.bak 's#\.sinan/todo/#TODO.md#g' "$WORK/copy/skills/sinan-todo-add/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-todo-add/SKILL.md.bak"
  expect_fail "sinan-todo-add moves the tracker back to TODO.md" run_static
fi
}

# 69. nor bring the retired merge attribute back with it
mutant_077() {
fresh_copy
printf '\nBoth tracker files carry `merge=union`, so parallel worktrees do not conflict.\n' \
  >> "$WORK/copy/skills/sinan-todo-add/SKILL.md"
expect_fail "a skill restates the retired merge=union rule" run_static
}

# 70. one file per item removed union-merge interleaving, not two branches
#     filing the same ID: sinan-todo-close owns the check that catches it
mutant_078() {
fresh_copy
if require_target 'sinan-todo check' "$WORK/copy/skills/sinan-todo-close/SKILL.md" "mutation 70"; then
  sed -i.bak '/sinan-todo check/d' "$WORK/copy/skills/sinan-todo-close/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-todo-close/SKILL.md.bak"
  expect_fail "sinan-todo-close loses its duplicate-ID check" run_static
fi
}

# --- decision 11: the tracker's mechanics are the script, and it works -------

# 71. a skill that goes back to hand-rolled tracker bash in prose
mutant_079() {
fresh_copy
if require_target 'sinan-todo resolve "<arg>"' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 71"; then
  sed -i.bak 's#`\.sinan/bin/sinan-todo resolve "<arg>"`#`test -f .sinan/todo/<arg>.md`#g; s#\.sinan/bin/sinan-todo resolve "<arg>"#test -f .sinan/todo/<arg>.md#g' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run resolves entries in prose instead of through sinan-todo" run_static
fi
}

# 72. the installer must ship the tracker script like every other one. Its
#     require_target also pins the full SCRIPTS line, sinan-land and
#     sinan-report included — together with the derived bin/* cmp loop (which
#     catches any missing member by construction) that is the whole membership
#     guard, so no per-script drop mutant exists beside this one. The pin is
#     the post-sed line, so adding a script to install.sh without updating it
#     here fails as a retarget rather than passing quietly.
mutant_080() {
fresh_copy
sed -i.bak 's/^SCRIPTS=(sinan-agent-run sinan-preflight sinan-clone sinan-todo /SCRIPTS=(sinan-agent-run sinan-preflight sinan-clone /' \
  "$WORK/copy/install.sh"
rm -f "$WORK/copy/install.sh.bak"
if require_target '^SCRIPTS=(sinan-agent-run sinan-preflight sinan-clone sinan-land sinan-land-squash sinan-report sinan-config sinan-verify sinan-uninstall sinan_defs.py)$' "$WORK/copy/install.sh" "mutation 72"; then
  expect_fail "install.sh stops shipping sinan-todo" run_static
fi
}

# 73. the Layer 3 fixture is product-shaped too: reverting it to the retired
#     tracker left the harness at 230 passed / 0 failed before the scan
#     covered it
mutant_081() {
fresh_copy
printf '\nprintf "TODO.md merge=union\\n" > .gitattributes\n' >> "$WORK/copy/tests/scenario.sh"
expect_fail "the scenario fixture goes back to TODO.md and merge=union" run_static
}

# 74. the blocker round three found: an entry nothing commits is invisible to
#     every worktree and unclosable, because git mv has no source
mutant_082() {
fresh_copy
if require_target '"commit", "-q", "-m", f"todo: add {eid}"' "$WORK/copy/bin/sinan-todo" "mutation 74"; then
  sed -i.bak 's#root, "commit", "-q", "-m", f"todo: add {eid}", "--", rel,#root, "status", "--short",#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add stops committing the entry" run_todo
fi
}

# 75. the ignore probe must test the file it is about to write: a host
#     ignoring .sinan/todo/*.md matches the entry and not its directory
mutant_083() {
fresh_copy
if require_target '"check-ignore", "-q", "--", rel' "$WORK/copy/bin/sinan-todo" "mutation 75"; then
  sed -i.bak 's#"check-ignore", "-q", "--", rel#"check-ignore", "-q", "--", TODO#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add probes the directory instead of the entry path" run_todo
fi
}

# 76. a closed entry that resolves as free text is what made sinan-run's
#     triage gate 1 unreachable and started a run on the bare ID string.
#     Addressed to state_of, because cmd_check also iterates STATES.
mutant_084() {
fresh_copy
if require_target '^def state_of(' "$WORK/copy/bin/sinan-todo" "mutation 76 address" \
   && require_target '    for state in STATES:' "$WORK/copy/bin/sinan-todo" "mutation 76"; then
  sed -i.bak '/^def state_of(/,/^def / s#for state in STATES:#for state in ("open", "parked", "withdrawn"):#' \
    "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve reports a closed entry as free text" run_todo
fi
}

# 77. git mv on an untracked source aborts with exit 128; the check that
#     turns it into a sentence must stay
mutant_085() {
fresh_copy
if require_target '"ls-files", "--error-unmatch", "--", src' "$WORK/copy/bin/sinan-todo" "mutation 77"; then
  sed -i.bak 's#"ls-files", "--error-unmatch", "--", src).returncode != 0:#"ls-files", "--error-unmatch", "--", src).returncode == -1:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close stops checking that the entry is tracked" run_todo
fi
}

# 78. git tracks no empty directory, so done/ never arrives with a clone
mutant_086() {
fresh_copy
if require_target '(root / STATE_DIRS\[to_state\]).mkdir(' "$WORK/copy/bin/sinan-todo" "mutation 78"; then
  sed -i.bak '/(root \/ STATE_DIRS\[to_state\]).mkdir(/d' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close stops creating done/" run_todo
fi
}

# --- the fourth review round: each runtime defect it found gets its mutant ---

# 79. the ID lives in the filename; a search that only reads bodies is blind
#     to the one name every entry has, and the duplicate scan with it
mutant_087() {
fresh_copy
if require_target 'and needle in entry.name:' "$WORK/copy/bin/sinan-todo" "mutation 79"; then
  sed -i.bak 's#and needle in entry.name:#and False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo search stops matching the filename" run_todo
fi
}

# 80. the closure keys must sit inside the frontmatter block: a whole-file
#     scan accepts completed:/by: parked in the body, unparseable to the index
mutant_088() {
fresh_copy
if require_target '^def extract_frontmatter(' "$WORK/copy/bin/sinan-todo" "mutation 80 address" \
   && require_target 'if line == "---":' "$WORK/copy/bin/sinan-todo" "mutation 80"; then
  sed -i.bak '/^def extract_frontmatter(/,/^def / s#if line == "---":#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close accepts closure fields outside the frontmatter" run_todo
fi
}

# 81. `git commit -- <path>` records the worktree copy; without the guard a
#     staged version matching neither HEAD nor the worktree is silently lost
mutant_089() {
fresh_copy
if require_target 'if staged_diff and wt_diff:' "$WORK/copy/bin/sinan-todo" "mutation 81"; then
  sed -i.bak 's#if staged_diff and wt_diff:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close drops a staged-only version of the entry" run_todo
fi
}

# 82. a tracked done/<id>.md missing from the worktree reads as merely open;
#     without the destination guard the close commits the open stub over the
#     closed copy's Resolution
mutant_090() {
fresh_copy
if require_target '"ls-files", "--cached", "--error-unmatch", "--", dst' "$WORK/copy/bin/sinan-todo" "mutation 82"; then
  sed -i.bak 's#"ls-files", "--cached", "--error-unmatch", "--", dst).returncode == 0:#"ls-files", "--cached", "--error-unmatch", "--", dst).returncode == -1:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close overwrites a tracked closed copy" run_todo
fi
}

# 83. the post-merge duplicate-ID check belongs in the skill that merges:
#     sinan-run's landing step is the moment the state is created
mutant_091() {
fresh_copy
if require_target 'sinan-todo check' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 83"; then
  sed -i.bak '/sinan-todo check/d' "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run loses its post-merge duplicate-ID check" run_static
fi
}

# --- issue #9: the self-host deploy-sync identity check ----------------------

# the ./install.sh . deploy step simulated in the copy: byte-copies, which is
# exactly what the installer writes on a host whose bindings stamp nothing
selfhost_sync() {
  mkdir -p "$WORK/copy/.claude" "$WORK/copy/.agents" "$WORK/copy/.codex" "$WORK/copy/.sinan"
  cp -R "$WORK/copy/skills"        "$WORK/copy/.claude/skills"
  cp -R "$WORK/copy/skills"        "$WORK/copy/.agents/skills"
  cp -R "$WORK/copy/agents/claude" "$WORK/copy/.claude/agents"
  cp -R "$WORK/copy/agents/codex"  "$WORK/copy/.codex/agents"
  cp -R "$WORK/copy/agents/agy"    "$WORK/copy/.agents/agents"
  cp -R "$WORK/copy/bin"           "$WORK/copy/.sinan/bin"
}

# 84. the synced copy is this repository's own committed state: it must pass,
#     or mutant 85's kill is vacuous
mutant_092() {
fresh_copy; selfhost_sync
if run_static >/dev/null; then
  pass=$((pass+1)); [[ "$VERBOSE" == "-v" ]] && printf '  \033[32mkilled\033[0m   (baseline) synced self-host copy passes\n'
else
  fail=$((fail+1)); printf '  \033[31mFAIL\033[0m synced self-host copy does not pass — the deploy-sync check misfires on identical trees\n'
fi
}

# 85. a source edit that skips the ./install.sh . deploy step leaves the
#     committed installed copies stale — the silent drift the check exists for
mutant_093() {
fresh_copy; selfhost_sync
printf '\nRead the bindings before discovering.\n' >> "$WORK/copy/skills/sinan-lessons/SKILL.md"
expect_fail "a skill edit without the ./install.sh . deploy step" run_static
}

# 87. sinan-run must land through sinan-land, not a hand-run git sequence
mutant_095() {
fresh_copy
if require_target '\.sinan/bin/sinan-land' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 87"; then
  sed -i.bak 's#\.sinan/bin/sinan-land#.sinan/bin/sinan-merge#g' "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run loses sinan-land" run_static
fi
}

# --- bin/sinan-land (PR #24 review): each landing guard removed must go red.
# 88. the default branch must come from .sinan/bindings.md before origin/HEAD,
#     or a host that binds `develop` lands its work on a stale local main
mutant_096() {
fresh_copy
# Bypass the bindings only for landing. Changing the shared resolver here
# also breaks preflight, whose checks cannot prove which branch was merged.
if require_target 'toplevel, explicit_default$' "$WORK/copy/bin/sinan-land" "mutation 88"; then
  sed -i.bak 's/toplevel, explicit_default$/toplevel, explicit_default, bindings={}/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land ignores the bound default branch" run_land
fi
}

# 89. a git fetch that fails must stop, not land on a default it could not
#     refresh — an expired credential is not a missing remote
mutant_097() {
fresh_copy
if require_target 'if fetch_proc.returncode != 0:' "$WORK/copy/bin/sinan-land" "mutation 89"; then
  sed -i.bak 's/if fetch_proc.returncode != 0:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land lands over an unreachable remote" run_land
fi
}

# 90. at deletion time, a branch a live worktree still holds must be named —
#     never deleted under it, and never blamed on the merge
mutant_098() {
fresh_copy
if require_target 'if holder is not None:' "$WORK/copy/bin/sinan-land" "mutation 90"; then
  sed -i.bak 's/if holder is not None:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land deletes a branch a worktree still holds" run_land
fi
}

# 91. the documented cleanup re-run must be idempotent: a worktree that is
#     already gone is not an error, or the branch is stranded forever
mutant_099() {
fresh_copy
if require_target 'if lookup_worktree_by_path(toplevel, worktree) is None:' "$WORK/copy/bin/sinan-land" "mutation 91"; then
  sed -i.bak 's/if lookup_worktree_by_path(toplevel, worktree) is None:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land fails the cleanup re-run on an absent worktree" run_land
fi
}

# The shared parser applies the same key rules to tags and default branches.
# todo.sh directly exercises both through Tags. land.sh separately checks
# which branch actually receives the merge.

# 92. the binding key must be matched case-folded — an unfolded key reads as
#     no binding at all and the landing falls back to main
mutant_100() {
fresh_copy
if require_target '.strip().lower()' "$WORK/copy/bin/sinan_defs.py" "mutation 92"; then
  sed -i.bak 's/\.strip()\.lower()/.strip()/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs stops folding the binding key" run_todo
fi
}

# 93. a repeated binding must resolve to the last line, as the dict overwrite
#     does — first-wins names a different branch off the same bindings.md
mutant_101() {
fresh_copy
if require_target 'bindings\[match' "$WORK/copy/bin/sinan_defs.py" "mutation 93"; then
  sed -i.bak 's/^            bindings\[\(.*\)\] = \(.*\)$/            bindings.setdefault(\1, \2)/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs takes the first repeated binding, not the last" run_todo
fi
}

# 94. the merge must pin commit.cleanup=whitespace, or a host's
#     commit.cleanup=strip silently deletes every '#'-headed verdict line
mutant_102() {
fresh_copy
if require_target '"commit.cleanup=whitespace",' "$WORK/copy/bin/sinan-land" "mutation 94"; then
  sed -i.bak 's/"-c",/"-c",/' "$WORK/copy/bin/sinan-land"
  sed -i.bak 's/"commit.cleanup=whitespace",/"commit.cleanup=strip",/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land lets commit.cleanup=strip eat the verdict" run_land
fi
}

# 95. --worktree must be proven to hold the branch being landed, or the wrong
#     path removes an innocent worktree wholesale
mutant_103() {
fresh_copy
if require_target 'if held_branch != branch:' "$WORK/copy/bin/sinan-land" "mutation 95"; then
  sed -i.bak 's/if held_branch != branch:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land removes whatever --worktree names" run_land
fi
}

# 96. --worktree must resolve to the absolute path porcelain records, even
#     when the directory is already gone
mutant_104() {
fresh_copy
if require_target 'return p.parent.resolve() / p.name' "$WORK/copy/bin/sinan_defs.py" "mutation 96"; then
  sed -i.bak 's|return p.parent.resolve() / p.name|return Path(raw)|' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land matches a raw relative --worktree against porcelain" run_land
fi
}

# 97. a non-conflict merge failure must quote git's own diagnosis, not a bare
#     "failed"
mutant_105() {
fresh_copy
if require_target 'git merge --no-ff {branch} failed: {sinan_defs.git_error(merge_err)}' "$WORK/copy/bin/sinan-land" "mutation 97"; then
  sed -i.bak 's/git merge --no-ff {branch} failed: {sinan_defs.git_error(merge_err)}/git merge --no-ff {branch} failed/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land discards the failed merge's diagnosis" run_land
fi
}

# 98. after the sync, a branch the forge landed must not be merged again or
#     claimed as this run's landing
mutant_106() {
fresh_copy
if require_target 'if already_upstream:' "$WORK/copy/bin/sinan-land" "mutation 98"; then
  sed -i.bak 's#if already_upstream:#if False:#' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land claims the forge's merge as its own" run_land
fi
}

# 99. an unregistered --worktree while a real worktree holds the branch must
#     stop before the merge — the half-landing gate
mutant_107() {
fresh_copy
if require_target 'if by_branch is not None:' "$WORK/copy/bin/sinan-land" "mutation 99"; then
  sed -i.bak 's/if by_branch is not None:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land lets a typo'd --worktree through to the merge" run_land
fi
}

# 100. an empty option value must be an argument error: an unset caller variable
#      must never silently turn into flag-absent
mutant_108() {
fresh_copy
if require_target 'if i + 1 >= len(argv) or not argv\[i + 1\]:' "$WORK/copy/bin/sinan-land" "mutation 100"; then
  sed -i.bak 's/if i + 1 >= len(argv) or not argv\[i + 1\]:/if i + 1 >= len(argv):/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land reads an empty --worktree as flag-absent" run_land
fi
}

# 101. a worktree-registry read that fails must stop the run — read as
#      "unregistered", it removes an innocent worktree on a transient error
mutant_109() {
fresh_copy
if require_target 'git worktree list --porcelain failed — cannot read the worktree registry' "$WORK/copy/bin/sinan_defs.py" "mutation 101"; then
  sed -i.bak '/^def parse_worktrees(/,/^def / s/if proc.returncode != 0:/if False:/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land reads a failed registry read as unregistered" run_land
fi
}

# 102. a rebase of the branch in progress must refuse the landing: mid-rebase
#      the worktree reports detached and no holder guard can see it
mutant_110() {
fresh_copy
if require_target 'if rebase_state is not None:' "$WORK/copy/bin/sinan-land" "mutation 102"; then
  sed -i.bak 's/if rebase_state is not None:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land merges a branch mid-rebase" run_land
fi
}

# 103. a verdict file inside the branch's worktree must be refused before the
#      merge, with or without --worktree, or the cleanup refuses after the
#      landing already happened
mutant_111() {
fresh_copy
if require_target 'message_file.relative_to(branch_wt)' "$WORK/copy/bin/sinan-land" "mutation 103"; then
  sed -i.bak 's/message_file.relative_to(branch_wt)/raise ValueError("disabled")/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land merges with the verdict inside the worktree" run_land
fi
}

# 104. a dirty loop worktree must be refused before the merge — discovered
#      after it, `git worktree remove` refuses and strands the cleanup with
#      the merge already landed
mutant_112() {
fresh_copy
if require_target 'if dirty_wt:' "$WORK/copy/bin/sinan-land" "mutation 104"; then
  sed -i.bak 's/if dirty_wt:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land merges over a dirty loop worktree" run_land
fi
}

# 110. the orchestrator must not name the run report itself: a bare timestamp
#      collides between parallel loops at minute granularity (issue #16)
mutant_118() {
fresh_copy
if require_target 'Never name the file yourself' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 110"; then
  sed -i.bak 's/Never name the file yourself/Use a timestamped filename/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run names the run report from a timestamp again" run_static
fi
}

# 111. the report's filename must come from the branch — the one key git
#      already refuses to duplicate
mutant_119() {
fresh_copy
if require_target 'branch.replace("/", "~")' "$WORK/copy/bin/sinan-preflight" "mutation 111"; then
  sed -i.bak 's/return branch.replace("\/", "~")/return "sinan-run"/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight drops the branch from the report's filename" run_preflight
fi
}

# 112. nothing above sinan_defs' version guard may need 3.11: `datetime.UTC`
#      there turns a pre-3.11 host's named exit 2 into an ImportError's exit 1,
#      which install.sh aborts on instead of skipping the projection (issue #12)
mutant_120() {
fresh_copy
if require_target '^import datetime as dt$' "$WORK/copy/bin/sinan-preflight" "mutation 112" \
   && require_target 'dt\.datetime\.now(dt\.UTC)' "$WORK/copy/bin/sinan-preflight" "mutation 112"; then
  sed -i.bak -e 's/^import datetime as dt$/from datetime import UTC, datetime/' \
             -e 's/dt\.datetime\.now(dt\.UTC)/datetime.now(UTC)/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight needs 3.11 before it can say so" run_preflight
fi
}

# 113. an empty --branch is as unusable as a missing one: it would name the run
#      report nothing at all
mutant_121() {
fresh_copy
if require_target '^            if not value$' "$WORK/copy/bin/sinan-preflight" "mutation 113"; then
  sed -i.bak 's/^            if not value$/            if value is None/' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight accepts an empty --branch" run_preflight
fi
}

# 114. the allowlist above sinan_defs' version guard: a 3.11-only module there
#      is in sys.stdlib_module_names, so only the allowlist catches it
mutant_122() {
fresh_copy
if require_target '^import argparse$' "$WORK/copy/bin/sinan-preflight" "mutation 114"; then
  sed -i.bak 's/^import argparse$/import argparse\
import tomllib/' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight imports a 3.11 module above its own 3.11 guard" run_static
fi
}

# 115. the `Run reports` binding is a filesystem path and nothing downstream is
#      loud about a bad one, so the script must refuse what it cannot commit
mutant_123() {
fresh_copy
if require_target '^PATH_SEGMENT = re.compile' "$WORK/copy/bin/sinan-preflight" "mutation 115"; then
  sed -i.bak 's/^PATH_SEGMENT = re.compile.*$/PATH_SEGMENT = re.compile(r".*")/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight takes any Run reports binding as a directory" run_preflight
fi
}

# 116. the branch is the report path's uniqueness key, so preflight must prove
#      it free where it mints the path — §2's `git worktree add -b` refuses it
#      only after every probe and the 120s push dry-run (issue #16)
mutant_124() {
fresh_copy
if require_target '^    check_branch(args.repo, args.branch)$' "$WORK/copy/bin/sinan-preflight" "mutation 116"; then
  sed -i.bak '/^    check_branch(args.repo, args.branch)$/d' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight passes a branch another loop already owns" run_preflight
fi
}

# 117. the slug must be injective, or the branch is not a key: `-` mapped
#      feat/x/y and feat/x-y onto one report path
mutant_125() {
fresh_copy
if require_target 'branch.replace("/", "~")' "$WORK/copy/bin/sinan-preflight" "mutation 117"; then
  sed -i.bak 's/return branch.replace("\/", "~")/return branch.replace("\/", "-")/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight slugs two distinct branches onto one report path" run_preflight
fi
}

# 118. the pre-3.11 import allowlist is a property of every script that runs
#      sinan_defs' guard, not of the one file that had the incident: the same
#      defect in the other script reproduces issue #12 exactly
mutant_126() {
fresh_copy
if require_target '^import argparse$' "$WORK/copy/bin/sinan-agent-run" "mutation 118"; then
  sed -i.bak 's/^import argparse$/import argparse\
import tomllib/' "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "sinan-agent-run imports a 3.11 module above sinan_defs' 3.11 guard" run_static
fi
}

# 119. Empty and missing Default branch bindings have different outcomes.
#      Preflight must name the empty value before looking for the branch.
mutant_127() {
fresh_copy
if require_target '^    if not value:$' "$WORK/copy/bin/sinan_defs.py" "mutation 119"; then
  sed -i.bak 's/^    if not value:$/    if False:/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs loses the named refusal for an empty default branch" run_preflight
fi
}

# 120. only the leading and trailing backtick runs come off a binding value:
#      stripping every backtick rewrites `release`-x into release`-x's
#      neighbour release-x and names a branch the host never wrote, silently,
#      because that is a legal refname too
mutant_128() {
fresh_copy
if require_target 'return value.strip().strip("`").strip()' "$WORK/copy/bin/sinan_defs.py" "mutation 120"; then
  sed -i.bak 's/return value.strip().strip("`").strip()/return value.replace("`", "").strip()/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs strips every backtick, not the outer runs" run_land
fi
}

# 121. Refuse a NUL in the binding by name before passing it to git.
mutant_129() {
fresh_copy
if require_target 'if "\\x00" in value:' "$WORK/copy/bin/sinan_defs.py" "mutation 121"; then
  # the sed pattern is the require_target pattern, character for character:
  # a `\\` too many here matched nothing, the mutation was a silent no-op, and
  # the mutant reported SURVIVED against a tree it had never changed
  sed -i.bak 's/if "\\x00" in value:/if False:/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs accepts a NUL in the default branch" run_land
fi
}

# 122. stderr must be emitted as UTF-8 bytes directly, never through the
#      re-encoding text stream: under PYTHONIOENCODING=ascii an em dash or
#      non-ASCII path in a refusal dies with UnicodeEncodeError instead of
#      producing a clean named refusal.
mutant_130() {
fresh_copy
if require_target 'sys.stderr.buffer.write(text.encode("utf-8", "surrogateescape"))' "$WORK/copy/bin/sinan-land" "mutation 122"; then
  sed -i.bak 's/sys.stderr.buffer.write(text.encode("utf-8", "surrogateescape"))/sys.stderr.write(text)/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land relays refusals through a re-encoding text stream" run_land
fi
}

# 123. a bindings.md that exists and cannot be read (including a dangling
#      symlink) is a broken binding source, not an absent one: checking
#      `is_file()` instead of `os.lstat()` walks past a dangling symlink onto
#      whatever origin/HEAD names.
mutant_131() {
fresh_copy
if require_target 'os.lstat(bindings_path)' "$WORK/copy/bin/sinan_defs.py" "mutation 123"; then
  sed -i.bak 's/os.lstat(bindings_path)/if not bindings_path.is_file(): raise FileNotFoundError()/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land falls through an unreadable bindings.md" run_land
fi
}

# 124. a bindings.md with no Default branch line — the state install.sh seeds
#      on every fresh host — must walk on to origin/HEAD and never stop.
mutant_132() {
fresh_copy
if require_target 'bound = bound_default_branch(bindings)' "$WORK/copy/bin/sinan_defs.py" "mutation 124"; then
  sed -i.bak 's/bound = bound_default_branch(bindings)/bound = bound_default_branch(bindings) or (_ for _ in ()).throw(BindingError("no Default branch binding"))/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs refuses discovery when no default branch is bound" run_preflight
fi
}

# 125. sinan-preflight must read the binding on every host, not only where
#      publication resolves to `pr` — publication defaults to none, and a
#      broken line left unchecked runs the whole loop before sinan-land refuses
mutant_133() {
fresh_copy
if require_target '^    default = check_default_branch(args.repo, bindings)$' "$WORK/copy/bin/sinan-preflight" "mutation 125"; then
  sed -i.bak 's/^    default = check_default_branch(args.repo, bindings)$/    default = "main"/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight skips the Default branch binding off the pr path" run_preflight
fi
}

# 126. sinan-land must catch BindingError cleanly as a named refusal, never
#      letting it escape as an unhandled Python traceback.
mutant_134() {
fresh_copy
if require_target 'except sinan_defs.BindingError as exc:' "$WORK/copy/bin/sinan-land" "mutation 126"; then
  sed -i.bak 's/except sinan_defs.BindingError as exc:/except ValueError as exc:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land lets sinan_defs' refusal out as a traceback" run_land
fi
}

# 127. stdout must also be emitted as UTF-8 bytes directly, so announcing a
#      landing onto a non-ASCII bound branch succeeds under PYTHONIOENCODING=ascii.
mutant_135() {
fresh_copy
if require_target 'sys.stdout.buffer.write(text.encode("utf-8", "surrogateescape"))' "$WORK/copy/bin/sinan-land" "mutation 127"; then
  sed -i.bak 's/sys.stdout.buffer.write(text.encode("utf-8", "surrogateescape"))/sys.stdout.write(text)/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land writes stdout through a re-encoding text stream" run_land
fi
}

# 128. a refusal from sinan_defs is raised, never swallowed into a fallback to main.
mutant_136() {
fresh_copy
if require_target '^            raise Failure(str(exc)) from exc$' "$WORK/copy/bin/sinan-land" "mutation 128"; then
  sed -i.bak 's/^            raise Failure(str(exc)) from exc$/            resolved_default, default_from = "main", "swallowed"/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land swallows the refusal sinan_defs wrote" run_land
fi
}

# 129. sinan-land must carry its top-level Python 3.11+ version guard above
#      the sinan_defs import so pre-3.11 hosts get exit 2 rather than an ImportError.
mutant_137() {
fresh_copy
if require_target '^if sys.version_info < (3, 11):$' "$WORK/copy/bin/sinan-land" "mutation 129"; then
  sed -i.bak 's/^if sys.version_info < (3, 11):$/if False:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land drops its top-level Python 3.11+ version guard" run_static
fi
}

# (mutant_138 / bash `127)` arm retired 2026-12-08 when sinan-land moved to Python:
# a missing python3 fails directly at #!/usr/bin/env python3 and cannot fall through.)

# 131. a .sinan/bin/ shipped without sinan_defs.py beside sinan-land must emit
#      a clean named refusal (`must ship whole`), not a raw traceback.
mutant_139() {
fresh_copy
if require_target 'if exc.name == "sinan_defs":' "$WORK/copy/bin/sinan-land" "mutation 131"; then
  sed -i.bak 's/if exc.name == "sinan_defs":/if False:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land drops its named stop when sinan_defs.py is missing" run_land
fi
}

# 132. a `.sinan/` with no search bit fails `os.lstat(bindings_path)` with
#      PermissionError (OSError, not FileNotFoundError). Catching OSError as
#      absent falls through onto main instead of refusing.
mutant_140() {
fresh_copy
if require_target 'except FileNotFoundError:' "$WORK/copy/bin/sinan_defs.py" "mutation 132"; then
  sed -i.bak 's/except FileNotFoundError:/except OSError:/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land reads an unsearchable .sinan/ as no binding" run_land
fi
}

# 133. sinan-land must not cache bytecode beside sinan_defs.py in .sinan/bin/.
mutant_141() {
fresh_copy
if require_target '^sys.dont_write_bytecode = True$' "$WORK/copy/bin/sinan-land" "mutation 133"; then
  sed -i.bak '/^sys.dont_write_bytecode = True$/d' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land caches bytecode beside sinan_defs.py" run_land
fi
}

# 134. step 7, the post-landing tracker check.
mutant_142() {
fresh_copy
if require_target 'if todo_proc.returncode != 0:' "$WORK/copy/bin/sinan-land" "mutation 134"; then
  sed -i.bak 's/if todo_proc.returncode != 0:/if False:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land lands an ID left open and closed at once" run_land
fi
}

# 135. step 7 is unconditional in `landed_already` too.
mutant_143() {
fresh_copy
if require_target 'if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK):' "$WORK/copy/bin/sinan-land" "mutation 135"; then
  sed -i.bak 's/if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK):/if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK) and not landed_already:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land skips the tracker check on a pure cleanup" run_land
fi
}

# 136. and unconditional in what the landing touched.
mutant_144() {
fresh_copy
if require_target 'if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK):' "$WORK/copy/bin/sinan-land" "mutation 136"; then
  sed -i.bak 's/if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK):/if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK) and git_run(toplevel, "diff", "--quiet", f"refs\/heads\/{default}^", f"refs\/heads\/{default}", "--", ".sinan\/todo").returncode != 0:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land checks the tracker only when the landing touched it" run_land
fi
}

# 137. the guard checks executable permission (`os.X_OK`), not mere existence.
mutant_145() {
fresh_copy
if require_target 'if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK):' "$WORK/copy/bin/sinan-land" "mutation 137"; then
  sed -i.bak 's/if sinan_todo.is_file() and os.access(sinan_todo, os.X_OK):/if sinan_todo.is_file():/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land runs a sinan-todo it cannot execute" run_land
fi
}

# 138. step 7 must pass `refs/heads/<default>` to sinan-todo check, not read
#      the working tree on disk.
mutant_146() {
fresh_copy
if require_target '\[os.fsencode(sinan_todo), b"check", sinan_defs._to_fs_bytes(f"refs/heads/{default}")\]' "$WORK/copy/bin/sinan-land" "mutation 138"; then
  sed -i.bak 's#\[os.fsencode(sinan_todo), b"check", sinan_defs._to_fs_bytes(f"refs/heads/{default}")\]#[os.fsencode(sinan_todo), b"check"]#' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land checks the tracker in the checkout instead of on the default" run_land
fi
}

# 139. sinan-todo's side of the same boundary: a revision accepted and then
#      ignored answers about the tree on disk under the caller's ref name.
mutant_147() {
fresh_copy
if require_target 'rev = args\[0\] if args else None' "$WORK/copy/bin/sinan-todo" "mutation 139"; then
  sed -i.bak 's#rev = args\[0\] if args else None#rev = None#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo check ignores the revision it was given" run_todo
fi
}

# 140. the gate's own suite list. Nothing but the filesystem can be compared
#      against a list that lives in one place, and until it was, SUITES could
#      be truncated to one entry and the gate would stamp PASS in 7s having
#      run an eighth of itself (iteration 2 review, B1/B2)
mutant_148() {
fresh_copy
if require_target '^SUITES=(' "$WORK/copy/tests/gate.sh" "mutation 140"; then
  sed -i.bak 's/^SUITES=(.*/SUITES=(portability)/' "$WORK/copy/tests/gate.sh"
  rm -f "$WORK/copy/tests/gate.sh.bak"
  expect_fail "the gate runs one suite and stamps the verdict of all of them" run_static
fi
}

# 141. the exit status is the stamped verdict, or `tests/gate.sh HEAD && git
#      push` reads a FAIL stamp as success — how the gate command has always
#      been written
mutant_149() {
fresh_copy
if require_target 'FAIL) exit 1 ;;' "$WORK/copy/tests/gate.sh" "mutation 141"; then
  sed -i.bak 's/FAIL) exit 1 ;;/FAIL) exit 0 ;;/' "$WORK/copy/tests/gate.sh"
  rm -f "$WORK/copy/tests/gate.sh.bak"
  expect_fail "the gate stamps FAIL and exits 0" run_gate_driver
fi
}

# 142. a suite killed by a signal is a fact about the machine, not the commit:
#      the gate run concurrent with two reviewers took mutation.sh's
#      Terminated, and the stamp is quoted verbatim into run reports
mutant_150() {
fresh_copy
if require_target 'if (( st > 128 )); then' "$WORK/copy/tests/gate.sh" "mutation 142"; then
  sed -i.bak 's/if (( st > 128 )); then/if false; then/' "$WORK/copy/tests/gate.sh"
  rm -f "$WORK/copy/tests/gate.sh.bak"
  expect_fail "the gate blames the commit for a suite the scheduler killed" run_gate_driver
fi
}

# 143. the tree annotation is the whole distinction between a verdict that
#      describes the operator's tree and one that describes its parent: the
#      builder contract's freeze-then-gate-then-commit order gates the parent
mutant_151() {
fresh_copy
if require_target 'TREE="dirty:\$DIRT"' "$WORK/copy/tests/gate.sh" "mutation 143"; then
  sed -i.bak 's/TREE="dirty:\$DIRT"/TREE=clean/' "$WORK/copy/tests/gate.sh"
  rm -f "$WORK/copy/tests/gate.sh.bak"
  expect_fail "the gate stamps a dirty tree as clean" run_gate_driver
fi
}

# 144. an unmarked Done-when criterion is the 'machine or a careful reader'
#      disjunction again — the seam where verification degrades into assertion
mutant_152() {
fresh_copy
if require_target 'is marked `command:` or `prose:`' "$WORK/copy/skills/sinan-todo-add/SKILL.md" "mutation 144"; then
  sed -i.bak 's/is marked `command:` or `prose:`/may be marked `command:` or `prose:`/' "$WORK/copy/skills/sinan-todo-add/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-todo-add/SKILL.md.bak"
  expect_fail "sinan-todo-add makes the Done-when kind marker optional" run_static
fi
}

# 145. a prose criterion closed on a bare 'met' is the zero-checks close the
#      typing exists to remove
mutant_153() {
fresh_copy
if require_target 'record a sign-off naming who verified it' "$WORK/copy/skills/sinan-todo-close/SKILL.md" "mutation 145"; then
  sed -i.bak 's/record a sign-off naming who verified it/note that it holds/' "$WORK/copy/skills/sinan-todo-close/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-todo-close/SKILL.md.bak"
  expect_fail "sinan-todo-close closes a prose criterion on a bare assertion" run_static
fi
}

# 146. the child's signal trap. Without it a slot killed by a signal records
#      `0 0 0 0` — a judged, clean slot — so the run says one fewer kill and
#      exits 0, and tests/gate.sh stamps PASS on a commit that mutant never
#      ran against (iteration 1 review, M6)
mutant_154() {
fresh_copy
if require_target "^  trap 'how=143; exit 143' TERM HUP\$" "$WORK/copy/tests/mutation.sh" "mutation 146"; then
  # anchored: this file quotes the same line in its own mutant block and in
  # tests/mutation-dispatch.sh's comment, and an unanchored delete takes those
  # too — leaving a syntax error rather than the defect
  sed -i.bak "/^  trap 'how=143; exit 143' TERM HUP\$/d" "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "a signal-killed slot records as a clean, judged slot" run_mutation_dispatch
fi
}

# 147. the reduction's own defect test: a slot that died mid-block must not
#      have its partial counters summed in, and must fail the run
mutant_155() {
fresh_copy
if require_target 'if (( how == 0 )); then' "$WORK/copy/tests/mutation.sh" "mutation 147"; then
  sed -i.bak 's/if (( how == 0 )); then/if true; then/' "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "a shell error inside a block passes as a clean run" run_mutation_dispatch
fi
}

# 148. -v is the operator's only view of which mutants ran. Not forwarded to
#      the child, `tests/mutation.sh -v` prints 0 of the 163 kills it counts.
#      What fails such a tree at the gate is tests/mutation-dispatch.sh, whose
#      two -v checks are the ones that bite (`54 passed, 2 failed` with the
#      defect committed); this mutant is what proves they bite, by running
#      that suite through run_mutation_dispatch. Its own require_target
#      cannot report `target gone` here — the grep is whole-file and this
#      block's quoted sed text still carries the pattern — so on a tree
#      already carrying the defect the mutation reads `163 killed, 0
#      survived` at exit 0: the sed rewrites this block's own line, the copy
#      keeps the committed defect, and run_mutation_dispatch fails on it. A
#      kill by that route is still a kill (measured, iteration 4).
mutant_156() {
fresh_copy
if require_target '"\$SELF" {} "\$WORK/out" "\$VERBOSE"' "$WORK/copy/tests/mutation.sh" "mutation 148"; then
  sed -i.bak 's#"$SELF" {} "$WORK/out" "$VERBOSE"#"$SELF" {} "$WORK/out" ""#' \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "-v does not reach the child and prints no kills" run_mutation_dispatch
fi
}

# 149. the differential record's verdict count. Not reduced, the summary reads
#      `0 scoping verdicts above, 0 flagged` at exit 0 with every verdict
#      block above it present
mutant_157() {
fresh_copy
if require_target 'blocks=\$((blocks + b))' "$WORK/copy/tests/mutation.sh" "mutation 149"; then
  sed -i.bak 's/blocks=$((blocks + b))/:/' "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "differential mode reports no verdicts and passes" run_mutation_dispatch
fi
}

# 150. the dispatch list is a second place the truth lives. Unasserted, a block
#      deleted from the list is silently never run and a mistyped name
#      dispatches nothing — both green (iteration 1 review, M1)
mutant_158() {
fresh_copy
if require_target 'the dispatch list and the defined mutant functions differ' "$WORK/copy/tests/mutation.sh" "mutation 150"; then
  sed -i.bak 's/^if \[\[ "$defined_mutants" != "$listed_mutants" \]\]; then$/if false; then/' \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "a mutant defined but never dispatched is not noticed" run_mutation_dispatch
fi
}

# 151. one tree per run: a child $WORK beside the parent's rather than inside
#      it leaves JOBS directories behind a hard-killed run, against the one
#      the serial harness left at a time (iteration 1 review, M5). Deleting
#      the line
#      also takes $TMPDIR's nesting with it — $WORK is what the export below
#      it points at — so the suite's runner-tree check fails here too. That
#      check is not redundant with this mutant: removing only the export
#      leaves every slot's own $WORK correctly nested and fails the
#      runner-tree and footprint checks alone (iteration 2 review, N1)
mutant_159() {
fresh_copy
if require_target 'WORK="\$(dirname "\$OUTDIR")/sinan-mutation.\$\$"' "$WORK/copy/tests/mutation.sh" "mutation 151"; then
  sed -i.bak 's#^  WORK="$(dirname "$OUTDIR")/sinan-mutation.$\$"$#  :#' \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "each slot mints its own top-level temporary tree" run_mutation_dispatch
fi
}

# 152. the auto-detected JOBS falls back to 1. `|| echo 1` covers only a
#      nonzero exit, so a getconf printing `undefined` at status 0 — POSIX's
#      shape for a recognised-but-unsupported variable — made the whole gate
#      exit 2 on a fine commit (iteration 1 review, M4)
mutant_160() {
fresh_copy
if require_target '\[\[ "\$JOBS" =~ \^\[1-9\]\[0-9\]\*\$ \]\] || JOBS=1' "$WORK/copy/tests/mutation.sh" "mutation 152"; then
  sed -i.bak 's/^  \[\[ "$JOBS" =~ \^\[1-9\]\[0-9\]\*\$ \]\] || JOBS=1$/  :/' \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "an auto-detected JOBS that is not a number refuses to run" run_mutation_dispatch
fi
}

# 153. --mutant is the parent's private handoff. Without the arity guard
#      `set -u` kills every child on $3 before it records, so a harness defect
#      stamps ABORTED rather than exiting 2 with its message
mutant_161() {
fresh_copy
if require_target 'mutation: --mutant is internal to tests/mutation.sh' "$WORK/copy/tests/mutation.sh" "mutation 153"; then
  sed -i.bak "/printf 'mutation: --mutant is internal to tests\/mutation.sh\\\\n' >&2/d" \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "--mutant with the wrong arity dies unbound instead of refusing" run_mutation_dispatch
fi
}

# 154. and the index guard beside it: an index past the list must be refused
#      by name, not by an unbound array reference
mutant_162() {
fresh_copy
if require_target 'is not a mutant index' "$WORK/copy/tests/mutation.sh" "mutation 154"; then
  sed -i.bak "/printf 'mutation: %s is not a mutant index\\\\n' \"\$MUTANT\" >&2/d" \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "--mutant with an out-of-range index is not refused by name" run_mutation_dispatch
fi
}

# 155. an explicit JOBS the caller set is refused, so JOBS=0 is not unbounded
#      parallelism
mutant_163() {
fresh_copy
if require_target 'JOBS must be a positive integer' "$WORK/copy/tests/mutation.sh" "mutation 155"; then
  sed -i.bak "/printf 'mutation: JOBS must be a positive integer, got %s\\\\n' \"\$JOBS\" >&2/d" \
    "$WORK/copy/tests/mutation.sh"
  rm -f "$WORK/copy/tests/mutation.sh.bak"
  expect_fail "an invalid JOBS the caller set is not refused by name" run_mutation_dispatch
fi
}

# 156. the `Worktrees` binding must be checked where the primary checkout is a
#      mount point: a worktree outside it lands on the container's own
#      filesystem, invisible from the host and gone with the container
mutant_164() {
fresh_copy
if require_target 'check_worktrees_binding(args.repo, bindings)' "$WORK/copy/bin/sinan-preflight" "preflight 156"; then
  sed -i.bak '/check_worktrees_binding(args.repo, bindings)/d' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight skips the Worktrees mount-point check" run_preflight
fi
}

# 157. the trailer block must stay fenced: unfenced, every Sinan-* line renders
#       as one run-on paragraph and no trailer can be copied back out
mutant_165() {
fresh_copy
if require_target '"## Provenance",' "$WORK/copy/bin/sinan-preflight" "mutation 157" \
   && require_target '"```",' "$WORK/copy/bin/sinan-preflight" "mutation 157"; then
  sed -i.bak '/"## Provenance",/,/^    \]$/ { /"```",/d; }' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight prints the trailers outside a fence" run_preflight
fi
}

# 158. the skeleton's acceptance-contract stub must survive: it is where the
#      criteria reviewers are handed live, and §7 no longer lists the sections
mutant_166() {
fresh_copy
if require_target '"## Acceptance contract",' "$WORK/copy/bin/sinan-preflight" "mutation 158"; then
  sed -i.bak '/"## Acceptance contract",/d' "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight omits the acceptance-contract stub" run_preflight
fi
}

# 159. the header's UTC start is the filename's own stamp — one mint, passed
#      in, or the report records a start its own name contradicts
mutant_167() {
fresh_copy
if require_target 'report = report_path(args.repo, bindings, args.branch, stamp)' \
     "$WORK/copy/bin/sinan-preflight" "mutation 159"; then
  sed -i.bak 's/report = report_path(args.repo, bindings, args.branch, stamp)/report = report_path(args.repo, bindings, args.branch, "19700101T0000Z")/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "the report filename's stamp and the header's UTC start disagree" run_preflight
fi
}

# 160. a local default carrying unpushed commits must be the base, or the
#      worktree is cut from a tip without them (the first self-hosted loop's
#      incident: no bindings, no plan, nothing failed)
mutant_168() {
fresh_copy
disable bin/sinan-preflight '    if ahead.returncode == 0 and ahead_out not in ("", "0"):' \
  && expect_fail "sinan-preflight bases on origin/<default> over an unpushed local default" run_preflight
}

# 161. the compaction moved sinan-run's conditional methodology into resources
#      beside SKILL.md. A resource that stops existing while SKILL.md still
#      names it leaves a dangling pointer in the always-loaded body — the same
#      class as mutant 36's publication-pr.md, one mutant per new resource so
#      each pin is proven to fire on its own.
mutant_169() {
fresh_copy
mv "$WORK/copy/skills/sinan-run/run-report.md" "$WORK/copy/skills/sinan-run/report-notes.md"
expect_fail "sinan-run's run-report.md reference dangles" run_static
}

mutant_170() {
fresh_copy
mv "$WORK/copy/skills/sinan-run/review-angles.md" "$WORK/copy/skills/sinan-run/angles.md"
expect_fail "sinan-run's review-angles.md reference dangles" run_static
}

mutant_171() {
fresh_copy
mv "$WORK/copy/skills/sinan-run/differential-harness.md" "$WORK/copy/skills/sinan-run/harness.md"
expect_fail "sinan-run's differential-harness.md reference dangles" run_static
}

mutant_172() {
fresh_copy
mv "$WORK/copy/skills/sinan-run/landing-squash.md" "$WORK/copy/skills/sinan-run/squash.md"
expect_fail "sinan-run's landing-squash.md reference dangles" run_static
}

# 162. the in-scope-deferral rule moved with the reviewer brief into
#      review-angles.md (mutant 111's sentence, at its new home): deferring
#      in-scope work becomes invisible without it, and the pin has to follow
#      the rule rather than the file it used to live in.
mutant_173() {
fresh_copy
if require_target 'is a finding, not a deferral' \
     "$WORK/copy/skills/sinan-run/review-angles.md" "mutation 162"; then
  sed -i.bak 's/is a finding, not a deferral/is a deferral like any other/' \
    "$WORK/copy/skills/sinan-run/review-angles.md"
  rm -f "$WORK/copy/skills/sinan-run/review-angles.md.bak"
  expect_fail "sinan-run stops treating an in-scope filed entry as a finding" run_static
fi
}

# 163. the report's git facts are a script (design decision 9). The skill that
#      drives the report must name it where install.sh puts it, or the metrics
#      go back to being re-derived by hand each round.
mutant_174() {
fresh_copy
if require_target '\.sinan/bin/sinan-report' \
     "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 163"; then
  sed -i.bak 's#\.sinan/bin/sinan-report#.sinan/bin/sinan-metrics#g' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run names the report helper at a path install.sh never writes" run_static
fi
}

# 164. run-report.md is where each sinan-report operation is actually invoked.
#      Dropping an invocation leaves the operation shipped and unused, which is
#      exactly the state the entry's tooling was meant to end.
mutant_175() {
fresh_copy
if require_target 'sinan-report provenance' \
     "$WORK/copy/skills/sinan-run/run-report.md" "mutation 164"; then
  sed -i.bak 's/sinan-report provenance/sinan-report rollup/' \
    "$WORK/copy/skills/sinan-run/run-report.md"
  rm -f "$WORK/copy/skills/sinan-run/run-report.md.bak"
  expect_fail "run-report.md stops running sinan-report provenance" run_static
fi
}

# 166. sinan-report's own behaviour, against tests/report.sh: a trailer block
#      missing a field must be refused, because diffs exclude commit messages
#      and no reviewer can catch a wrong trailer. Widening the accepted set to
#      whatever a commit happens to carry is the silent version of that defect.
mutant_177() {
fresh_copy
if require_target 'missing = \[name for name in expected if name not in trailers\]' \
     "$WORK/copy/bin/sinan-report" "mutation 166"; then
  sed -i.bak 's/missing = \[name for name in expected if name not in trailers\]/missing = []/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report accepts a commit missing trailer fields" run_report
fi
}

# 167. the two git instruments are scoped to the round's OWN commits by
#      --not <default-branch>. Dropping that scope scores everything a mid-run
#      sync imported as work this round did — the measurement silently wrong
#      in the direction that makes a converging round look like a building one.
mutant_178() {
fresh_copy
if require_target '"--not", default_branch,' "$WORK/copy/bin/sinan-report" "mutation 167"; then
  sed -i.bak 's/"--not", default_branch,//g' "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report scores a mid-run sync as the round's own work" run_report
fi
}

# 168. the defensive share counts tags the orchestrator already assigned and
#      refuses one outside the vocabulary. Bucketing an unrecognised tag as
#      "not defensive" moves the share with nothing saying so.
mutant_179() {
fresh_copy
if require_target 'rejected.append(f"{raw!r} is not one of' "$WORK/copy/bin/sinan-report" "mutation 168"; then
  sed -i.bak 's/^            rejected.append(f"{raw!r} is not one of .*$/            pass/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report silently buckets a tag outside the finding vocabulary" run_report
fi
}

# 169. the final mechanical check must see a report revised but not committed:
#      an uncommitted report is invisible to every future session, and the
#      whole point of the check is that the branch tip carries what is on disk.
mutant_180() {
fresh_copy
if require_target 'if committed_norm == disk_norm:' "$WORK/copy/bin/sinan-report" "mutation 169"; then
  sed -i.bak 's/if committed_norm == disk_norm:/if True:/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report passes a report revised but never committed" run_report
fi
}

# 170. the reach vocabulary lives in review-angles.md, which owns what every
#      brief carries. Without it the brief asks for two tags and no finding
#      states its distance from the acceptance contract.
mutant_181() {
fresh_copy
if require_target 'reach: contract-case' "$WORK/copy/skills/sinan-run/review-angles.md" "mutation 170"; then
  sed -i.bak 's/reach: contract-case/reach: on-contract/g' \
    "$WORK/copy/skills/sinan-run/review-angles.md"
  rm -f "$WORK/copy/skills/sinan-run/review-angles.md.bak"
  expect_fail "the reviewer brief loses the reach vocabulary" run_static
fi
}

# 171. the load-bearing half of the reach tag is the default routing: a tag
#      nothing sorts on decays like any unread field, and a peripheral finding
#      then gets fixed on the branch instead of filed.
mutant_182() {
fresh_copy
if require_target 'finding defaults to' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 171"; then
  sed -i.bak 's/finding defaults to/finding may be routed to/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "a peripheral finding no longer defaults to the tracker" run_static
fi
}

# 172. the counterweight to that default. An unnamed promotion is the loop
#      choosing its own next subject.
mutant_183() {
fresh_copy
if require_target 'names the contract case the finding blocks' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 172"; then
  sed -i.bak 's/names the contract case the finding blocks/is the adjudicator.s call/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "a tracker-candidate is promoted with no contract case named" run_static
fi
}

# 173. the closing round's bound. "Close what the last round broke" licenses
#      one more round forever, because every small round breaks something small.
mutant_184() {
fresh_copy
if require_target 'the round bounds which findings it is about' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 173"; then
  sed -i.bak 's/the round bounds which findings it is about/the round decides for itself which findings are/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "the closing round decides disposition instead of deferring" run_static
fi
}

# 174. the claim-narrowing preference reaches the builder only from the
#      standing definitions; without it a falsified claim is met by extending
#      code, and the subject the next round reviews widens.
mutant_185() {
fresh_copy
for f in agents/claude/sinan-agent-builder.md agents/codex/sinan_agent_builder.toml; do
  if require_target 'narrow the claim to the contract rather than extending code' "$WORK/copy/$f" "mutation 174"; then
    sed -i.bak 's/narrow the claim to the contract rather than extending code/extend the code/' \
      "$WORK/copy/$f"
    rm -f "$WORK/copy/$f.bak"
  fi
done
expect_fail "the builder contracts lose the claim-narrowing preference" run_static
}

# 175. and its exception, stated with the rule: without it, narrowing becomes a
#      licence to weaken a claim the Done-when actually requires.
mutant_186() {
fresh_copy
for f in agents/claude/sinan-agent-builder.md agents/codex/sinan_agent_builder.toml; do
  if require_target 'unless the contract requires the behaviour the claim asserts' "$WORK/copy/$f" "mutation 175"; then
    sed -i.bak 's/unless the contract requires the behaviour the claim asserts/in every case/' \
      "$WORK/copy/$f"
    rm -f "$WORK/copy/$f.bak"
  fi
done
expect_fail "the builder contracts lose the claim-narrowing exception" run_static
}

# 176. the contract-case share counts reach: tags the orchestrator already
#      assigned. Bucketing an unrecognised one as "not contract-case" moves the
#      fourth instrument with nothing saying so — mutation 168's argument, on
#      the half of the vocabulary that routes a peripheral finding.
mutant_187() {
fresh_copy
if require_target 'if value not in REACHES:' "$WORK/copy/bin/sinan-report" "mutation 176"; then
  sed -i.bak 's/if value not in REACHES:/if False:/' "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report silently buckets a value outside the reach vocabulary" run_report
fi
}

# 177. the reach vocabulary without its criteria sorts nothing: delete the test
#      that separates `adjacent` from `peripheral` and a finding off the
#      contract has three values to choose from and no stated way to choose.
mutant_188() {
fresh_copy
if require_target 'the failing path is one the task statement names' "$WORK/copy/skills/sinan-run/review-angles.md" "mutation 177"; then
  sed -i.bak 's/the failing path is one the task statement names/it fails somewhere/' \
    "$WORK/copy/skills/sinan-run/review-angles.md"
  rm -f "$WORK/copy/skills/sinan-run/review-angles.md.bak"
  expect_fail "the reach criteria lose the test separating adjacent from peripheral" run_static
fi
}

# 178. the `continue` after an invalid `reach:` value is what keeps it out of
#      the reach denominator. Without it a misspelling both draws a refusal
#      and deflates the contract-case share it was never counted into --- the
#      share moving with nothing saying so, which is the defect count_tags
#      exists to prevent.
mutant_189() {
fresh_copy
if require_target "is not one of {'/'.join(REACHES)}" "$WORK/copy/bin/sinan-report" "mutation 178"; then
  sed -i.bak "/join(REACHES)/{n
s/^ *continue$/                pass/
}" "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "an invalid reach: value is counted into the reach denominator" run_report
fi
}

# 179. rule 1 is what keeps a branch-introduced regression on the branch at
#      every reach. Narrow it to contract-case and the loop may file a
#      regression it caused because the budget ran out --- the outcome the
#      entry's 2026-08-28 amendment exists to forbid.
mutant_190() {
fresh_copy
if require_target 'at every reach in every round' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 179"; then
  sed -i.bak 's/at every reach in every round/at contract-case reach only/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "the regression rule consults reach again" run_static
fi
}

# 180. rule 3 is the closing round's only default. Delete it and an adjacent
#      finding there falls to rule 4's no-default case, which is how a closing
#      round grows into a build round.
mutant_191() {
fresh_copy
if require_target 'finding in the closing round is filed' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 180"; then
  sed -i.bak 's/finding in the closing round is filed/finding is adjudicated like any other/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "the closing round loses its adjacent default" run_static
fi
}

# 181. the reach vocabulary is closed: three values, each with a distinct
#      consequence in §3.5. Append a fourth and the refusal message grows a
#      value the anchored assertion in tests/report.sh does not name --- the
#      unanchored prefix grep it replaces accepted exactly this expansion.
mutant_192() {
fresh_copy
if require_target '"contract-case", "adjacent", "peripheral"' "$WORK/copy/bin/sinan-report" "mutation 181"; then
  sed -i.bak 's/"contract-case", "adjacent", "peripheral"/"contract-case", "adjacent", "peripheral", "unbounded"/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report's reach vocabulary accepts a fourth value" run_report
fi
}

# 182. rule 1's escalation is what keeps an unsettleable parent state from
#      being presumed in either direction. Rewrite it to a fall-through and
#      the loop dates the undatable by reach.
mutant_193() {
fresh_copy
if require_target 'goes to the user as a decision; no rule below ever sorts it' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 182"; then
  sed -i.bak 's/goes to the user as a decision; no rule below ever sorts it/falls through to the rules below and sorts by reach/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "an unsettleable parent state is sorted anyway" run_static
fi
}

# 183. rule 4 is deliberately default-free. Give it one and every finding the
#      first three rules do not name is disposed of without its merits read
#      --- the rewrite the redesign's final review demonstrated passing the
#      whole gate.
mutant_194() {
fresh_copy
if require_target 'Everything else carries no default' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 183"; then
  sed -i.bak 's/Everything else carries no default/Everything else defaults to `fix-here`/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "rule 4 grows a default" run_static
fi
}

# 170. fm_field is three defences on one function, and each admits a different
#      wrong read of the frontmatter index. The startswith anchor first: a
#      `key: value` line whose value mentions another field is ordinary prose
#      here ("found-during: reading the tags: line"), and unanchored it wins,
#      so list prints a phantom tag and --tag filters on it.
mutant_195() {
fresh_copy
if require_target '^def fm_field(' "$WORK/copy/bin/sinan-todo" "mutation 170 address" \
   && require_target 'if line.startswith(prefix):' "$WORK/copy/bin/sinan-todo" "mutation 170"; then
  sed -i.bak '/^def fm_field(/,/^def / { s#if line.startswith(prefix):#if prefix in line:#; s#line\[len(prefix) :\]#line.split(prefix, 1)[1]#; }' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo reads a frontmatter field off any line that names it" run_todo
fi
}
# 171. first-match-wins: a repeated key makes fm_field answer with two lines,
#      and list's record is then two lines — breaking the <id><TAB><What>
#      columns something already consumes.
mutant_196() {
fresh_copy
if require_target '^def fm_field(' "$WORK/copy/bin/sinan-todo" "mutation 171 address" \
   && require_target 'return line\[len(prefix) :\].strip()' "$WORK/copy/bin/sinan-todo" "mutation 171"; then
  sed -i.bak '/^def fm_field(/,/^def / s#prefix = f"{key}:"#prefix = f"{key}:"; return "\\n".join(l[len(prefix):].strip() for l in fm_lines if l.startswith(prefix))#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo answers a repeated frontmatter key with every line" run_todo
fi
}
# 172. the trailing-whitespace trim: a hand-edited `priority: 3 ` reads as
#      "3 " and `tags: bin, hygiene ` as "bin, hygiene ", so `list` prints the
#      space back in both index columns.
mutant_197() {
fresh_copy
if require_target 'return line\[len(prefix) :\].strip()' "$WORK/copy/bin/sinan-todo" "mutation 172"; then
  sed -i.bak 's#return line\[len(prefix) :\].strip()#return line[len(prefix) :].lstrip()#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo keeps a frontmatter value's trailing whitespace" run_todo
fi
}
# 173. normalize strips each state directory off an argument so the script
#      accepts the paths it prints. Without the withdrawn/ strip the argument
#      still carries a `/`, which is free-text at exit 0 — sinan-run's triage
#      reads that as "the user's statement is the task", against an ID that
#      is filed and tracked.
mutant_198() {
fresh_copy
if require_target 'a = a.removeprefix("withdrawn/")' "$WORK/copy/bin/sinan-todo" "mutation 173"; then
  sed -i.bak '/a = a.removeprefix("withdrawn\/")/d' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolves withdrawn/<id> as free text" run_todo
fi
}
# 174. `check` keys on the whole ID. Keyed on its first whitespace-separated
#      word instead, two different entries whose IDs share one collapse into
#      a single key and `check` refuses a tracker with no defect — and
#      bin/sinan-land runs `check` last against the merged default, so the
#      false refusal turns a completed landing into a failure.
mutant_199() {
fresh_copy
if require_target 'seen.setdefault(eid, \[\]).append(state)' "$WORK/copy/bin/sinan-todo" "mutation 174"; then
  sed -i.bak 's#seen.setdefault(eid, \[\]).append(state)#seen.setdefault(eid.split()[0], []).append(state)#' \
    "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo check keys on an ID's first word" run_todo
fi
}
# 175. the other end of the same key: keyed on state and ID together, every
#      copy of one ID has a key of its own, no ID is ever in more than one
#      state, and `check` passes every tracker it is ever handed.
mutant_200() {
fresh_copy
if require_target 'seen.setdefault(eid, \[\]).append(state)' "$WORK/copy/bin/sinan-todo" "mutation 175"; then
  sed -i.bak 's#seen.setdefault(eid, \[\]).append(state)#seen.setdefault(f"{state}/{eid}", []).append(state)#' \
    "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo check keys on the state and the ID together" run_todo
fi
}
# 176. `list` tracks *whether* --tag was given apart from its value. Gated on
#      the value being non-empty instead, `--tag "$AREA"` with AREA unset
#      skips the filter and prints the whole backlog at exit 0 —
#      indistinguishable from every entry carrying the tag.
mutant_201() {
fresh_copy
if require_target 'if tag_given:' "$WORK/copy/bin/sinan-todo" "mutation 176"; then
  sed -i.bak 's#if tag_given:#if want_tag:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo list validates only a non-empty --tag value" run_todo
fi
}
# 177. the two index guards are split because they guard different things.
#      `check_tags` is the one about entering the open set, so `promote`
#      carries it: without it an untagged entry lands in the set `list`
#      indexes, and the field nothing writes is never read.
mutant_202() {
fresh_copy
if require_target 'check_tags(fm, src, tag_resolver)' "$WORK/copy/bin/sinan-todo" "mutation 177"; then
  sed -i.bak 's#check_tags(fm, src, tag_resolver)#pass#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo promote lands an untagged entry in the open set" run_todo
fi
}
# 178. and the other half of that split, which is an absence: the agent
#      priority guard is a guard on what an *agent* files, so no move carries
#      it. Applied on promote, a parked proposal the user ranked `1`
#      themselves is refused as an agent's mistake, leaving them the hand
#      `git mv` promote exists to replace.
mutant_203() {
fresh_copy
if require_target 'check_tags(fm, src, tag_resolver)' "$WORK/copy/bin/sinan-todo" "mutation 178"; then
  sed -i.bak 's#check_tags(fm, src, tag_resolver)#check_tags(fm, src, tag_resolver); check_agent_priority(fm, src)#' \
    "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo promote enforces the agent priority guard on the user" run_todo
fi
}
# 179. an ID is taken by *any* state. Narrowed to parked, an add over a
#      withdrawn stem falls to the multi-state arm and the caller is sent to
#      a `check` that will pass — a collision reported as a merge that is not
#      there.
mutant_204() {
fresh_copy
if require_target 'if len(existing) == 1:' "$WORK/copy/bin/sinan-todo" "mutation 179"; then
  sed -i.bak 's#if len(existing) == 1:#if existing == ["parked"]:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add reports an add over a withdrawn ID as a merge" run_todo
fi
}
# 180. and the arm below it, the one no single-state branch reaches: an ID
#      already in two states matches nothing else, so without it `add` falls
#      out, files, and commits — manufacturing a three-state ID, which is
#      exactly what the guard exists to prevent.
mutant_205() {
fresh_copy
if require_target 'is already .* at once — reconcile' "$WORK/copy/bin/sinan-todo" "mutation 180"; then
  sed -i.bak '/if existing:/,/ls-files/ s#^        die($#        str(#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add files a third copy over an unresolved merge" run_todo
fi
}
# 181. `resolve`'s closed arm. The state is printed above and the multi-state
#      arm exits 1 too, so without it a closed entry is reported as "closed
#      at once — an unresolved merge", sending the caller to reconcile a
#      tracker that has nothing to reconcile.
mutant_206() {
fresh_copy
if require_target 'if states == \["closed"\]:' "$WORK/copy/bin/sinan-todo" "mutation 181"; then
  sed -i.bak 's#if states == \["closed"\]:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve calls a closed entry an unresolved merge" run_todo
fi
}
# 182. `resolve`'s parked arm, and the recovery pointer that is why it exists:
#      without it a parked ID is reported as an unresolved merge and the
#      caller is never told `sinan-todo promote` is the way out.
mutant_207() {
fresh_copy
if require_target 'if states == \["parked"\]:' "$WORK/copy/bin/sinan-todo" "mutation 182"; then
  sed -i.bak 's#if states == \["parked"\]:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve drops the promote pointer for a parked entry" run_todo
fi
}
# 183. `resolve`'s withdrawn arm, the third of the same shape: a withdrawal is
#      a closure that produced nothing, and the multi-state arm calls it an
#      unresolved merge instead.
mutant_208() {
fresh_copy
if require_target 'if states == \["withdrawn"\]:' "$WORK/copy/bin/sinan-todo" "mutation 183"; then
  sed -i.bak 's#if states == \["withdrawn"\]:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve calls a withdrawn entry an unresolved merge" run_todo
fi
}
# 184. `move_entry`'s empty-states arm: an ID in no state at all. Without it
#      the caller never receives the "no entry" refusal.
mutant_209() {
fresh_copy
if require_target '^def move_entry(' "$WORK/copy/bin/sinan-todo" "mutation 184 address" \
   && require_target 'if not states:' "$WORK/copy/bin/sinan-todo" "mutation 184"; then
  sed -i.bak '/^def move_entry(/,/^def / s#if not states:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close reports an unknown ID as an entry in a state" run_todo
fi
}
# 185. `check_frontmatter`'s opening arm: the block has to *open* the entry.
#      Without it a body whose keys sit under a junk first line is filed, and
#      the flat-scalar index is no longer where `head -n 8` reads it.
mutant_210() {
fresh_copy
if require_target 'if not lines or lines\[0\] != "---":' "$WORK/copy/bin/sinan-todo" "mutation 185"; then
  sed -i.bak 's#if not lines or lines\[0\] != "---":#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add files an entry that does not open with frontmatter" run_todo
fi
}
# 186. the frontmatter scanner skips line 0 because line 0 is the opening
#      `---`. Without the skip, the opening delimiter is read as the closing
#      one and every body starting with `---` passes unread.
mutant_211() {
fresh_copy
if require_target '^def check_frontmatter(' "$WORK/copy/bin/sinan-todo" "mutation 186 address" \
   && require_target 'for line in lines\[1:\]:' "$WORK/copy/bin/sinan-todo" "mutation 186"; then
  sed -i.bak '/^def check_frontmatter(/,/^def / s#for line in lines\[1:\]:#for line in lines:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add reads the opening --- as the closing one" run_todo
fi
}
# 187. the flat-scalar rule itself: without it a nested or list-valued key is
#      accepted, and `head -n 8 .sinan/todo/*.md` stops being an index.
mutant_212() {
fresh_copy
if require_target 'if FM_KEY_RE.match(line) is None:' "$WORK/copy/bin/sinan-todo" "mutation 187"; then
  sed -i.bak 's#if FM_KEY_RE.match(line) is None:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add accepts nested frontmatter" run_todo
fi
}
# 188. without the closing-delimiter check an unterminated block is filed.
mutant_213() {
fresh_copy
if require_target 'if not closed:' "$WORK/copy/bin/sinan-todo" "mutation 188"; then
  sed -i.bak 's#if not closed:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add files an entry whose frontmatter is never closed" run_todo
fi
}
# 189. the die call inside the flat-scalar guard: the scanner detects the
#      nested line and no longer stops on it.
mutant_214() {
fresh_copy
if require_target 'if FM_KEY_RE.match(line) is None:' "$WORK/copy/bin/sinan-todo" "mutation 189 address" \
   && require_target 'flat scalars only, no nesting and no lists' "$WORK/copy/bin/sinan-todo" "mutation 189"; then
  sed -i.bak '/if FM_KEY_RE.match(line) is None:/,/if not closed:/ s#die(#str(#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add detects nested frontmatter and files it anyway" run_todo
fi
}
# 190. the call, not the checker: `cmd_add` runs `check_frontmatter` before
#      `check_tags`, and dropping the call leaves `check_tags` answering for
#      every malformed body it happens to refuse.
mutant_215() {
fresh_copy
if require_target 'check_frontmatter(body)' "$WORK/copy/bin/sinan-todo" "mutation 190"; then
  sed -i.bak '/check_frontmatter(body)/d' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo add stops checking the frontmatter's shape" run_todo
fi
}
# 191. `close`'s Resolution guard, the second of the two the closed arm runs.
mutant_216() {
fresh_copy
if require_target 'if not any(line.startswith("\*\*Resolution\.\*\*") for line in lines):' "$WORK/copy/bin/sinan-todo" "mutation 191"; then
  sed -i.bak 's#if not any(line.startswith("\*\*Resolution\.\*\*") for line in lines):#if False:#' \
    "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo close moves an entry that records no Resolution" run_todo
fi
}
# 192. the unreadable-path classifier in read_status_record.
mutant_217() {
fresh_copy
if require_target 'if sinan_defs.is_unreadable_status_line(line):' "$WORK/copy/bin/sinan-land" "mutation 192"; then
  sed -i.bak 's/if sinan_defs.is_unreadable_status_line(line):/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land reads a tree git could not look at as clean" run_land
fi
}
# (mutant_218 / bash mktemp stderr-sink retired 2026-12-08 when sinan-land moved
# to Python: subprocess.run captures git status stderr over pipes with no temp file.)

# 194. the classifier reads every line of git's stderr, not the first one.
mutant_219() {
fresh_copy
if require_target 'for raw_line in stderr_text.split("\\n"):' \
     "$WORK/copy/bin/sinan-land" "mutation 194"; then
  sed -i.bak 's/for raw_line in stderr_text.split("\\n"):/for raw_line in stderr_text.split("\\n")[:1]:/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land classifies only the first line of git status' stderr" run_land
fi
}
# 195. Ignore the untracked scan's warning in the landing decision itself.
# Changing both classifiers also breaks clone.sh, which checks a different
# outcome. The eacu fixture here must show that nothing was merged.
mutant_220() {
fresh_copy
if require_target 'if sinan_defs\.is_unreadable_status_line(line):' "$WORK/copy/bin/sinan-land" "mutation 195"; then
  sed -i.bak 's/if sinan_defs\.is_unreadable_status_line(line):/if sinan_defs.is_unreadable_status_line(line) and not line.startswith("warning: could not open directory "):/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land reads a directory git could not open as removable" run_land
fi
}
# 196. a git-prefixed diagnostic is decided by its prefix and never by its tail.
mutant_221() {
fresh_copy
if require_target 'if line.startswith(("warning:", "error:", "fatal:")):' "$WORK/copy/bin/sinan_defs.py" "mutation 196" \
   && require_target 'warning:\*|error:\*|fatal:\*' "$WORK/copy/bin/sinan-clone" "mutation 196"; then
  sed -i.bak 's/if line.startswith(("warning:", "error:", "fatal:")):/if False:/' "$WORK/copy/bin/sinan_defs.py"
  sed -i.bak '/warning:\*|error:\*|fatal:\*/s/return 1 ;;/;;/' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak" "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-land refuses a clean tree over git's own warning" run_land
fi
}
# 197. the second reason the classifier recognizes (`Too many levels of symbolic links`).
mutant_222() {
fresh_copy
if require_target '": Too many levels of symbolic links"' \
     "$WORK/copy/bin/sinan_defs.py" "mutation 197" \
   && require_target 'Too many levels of symbolic links") return 0' \
     "$WORK/copy/bin/sinan-clone" "mutation 197"; then
  sed -i.bak 's/, ": Too many levels of symbolic links"//' "$WORK/copy/bin/sinan_defs.py"
  sed -i.bak 's/|\*": Too many levels of symbolic links"//' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak" "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-land reads a path behind a symlink loop as clean" run_land
fi
}
# 198. the `fatal:` alternative of the prefix arm.
mutant_223() {
fresh_copy
if require_target 'if line.startswith(("warning:", "error:", "fatal:")):' "$WORK/copy/bin/sinan_defs.py" "mutation 198" \
   && require_target '|fatal:\*)' "$WORK/copy/bin/sinan-clone" "mutation 198"; then
  sed -i.bak 's/if line.startswith(("warning:", "error:", "fatal:")):/if line.startswith(("warning:", "error:")):/' "$WORK/copy/bin/sinan_defs.py"
  sed -i.bak 's/|fatal:\*)/)/' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak" "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-land refuses a clean tree over git's own fatal" run_land
fi
}
# 199. the `error:` alternative of the prefix arm.
mutant_224() {
fresh_copy
if require_target 'if line.startswith(("warning:", "error:", "fatal:")):' "$WORK/copy/bin/sinan_defs.py" "mutation 199" \
   && require_target '|error:\*|' "$WORK/copy/bin/sinan-clone" "mutation 199"; then
  sed -i.bak 's/if line.startswith(("warning:", "error:", "fatal:")):/if line.startswith(("warning:", "fatal:")):/' "$WORK/copy/bin/sinan_defs.py"
  sed -i.bak 's/|error:\*|/|/' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak" "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-land refuses a clean tree over a line in git's error shape" run_land
fi
}
# 200. the adapter's budget must reach the Claude child's own Bash tool: with
#      the ceiling gone, the child's foreground cap is back to ten minutes and a
#      long gate inside it is cut, not bounded (design decision 18).
mutant_225() {
fresh_copy
if require_target 'env\["BASH_MAX_TIMEOUT_MS"\] = bash_timeout_ms' "$WORK/copy/bin/sinan-agent-run" "mutation 200"; then
  sed -i.bak '/env\["BASH_MAX_TIMEOUT_MS"\] = bash_timeout_ms/d' "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "Claude adapter loses the child's Bash ceiling" run_runner
fi
}
# 201. the second observer: submodule root searchability probe.
mutant_226() {
fresh_copy
if require_target 'bad_root = sinan_defs.find_unreadable_submodule_root(directory)' \
     "$WORK/copy/bin/sinan-land" "mutation 201"; then
  sed -i.bak 's/bad_root = sinan_defs.find_unreadable_submodule_root(directory)/bad_root = None/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land reads an unreadable submodule root as clean" run_land
fi
}
# 202. the bit that observer tests (`os.X_OK`, not `os.R_OK`).
mutant_227() {
fresh_copy
if require_target 'if os.access(full, os.X_OK):' \
     "$WORK/copy/bin/sinan_defs.py" "mutation 202"; then
  sed -i.bak 's/if os.access(full, os.X_OK):/if os.access(full, os.R_OK):/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land probes the submodule root's read bit, not its search bit" run_land
fi
}
# 203. requiring readability *as well* refuses a clean mode-111 submodule root.
mutant_228() {
fresh_copy
if require_target 'if os.access(full, os.X_OK):' \
     "$WORK/copy/bin/sinan_defs.py" "mutation 203"; then
  sed -i.bak 's/if os.access(full, os.X_OK):/if os.access(full, os.R_OK | os.X_OK):/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land refuses a clean tree behind an unlistable submodule root" run_land
fi
}
# 204. NUL delimiter on both ends of the index listing (`ls-files --stage -z`).
mutant_229() {
fresh_copy
if require_target '"ls-files", "--stage", "-z"' "$WORK/copy/bin/sinan_defs.py" "mutation 204" \
   && require_target 'proc.stdout.split(b"\\x00")' "$WORK/copy/bin/sinan_defs.py" "mutation 204"; then
  sed -i.bak 's/"ls-files", "--stage", "-z"/"ls-files", "--stage"/' "$WORK/copy/bin/sinan_defs.py"
  sed -i.bak 's/proc.stdout.split(b"\\x00")/proc.stdout.split(b"\\n")/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land reads its index listing a line at a time" run_land
fi
}
# 205. index paths must be rendered onto one stderr line, never interpolated raw.
mutant_230() {
fresh_copy
if require_target 'sinan_defs.render_index_path(bad_root)' "$WORK/copy/bin/sinan-land" "mutation 205"; then
  sed -i.bak 's/sinan_defs.render_index_path(bad_root)/bad_root/' \
    "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land interpolates a raw index path into a one-line stop" run_land
fi
}
# 206. path starts at the FIRST tab (`partition`), not the LAST (`rpartition`).
mutant_231() {
fresh_copy
if require_target 'rec.partition(b"\\t")' "$WORK/copy/bin/sinan_defs.py" "mutation 206"; then
  sed -i.bak 's/rec.partition(b"\\t")/rec.rpartition(b"\\t")/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land takes an index path from the record's last tab" run_land
fi
}
# 207. only a gitlink standing as a directory is probed.
mutant_232() {
fresh_copy
if require_target 'if not full.is_dir():' \
     "$WORK/copy/bin/sinan_defs.py" "mutation 207"; then
  sed -i.bak 's/if not full.is_dir():/if False:/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land probes a gitlink whose directory is not there" run_land
fi
}
# 208. render_index_path escapes backslashes first so rendering stays reversible.
mutant_233() {
fresh_copy
if require_target 'path.replace("\\\\", "\\\\\\\\")' "$WORK/copy/bin/sinan_defs.py" "mutation 208"; then
  sed -i.bak 's/path.replace("\\\\", "\\\\\\\\")/path/' "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan-land renders an index path without escaping its backslashes" run_land
fi
}

# 209. sinan-clone's own copy of that classifier, and both places it reads the
#      porcelain: the refuse-a-dirty-worktree guard, and the snapshot pair
#      that claims to prove the shared worktree untouched. With the line that
#      recognizes an unreadable path never firing, both are the output-only
#      test again — the fixture's worktree with a tracked file modified under
#      a `chmod 000` directory was cloned, and the copy carried the committed
#      content while the uncommitted work a reviewer was meant to see was
#      silently absent. It breaks both reads at once and so proves neither on
#      its own: mutation 210 is the one that reverts the guard alone.
mutant_234() {
fresh_copy
if require_target 'if unreadable_line "\$line"' "$WORK/copy/bin/sinan-clone" "mutation 209"; then
  sed -i.bak 's/if unreadable_line "\$line"/if false/' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-clone reads a tree git could not look at as clean" run_clone
fi
}

# 210. the dirty guard's own read, reverted to the parent's output-only test
#      and nothing else. The pre-clone snapshot is left classified, and it
#      reads a superset of the guard's state before `git clone` runs — so the
#      unreadable tree is still refused and no copy is made, which is why a
#      fixture greping the two stops' shared prefix survives this and three
#      reviewers measured it green. What changes is the tail: the snapshot
#      says "cannot be proven untouched" where the guard says "cannot prove
#      the shared worktree clean", and git's raw `sub/f.txt: Permission
#      denied` reaches stderr unclassified. Killed by the copy6 and copy9
#      cases, which assert the guard's own tail.
#
#      The continuation line the sed leaves behind becomes arguments to `:`,
#      so the mutant is bash the parser accepts and the read is the parent's.
mutant_235() {
fresh_copy
if require_target '^read_status_record "\$worktree" \\$' "$WORK/copy/bin/sinan-clone" "mutation 210"; then
  sed -i.bak 's#^read_status_record "\$worktree" \\$#status_record="$(git -C "$worktree" status --porcelain --untracked-files=no)"; : \\#' \
    "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-clone reverts its dirty guard to the output-only test" run_clone
fi
}

# 211. the one line that connects a stop to the copy already on disk. Every
#      stop after `git clone` claims "the copy was removed", and without this
#      assignment fail()'s rm has nothing to remove: the branch left the copy
#      behind while printing that it had not. Only a post-clone failure
#      reaches it, so the copy8 case is the killer — it lets the real clone
#      succeed and makes the shared worktree unreadable underneath the
#      snapshot that follows.
mutant_236() {
fresh_copy
if require_target '^made_copy="\$copy"$' "$WORK/copy/bin/sinan-clone" "mutation 211"; then
  sed -i.bak '/^made_copy="\$copy"$/d' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-clone forgets the copy a failed proof must take with it" run_clone
fi
}

# 212. the drift between sinan-clone's copy of unreadable_line and sinan-land's
#      original. The symlink-loop tail is staged in tests/land.sh alone — of
#      the classifier's shapes tests/clone.sh reaches only the two an
#      unreadable directory produces — so this mutation leaves tests/clone.sh
#      green: 23 passed, 0 failed, by the
#      commands on that check in tests/portability.sh — and the clone would
#      run over a path behind a symlink loop that the landing refuses.
#      Killed by Layer 1's body comparison alone. The same tail leaving both
#      copies is mutation 197, a different defect with a different killer.
mutant_237() {
fresh_copy
if require_target 'Too many levels of symbolic links") return 0' \
     "$WORK/copy/bin/sinan-clone" "mutation 212"; then
  sed -i.bak 's/|\*": Too many levels of symbolic links"//' "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-clone's classifier drifts from sinan-land's" run_static
fi
}

# 213. the snapshot's half of the note|stop argument, flipped to the guard's.
#      The two differ on exactly one arm: an unreadable path reached with a
#      record already in hand. Every fixture but one reaches the snapshot's
#      read with an empty record, and there both arguments leave through the
#      empty-record stop — which is why the earlier clone.sh cases survive
#      this. (copy9 does hold a record at that arm, but at the guard's read,
#      whose call site this mutant leaves alone.) The copy10
#      case stages the arm itself: an untracked file git can see beside an
#      untracked directory it cannot, so the snapshot's read holds a partial
#      record. With `note` the run prints two notes, exits 0, and leaves a
#      copy whose untouched proof compared two partial records.
mutant_238() {
fresh_copy
if require_target 'read_status_record "\$worktree" "\$1" stop' \
     "$WORK/copy/bin/sinan-clone" "mutation 213"; then
  sed -i.bak 's/read_status_record "\$worktree" "\$1" stop/read_status_record "$worktree" "$1" note/' \
    "$WORK/copy/bin/sinan-clone"
  rm -f "$WORK/copy/bin/sinan-clone.bak"
  expect_fail "sinan-clone notes a partial record its untouched proof cannot use" run_clone
fi
}

# 214. `resolve`'s name guard, narrowed from a substring to the exact slug.
#      The bare-slug case survives that — it is the substring case with the
#      whole slug — so only a hyphenated piece of one falls back through to
#      `state=free-text` at rc 0, which is what sinan-run adopts as the task.
mutant_239() {
fresh_copy
if require_target 'if not (slug == arg or ("-" in arg and arg in slug)):' "$WORK/copy/bin/sinan-todo" "mutation 214"; then
  sed -i.bak 's#if not (slug == arg or ("-" in arg and arg in slug)):#if not (slug == arg):#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve adopts a piece of one slug as free text" run_todo
fi
}

# 215. the one-match arm of that guard. The several-match arm below it exits 1
#      and names the ID too, so without this arm a bare slug is refused as
#      "part of 1 IDs" and the caller is never handed the re-invocation — the
#      whole cost the refusal is chosen for.
mutant_240() {
fresh_copy
if require_target 'if len(hits) == 1:' "$WORK/copy/bin/sinan-todo" "mutation 215"; then
  sed -i.bak 's#if len(hits) == 1:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve drops the re-invocation a named entry owes" run_todo
fi
}

# 216. and the several-match arm. Without it a token carried by two filed
#      slugs falls out of the guard to `state=free-text` at rc 0 — the
#      ambiguous case is the one a caller is likeliest to type.
mutant_241() {
fresh_copy
if require_target 'if hits:' "$WORK/copy/bin/sinan-todo" "mutation 216"; then
  sed -i.bak 's#if hits:#if len(hits) == 1:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve adopts an ambiguous slug token as free text" run_todo
fi
}

# 217. the dedup inside that guard. One ID filed in two tracker states at once
#      is `check`'s defect, not two candidates: without the dedup its bare
#      slug is refused as "part of 2 IDs", listing the same ID twice, and the
#      caller is never handed the re-invocation.
mutant_242() {
fresh_copy
if require_target 'if eid not in seen:' "$WORK/copy/bin/sinan-todo" "mutation 217"; then
  sed -i.bak 's#if eid not in seen:#if True:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo resolve double-counts an ID filed in two states" run_todo
fi
}

# 218. sinan-todo imports sinan_defs from its own directory; without the
#      bytecode guard it writes __pycache__ into .sinan/bin/.
mutant_243() {
fresh_copy
if require_target '^sys.dont_write_bytecode = True$' "$WORK/copy/bin/sinan-todo" "mutation 218"; then
  sed -i.bak '/^sys.dont_write_bytecode = True$/d' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo writes __pycache__ beside sinan_defs.py" run_todo
fi
}

# 219. sinan-todo --repo must anchor operations to the named repo rather than
#      silently falling back to cwd.
mutant_244() {
fresh_copy
if require_target '^def resolve_root(' "$WORK/copy/bin/sinan-todo" "mutation 219 address" \
   && require_target 'if repo is not None:' "$WORK/copy/bin/sinan-todo" "mutation 219"; then
  sed -i.bak '/^def resolve_root(/,/^def / s#if repo is not None:#if False:#' "$WORK/copy/bin/sinan-todo"
  rm -f "$WORK/copy/bin/sinan-todo.bak"
  expect_fail "sinan-todo ignores --repo and operates on cwd" run_todo
fi
}

# 220. sinan-land --repo must resolve caller-relative --message-file to an
#      absolute physical path, or containment against the worktree fails.
mutant_245() {
fresh_copy
if require_target 'message_file = sinan_defs.resolve_abs_path(raw_message_file, caller_cwd)' "$WORK/copy/bin/sinan-land" "mutation 220"; then
  sed -i.bak 's/message_file = sinan_defs.resolve_abs_path(raw_message_file, caller_cwd)/message_file = Path(raw_message_file)/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land fails to resolve --message-file to an absolute physical path" run_land
fi
}

# 221. recall's sink-discovery order must agree with sinan-lessons's copy:
#      reordering steps 1 and 2 makes recall read CLAUDE.md/AGENTS.md before
#      .sinan/bindings.md while sinan-lessons writes to the binding first.
mutant_246() {
fresh_copy
if require_target '^1\. \*\*Does `\.sinan/bindings\.md` name a `Lessons` sink?\*\*' \
     "$WORK/copy/skills/sinan-lessons-recall/SKILL.md" "mutation 221"; then
  sed -i.bak \
    -e 's/^1\. \*\*Does `\.sinan\/bindings\.md`/2. **Does `.sinan\/bindings.md`/' \
    -e 's/^2\. \*\*Does `CLAUDE\.md`/1. **Does `CLAUDE.md`/' \
    "$WORK/copy/skills/sinan-lessons-recall/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-lessons-recall/SKILL.md.bak"
  expect_fail "sinan-lessons-recall sink-discovery order diverges from sinan-lessons" run_static
fi
}

# 222. sinan-run must delegate workspace checks to sinan-verify workspace.
mutant_247() {
fresh_copy
if require_target '\.sinan/bin/sinan-verify workspace' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 222"; then
  sed -i.bak 's|\.sinan/bin/sinan-verify workspace|manual-check|g' "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run stops naming .sinan/bin/sinan-verify workspace" run_static
fi
}

# 223. sinan-verify workspace must detect primary default-branch drift.
mutant_248() {
fresh_copy
if require_target 'elif actual_def != expected_def:' "$WORK/copy/bin/sinan-verify" "mutation 223"; then
  sed -i.bak 's#elif actual_def != expected_def:#elif False:#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify workspace ignores primary default-branch drift" run_verify
fi
}

# 224. sinan-verify citations must catch out-of-bounds line numbers.
mutant_249() {
fresh_copy
if require_target 'elif start > nlines or (end is not None and end > nlines):' "$WORK/copy/bin/sinan-verify" "mutation 224"; then
  sed -i.bak 's#elif start > nlines or (end is not None and end > nlines):#elif False:#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify citations stops checking line-count upper bounds" run_verify
fi
}

# 225. sinan-verify tree-match must fail on mismatched tree hashes.
mutant_250() {
fresh_copy
if require_target 'if actual != expected:' "$WORK/copy/bin/sinan-verify" "mutation 225"; then
  sed -i.bak 's#if actual != expected:#if False:#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match accepts mismatched tree hashes" run_verify
fi
}

# 226. sinan-verify skip-diff must diff reasons, not just total skip counts.
mutant_251() {
fresh_copy
if require_target 'added = head_counts - base_counts' "$WORK/copy/bin/sinan-verify" "mutation 226"; then
  sed -i.bak 's#added = head_counts - base_counts#added = Counter({"count": 1}) if sum(head_counts.values()) > sum(base_counts.values()) else Counter()#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify skip-diff compares only counts instead of reasons" run_verify
fi
}

# 227. publication-pr.md must read PR CI checks before sinan-land runs.
mutant_252() {
fresh_copy
if require_target 'gh pr checks' "$WORK/copy/skills/sinan-run/publication-pr.md" "mutation 227"; then
  sed -i.bak 's|gh pr checks|gh pr view|g' "$WORK/copy/skills/sinan-run/publication-pr.md"
  rm -f "$WORK/copy/skills/sinan-run/publication-pr.md.bak"
  expect_fail "publication-pr.md drops pre-landing gh pr checks" run_static
fi
}

# 228. landing-squash.md must delegate cleanup to .sinan/bin/sinan-land-squash.
mutant_253() {
fresh_copy
if require_target '\.sinan/bin/sinan-land-squash' "$WORK/copy/skills/sinan-run/landing-squash.md" "mutation 228"; then
  sed -i.bak 's|\.sinan/bin/sinan-land-squash|git branch -D|g' "$WORK/copy/skills/sinan-run/landing-squash.md"
  rm -f "$WORK/copy/skills/sinan-run/landing-squash.md.bak"
  expect_fail "landing-squash.md stops naming .sinan/bin/sinan-land-squash" run_static
fi
}

# 229. sinan-land-squash must refuse invocation from inside a linked worktree.
mutant_254() {
fresh_copy
if require_target 'if git_dir != common_dir:' "$WORK/copy/bin/sinan-land-squash" "mutation 229"; then
  sed -i.bak 's#if git_dir != common_dir:#if False:#' "$WORK/copy/bin/sinan-land-squash"
  rm -f "$WORK/copy/bin/sinan-land-squash.bak"
  expect_fail "sinan-land-squash runs inside a linked worktree" run_land_squash
fi
}

# 230. sinan-land-squash must fetch upstream before proving the squash landed.
mutant_255() {
fresh_copy
if require_target 'fetch_proc = git_run(toplevel, "fetch", "--quiet", remote)' "$WORK/copy/bin/sinan-land-squash" "mutation 230"; then
  sed -i.bak 's#fetch_proc = git_run(toplevel, "fetch", "--quiet", remote)#fetch_proc = git_run(toplevel, "status", "--short")#' "$WORK/copy/bin/sinan-land-squash"
  rm -f "$WORK/copy/bin/sinan-land-squash.bak"
  expect_fail "sinan-land-squash skips git fetch before proving" run_land_squash
fi
}

# 231. sinan-land-squash must refuse an unproved branch rather than deleting it.
mutant_256() {
fresh_copy
if require_target 'proof, proved_sha = prove_squash(' "$WORK/copy/bin/sinan-land-squash" "mutation 231"; then
  sed -i.bak 's#proof, proved_sha = prove_squash(.*#proof, proved_sha = "skipped", None#' "$WORK/copy/bin/sinan-land-squash"
  rm -f "$WORK/copy/bin/sinan-land-squash.bak"
  expect_fail "sinan-land-squash deletes an unproved branch" run_land_squash
fi
}

# 232. Antigravity adapter must corroborate init.model against --model.
mutant_257() {
fresh_copy
if require_target 'reported_model != args\.model' "$WORK/copy/bin/sinan-agent-run" "mutation 232"; then
  sed -i.bak 's/reported_model != args\.model/False/' "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "Antigravity adapter ignores init.model mismatch" run_runner
fi
}

# 233. Antigravity adapter must corroborate init.agent against the requested role.
mutant_258() {
fresh_copy
disable bin/sinan-agent-run '    if reported_agent != role_name:' \
  && expect_fail "Antigravity adapter ignores init.agent mismatch" run_runner
}

# 234. Antigravity adapter must grant scoped command(*) permission via --settings.
mutant_259() {
fresh_copy
if require_target 'AGY_PERMISSION_SETTINGS,' "$WORK/copy/bin/sinan-agent-run" "mutation 234"; then
  sed -i.bak '/AGY_PERMISSION_SETTINGS,/d' "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "Antigravity adapter drops scoped command(*) permission settings" run_runner
fi
}

# 235. Antigravity definitions must not pin launch-time execution settings.
mutant_260() {
fresh_copy
disable bin/sinan_defs.py '        if forbidden in fields:' \
  && expect_fail "sinan_defs accepts pinned execution settings in an Antigravity agent" run_preflight
}

# 236. Antigravity bindings must refuse a model effort suffix conflicting with effort.
mutant_261() {
fresh_copy
disable bin/sinan_defs.py '            if lower_model.endswith(f"-{suffix}") and suffix != effort:' \
  && expect_fail "sinan_defs accepts conflicting Antigravity model effort suffix" run_preflight
}

# 237. Antigravity role contract must stay in sync with Claude and Codex.
mutant_262() {
fresh_copy
printf '\nDrifted Antigravity-only instruction.\n' >> "$WORK/copy/agents/agy/sinan-agent-reviewer/agent.md"
expect_fail "Antigravity reviewer contract drifts from Claude and Codex" run_static
}

# 238. sinan-land must refuse a --message-file that does not state MERGEABLE.
mutant_263() {
fresh_copy
if require_target 'if not verdict_is_mergeable(message_bytes):' "$WORK/copy/bin/sinan-land" "mutation 238"; then
  sed -i.bak 's/if not verdict_is_mergeable(message_bytes):/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land skips MERGEABLE verdict check on --message-file" run_land
fi
}

# 239. sinan-land --report must run sinan-report check before merging.
mutant_264() {
fresh_copy
if require_target 'if rep_proc.returncode != 0:' "$WORK/copy/bin/sinan-land" "mutation 239"; then
  sed -i.bak 's/if rep_proc.returncode != 0:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land --report skips pre-land report check" run_land
fi
}

# 240. sinan-land --report must run sinan-report provenance before merging.
mutant_265() {
fresh_copy
if require_target 'if prov_proc.returncode != 0:' "$WORK/copy/bin/sinan-land" "mutation 240"; then
  sed -i.bak 's/if prov_proc.returncode != 0:/if False:/' "$WORK/copy/bin/sinan-land"
  sed -i.bak 's/merge_trailers = prov_proc.stdout.decode("utf-8", "replace").strip()/merge_trailers = "Sinan-Orchestrator-Model: fake"/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land --report skips pre-land provenance check" run_land
fi
}

# 241. sinan-land --report must run sinan-verify citations before merging.
mutant_266() {
fresh_copy
if require_target 'if cite_proc.returncode != 0:' "$WORK/copy/bin/sinan-land" "mutation 241"; then
  sed -i.bak 's/if cite_proc.returncode != 0:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land --report skips pre-land citation check" run_land
fi
}

# 242. sinan-report check must refuse a report whose Status is still 'in progress'.
mutant_267() {
fresh_copy
disable bin/sinan-report '        if status_is_in_progress(committed):' \
  && expect_fail "sinan-report check accepts an in-progress report" run_report
}

# 243. sinan-run must pass --report to sinan-land.
mutant_268() {
fresh_copy
if require_target '--report <report-path>' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 243"; then
  sed -i.bak 's/--report <report-path>//g' "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run drops --report from sinan-land" run_static
fi
}

# 244. sinan-report provenance --trailers-only must fail closed on invalid commits.
mutant_269() {
fresh_copy
disable bin/sinan-report '        if problems:' \
  && expect_fail "sinan-report --trailers-only emits trailers on invalid commits" run_report
}

# 245. sinan-land must append Sinan-* actor trailers to the merge commit message.
mutant_270() {
fresh_copy
if require_target 'if merge_trailers:' "$WORK/copy/bin/sinan-land" "mutation 245"; then
  sed -i.bak 's/if merge_trailers:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land drops Sinan-* actor trailers from the merge commit" run_land
fi
}

# 246. sinan-land-squash must warn when a proven squash commit lacks Sinan-* actor trailers.
mutant_271() {
fresh_copy
disable bin/sinan-land-squash '            if missing_actor:' \
  && expect_fail "sinan-land-squash stays silent on a squash commit lacking actor trailers" run_land_squash
}

# 247. install.sh must support piped remote bootstrap when sibling dirs are absent.
mutant_272() {
fresh_copy
if require_target 'if \[\[ -z "\$SRC" \]\]; then' "$WORK/copy/install.sh" "mutation 247"; then
  sed -i.bak 's/if \[\[ -z "\$SRC" \]\]; then/if false; then/' "$WORK/copy/install.sh"
  rm -f "$WORK/copy/install.sh.bak"
  expect_fail "install.sh loses piped remote bootstrap"
fi
}

# 248. sinan-config refresh-models must filter hidden codex models.
mutant_273() {
fresh_copy
disable bin/sinan-config '            if entry.get("visibility", "list") != "list":' \
  && expect_fail "sinan-config refresh-models lists hidden codex models" run_config
}

# 249. sinan-config skill must document refresh-models.
mutant_274() {
fresh_copy
if require_target 'sinan-config refresh-models' "$WORK/copy/skills/sinan-config/SKILL.md" "mutation 249"; then
  sed -i.bak 's/sinan-config refresh-models/sinan-config get/g' "$WORK/copy/skills/sinan-config/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-config/SKILL.md.bak"
  expect_fail "sinan-config skill drops refresh-models" run_static
fi
}

# 250. S13: a Default branch binding written as origin/<name> must be refused
#      as not a branch name in sinan_defs (shared by preflight and land).
mutant_275() {
fresh_copy
disable bin/sinan_defs.py '    if value.startswith("origin/"):' \
  && expect_fail "sinan_defs accepts an origin/<name> Default branch binding" run_preflight
}

# 251. S7: a Default branch binding whose branch exists nowhere on the host
#      must be refused through sinan_defs (shared by preflight and land).
mutant_276() {
fresh_copy
disable bin/sinan_defs.py '            if not default_branch_exists(toplevel, bound):' \
  && expect_fail "sinan_defs accepts a bound Default branch that exists nowhere" run_preflight
}

# 252. S12: an origin/HEAD whose target ref does not exist on the host must
#      be refused through sinan_defs (shared by preflight and land).
mutant_277() {
fresh_copy
disable bin/sinan_defs.py '        if not target or not ref_exists(toplevel, origin_head):' \
  && expect_fail "sinan_defs accepts an origin/HEAD naming a deleted ref" run_preflight
}

# 253. an origin/HEAD pointing outside refs/remotes/origin/ must fail closed in
#      sinan_defs (even when the pointed-to local branch exists).
mutant_278() {
fresh_copy
disable bin/sinan_defs.py '        if not origin_head.startswith("refs/remotes/origin/"):' \
  && expect_fail "sinan_defs accepts an origin/HEAD outside refs/remotes/origin/" run_preflight
}

# 254. ref_exists() must check exact full refs with git show-ref --verify rather
#      than git rev-parse, or rev-parse expressions like trunk~0 falsely pass.
mutant_279() {
fresh_copy
if require_target '"show-ref", "--verify", "--quiet", "--", full_ref' "$WORK/copy/bin/sinan_defs.py" "mutation 254"; then
  sed -i.bak 's/"show-ref", "--verify", "--quiet", "--", full_ref/"rev-parse", "--verify", "--quiet", full_ref/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs validates refs with rev-parse instead of show-ref --verify" run_preflight
fi
}

# 255. default_branch_exists() must ask for refs/heads/<branch> or
#      refs/remotes/origin/<branch> explicitly — bare rev-parse lets a tag or
#      another remote's ref pass.
mutant_280() {
fresh_copy
if require_target 'if ref_exists(repo, f"refs/heads/{branch}"):' "$WORK/copy/bin/sinan_defs.py" "mutation 255"; then
  sed -i.bak 's/if ref_exists(repo, f"refs\/heads\/{branch}"):/if git_run(repo, "rev-parse", "--verify", "--quiet", branch).returncode == 0:/' \
    "$WORK/copy/bin/sinan_defs.py"
  rm -f "$WORK/copy/bin/sinan_defs.py.bak"
  expect_fail "sinan_defs checks bare rev-parse instead of explicit branch refs" run_preflight
fi
}

# 256. workspace-write Codex builders need --add-dir for git metadata (linked-worktree commits).
mutant_281() {
fresh_copy
if require_target 'if args\.role == "builder" and args\.sandbox == "workspace-write"' "$WORK/copy/bin/sinan-agent-run" "mutation 256"; then
  sed -i.bak 's/if args\.role == "builder" and args\.sandbox == "workspace-write"/if False/' \
    "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "sinan-agent-run omits --add-dir for workspace-write Codex builder" run_runner
fi
}

# 257. --sandbox applies only to the Codex adapter in sinan-agent-run.
mutant_282() {
fresh_copy
disable bin/sinan-agent-run '    if args.runtime != "codex" and args.sandbox is not None:' \
  && expect_fail "sinan-agent-run accepts --sandbox on non-Codex runtimes" run_runner
}

# 258. an explicit --sandbox must override the role default in resolve_codex_sandbox.
mutant_283() {
fresh_copy
disable bin/sinan_defs.py '    if explicit is not None:' \
  && expect_fail "sinan_defs.resolve_codex_sandbox ignores explicit --sandbox override" run_preflight
}

# 259. Codex reviewers must not receive builder git --add-dir grants.
mutant_284() {
fresh_copy
if require_target 'if args\.role == "builder" and args\.sandbox == "workspace-write"' "$WORK/copy/bin/sinan-agent-run" "mutation 259"; then
  sed -i.bak 's/if args\.role == "builder" and args\.sandbox == "workspace-write"/if args.sandbox == "workspace-write"/' \
    "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "sinan-agent-run grants git --add-dir to Codex reviewer" run_runner
fi
}

# 260. sinan-report round --base must advance a stale pre-sync base past synced
#      default-branch commits so mid-run imports stay excluded from cumulative delta.
mutant_285() {
fresh_copy
if require_target '    candidates = list(dict\.fromkeys(\[base, \*sync_bases\]))' "$WORK/copy/bin/sinan-report" "mutation 260"; then
  sed -i.bak 's/    candidates = list(dict\.fromkeys(\[base, \*sync_bases\]))/    candidates = [base]/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report --base leaks synced default-branch imports on a stale base" run_report
fi
}

# 261. sinan-report round --base must preserve an explicit stacked-branch base
#      rather than rewinding it to merge-base(default, until).
mutant_286() {
fresh_copy
if require_target '    candidates = list(dict\.fromkeys(\[base, \*sync_bases\]))' "$WORK/copy/bin/sinan-report" "mutation 261"; then
  sed -i.bak 's/    candidates = list(dict\.fromkeys(\[base, \*sync_bases\]))/    candidates = sync_bases/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report --base rewinds a stacked-branch base to default-branch" run_report
fi
}

# 262. sinan-report round must format binary-only files as '  binary  <path>'
#      rather than +0/-0 so binary churn stays distinguishable and distinct from widening.
mutant_287() {
fresh_copy
disable bin/sinan-report '    if is_binary and ins == 0 and dels == 0:' \
  && expect_fail "sinan-report round formats binary-only paths as +0/-0 instead of binary" run_report
}

# 263. sinan-report round must sort per-file deltas by descending (ins + del)
#      then path so the heaviest files surface first.
mutant_288() {
fresh_copy
if require_target 'rendered\.sort(key=lambda item: (-(item\[2\]\[0\] + item\[2\]\[1\]), item\[0\], item\[1\]))' \
     "$WORK/copy/bin/sinan-report" "mutation 263"; then
  sed -i.bak 's/rendered\.sort(key=lambda item: (-(item\[2\]\[0\] + item\[2\]\[1\]), item\[0\], item\[1\]))/rendered.sort(key=lambda item: item[0])/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report round stops sorting per-file deltas by descending churn" run_report
fi
}

# 264. sinan-run §3.5 must stop and escalate on mechanism/trust-boundary pivots
#      rather than dispatching another fixer round (design decision 29).
mutant_289() {
fresh_copy
if require_target '\*\*stop and escalate to the user\*\*' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 264"; then
  sed -i.bak 's/\*\*stop and escalate to the user\*\*/dispatch another fixer round/' \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run §3.5 loses its mechanism/trust-boundary stop-loss escalation" run_static
fi
}

# 265. run-report.md must pass --base <merge-base> inside its sinan-report round
#      command invocation block (not prose alone) so cumulative per-file deltas
#      inform §3.5/§4 stop-loss checks.
mutant_290() {
fresh_copy
if require_target '^  --base <merge-base> \\$' "$WORK/copy/skills/sinan-run/run-report.md" "mutation 265"; then
  sed -i.bak '/^  --base <merge-base> \\$/d' "$WORK/copy/skills/sinan-run/run-report.md"
  rm -f "$WORK/copy/skills/sinan-run/run-report.md.bak"
  expect_fail "run-report.md drops --base <merge-base> from its sinan-report round command block" run_static
fi
}

# 266. sinan-run-batch §5 must enforce sinan-run §3.5's mechanism/trust-boundary
#      stop-loss as a hard precondition before granting rounds 4-6.
mutant_291() {
fresh_copy
if require_target '\*Mechanism/trust-boundary stop-loss (`sinan-run` §3\.5):\*' \
     "$WORK/copy/skills/sinan-run-batch/SKILL.md" "mutation 266"; then
  sed -i.bak 's/\*Mechanism\/trust-boundary stop-loss (`sinan-run` §3\.5):\*/\*Optional advisory note:\*/' \
    "$WORK/copy/skills/sinan-run-batch/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run-batch/SKILL.md.bak"
  expect_fail "sinan-run-batch §5 loses its mechanism/trust-boundary stop-loss precondition" run_static
fi
}

# 267. all three builder definitions must instruct builders to report mechanism/
#      trust-boundary pivots instead of silently building heavier machinery.
mutant_292() {
fresh_copy
for f in agents/claude/sinan-agent-builder.md \
         agents/codex/sinan_agent_builder.toml \
         agents/agy/sinan-agent-builder/agent.md; do
  if require_target 'stop and report the trade-off to the orchestrator instead of silently building it\.' \
       "$WORK/copy/$f" "mutation 267"; then
    sed -i.bak 's/stop and report the trade-off to the orchestrator instead of silently building it\./build the heavier mechanism directly./' \
      "$WORK/copy/$f"
    rm -f "$WORK/copy/$f.bak"
  fi
done
expect_fail "the builder contracts lose the mechanism/trust-boundary stop-and-report rule" run_static
}

# 268. sinan-report round --base must refuse any --base that is not an ancestor
#      of --to so historical replay never inverts future commits as deletions.
mutant_293() {
fresh_copy
disable bin/sinan-report '    if not is_ancestor(repo, base, until):' \
  && expect_fail "sinan-report --base accepts a non-ancestor base ref" run_report
}

# 269. sinan-report round --base must combine incomparable local+remote bases
#      via merge-tree rather than falling back to local base and charging
#      imported upstream commits to the task.
mutant_294() {
fresh_copy
if require_target '    if len(maximal) == 1:' "$WORK/copy/bin/sinan-report" "mutation 269"; then
  sed -i.bak 's/    if len(maximal) == 1:/    if len(maximal) >= 1:/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report --base falls back to local base on divergent local+remote sync" run_report
fi
}

# 270. sinan-report round must keep rename-aware numstat accounting rather than
#      passing --no-renames and inflating renames into full delete+add churn.
mutant_295() {
fresh_copy
if require_target '"log", "--no-merges", "--numstat", "-z"' "$WORK/copy/bin/sinan-report" "mutation 270"; then
  sed -i.bak 's/"log", "--no-merges", "--numstat", "-z"/"log", "--no-merges", "--numstat", "--no-renames", "-z"/' \
    "$WORK/copy/bin/sinan-report"
  rm -f "$WORK/copy/bin/sinan-report.bak"
  expect_fail "sinan-report round drops rename-aware numstat accounting" run_report
fi
}

# 271. sinan-run §3.6 must give §3.5's mechanism/trust-boundary stop-loss
#      first-fit precedence over Clean pass and automatic defense-only passes.
mutant_296() {
fresh_copy
if require_target "stop immediately and take §4's stop-loss escalation" "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 271"; then
  sed -i.bak "s/stop immediately and take §4's stop-loss escalation/evaluate items 1-5 normally/" \
    "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run §3.6 loses first-fit stop-loss precedence over Clean pass and defense-only continuation" run_static
fi
}

# 272. bound_auto_land must fail closed on invalid Auto-land values instead of
#      returning None and silently falling through to the default.
mutant_297() {
fresh_copy
disable bin/sinan_defs.py '    if value not in AUTO_LAND_VALUES:' \
  && expect_fail "sinan_defs.bound_auto_land accepts invalid Auto-land values" run_preflight
}

# 273. sinan-preflight must refuse --pr --land (Publication: pr stays user-approved).
mutant_298() {
fresh_copy
disable bin/sinan-preflight '        if flag == "on":' \
  && expect_fail "sinan-preflight allows --pr --land" run_preflight
}

# 274. sinan-preflight must give --land / --no-land CLI flags precedence over
#      the Auto-land binding in .sinan/bindings.md.
mutant_299() {
fresh_copy
if require_target '^    if flag == "on":$' "$WORK/copy/bin/sinan-preflight" "mutation 274"; then
  sed -i.bak 's/^    if flag == "on":$/    if flag == "on" and bound is None:/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight lets Auto-land binding override --land" run_preflight
fi
}

# 275. sinan-config unset must remove optional setting lines from .sinan/bindings.md.
mutant_300() {
fresh_copy
disable bin/sinan-config '        if key in unset_settings:' \
  && expect_fail "sinan-config unset leaves optional setting lines in bindings.md" run_config
}

# 276. sinan-setup's bindings template must keep the Auto-land line.
mutant_301() {
fresh_copy
if require_target '^- \*\*Auto-land:\*\* <on \| off>$' "$WORK/copy/skills/sinan-setup/SKILL.md" "mutation 276"; then
  sed -i.bak '/^- \*\*Auto-land:\*\* <on | off>$/d' "$WORK/copy/skills/sinan-setup/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-setup/SKILL.md.bak"
  expect_fail "sinan-setup template drops the Auto-land line" run_static
fi
}

# 277. sinan-config skill must document unsetting auto-land.
mutant_302() {
fresh_copy
if require_target 'sinan-config unset auto-land' "$WORK/copy/skills/sinan-config/SKILL.md" "mutation 277"; then
  sed -i.bak 's/sinan-config unset auto-land/sinan-config get/g' "$WORK/copy/skills/sinan-config/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-config/SKILL.md.bak"
  expect_fail "sinan-config skill drops unset auto-land" run_static
fi
}

# 278. sinan_defs._parse_timeout must reject zero and non-finite Timeout values.
mutant_303() {
fresh_copy
disable bin/sinan_defs.py '    if not math.isfinite(seconds) or seconds <= 0:' \
  && expect_fail "sinan_defs._parse_timeout accepts zero or non-finite Timeout values" run_preflight
}

# 279. sinan_defs._parse_rounds must reject inverted Rounds caps (soft > hard).
mutant_304() {
fresh_copy
disable bin/sinan_defs.py '    if soft > hard:' \
  && expect_fail "sinan_defs._parse_rounds accepts inverted Rounds caps (soft > hard)" run_preflight
}

# 280. sinan-preflight must emit the resolved Timeout on adapter launch lines.
mutant_305() {
fresh_copy
if require_target 'parts\.append(f"--timeout-seconds {format_timeout(timeout)}")' "$WORK/copy/bin/sinan-preflight" "mutation 280"; then
  sed -i.bak 's/parts\.append(f"--timeout-seconds {format_timeout(timeout)}")/parts.append(f"--timeout-seconds {format_timeout(ADAPTER_TIMEOUT_SECONDS)}")/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight ignores bound Timeout on adapter launch lines" run_preflight
fi
}

# 281. sinan-preflight must validate and surface bound Rounds.
mutant_306() {
fresh_copy
if require_target '^    rounds_bound = bound_rounds(bindings)$' "$WORK/copy/bin/sinan-preflight" "mutation 281"; then
  sed -i.bak 's/^    rounds_bound = bound_rounds(bindings)$/    rounds_bound = None/' \
    "$WORK/copy/bin/sinan-preflight"
  rm -f "$WORK/copy/bin/sinan-preflight.bak"
  expect_fail "sinan-preflight ignores bound Rounds" run_preflight
fi
}

# 282. sinan-setup's bindings template must keep the Timeout line.
mutant_307() {
fresh_copy
if require_target '^- \*\*Timeout:\*\* `<seconds>`$' "$WORK/copy/skills/sinan-setup/SKILL.md" "mutation 282"; then
  sed -i.bak '/^- \*\*Timeout:\*\* `<seconds>`$/d' "$WORK/copy/skills/sinan-setup/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-setup/SKILL.md.bak"
  expect_fail "sinan-setup template drops the Timeout line" run_static
fi
}

# 283. sinan-config skill must document setting rounds.
mutant_308() {
fresh_copy
if require_target 'sinan-config set rounds 2/4' "$WORK/copy/skills/sinan-config/SKILL.md" "mutation 283"; then
  sed -i.bak 's/sinan-config set rounds 2\/4/sinan-config get/g' "$WORK/copy/skills/sinan-config/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-config/SKILL.md.bak"
  expect_fail "sinan-config skill drops set rounds" run_static
fi
}

# 284. sinan_defs._parse_timeout must reject decimal Timeout values above ADAPTER_MAX_TIMEOUT_SECONDS (even when float64 rounds down).
mutant_309() {
fresh_copy
disable bin/sinan_defs.py '    if dec > decimal.Decimal(int(ADAPTER_MAX_TIMEOUT_SECONDS)):' \
  && expect_fail "sinan_defs._parse_timeout accepts decimal Timeout values above ADAPTER_MAX_TIMEOUT_SECONDS" run_preflight
}

# 285. sinan-agent-run must validate --timeout-seconds through sinan_defs.validate_timeout before spawning.
mutant_310() {
fresh_copy
if require_target 'args\.timeout_seconds = validate_timeout(args\.timeout_seconds)' "$WORK/copy/bin/sinan-agent-run" "mutation 285"; then
  sed -i.bak 's/args\.timeout_seconds = validate_timeout(args\.timeout_seconds)/args.timeout_seconds = float(args.timeout_seconds)/' "$WORK/copy/bin/sinan-agent-run"
  rm -f "$WORK/copy/bin/sinan-agent-run.bak"
  expect_fail "sinan-agent-run bypasses validate_timeout on --timeout-seconds" run_runner
fi
}

# 286. sinan-agent-run run_child BaseException cleanup must terminate the whole process group, not only the leader.
mutant_311() {
fresh_copy
if require_target '^    except BaseException:$' "$WORK/copy/bin/sinan-agent-run" "mutation 286"; then
  python3 - "$WORK/copy/bin/sinan-agent-run" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
old = "    except BaseException:\n        terminate_process_group(process)\n"
new = "    except BaseException:\n        process.kill()\n"
if old not in src:
    raise SystemExit("mutation 286 target block missing")
open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
PY
  expect_fail "sinan-agent-run BaseException handler kills only the leader instead of the process group" run_runner
fi
}

# 287. sinan-config set must not let argparse hijack dash-prefixed values (e.g. rounds -1/6).
mutant_312() {
fresh_copy
if require_target 'set_command\.add_argument("changes", nargs=argparse\.REMAINDER)' "$WORK/copy/bin/sinan-config" "mutation 287"; then
  sed -i.bak 's/nargs=argparse\.REMAINDER/nargs="+"/' "$WORK/copy/bin/sinan-config"
  rm -f "$WORK/copy/bin/sinan-config.bak"
  expect_fail "sinan-config set lets argparse consume dash-prefixed setting values" run_config
fi
}

# 288. sinan-verify tree-match --ignore-dir must reject glob metacharacters with exit 2.
mutant_313() {
fresh_copy
if require_target 'if GLOB_META_RE\.search(raw) is not None:' "$WORK/copy/bin/sinan-verify" "mutation 288"; then
  sed -i.bak 's#if GLOB_META_RE\.search(raw) is not None:#if False:#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir allows glob metacharacters" run_verify
fi
}

# 289. sinan-verify tree-match --ignore-dir must verify expected-tree resolves to the exact tree object.
mutant_314() {
fresh_copy
if require_target 'if expected_tree != expected:' "$WORK/copy/bin/sinan-verify" "mutation 289"; then
  sed -i.bak 's#if expected_tree != expected:#if False:#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir skips expected tree object verification" run_verify
fi
}

# 290. sinan-verify tree-match --ignore-dir must pass --no-textconv to git diff.
mutant_315() {
fresh_copy
if require_target '"--no-textconv",' "$WORK/copy/bin/sinan-verify" "mutation 290"; then
  sed -i.bak '/"--no-textconv",/d' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir drops --no-textconv" run_verify
fi
}

# 291. sinan-verify tree-match --ignore-dir must enforce --ignore-submodules=none.
mutant_316() {
fresh_copy
if require_target '"--ignore-submodules=none",' "$WORK/copy/bin/sinan-verify" "mutation 291"; then
  sed -i.bak '/"--ignore-submodules=none",/d' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir drops --ignore-submodules=none" run_verify
fi
}

# 292. sinan-verify tree-match --ignore-dir must fail closed when a non-tree entry (e.g. gitlink) differs at an ignored path.
mutant_317() {
fresh_copy
if require_target 'if not (exp_is_dir and act_is_dir) and exp_entry != act_entry:' "$WORK/copy/bin/sinan-verify" "mutation 292"; then
  sed -i.bak 's#if not (exp_is_dir and act_is_dir) and exp_entry != act_entry:#if False:#' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir allows non-tree gitlink replacement at ignored path" run_verify
fi
}

# 293. sinan-run §3.2 must reject builder self-reports and require tree-match --ignore-dir for verdict reuse.
mutant_318() {
fresh_copy
if require_target '(never a builder self-report)' "$WORK/copy/skills/sinan-run/SKILL.md" "mutation 293"; then
  sed -i.bak 's/(never a builder self-report)/(or a builder self-report)/' "$WORK/copy/skills/sinan-run/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-run/SKILL.md.bak"
  expect_fail "sinan-run §3.2 allows builder self-reports for verdict reuse" run_static
fi
}

# 294. sinan-todo-close step 1 must require auditable Resolution evidence when reusing a certified verdict.
mutant_319() {
fresh_copy
if require_target 'must record the exact command, exit 0, the certified commit/tree SHA' "$WORK/copy/skills/sinan-todo-close/SKILL.md" "mutation 294"; then
  sed -i.bak 's/must record the exact command, exit 0, the certified commit\/tree SHA/may summarize that the gate passed/' "$WORK/copy/skills/sinan-todo-close/SKILL.md"
  rm -f "$WORK/copy/skills/sinan-todo-close/SKILL.md.bak"
  expect_fail "sinan-todo-close drops auditable Resolution evidence for certified verdict reuse" run_static
fi
}

# 295. sinan-verify tree-match --ignore-dir must disable external diff drivers (--no-ext-diff).
mutant_320() {
fresh_copy
if require_target '"--no-ext-diff",' "$WORK/copy/bin/sinan-verify" "mutation 295"; then
  python3 - "$WORK/copy/bin/sinan-verify" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
old = '        "--no-textconv",\n        "--no-ext-diff",\n'
new = '        "--no-textconv",\n'
if old not in src:
    raise SystemExit("mutation 295 target block missing")
open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
PY
  expect_fail "sinan-verify tree-match --ignore-dir drops --no-ext-diff" run_verify
fi
}

# 296. sinan-verify tree-match --ignore-dir must pass --no-relative so diff.relative=true cannot hide root edits.
mutant_321() {
fresh_copy
if require_target '"--no-relative",' "$WORK/copy/bin/sinan-verify" "mutation 296"; then
  sed -i.bak '/"--no-relative",/d' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir drops --no-relative" run_verify
fi
}

# 297. sinan-verify tree-match --ignore-dir must pass --no-renames to git diff.
mutant_322() {
fresh_copy
if require_target '"--no-renames",' "$WORK/copy/bin/sinan-verify" "mutation 297"; then
  sed -i.bak '/"--no-renames",/d' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir drops --no-renames" run_verify
fi
}

# 298. sinan-verify git_raw must strip inherited Git pathspec env vars.
mutant_323() {
fresh_copy
if require_target 'for var in GIT_PATHSPEC_ENV_VARS:' "$WORK/copy/bin/sinan-verify" "mutation 298"; then
  sed -i.bak 's/for var in GIT_PATHSPEC_ENV_VARS:/for var in ():/' "$WORK/copy/bin/sinan-verify"
  rm -f "$WORK/copy/bin/sinan-verify.bak"
  expect_fail "sinan-verify tree-match --ignore-dir inherits Git pathspec env vars" run_verify
fi
}

# 299. sinan-land must refuse when post-fetch upstream drifts outside --ignore-dir.
mutant_324() {
fresh_copy
if require_target 'if expected_default_tree:' "$WORK/copy/bin/sinan-land" "mutation 299"; then
  sed -i.bak 's/if expected_default_tree:/if False:/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land ignores post-fetch default-tree drift refusal" run_land
fi
}

# 300. A branch and tag can have the same name and different tips.
mutant_325() {
fresh_copy
if require_target 'merge_args, branch_tip_validated)' "$WORK/copy/bin/sinan-land" "mutation 300"; then
  sed -i.bak 's/merge_args, branch_tip_validated)/merge_args, branch)/' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land merges an ambiguous short name" run_land
fi
}

# 301. Matching inputs alone do not certify a different merge result.
mutant_326() {
fresh_copy
if require_target 'verify_tree(toplevel, sinan_verify, certified, predicted_tree,' "$WORK/copy/bin/sinan-land" "mutation 301"; then
  sed -i.bak '/verify_tree(toplevel, sinan_verify, certified, predicted_tree,/d' "$WORK/copy/bin/sinan-land"
  rm -f "$WORK/copy/bin/sinan-land.bak"
  expect_fail "sinan-land skips prospective merge verification" run_land
fi
}

# --- the dispatch list -------------------------------------------------------
#
# File order, and the order of every line of output and of the DIFFERENTIAL=1
# record. It is deliberately not derived from the # N. labels: those repeat
# (44-52 twice), skip (15, 129-131) and run out of order (57->60...64->58).
MUTANTS=(
  mutant_001 mutant_002 mutant_003 mutant_004 mutant_005 mutant_006
  mutant_007 mutant_008 mutant_009 mutant_010 mutant_011 mutant_012
  mutant_013 mutant_014 mutant_015 mutant_016 mutant_017 mutant_018
  mutant_019 mutant_020 mutant_021 mutant_022 mutant_023
  mutant_026 mutant_027 mutant_028 mutant_029 mutant_030
  mutant_031 mutant_033 mutant_034 mutant_035 mutant_036
  mutant_037 mutant_038 mutant_039 mutant_042
  mutant_043 mutant_044 mutant_045 mutant_046 mutant_048
  mutant_049 mutant_050 mutant_051 mutant_052 mutant_053 mutant_054
  mutant_055 mutant_056 mutant_057 mutant_058 mutant_059 mutant_060
  mutant_061 mutant_062 mutant_063 mutant_064 mutant_065 mutant_066
  mutant_067 mutant_068 mutant_069 mutant_070 mutant_071 mutant_072
  mutant_073 mutant_074 mutant_075 mutant_076 mutant_077 mutant_078
  mutant_079 mutant_080 mutant_081 mutant_082 mutant_083 mutant_084
  mutant_085 mutant_086 mutant_087 mutant_088 mutant_089 mutant_090
  mutant_091 mutant_092 mutant_093 mutant_095 mutant_096
  mutant_097 mutant_098 mutant_099 mutant_100 mutant_101 mutant_102
  mutant_103 mutant_104 mutant_105 mutant_106 mutant_107 mutant_108
  mutant_109 mutant_110 mutant_111 mutant_112
  mutant_118 mutant_119 mutant_120
  mutant_121 mutant_122 mutant_123 mutant_124 mutant_125 mutant_126
  mutant_127 mutant_128 mutant_129 mutant_130 mutant_131 mutant_132
  mutant_133 mutant_134 mutant_135 mutant_136 mutant_137
  mutant_139 mutant_140 mutant_141 mutant_142 mutant_143 mutant_144
  mutant_145 mutant_146 mutant_147 mutant_148 mutant_149 mutant_150
  mutant_151 mutant_152 mutant_153 mutant_154 mutant_155 mutant_156
  mutant_157 mutant_158 mutant_159 mutant_160 mutant_161 mutant_162
  mutant_163 mutant_164 mutant_165 mutant_166 mutant_167 mutant_168
  mutant_169 mutant_170 mutant_171 mutant_172 mutant_173 mutant_174
  mutant_175 mutant_177 mutant_178 mutant_179 mutant_180
  mutant_181 mutant_182 mutant_183 mutant_184 mutant_185 mutant_186
  mutant_187 mutant_188 mutant_189 mutant_190
  mutant_191 mutant_192 mutant_193 mutant_194
  mutant_195 mutant_196 mutant_197 mutant_198 mutant_199 mutant_200
  mutant_201 mutant_202 mutant_203 mutant_204 mutant_205 mutant_206
  mutant_207 mutant_208 mutant_209 mutant_210 mutant_211 mutant_212
  mutant_213 mutant_214 mutant_215 mutant_216 mutant_217
  mutant_219 mutant_220 mutant_221 mutant_222 mutant_223 mutant_224
  mutant_225 mutant_226 mutant_227 mutant_228 mutant_229 mutant_230
  mutant_231 mutant_232 mutant_233 mutant_234 mutant_235 mutant_236
  mutant_237 mutant_238 mutant_239 mutant_240 mutant_241 mutant_242
  mutant_243 mutant_244 mutant_245 mutant_246 mutant_247 mutant_248
  mutant_249 mutant_250 mutant_251 mutant_252 mutant_253 mutant_254
  mutant_255 mutant_256 mutant_257 mutant_258 mutant_259 mutant_260
  mutant_261 mutant_262 mutant_263 mutant_264 mutant_265 mutant_266
  mutant_267 mutant_268 mutant_269 mutant_270 mutant_271 mutant_272
  mutant_273 mutant_274 mutant_275 mutant_276 mutant_277 mutant_278
  mutant_279 mutant_280 mutant_281 mutant_282 mutant_283 mutant_284
  mutant_285 mutant_286 mutant_287 mutant_288 mutant_289 mutant_290
  mutant_291 mutant_292 mutant_293 mutant_294 mutant_295 mutant_296
  mutant_297 mutant_298 mutant_299 mutant_300 mutant_301 mutant_302
  mutant_303 mutant_304 mutant_305 mutant_306 mutant_307 mutant_308
  mutant_309 mutant_310 mutant_311 mutant_312
  mutant_313 mutant_314 mutant_315 mutant_316 mutant_317 mutant_318 mutant_319
  mutant_320 mutant_321 mutant_322 mutant_323 mutant_324 mutant_325 mutant_326
)

# --- the child: one mutant, one process --------------------------------------
if [[ -n "$MUTANT" ]]; then
  if [[ ! "$MUTANT" =~ ^[0-9]+$ ]] || (( MUTANT < 1 || MUTANT > ${#MUTANTS[@]} )); then
    printf 'mutation: %s is not a mutant index\n' "$MUTANT" >&2
    exit 2
  fi
  # One tree per run: the child's $WORK nests under the parent's, so a
  # hard-killed run leaves the single directory the serial harness left rather
  # than one per slot, and the parent's own `rm -rf "$WORK"` covers every
  # slot's copy. $OUTDIR is the parent's "$WORK/out", so its dirname is the
  # parent's $WORK — the one value the parent already hands every child. The
  # basename stays sinan-mutation.<pid>, so failed_checks's greedy path
  # redaction still folds it to <tmp>/sinan-mutation and the record is
  # byte-identical (iteration 1 review, M5). Every $WORK/copy reference in
  # every block is untouched.
  WORK="$(dirname "$OUTDIR")/sinan-mutation.$$"
  mkdir -p "$WORK"
  # Nest each suite's own fixtures under its slot as well. A hard kill
  # then leaves just the parent's tree. failed_checks redacts nested paths.
  export TMPDIR="$WORK"
  # Only a slot that recorded is judged, and the fourth field of the record is
  # how it left: 0 the mutant ran to the end, >128 a signal reached the slot,
  # anything else a shell error inside the block. The EXIT trap is what makes
  # the last two record rather than vanish — measured on Linux, bash runs it
  # on a `set -u` death (status 1) and on SIGTERM (143); only SIGKILL leaves
  # nothing, and nothing at all is what the parent reports as not judged.
  #
  # The mutant function's own exit status is deliberately not that field: the
  # serial script never consulted a block's status either, and several blocks
  # legitimately end 1 on the `[[ $VERBOSE == -v ]] && printf` idiom. What
  # counts is what expect_fail put in the counters.
  how=1; last=0
  child_record() {
    printf '%d %d %d %d\n' "$pass" "$fail" "$blocks" "$how" > "$OUTDIR/$MUTANT.res"
  }
  trap 'last=$?; (( how > 128 )) || how=$last; child_record; rm -rf "$WORK"' EXIT
  # $? on a signal-triggered EXIT is the status of whatever ran last, not the
  # signal, so the signal has to name itself.
  trap 'how=130; exit 130' INT
  trap 'how=143; exit 143' TERM HUP
  # A dispatch that does not name a function is a harness defect, not a clean
  # slot: without this, `set -u` and no `set -e` let a 127 fall through to the
  # `how=0` below and a slot that never ran records as judged (iteration 1
  # review, M1). The parent's list assertion catches the same defect earlier;
  # this is the child's half, so no dispatch path can reach a clean record
  # without invoking its block.
  if ! declare -F "${MUTANTS[$((MUTANT - 1))]}" >/dev/null; then
    printf 'mutation: %s is not a defined mutant function\n' \
      "${MUTANTS[$((MUTANT - 1))]}" >&2
    how=127; exit 127
  fi
  # stdout is the record, so it goes to the file; stderr is not.
  "${MUTANTS[$((MUTANT - 1))]}" > "$OUTDIR/$MUTANT.out"
  how=0
  trap 'child_record; rm -rf "$WORK"' EXIT
  exit 0
fi

# --- the parent: the dispatch list is the mutants ------------------------------
#
# On the serial script, writing a block was running it. Under dispatch the list
# is a second place the truth lives, and the two can drift in either direction
# without a single check noticing: a block deleted from the list is silently
# never run, and a mistyped name dispatches nothing — the child's `set -u`
# without `-e` discarded the 127 and recorded a clean slot, so both read as a
# green run (iteration 1 review, M1). Assert them equal before any slot is
# dispatched. This is a harness defect, so it exits 1 rather than the >128 the
# gate reads as ABORTED: nothing about it is a scheduler event.
defined_mutants="$(declare -F | sed -n 's/^declare -f \(mutant_[0-9A-Za-z_]*\)$/\1/p' | LC_ALL=C sort)"
listed_mutants="$(printf '%s\n' "${MUTANTS[@]}" | LC_ALL=C sort)"
# Duplicates first: the comparison below sees a repeated name as one the list
# has and no function defines, which is true but names the wrong defect.
if (( ${#MUTANTS[@]} != $(printf '%s\n' "${MUTANTS[@]}" | LC_ALL=C sort -u | wc -l) )); then
  printf 'mutation: MUTANTS lists the same function twice — harness defect\n' >&2
  printf '%s\n' "$listed_mutants" | LC_ALL=C uniq -d | sed 's/^/  listed twice: /' >&2
  exit 1
fi
if [[ "$defined_mutants" != "$listed_mutants" ]]; then
  printf 'mutation: the dispatch list and the defined mutant functions differ\n' >&2
  LC_ALL=C comm -23 <(printf '%s\n' "$defined_mutants") <(printf '%s\n' "$listed_mutants") \
    | sed 's/^/  defined but not in MUTANTS: /' >&2
  LC_ALL=C comm -13 <(printf '%s\n' "$defined_mutants") <(printf '%s\n' "$listed_mutants") \
    | sed 's/^/  in MUTANTS but not defined: /' >&2
  printf 'mutation: harness defect — fix the list, this is not a verdict on the tree\n' >&2
  exit 1
fi

# --- the parent: baselines, then the slots -----------------------------------
mkdir -p "$WORK/out"
parent_prologue

# xargs -P reaps whichever slot finishes; plain `wait` would head-of-line
# block on the slowest mutant, and the single-job form that would not is bash
# 4. The </dev/null is inside the child, not on the pipeline — on the pipeline
# it would close xargs's own input list — because BSD xargs does not promise
# the child a stdin detached from that list. (-n and -I are mutually
# exclusive; -I already dispatches one argument per child.)
seq 1 "${#MUTANTS[@]}" \
  | xargs -P "$JOBS" -I{} \
      bash -c 'exec bash "$0" --mutant "$1" "$2" "$3" </dev/null' \
        "$SELF" {} "$WORK/out" "$VERBOSE"
# xargs's own status is not the verdict: GNU xargs exits 125 the moment one
# child dies by a signal, and stops dispatching, so the tail is unrecorded too.
# The reduction below is what decides, and an unrecorded mutant is not a kill.

# Replay in list order, so the record does not vary with slot count.
unjudged=0
unjudged_names=""
child_error=0
child_error_names=""
i=1
while (( i <= ${#MUTANTS[@]} )); do
  [[ -f "$WORK/out/$i.out" ]] && cat "$WORK/out/$i.out"
  if [[ -f "$WORK/out/$i.res" ]] && read -r p f b how < "$WORK/out/$i.res" \
     && (( how <= 128 )); then
    if (( how == 0 )); then
      pass=$((pass + p)); fail=$((fail + f)); blocks=$((blocks + b))
    else
      # A shell error inside the block. The serial script died on it outright;
      # here the slot's counters are partial — it stopped somewhere in the
      # middle — so summing them prints a count for work that did not happen.
      # Name it instead, the way the unjudged path does (iteration 1 review,
      # M2): the harness's own failures surface at the summary, never only as
      # one stderr line inline.
      child_error=$((child_error + 1))
      child_error_names="$child_error_names ${MUTANTS[$((i - 1))]}($how)"
    fi
  else
    # no record at all, or a record saying a signal reached the slot: neither
    # a kill nor a survival
    unjudged=$((unjudged + 1))
    unjudged_names="$unjudged_names ${MUTANTS[$((i - 1))]}"
  fi
  i=$((i + 1))
done

printf '\n%sSummary%s\n' "$B" "$B0"
if [[ -n "$DIFFERENTIAL" ]]; then
  printf '  %d scoping verdicts above, %d flagged\n' "$blocks" "$fail"
  printf "  (mutant 84's synced-copy baseline also passes, outside differential mode:\n"
  printf '   a positive control, not a scoping, so it prints no verdict block)\n'
else
  printf '  %d killed, %d survived\n' "$pass" "$fail"
fi
if (( child_error > 0 )); then
  # Not a kill, not a survival, and not a scheduler event either: the block
  # hit a shell error partway through, so its counters are excluded from the
  # figures above and the run is a harness defect, exit 1.
  printf '  \033[31m%d died mid-block\033[0m — a shell error in the block, counters excluded:\n' \
    "$child_error"
  printf '  %s\n' "$child_error_names"
fi
if (( unjudged > 0 )); then
  # Neither a kill nor a survival: the slot died before it recorded. Exiting
  # >128 is what makes tests/gate.sh's `st > 128` branch stamp ABORTED — a
  # scheduler event is not a verdict on a commit.
  printf '  \033[33m%d not judged\033[0m — the slot was killed before it recorded:\n' \
    "$unjudged"
  printf '   %s\n' "$unjudged_names"
  echo
  exit 143
fi
[[ "$VERBOSE" != "-v" ]] && printf '  (run with -v to see every kill)\n'
echo
# A slot whose record says it died mid-block hit a shell error there — a
# harness defect, which the serial script would have died on. It is named in
# the summary above and its partial counters were never summed in.
(( child_error == 0 )) || exit 1
(( fail == 0 )) || exit 1
