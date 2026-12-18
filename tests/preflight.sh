#!/usr/bin/env bash
# Offline contract tests for bin/sinan-preflight using fake claude/codex/gh
# executables and a throwaway host with a local bare origin. Every mechanical
# check the script owns is exercised in both directions: the passing shape,
# and the failure it must name.

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-preflight.$$"
HOST="$WORK/host"
ORIGIN="$WORK/origin.git"
ORIGIN_URL="https://github.com/acme/host.git"
NOWHERE_URL="https://github.com/acme/nowhere.git"
FAKE_BIN="$WORK/fake-bin"
LOG="$WORK/log"
PREFLIGHT="$SRC/bin/sinan-preflight"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok() { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

# --- fixture -------------------------------------------------------------------

mkdir -p "$HOST" "$FAKE_BIN" "$LOG"
(
  cd "$HOST"
  git init -q
  git symbolic-ref HEAD refs/heads/main
  git config user.email sinan@example.invalid
  git config user.name  sinan-preflight
  mkdir -p .claude/agents .codex/agents .agents/agents .sinan/bin
  cp "$SRC"/agents/claude/*.md .claude/agents/
  cp "$SRC"/agents/codex/*.toml .codex/agents/
  cp -R "$SRC"/agents/agy/* .agents/agents/
  cp "$SRC/bin/sinan-agent-run" "$SRC/bin/sinan_defs.py" .sinan/bin/
  chmod +x .sinan/bin/sinan-agent-run
  echo host > README.md
  git add -A && git commit -qm "host"
  git init -q --bare "$ORIGIN"
  # origin keeps a forge-shaped fetch URL (so gh auth has a host to check)
  # while pushes are rewritten to the local bare repo, so push --dry-run works
  # offline; `git remote get-url` reports the fetch URL, which insteadOf would
  # rewrite and pushInsteadOf leaves alone
  git config url."$ORIGIN".pushInsteadOf "$ORIGIN_URL"
  git config url."$WORK/nowhere.git".pushInsteadOf "$NOWHERE_URL"
  git remote add origin "$ORIGIN_URL"
  git push -q -u origin main
) || bad "could not build the throwaway host"

# Hermetic PATH: the fakes plus symlinks to the tools this script and
# sinan-preflight need — never the real claude/codex/gh, which a missing fake
# would otherwise reach (a real `codex exec` probe costs money).
TOOLS="$WORK/tools"; mkdir -p "$TOOLS"
for tool in git python3 bash sh cat sed grep wc tr cut head diff cmp rm mv cp chmod mkdir env sort sleep ln; do
  real="$(command -v "$tool" 2>/dev/null)" || continue
  [[ "$real" == /* ]] && ln -s "$real" "$TOOLS/$tool"
done

cat > "$FAKE_BIN/claude" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FAKE_LOG/claude.calls"
model=""; effort=""
while (( $# )); do
  if [[ "$1" == "--model" ]]; then shift; model="$1"; fi
  if [[ "$1" == "--effort" ]]; then shift; effort="$1"; fi
  shift
done
cat >/dev/null
printf '%s\n' "${CLAUDE_CODE_EFFORT_LEVEL-unset}" >> "$FAKE_LOG/claude.env-effort"
case "${FAKE_MODE-}" in
  unavailable) echo "API Error: model $model is not available" >&2; exit 1 ;;
  bad_effort) echo "API Error: effort $effort is not supported by $model" >&2; exit 1 ;;
  hang) sleep 5; exit 0 ;;
  wrong_model) printf '%s\n' '{"result":"PROBE_OK","is_error":false,"modelUsage":{"claude-other-1":{}}}'; exit 0 ;;
  mcp_noise)
    printf '{"result":"PROBE_OK","is_error":false,"modelUsage":{"%s":{"inputTokens":1}}}\n' "$model"
    echo 'Client.listTools() called but server does not advertise tools capability - returning empty list'
    exit 0 ;;
  no_result) echo 'Client.listTools() called but server does not advertise tools capability - returning empty list'; exit 0 ;;
esac
printf '{"result":"PROBE_OK","is_error":false,"modelUsage":{"%s":{"inputTokens":1}}}\n' "$model"
EOF
cat > "$FAKE_BIN/codex" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FAKE_LOG/codex.calls"
cat >/dev/null
case "${FAKE_MODE-}" in
  unavailable) echo "unsupported model" >&2; exit 1 ;;
  failed_turn) printf '%s\n' '{"type":"turn.failed","error":{"message":"usage limit"}}'; exit 0 ;;
  wrong_model) printf '%s\n' '{"type":"thread.started","model":"gpt-other"}' '{"type":"turn.completed","usage":{"input_tokens":1}}'; exit 0 ;;
  u2028_event)
    printf '{"type":"item.completed","item":{"text":"ok\342\200\250line\342\200\251para\302\205nel"}}\r\n'
    printf ' \t \r\n'
    printf '{"type":"turn.completed","usage":{"input_tokens":1}}\r\n'
    exit 0 ;;
  bare_u2028_line)
    printf '{"type":"turn.completed","usage":{"input_tokens":1}}\n'
    printf ' \t \r\n'
    printf '\342\200\250\n'
    exit 0 ;;
  u2028_prefixed_json)
    printf '\342\200\250{"type":"turn.completed","usage":{"input_tokens":1}}\n'
    exit 0 ;;
  u2028_unterminated_turn_failed)
    printf '{"type":"thread.started"}\r\n'
    printf ' \t \r\n'
    printf '{"type":"turn.failed","error":{"message":"quota\342\200\250line\342\200\251para\302\205nel"}}'
    exit 0 ;;
  u2028_error_json)
    printf '{"type":"error","message":"earlier error"}\r\n'
    printf '{"type":"turn.failed","error":{"message":"  \342\200\250quota\342\200\250line\342\200\251para\302\205  "}}\r\n'
    printf 'stderr fallback noise\n' >&2
    exit 1 ;;
esac
printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":1}}'
EOF
cat > "$FAKE_BIN/agy" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FAKE_LOG/agy.calls"
model=""
while (( $# )); do
  if [[ "$1" == "--model" ]]; then shift; model="$1"; fi
  shift
done
cat > "$FAKE_LOG/agy.stdin"
case "${FAKE_MODE-}" in
  unavailable)
    printf '{"event":"result","result":{"status":"ERROR","response":"","error":"model %s is not recognized"}}\n' "$model"
    exit 1
    ;;
  u2028_unavailable)
    printf '{"event":"result","result":{"status":"ERROR","response":"","error":"model %s\342\200\250line\342\200\251para\302\205 not recognized"}}\r\n' "$model"
    exit 1
    ;;
  error_status)
    printf '{"event":"init","init":{"model":"%s"}}\n' "$model"
    printf '{"event":"result","result":{"status":"ERROR","response":"","error":"quota reached"}}\n'
    exit 0
    ;;
  wrong_model)
    printf '{"event":"init","init":{"model":"gemini-4-other"}}\n'
    printf '{"event":"result","result":{"status":"SUCCESS","response":"PROBE_OK"}}\n'
    exit 0
    ;;
  malformed)
    printf 'not-jsonl\n'
    exit 0
    ;;
  hang) sleep 5; exit 0 ;;
esac
printf '{"event":"init","init":{"model":"%s"}}\n' "$model"
printf '{"event":"result","result":{"status":"SUCCESS","response":"PROBE_OK"}}\n'
EOF
cat > "$FAKE_BIN/gh" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FAKE_LOG/gh.calls"
case "${FAKE_GH-}" in
  fail) echo "You are not logged into any GitHub hosts." >&2; exit 1 ;;
esac
exit 0
EOF
chmod +x "$FAKE_BIN"/*

export PATH="$FAKE_BIN:$TOOLS"
export FAKE_LOG="$LOG"
unset CLAUDE_CODE_SUBAGENT_MODEL CLAUDE_CODE_EFFORT_LEVEL

bindings() { # $1 builder triple, $2 reviewer triple, [$3 publication]
  {
    printf '# sinan bindings\n\n## Repository facts\n\n'
    printf -- '- **Default branch:** `main`\n\n## sinan settings\n\n'
    printf -- '- **Builder:** %s\n' "$1"
    printf -- '- **Reviewer:** %s\n' "$2"
    [[ -n "${3-}" ]] && printf -- '- **Publication:** %s\n' "$3"
  } > "$HOST/.sinan/bindings.md"
}
reset_log() { rm -f "$LOG"/*.calls; }
calls() { [[ -f "$LOG/$1.calls" ]] && wc -l < "$LOG/$1.calls" | tr -d ' ' || echo 0; }
stamp_host() { # make the installed Claude frontmatter match the bindings, committed
  "$PREFLIGHT" --stamp --repo "$HOST" >/dev/null 2>&1
  ( cd "$HOST" && git add -A && git commit -qm "bindings" >/dev/null 2>&1 || true )
}
ORCH=(--orchestrator-runtime claude --orchestrator-model claude-opus-5 --orchestrator-effort high)
pf() { # run preflight with the orchestrator triple; stdout/stderr captured.
  # --branch is required of every preflight — it names the run report — so a
  # caller that does not care about the branch gets this one; argparse takes
  # the last occurrence, so a caller's own --branch still wins.
  reset_log
  "$PREFLIGHT" --repo "$HOST" "${ORCH[@]}" --branch loop/x "$@" >"$WORK/out" 2>"$WORK/err"
}
fails_naming() { # $1 label, $2 expected fragment of the failure; remaining: pf args
  local label="$1" want="$2"; shift 2
  if pf "$@"; then
    bad "$label (exited 0)"
  elif grep -q "FAIL.*$want" "$WORK/err"; then
    ok "$label"
  else
    bad "$label — failure not named: $(grep FAIL "$WORK/err" | head -1)"
  fi
  [[ ! -s "$WORK/out" ]] || bad "$label: a failed preflight printed a paste block"
}
run_reports() { # $1 `Run reports` value; runs pf with it bound, then restores
  local status
  cp "$HOST/.sinan/bindings.md" "$WORK/bindings.keep"
  printf -- '- **Run reports:** %s\n' "$1" >> "$HOST/.sinan/bindings.md"
  pf
  status=$?
  cp "$WORK/bindings.keep" "$HOST/.sinan/bindings.md"
  return $status
}
refuses_binding() { # $1 label, $2 `Run reports` value
  # anchored at line start and on the exact recovery suffix: every stderr line
  # must be a clean sinan-preflight diagnostic (no traceback or stray stderr,
  # 2026-08-25 lesson, §1), with exactly one terminal FAIL line pointing back
  # to sinan-setup (state-the-rule-once).
  local status=0 fail_count last_line
  run_reports "$2" || status=$?
  fail_count="$(grep -c '^sinan-preflight: FAIL ' "$WORK/err" || true)"
  last_line="$(sed -n '$p' "$WORK/err")"
  if (( status != 1 )); then
    bad "$1 (exited $status, expected 1)"
  elif grep -qvE '^sinan-preflight: ' "$WORK/err"; then
    bad "$1 — unexpected stderr output or traceback"
  elif [[ "$fail_count" != 1 ]]; then
    bad "$1 — expected exactly one FAIL line, got $fail_count"
  elif ! grep -qE '^sinan-preflight: FAIL `Run reports` binding .*, or re-run sinan-setup$' <<<"$last_line"; then
    bad "$1 — terminal FAIL line did not match expected refusal and sinan-setup pointer: $last_line"
  elif [[ -s "$WORK/out" ]]; then
    bad "$1 — a failed preflight printed a paste block"
  else
    ok "$1"
  fi
}
gate_binding() { # $1 `Verification gate` value; runs pf with it bound, then restores
  local status
  cp "$HOST/.sinan/bindings.md" "$WORK/bindings.keep"
  printf -- '- **Verification gate:** %s\n' "$1" >> "$HOST/.sinan/bindings.md"
  pf
  status=$?
  cp "$WORK/bindings.keep" "$HOST/.sinan/bindings.md"
  return $status
}
refuses_gate() { # $1 label, $2 `Verification gate` value
  # anchored at the line start: a refusal is a line sinan-preflight wrote, not
  # the same words reaching stderr some other way — a traceback quoting the
  # message it failed to relay is the shape that made a sibling suite report ok
  # on the tree it was written to reject (2026-08-25 lesson, §1)
  if gate_binding "$2"; then
    bad "$1 (exited 0)"
  elif ! grep -q '^sinan-preflight: FAIL `Verification gate` binding' "$WORK/err"; then
    bad "$1 — failure not named: $(grep FAIL "$WORK/err" | head -1)"
  elif [[ -s "$WORK/out" ]]; then
    bad "$1 — a failed preflight printed a paste block"
  else
    ok "$1"
  fi
}

# --- all-Claude happy path ---------------------------------------------------------

bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host
check "all-Claude bindings pass" pf
check "stdout carries the Actors table header" \
  grep -qx '| Role | Runtime | Model | Effort | Launch |' "$WORK/out"
check "Actors rows carry exact ids and native launches" \
  grep -qx '| Builder | Claude Code | claude-opus-5 | high | native |' "$WORK/out"
check "Actors table starts with the orchestrator row" \
  grep -qx '| Orchestrator | Claude Code | claude-opus-5 | high | — |' "$WORK/out"
check "trailer block names every actor field" \
  bash -c "grep -qx 'Sinan-Reviewer-Model: claude-opus-5' '$WORK/out' && grep -qx 'Sinan-Reviewer-Effort: high' '$WORK/out' && grep -qx 'Sinan-Builder-Launch: native' '$WORK/out' && grep -qx 'Sinan-Orchestrator-Runtime: Claude Code' '$WORK/out'"
check "per-iteration trailers are left as placeholders" \
  bash -c "grep -qx 'Sinan-Iteration: <i>/<N>' '$WORK/out' && grep -qx 'Sinan-Role: <worker | fixer>' '$WORK/out'"
# sinan_defs owns the block: the field names preflight emits must be exactly
# sinan_defs.trailer_fields(), in order, or composition and the validation
# sinan-report does against the same list have drifted apart with nothing
# saying so — the defect no diff shows, because diffs exclude commit messages.
check "the emitted block's field names are sinan_defs.trailer_fields(), in order" \
  python3 - "$SRC/bin" "$WORK/out" <<'PY'
import sys
# No .pyc into bin/: the shipped scripts set this too, and the mutation
# harness's static pass flags a __pycache__ a suite left behind.
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs
emitted = [
    line.split(":", 1)[0]
    for line in open(sys.argv[2], encoding="utf-8").read().splitlines()
    if line.startswith("Sinan-")
]
sys.exit(0 if tuple(emitted) == sinan_defs.trailer_fields() else 1)
PY
# The per-commit role line names BUILD_ROLES, never the full vocabulary: it is
# the builder's instruction, and a builder never commits as the orchestrator.
check "the emitted Sinan-Role placeholder names sinan_defs.BUILD_ROLES only" \
  python3 - "$SRC/bin" "$WORK/out" <<'PY'
import sys
# No .pyc into bin/: the shipped scripts set this too, and the mutation
# harness's static pass flags a __pycache__ a suite left behind.
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs
wanted = sinan_defs.per_commit_lines()[1]
lines = open(sys.argv[2], encoding="utf-8").read().splitlines()
sys.exit(0 if wanted in lines and sinan_defs.ORCHESTRATOR_ROLE not in wanted else 1)
PY
check "publication defaults to none" grep -qx 'Publication: none' "$WORK/out"
check "the orchestrator's own model and effort are not probed" [ "$(calls claude)" = 0 ]
check "check log goes to stderr" grep -q 'ok   Builder: claude' "$WORK/err"
# the report's path is the script's to name (issue #16): the start stamp,
# then the branch slugged for a filename, under the default directory
check "the paste block names the run report, slugging the branch's /" \
  grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-loop~x\.md$' "$WORK/out"
pf --branch solo
check "a branch with no / is its own slug" \
  grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-solo\.md$' "$WORK/out"
pf --branch loop/todo/20260823-x
check "every / in a branch is replaced, not just the first" \
  grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-loop~todo~20260823-x\.md$' "$WORK/out"
# the slug is injective or the branch is not a uniqueness key: `-` mapped this
# pair onto one path, which is issue #16's clobber outliving its own fix. `~`
# is a character git refuses in a refname, so the substitution is reversible.
pf --branch feat/x/y
check "a / becomes a character no branch name may hold" \
  grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-feat~x~y\.md$' "$WORK/out"
pf --branch feat/x-y
check "a - in a branch stays a -, so the pair no longer shares a path" \
  grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-feat~x-y\.md$' "$WORK/out"

# Only a known-empty lessons directory can bypass the read-only lookup.
# Restore the all-Claude fixture for the following skeleton checks.
lesson_hint() {
  local hint
  hint="$("$PREFLIGHT" --check-lessons --repo "${2:-$HOST}")" || return 1
  [[ "$hint" == "$1" ]]
}
check "an unbound sink still needs discovery" lesson_hint recall
cp "$HOST/.sinan/bindings.md" "$WORK/without-lessons"
printf '%s\n' '- **Lessons:** `notes/`' >> "$HOST/.sinan/bindings.md"
stamp_host
check "an absent bound directory needs no recall" lesson_hint empty
mkdir -p "$HOST/notes"
check "empty bound lessons directory" lesson_hint empty
printf '# Lessons\n\nDurable engineering lessons learned while working on `demo`.\n' > "$HOST/notes/README.md"
stamp_host
check "a starter README contains no lessons" lesson_hint empty
printf '\nAlways use a monotonic clock.\n' >> "$HOST/notes/README.md"
stamp_host
check "lessons in the README itself still get recalled" lesson_hint recall
printf '# Lessons\n' > "$HOST/notes/README.md"
printf 'A lesson\n' > "$HOST/notes/lesson.md"
stamp_host
# The pre-fetch primary checkout can differ from the actual launch tree.
git -C "$HOST" worktree add -q --detach "$WORK/launch" HEAD &&
  git -C "$HOST" worktree add -q --detach "$WORK/before" HEAD~2 &&
  lesson_hint empty "$WORK/before" && lesson_hint recall "$WORK/launch" &&
  ok "lessons check follows the launch worktree even after a base advance" \
  || bad "lessons hint was stale across the launch base change"
git -C "$WORK/launch" sparse-checkout set .sinan .claude &&
  ! test -e "$WORK/launch/notes/lesson.md" && lesson_hint recall "$WORK/launch" &&
  ok "sparse checkout cannot hide a lesson from the shortcut" \
  || bad "sparse checkout was mistaken for an empty directory"
git -C "$HOST" worktree remove "$WORK/launch"
git -C "$HOST" worktree remove "$WORK/before"
check "a separate lesson still gets recalled" lesson_hint recall
mv "$HOST/notes/lesson.md" "$WORK/lesson.md"
check "a lesson absent locally but present at the base still gets recalled" lesson_hint recall
mv "$HOST/notes" "$WORK/notes"
cp "$WORK/without-lessons" "$HOST/.sinan/bindings.md"
stamp_host

# --- the run report skeleton --------------------------------------------------
# stdout is the whole document SKILL.md §7 has the orchestrator write once §2
# has created the branch — not a block to paste into a report it typed itself.
# The `grep -qx` checks above pin the Provenance block's lines, matched whole,
# because §5 and §7 name them line by line; these pin the document around it.
provenance_block() { # the fenced region after ## Provenance, fences excluded
  sed -n '/^## Provenance$/,$p' "$WORK/out" | sed -n '/^```$/,/^```$/p' | sed '1d;$d'
}
fences_after_provenance() {
  sed -n '/^## Provenance$/,$p' "$WORK/out" | grep -c '^```$'
}
fenced_line() { provenance_block | grep -qxF "$1"; }
fenced_report_path() { provenance_block | grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-loop~x\.md$'; }
# Whole-block equality, not a bag of `grep -qx` lines: §5 and §7 name these
# lines *in order*, and every consumer copies the block out as a unit, so a
# reordered block or a rewritten adapter heading is a defect no line-wise check
# can see. The stamp is the one token that varies, so it is normalised away.
block_is() { # $1 label; the expected block on stdin
  local label="$1" want
  want="$(cat)"
  if [[ "$(provenance_block | sed 's|/[0-9]\{8\}T[0-9]\{4\}Z-|/<stamp>-|')" == "$want" ]]; then
    ok "$label"
  else
    bad "$label"
    diff <(printf '%s\n' "$want") \
         <(provenance_block | sed 's|/[0-9]\{8\}T[0-9]\{4\}Z-|/<stamp>-|') | head -20
  fi
}
pf --branch loop/x
check "the skeleton's title names the branch" \
  grep -qxF '# sinan-run — loop/x' "$WORK/out"
check "the skeleton opens in progress" grep -qxF '**Status:** in progress' "$WORK/out"
# the filename's stamp and the header's UTC start are one mint, or the report
# records a start its own name contradicts
skeleton_stamp="$(sed -n 's|^Run report: .*/\([0-9]\{8\}T[0-9]\{4\}Z\)-.*\.md$|\1|p' "$WORK/out")"
check "UTC start is the filename's own stamp" \
  grep -qxF "**UTC start:** ${skeleton_stamp:0:4}-${skeleton_stamp:4:2}-${skeleton_stamp:6:5}:${skeleton_stamp:11:2}Z" "$WORK/out"
# resolved on a host that publishes nothing: §2 cuts the branch from this base
# one step later, so preflight answers it rather than leaving §2 to guess.
# `main`, not `origin/main`: the fixture's bindings commit is never pushed, so
# this host is the local-default-ahead form; the nobase host below asserts
# each form in turn
check "Base names the default branch" \
  grep -qxF '**Base:** `main`' "$WORK/out"
check "the header repeats the branch" grep -qxF '**Branch:** `loop/x`' "$WORK/out"
# backticked in the header, bare in the Provenance block: the slug's ~ reads as
# strikethrough in running Markdown, while the block's line is matched whole
check "the header's Run report path is backticked, unlike the block's" \
  grep -qE '^\*\*Run report:\*\* `[^`]+`$' "$WORK/out"
check "Task is left for the orchestrator" grep -q '^\*\*Task:\*\* <' "$WORK/out"
check "Iteration cap is left for the orchestrator" grep -q '^\*\*Iteration cap:\*\* <' "$WORK/out"
for heading in '## Actors' '## Acceptance contract' '## Iterations' \
               '## Findings history' '## Cost' \
               '## What this run measured about the loop' \
               "## Still specific to this task's shape" \
               '## Proposed improvements' '## Landing' '## Provenance'; do
  check "the skeleton carries the $heading stub" grep -qxF "$heading" "$WORK/out"
done
cost_header='| Round | Wall clock | Suite runs | Tokens | Net diff delta | File-set widening | Defensive share | Contract-case share |'
# GFM breaks a table at the first blank line, so the delimiter must be the
# line immediately after the header — not merely the next non-blank one — and
# the header the first non-blank line under the heading. Either row elsewhere,
# or a blank between them, renders the whole table as literal pipes, which an
# existence check passes. `sed '/./,$!d'` drops the leading blanks and nothing
# after them; every construct here is POSIX, so BSD sed spells it the same.
cost_rows() { sed -n '/^## Cost$/,$p' "$WORK/out" | sed '1d' | sed '/./,$!d'; }
check "the Cost table carries the four convergence instruments" \
  test "$(cost_rows | sed -n '1p')" = "$cost_header"
check "the delimiter row follows the Cost header, one cell per header cell" \
  test "$(cost_rows | sed -n '2p')" = '| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |'
# the trailer block lives inside a fence, or every Sinan-* line renders as one
# run-on paragraph and no trailer can be copied back out of the report
check "a fence opens after ## Provenance and closes" \
  test "$(fences_after_provenance)" = 2
check "the Sinan-* trailers are inside that fence" \
  fenced_line 'Sinan-Builder-Model: claude-opus-5'
check "the report path line is inside that fence too" fenced_report_path
block_is "the Provenance block is the paste block entire, in order" <<'BLOCK'
Publication: none
Run report: .sinan/runs/<stamp>-loop~x.md

Sinan-Iteration: <i>/<N>
Sinan-Role: <worker | fixer>
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Claude Code
Sinan-Reviewer-Launch: native
Sinan-Reviewer-Model: claude-opus-5
Sinan-Reviewer-Effort: high
BLOCK
run_reports '`docs/sinan-runs/`'
check "a Run reports binding is honoured, its trailing slash normalised" \
  grep -qE '^Run report: docs/sinan-runs/[0-9]{8}T[0-9]{4}Z-loop~x\.md$' "$WORK/out"
# sinan-setup's fenced .sinan/bindings.md template must carry exactly one
# `Run reports` binding (parsed with sinan_defs' production grammar) and that
# line must round-trip verbatim through sinan-preflight, resolving to .sinan/runs/.
: > "$WORK/setup-run-reports.lines"
check "sinan-setup's fenced bindings template carries exactly one Run reports binding" \
  python3 - "$SRC/bin" "$SRC/skills/sinan-setup/SKILL.md" "$WORK/setup-run-reports.lines" <<'PY'
import re, sys
# No .pyc into bin/: the shipped scripts set this too, and the mutation
# harness's static pass flags a __pycache__ a suite left behind.
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs

text = open(sys.argv[2], encoding="utf-8").read()
# Scope extraction strictly to section `## 3.` (starting at `^## 3\.` and
# stopping at the next top-level/H2 heading outside any open fence) so
# formatting or examples in §1 or §2 can never affect or shadow §3. Inside §3,
# parse CommonMark fenced code blocks (backtick or tilde, length >= 3; no
# backticks in a backtick info string; closing fence of the same char and
# length >= opening length), tolerating list-item and blockquote container
# prefixes so a list-item fence can never desync fence state.
bq_re = re.compile(r"^ {0,3}> ?")
list_re = re.compile(r"^( {0,3}(?:[-+*]|[0-9]{1,9}[.)])( {1,4}))(.*)$")
fence_re = re.compile(r"^( {0,3})(`{3,}|~{3,})([^\r\n]*)$")
sec3_re = re.compile(r"^ {0,3}## 3\.")
next_h2_re = re.compile(r"^ {0,3}#{1,2}[ \t]")

def parse_open_fence(line: str):
    containers = []
    rest = line
    while True:
        m = fence_re.match(rest)
        if m:
            indent, fence, info = m.groups()
            ch = fence[0]
            if ch == "`" and "`" in info:
                return None
            return containers, len(indent), ch, len(fence), info
        m_bq = bq_re.match(rest)
        if m_bq:
            containers.append(("bq", 0))
            rest = rest[m_bq.end():]
            continue
        m_list = list_re.match(rest)
        if m_list:
            prefix, post_spaces, after = m_list.groups()
            if len(post_spaces) == 4 and after.startswith(" "):
                return None
            containers.append(("list", len(prefix)))
            rest = after
            continue
        return None

def strip_containers(line: str, containers: list[tuple[str, int]]) -> tuple[bool, str]:
    rest = line
    for kind, indent in containers:
        if kind == "bq":
            m = bq_re.match(rest)
            if not m:
                return False, rest
            rest = rest[m.end():]
        elif len(rest) - len(rest.lstrip(" ")) >= indent:
            rest = rest[indent:]
        elif rest.strip() == "":
            rest = ""
        else:
            return False, rest
    return True, rest

blocks = []
in_sec3 = False
fence_char = None
close_re = None
fence_indent = 0
fence_containers: list[tuple[str, int]] = []
info_lang = ""
buf: list[str] = []

lines_all = text.splitlines()
idx = 0
while idx < len(lines_all):
    line = lines_all[idx]
    if not in_sec3:
        if sec3_re.match(line):
            in_sec3 = True
        idx += 1
        continue
    if fence_char is not None:
        ok, stripped = strip_containers(line, fence_containers)
        if not ok:
            if info_lang == "markdown":
                blocks.append("\n".join(buf))
            fence_char = None
            continue
        if close_re.match(stripped):
            if info_lang == "markdown":
                blocks.append("\n".join(buf))
            fence_char = None
            idx += 1
            continue
        if fence_indent:
            strip_n = min(fence_indent, len(stripped) - len(stripped.lstrip(" ")))
            stripped = stripped[strip_n:]
        buf.append(stripped)
        idx += 1
        continue
    if next_h2_re.match(line):
        break
    opened = parse_open_fence(line)
    if opened is not None:
        fence_containers, fence_indent, fence_char, fence_len, info = opened
        close_re = re.compile(rf"^ {{0,3}}{re.escape(fence_char)}{{{fence_len},}}[ \t]*$")
        parts = info.strip().split()
        info_lang = parts[0].lower() if parts else ""
        buf = []
    idx += 1
templates = [b for b in blocks if re.search(r"(?m)^# sinan bindings\s*$", b)]
if len(templates) != 1:
    sys.exit(1)
template = templates[0]
parsed = sinan_defs.parse_bindings(template)
lines = [
    line for line in template.splitlines()
    if (m := sinan_defs.BINDING_LINE.match(line))
    and m.group(1).strip().lower() == "run reports"
]
with open(sys.argv[3], "w", encoding="utf-8") as out:
    for line in lines:
        out.write(line + "\n")
sys.exit(0 if "run reports" in parsed and len(lines) == 1 else 1)
PY
cp "$HOST/.sinan/bindings.md" "$WORK/bindings.keep"
cat "$WORK/setup-run-reports.lines" >> "$HOST/.sinan/bindings.md"
if [[ -s "$WORK/setup-run-reports.lines" ]]; then
  check "sinan-setup's Run reports template line round-trips verbatim through sinan-preflight" pf
else
  : > "$WORK/out"
  bad "sinan-setup's Run reports template line round-trips verbatim through sinan-preflight (no line extracted)"
fi
cp "$WORK/bindings.keep" "$HOST/.sinan/bindings.md"
check "sinan-setup's Run reports template line resolves to .sinan/runs/" \
  grep -qE '^Run report: \.sinan/runs/[0-9]{8}T[0-9]{4}Z-loop~x\.md$' "$WORK/out"
# `Run reports` is the first binding used as a filesystem path: paths that
# cannot be committed on a branch (absolute paths, paths escaping the
# repository via `..`, or `.git`) would break committing, non-canonical
# `.`/`..` segments are rejected to keep paths canonical, and unfilled
# placeholders (`<path>`) or trailing notes would silently create bogus literal
# paths in the repository that preflight would otherwise hand to the
# orchestrator without error. So the script refuses values outside its path
# contract — starting with an unfilled `<path>` placeholder (the shape
# sinan-setup's template used to emit before defaulting to `.sinan/runs/`).
refuses_binding "an unfilled \`<path>\` placeholder is refused, not used as a directory" '`<path>`'
refuses_binding "an absolute Run reports path is refused" '`/var/log/sinan-runs`'
refuses_binding "a Run reports path escaping the repository is refused" '`../sinan-runs`'
refuses_binding "a Run reports value carrying a trailing note is refused" '`docs/sinan-runs/` (team convention)'
refuses_binding "a refused Run reports value containing Traceback is still accepted as a clean refusal" '`docs/Traceback (team convention)`'
refuses_binding "a Run reports path under .git is refused — git stages nothing there" '`.git/runs`'
refuses_binding "a . segment is refused" '`docs/./sinan-runs`'
refuses_binding "a .Git path is refused — case-insensitive filesystems make it .git" '`.Git/runs`'
# `Verification gate` is read by an agent and run verbatim, and sinan-setup's
# own rule is that a stated-but-wrong gate is worse than an absent one: a
# missing gate reads as "not run", a wrong one produces a confident false
# verdict. This repository's own binding was written as a code span carrying a
# trailing note and an unfilled `<ref>`, which is a bash syntax error.
# Each of these matches the whole line, not a substring of it, because the two
# outcomes are prefixes of each other: `verification gate: none` (the binding
# was honoured) and `verification gate: none bound` (it was not). Unanchored,
# the third check matched both, and a mutant dropping every non-code-span value
# left this suite at 126 passed, 0 failed with that check logged as ok
# (iteration 4 review, F2; docs/lessons/2026-08-25-assertions-that-cannot-fail.md).
gate_ok() {  # $1: the exact `verification gate:` line sinan-preflight must log
  grep -qxF "sinan-preflight: ok   verification gate: $1" "$WORK/err"
}
pf
check "an absent Verification gate binding is reported, not invented" \
  gate_ok 'none bound'
gate_binding '`make test`'
check "a bound Verification gate is echoed back stripped of its code span" \
  gate_ok 'make test'
gate_binding 'none'
check "a plain phrase is accepted — hosts that state no gate in a code span" \
  gate_ok 'none'
refuses_gate "an unfilled \`<command>\` placeholder is refused, not run" '`<command>`'
refuses_gate "a gate command carrying an unfilled argument is refused" '`tests/gate.sh <ref>`'
refuses_gate "a gate value with a trailing note is refused — it is run as written" \
  '`tests/gate.sh HEAD` — snapshots the commit; see AGENTS.md'
refuses_gate "an unterminated code span is refused" '`tests/gate.sh HEAD'
# The one input on which this validator and sinan_defs' bound_default_branch()
# disagree, pinned so it stays a decision rather than an oversight: a
# present-but-empty binding reads as no binding, where the sibling refuses one
# (iteration 4 review, F8; the reason is in gate_command's docstring).
gate_binding ''
check "a present-but-empty Verification gate reads as no binding, unlike its sibling" \
  gate_ok 'none bound'

# `Worktrees` under a mount-point root. Two mechanisms, because one cannot do
# both jobs. The seam SINAN_FAKE_ROOT_IS_MOUNT=1 reaches the check through a
# whole preflight run — the fixture host is a tmpdir, where nothing is a mount
# point, and CI's macOS cannot make one — but a mutant that deletes the real
# os.path.ismount term and keeps the seam survives every seam case. So the
# check's own function is also called against a directory that is a mount
# point everywhere: `/` is one on Linux, on macOS, and inside the container,
# with no privilege and no skip, which is what makes that case run on every
# platform this gate runs on.
worktrees_binding() { # $1 `Worktrees` value ('' binds no line); runs pf, restores
  local status
  cp "$HOST/.sinan/bindings.md" "$WORK/bindings.keep"
  # the stock fixture states no `Worktrees` line today; strip one anyway, so a
  # future fixture that binds it cannot turn the absence case below into a
  # silent duplicate of the explicit-binding case
  sed -i.bak '/^- \*\*Worktrees:\*\*/d' "$HOST/.sinan/bindings.md"
  rm -f "$HOST/.sinan/bindings.md.bak"
  [[ -n "$1" ]] && printf -- '- **Worktrees:** %s\n' "$1" >> "$HOST/.sinan/bindings.md"
  pf "${@:2}"
  status=$?
  cp "$WORK/bindings.keep" "$HOST/.sinan/bindings.md"
  return $status
}
refuses_worktrees() { # $1 label, $2 `Worktrees` value ('' for no line at all), $3... pf args
  if worktrees_binding "${@:2}"; then
    bad "$1 (exited 0)"
  elif ! grep -q '^sinan-preflight: FAIL .*`Worktrees`' "$WORK/err"; then
    bad "$1 — failure not named: $(grep FAIL "$WORK/err" | head -1)"
  elif [[ -s "$WORK/out" ]]; then
    bad "$1 — a failed preflight printed a paste block"
  else
    ok "$1"
  fi
}
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "a Worktrees binding outside a mount-point root is refused, naming Worktrees" '`../x-worktrees/`'
# absence is the same defect: sinan-run §2 takes ../<repo-name>-worktrees/, also
# outside the mount, so refusing only a stated value would pass the very host
# the 2026-08-26 incident came from
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "no Worktrees line under a mount-point root is refused too — the default is outside" ''
# the host is $WORK/host, so ../host-worktrees/ is a *name-prefixed sibling* of
# the root — the shape the incident had (/workspace beside /workspace-worktrees)
# and the one a containment test written as a string prefix lets through
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "a sibling whose name merely extends the root's is refused, not read as inside" '`../host-worktrees/`'
# and a .worktrees/ that is a *symlink* out of the root is refused: the value
# reads as inside, only resolving the link says otherwise
ln -s "$WORK/elsewhere-worktrees" "$HOST/.worktrees"
mkdir -p "$WORK/elsewhere-worktrees"
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "a .worktrees/ symlink pointing outside the root is refused" '`.worktrees/`'
rm -f "$HOST/.worktrees"
# a value that is not a plain path is refused rather than resolved: §2 hands it
# to a shell, where `~` expands outside the mount and nothing here would see it
# — the same residue `Run reports` and `Verification gate` already refuse, and
# `<path>` is the line skills/sinan-setup/SKILL.md itself ships
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "an unfilled \`<path>\` placeholder is refused, not resolved" '`<path>`'
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "a Worktrees value carrying a trailing note is refused" '`.worktrees/` (git-ignored)'
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees \
  "a ~ path is refused — §2's shell expands it outside the mount" '`~/wt`'
# each of those three is the negative half of a pair: off a mount-point root
# the same value passes, because this check ranks no host's conventions
check "the placeholder passes where the root is not a mount point" \
  worktrees_binding '`<path>`'
check "the trailing note passes where the root is not a mount point" \
  worktrees_binding '`.worktrees/` (git-ignored)'
check "the ~ path passes where the root is not a mount point" \
  worktrees_binding '`~/wt`'
check "the same outside binding passes where the root is not a mount point" \
  worktrees_binding '`../x-worktrees/`'
# ... and that pass is the non-mount branch, not any other way of returning 0:
# replacing that branch with a bare pass left this pair green until the line
# below asserted which branch answered
check "the non-mount pass names the reason, so the branch is the one asserted" \
  grep -qF 'sinan-preflight: ok   worktrees: ../x-worktrees/ (root is not a mount point)' "$WORK/err"
worktrees_inside() { SINAN_FAKE_ROOT_IS_MOUNT=1 worktrees_binding '`.worktrees/`'; }
check "a .worktrees/ binding passes under a mount-point root" worktrees_inside
check "the pass is logged, so the binding was read, not skipped" \
  grep -qF 'sinan-preflight: ok   worktrees: .worktrees/ (inside the mount-point root)' "$WORK/err"
# a `.` binding is the boundary of the containment test: the root itself is
# inside the root, and dropping the equality term refuses it
worktrees_dot() { SINAN_FAKE_ROOT_IS_MOUNT=1 worktrees_binding '`.`'; }
check "a . binding passes under a mount-point root — the root is inside itself" worktrees_dot
# an *absolute* value inside the root is the boundary of the shape rule: its
# leading segment is empty, and that is the one segment PATH_SEGMENT cannot be
# asked about — dropping the exemption refuses a legal binding as "not a plain
# path". It is written as $HOST's own absolute path because the check resolves
# against the primary checkout.
worktrees_abs() { SINAN_FAKE_ROOT_IS_MOUNT=1 worktrees_binding "\`$HOST/.worktrees/\`"; }
check "an absolute binding inside the root passes — its empty leading segment is exempt" \
  worktrees_abs
check "and it passed through the containment branch, not some other return" \
  grep -qF "sinan-preflight: ok   worktrees: $HOST/.worktrees/ (inside the mount-point root)" "$WORK/err"

# The check reads the *primary checkout*, not whatever worktree preflight ran
# from. --repo defaults to `git rev-parse --show-toplevel`, which inside a
# linked worktree is that worktree; taking it would read .worktrees/home as the
# root, find it is not a mount point, and pass under the seam the binding a
# preflight run from the primary refuses — and README's own launch order runs
# sinan-run from a worktree.
# the linked worktree is a checkout of the same commit, so .claude/agents and
# .sinan/ come with it; only bindings.md is written per case, into the repo
# --repo names, which is where preflight reads it
( cd "$HOST" && git worktree add -q --detach "$HOST/.worktrees/home" HEAD 2>/dev/null )
LINKED="$HOST/.worktrees/home"
from_worktree() { # $1 `Worktrees` value ('' for no line); preflight run with --repo naming the linked worktree
  local status
  sed -i.bak '/^- \*\*Worktrees:\*\*/d' "$LINKED/.sinan/bindings.md"
  rm -f "$LINKED/.sinan/bindings.md.bak"
  [[ -n "$1" ]] && printf -- '- **Worktrees:** %s\n' "$1" >> "$LINKED/.sinan/bindings.md"
  pf --repo "$LINKED"
  status=$?
  return $status
}
refuses_from_worktree() { # $1 label, $2 value
  if from_worktree "$2"; then
    bad "$1 (exited 0)"
  elif ! grep -q "^sinan-preflight: FAIL $HOST is a mount point" "$WORK/err"; then
    bad "$1 — failure not named against the primary: $(grep FAIL "$WORK/err" | head -1)"
  else
    ok "$1"
  fi
}
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_from_worktree \
  "run from a linked worktree, the outside binding is still refused — against the primary" '`../x-worktrees/`'
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_from_worktree \
  "run from a linked worktree, an absent Worktrees line is still refused" ''
worktrees_inside_from_worktree() { SINAN_FAKE_ROOT_IS_MOUNT=1 from_worktree '`.worktrees/`'; }
check "run from a linked worktree, .worktrees/ still passes" worktrees_inside_from_worktree
( cd "$HOST" && git worktree remove --force "$HOST/.worktrees/home" && git worktree prune )

# The seam cannot defend the check on its own: a mutant that deletes the real
# os.path.ismount term and keeps `SINAN_FAKE_ROOT_IS_MOUNT == "1"` passes
# every case above. So the check's own function is called here against `/` —
# a mount point on Linux, on macOS, and in the container alike, needing no
# privilege and no seam, which is why this case runs wherever the gate does.
# `/` contains every relative path, so the assertion is on *which branch
# answered*: "(inside the mount-point root)" only if the mount-point branch
# was taken at all. -B, because the loader writes bin/__pycache__ before the
# script's own sys.dont_write_bytecode runs, and this script must leave no
# bytecode in a host's .sinan/bin/.
check "os.path.ismount decides the branch with no seam set — / is a mount point everywhere" \
  env -u SINAN_FAKE_ROOT_IS_MOUNT python3 -B -c '
import importlib.util, sys
from importlib.machinery import SourceFileLoader
from pathlib import Path
spec = importlib.util.spec_from_loader("lp", SourceFileLoader("lp", sys.argv[1]))
lp = importlib.util.module_from_spec(spec)
sys.modules["lp"] = lp
spec.loader.exec_module(lp)
line, failure = lp.worktrees_verdict(Path("/"), {"worktrees": "`.worktrees/`"})
assert failure is None, failure
assert line == "worktrees: .worktrees/ (inside the mount-point root)", line
' "$PREFLIGHT"

# The shape rule judges the binding author's segments, never the host's path
# to the root. The absolute case above cannot say so: $HOST is under $TMPDIR,
# and on a host whose TMPDIR has a space or a leading-dash segment that case
# was refused for characters nobody wrote in bindings.md. Named roots say it
# on every host — this one runs everywhere because nothing here touches the
# filesystem: the seam decides the mount-point branch, and Path.resolve() is
# non-strict, so /x/-odd dir/my repo need not exist.
check "the shape rule judges the value's own segments, not the root's — root segments no PATH_SEGMENT accepts" \
  env SINAN_FAKE_ROOT_IS_MOUNT=1 python3 -B -c '
import importlib.util, sys
from importlib.machinery import SourceFileLoader
from pathlib import Path
spec = importlib.util.spec_from_loader("lp", SourceFileLoader("lp", sys.argv[1]))
lp = importlib.util.module_from_spec(spec)
sys.modules["lp"] = lp
spec.loader.exec_module(lp)
root = Path("/x/-odd dir/my repo")
line, failure = lp.worktrees_verdict(root, {"worktrees": "`/x/-odd dir/my repo/.worktrees/`"})
assert failure is None, failure
assert line == "worktrees: /x/-odd dir/my repo/.worktrees/ (inside the mount-point root)", line
# and the tail the binding itself carries is still judged: refused by name
line, failure = lp.worktrees_verdict(root, {"worktrees": "`/x/-odd dir/my repo/bad name/`"})
assert failure is not None, line
assert "`Worktrees` binding" in failure and "not a plain path" in failure, failure
# the root is stripped by prefix, never by normalizing the value first: a
# normpath would cancel `$HOME/..` to the root and lose the segment the shape
# rule exists to catch, where the shell in sinan-run expands $HOME to an
# absolute path, and <abs>/.. is not the root at all
line, failure = lp.worktrees_verdict(root, {"worktrees": "`/x/-odd dir/my repo/$HOME/../`"})
assert failure is not None, line
assert "not a plain path" in failure, failure
' "$PREFLIGHT"

# The refusal comes before the frontmatter stamp and before any probe — the
# same two halves check_default_branch_binding carries, for the same reason:
# this runs at §1, before a branch exists, so a host that has to be told to
# rebind should hear it without paying for a stamp it must then undo or a
# probe that costs money. Here the reviewer is bound to a model its installed
# frontmatter does not carry, so stamp_claude_definitions() raises too: the
# `Worktrees` binding is only the named failure if it was read first.
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-sonnet-5` · `high`'
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees   "the Worktrees refusal comes before the frontmatter stamp" '`../x-worktrees/`'
# and here the same bindings are stamped in first, so nothing stamps and
# nothing else stops the run: a preflight that got past the binding reaches
# the availability probes, and `calls claude` counts them. Measured: moving
# check_worktrees_binding() below the probe loop in bin/sinan-preflight leaves
# the case above green and this count at 1.
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-sonnet-5` · `high`'
stamp_host
SINAN_FAKE_ROOT_IS_MOUNT=1 refuses_worktrees   "the Worktrees refusal is named on a fully stamped host too" '`../x-worktrees/`'
check "the Worktrees binding is refused before any availability probe" \
  test "$(calls claude)" = 0
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host  # back to the frontmatter every case below this one assumes

bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `xhigh`'
stamp_host
check "the orchestrator's model at another effort passes" pf
check "the orchestrator's model at another effort is probed at that effort" \
  bash -c "[ \"\$(wc -l < '$LOG/claude.calls' | tr -d ' ')\" = 1 ] && grep -q -- '--model claude-opus-5 --effort xhigh' '$LOG/claude.calls'"
# the same bindings, so a passing preflight probes once: the report's path is
# minted before that, which is both why its stamp is the loop's start (§7) and
# why a refused binding costs no probe
run_reports '`<path>`'; probes="$(calls claude)"
check "the report's path is minted before the probes, not at render" [ "$probes" = 0 ]
# the branch is the report path's uniqueness key, so preflight proves it free
# where it mints the path: §2's `git worktree add -b` refuses a branch another
# loop holds, but only after every probe and the 120s push dry-run
( cd "$HOST" && git branch taken/x ) >/dev/null 2>&1
fails_naming "a branch another loop may already own is refused" 'already exists' --branch taken/x
check "a taken branch costs no probe either" [ "$(calls claude)" = 0 ]
( cd "$HOST" && git branch -D taken/x ) >/dev/null 2>&1
# and a name git would refuse: `worktree add -b` would too, and the slug is
# injective only over names git will take
fails_naming "a branch name git itself would refuse is refused" 'not a valid branch name' --branch 'loop/x~1'
# `--branch` would expand `@{-1}` to the previous branch instead of refusing
# the shorthand; the full-ref form rejects it (`@{` is illegal in a refname)
fails_naming "an @{-N} shorthand is not a branch name" 'not a valid branch name' --branch '@{-1}'
# git stores branches as files under refs/heads/: an existing branch that is
# a /-prefix of the new name — or one nested under it — blocks `worktree add
# -b` like an equal name does (`cannot lock ref`), and only after the probes
( cd "$HOST" && git branch taken ) >/dev/null 2>&1
fails_naming "a branch nested under an existing branch is refused" 'cannot create' --branch taken/x
( cd "$HOST" && git branch -D taken && git branch taken/x ) >/dev/null 2>&1
fails_naming "a branch an existing branch nests under is refused" 'cannot create' --branch taken
( cd "$HOST" && git branch -D taken/x ) >/dev/null 2>&1
# §4 frees the branch name at landing: re-minting the same path in the same
# minute would silently overwrite the landed report (issue #16's residual).
# Files for this minute and the next two, so the check is not stamp-racy.
mkdir -p "$HOST/.sinan/runs"
while IFS= read -r stamp; do
  : > "$HOST/.sinan/runs/$stamp-loop~x.md"
done < <(python3 -c 'import datetime as d
now = d.datetime.now(d.timezone.utc)
[print((now + d.timedelta(minutes=m)).strftime("%Y%m%dT%H%MZ")) for m in range(3)]')
fails_naming "an existing report at the minted path is refused" 'already exists'
rm -f "$HOST/.sinan/runs"/*-loop~x.md
# host-owned files under .claude/agents/ are not sinan's to read: a dangling
# symlink there must not fail the preflight
ln -s "$HOST/.claude/agents/missing-target.md" "$HOST/.claude/agents/mine.md"
check "a host-owned definition beside sinan's (even a dangling symlink) is ignored" pf
rm -f "$HOST/.claude/agents/mine.md"

# --- availability probe: once per distinct unproven (runtime, model, effort), never retried ---

bindings '`claude` · `claude-fable-5` · `high`' '`claude` · `claude-fable-5` · `high`'
stamp_host
check "a distinct bound model passes its probe" pf
check "a model and effort shared by both roles is probed exactly once" [ "$(calls claude)" = 1 ]
check "the probe is read-only (no tools) and names the exact model" \
  bash -c "grep -q -- '--tools ' '$LOG/claude.calls' && grep -q -- '--model claude-fable-5' '$LOG/claude.calls'"
check "the probe carries the bound effort the way sinan-agent-run does (flag and env)" \
  bash -c "grep -q -- '--effort high' '$LOG/claude.calls' && grep -qx 'high' '$LOG/claude.env-effort'"
FAKE_MODE=unavailable fails_naming "an unavailable model fails preflight" 'probe of claude claude-fable-5 · high failed'
check "a failed probe is never retried" [ "$(calls claude)" = 1 ]
FAKE_MODE=bad_effort fails_naming "a model that rejects the bound effort fails preflight" 'effort high is not supported'
FAKE_MODE=wrong_model fails_naming "a probe answered by another model fails" 'not the bound model'
FAKE_MODE=hang fails_naming "a hung probe is a named failure, not a traceback" 'timed out after 1s' --probe-timeout-seconds 1
check "the timeout is named, never raised" bash -c "! grep -q Traceback '$WORK/err'"
# the CLI leaks MCP client diagnostics onto stdout beside the result object
# (measured 2026-08-25); the probe reads the result, not the noise
FAKE_MODE=mcp_noise check "a probe result followed by an MCP diagnostic line still passes" pf
FAKE_MODE=no_result fails_naming "a probe with no result object on stdout fails by name" 'returned malformed JSON'
bindings '`claude` · `claude-fable-5` · `high`' '`claude` · `claude-fable-5` · `xhigh`'
stamp_host
check "one model at two efforts passes" pf
check "one model at two efforts is probed once per effort" \
  bash -c "[ \"\$(wc -l < '$LOG/claude.calls' | tr -d ' ')\" = 2 ] && grep -q -- '--effort high' '$LOG/claude.calls' && grep -q -- '--effort xhigh' '$LOG/claude.calls'"

bindings '`claude` · `claude-sonnet-5` · `high`' '`claude` · `claude-fable-5` · `high`'
stamp_host
check "two distinct models pass" pf
check "two distinct models are probed once each" [ "$(calls claude)" = 2 ]

# --- bindings shape ---------------------------------------------------------------------

rm "$HOST/.sinan/bindings.md"
fails_naming "missing bindings file" 'bindings.md not found'
bindings '`claude` · `claude-opus-5` · `high`' ''
sed -i.bak '/Reviewer/d' "$HOST/.sinan/bindings.md"; rm -f "$HOST/.sinan/bindings.md.bak"
fails_naming "missing Reviewer line" 'no Reviewer line'
bindings '`claude` · `opus` · `high`' '`claude` · `claude-opus-5` · `high`'
fails_naming "family alias opus is refused" "'opus' is a family alias"
bindings '`claude` · `claude-opus` · `high`' '`claude` · `claude-opus-5` · `high`'
fails_naming "versionless claude-opus is refused" 'family alias'
bindings '`codex` · `gpt` · `high`' '`claude` · `claude-opus-5` · `high`'
fails_naming "bare gpt is refused" 'family alias'
bindings '`gemini` · `gemini-3` · `high`' '`claude` · `claude-opus-5` · `high`'
fails_naming "unknown runtime is refused" "runtime 'gemini'"
bindings '`claude` · `claude-opus-5` · `ultra`' '`claude` · `claude-opus-5` · `high`'
fails_naming "an effort the runtime lacks is refused" "effort 'ultra'"
bindings '`claude` · `claude-opus-5`' '`claude` · `claude-opus-5` · `high`'
fails_naming "a two-part binding is refused" 'not a `runtime · exact model id · effort` triple'
bindings 'claude / claude-opus-5 / high' 'claude / claude-opus-5 / high'
stamp_host
check "slash-separated triples without backticks parse" pf
check "the orchestrator model is validated too" \
  bash -c "! '$PREFLIGHT' --repo '$HOST' --orchestrator-runtime claude --orchestrator-model opus --orchestrator-effort high --branch loop/x >/dev/null 2>'$WORK/err' && grep -q \"FAIL orchestrator: 'opus' is a family alias\" '$WORK/err'"

# Pair policy applies before projection or availability probes.
bindings '`claude` · `claude-opus-5` · `xhigh`' '`claude` · `claude-opus-5` · `high`'
fails_naming "a weaker reviewer effort is refused" 'Reviewer effort is weaker'
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-sonnet-5` · `high`'
fails_naming "a weaker reviewer family is refused" 'Reviewer model family is weaker'
check "invalid pairs are refused before availability probes" test "$(calls claude)" = 0

# --- Claude frontmatter: the projection is code -----------------------------------------

bindings '`claude` · `claude-fable-5` · `high`' '`claude` · `claude-fable-5` · `xhigh`'
cp "$SRC"/agents/claude/*.md "$HOST/.claude/agents/"   # shipped defaults: drift
fails_naming "frontmatter drift stamps and stops" 'stamped .claude/agents/sinan-agent-builder.md, .claude/agents/sinan-agent-reviewer.md'
check "the stop names the commit-and-restart step" \
  bash -c "grep -q 'commit the stamp before creating the worktree' '$WORK/err' && grep -q 'restart the runtime' '$WORK/err'"
check "the stamp wrote the bound model and effort" \
  bash -c "grep -qx 'model: claude-fable-5' '$HOST/.claude/agents/sinan-agent-reviewer.md' && grep -qx 'effort: xhigh' '$HOST/.claude/agents/sinan-agent-reviewer.md' && grep -qx 'effort: high' '$HOST/.claude/agents/sinan-agent-builder.md'"
check "the stamp touched only the two frontmatter lines" \
  bash -c "cd '$HOST' && [ \"\$(git diff --numstat -- .claude/agents/sinan-agent-reviewer.md | cut -f1,2)\" = \"\$(printf '2\t2')\" ]"
( cd "$HOST" && git commit -qam "stamp" )
check "after committing the stamp, preflight passes" pf
check "the paste block carries the stamped values" grep -qx 'Sinan-Reviewer-Effort: xhigh' "$WORK/out"
sed -i.bak 's/^name: sinan-agent-builder$/name: sinan-agent-worker/' "$HOST/.claude/agents/sinan-agent-builder.md"
rm -f "$HOST/.claude/agents/sinan-agent-builder.md.bak"
fails_naming "a renamed Claude definition is refused" "name='sinan-agent-worker'"
( cd "$HOST" && git checkout -q -- .claude/agents )
rm "$HOST/.claude/agents/sinan-agent-reviewer.md"
fails_naming "a missing Claude definition is refused" 'sinan-agent-reviewer.md — run install.sh'
( cd "$HOST" && git checkout -q -- .claude/agents )

# --stamp mode: the same projection, for install.sh and sinan-setup
cp "$SRC"/agents/claude/*.md "$HOST/.claude/agents/"
check "--stamp projects the bindings in place and exits 0" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' >'$WORK/out' 2>'$WORK/err' && grep -qx 'model: claude-fable-5' '$HOST/.claude/agents/sinan-agent-builder.md' && grep -q 'stamped' '$WORK/err'"
check "--stamp prints the stamped names, relative, on stdout" \
  bash -c "[ \"\$(cat '$WORK/out')\" = \"\$(printf 'sinan-agent-builder.md\nsinan-agent-reviewer.md')\" ]"
check "--stamp is idempotent" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' >'$WORK/out' 2>'$WORK/err' && grep -q 'nothing stamped' '$WORK/err' && [ ! -s '$WORK/out' ]"
# a host's own definition beside sinan's is never read or rewritten in place
printf 'not frontmatter at all\n' > "$HOST/.claude/agents/mine.md"
check "--stamp in place touches only sinan's role definitions" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' >/dev/null 2>&1 && [ \"\$(cat '$HOST/.claude/agents/mine.md')\" = 'not frontmatter at all' ]"
rm -f "$HOST/.claude/agents/mine.md"
rm -rf "$WORK/projected"
check "--stamp --from/--to projects shipped definitions into another directory" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' --from '$SRC/agents/claude' --to '$WORK/projected' 2>/dev/null && grep -qx 'effort: xhigh' '$WORK/projected/sinan-agent-reviewer.md' && cmp -s '$SRC/agents/claude/sinan-agent-builder.md' <(sed 's/^model: claude-fable-5$/model: claude-opus-5/' '$WORK/projected/sinan-agent-builder.md')"
check "--stamp refuses a malformed binding" \
  bash -c "printf -- '- **Builder:** \`claude\` · \`opus\` · \`high\`\n' >> '$HOST/.sinan/bindings.md'; ! '$PREFLIGHT' --stamp --repo '$HOST' 2>'$WORK/err' && grep -q 'family alias' '$WORK/err'"
( cd "$HOST" && git checkout -q -- .claude/agents )
bindings '`codex` · `gpt-5.6-sol` · `high`' '`codex` · `gpt-5.6-sol` · `high`'
cp "$HOST/.claude/agents/sinan-agent-builder.md" "$WORK/builder.before"
check "--stamp with no Claude role stamps nothing" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' 2>'$WORK/err' && grep -q 'nothing to stamp' '$WORK/err' && cmp -s '$WORK/builder.before' '$HOST/.claude/agents/sinan-agent-builder.md'"

# --- Codex definitions --------------------------------------------------------------------

ORCH=(--orchestrator-runtime codex --orchestrator-model gpt-5.6-sol --orchestrator-effort high)
bindings '`codex` · `gpt-5.6-sol` · `high`' '`codex` · `gpt-5.6-sol` · `high`'
check "all-Codex bindings pass natively" pf
check "native Codex roles need no probe of the orchestrator's model" [ "$(calls codex)" = 0 ]
printf '\nmodel = "gpt-5.6-sol"\n' >> "$HOST/.codex/agents/sinan_agent_builder.toml"
fails_naming "a Codex TOML pinning model is refused" 'must not set model'
cp "$SRC/agents/codex/sinan_agent_builder.toml" "$HOST/.codex/agents/sinan_agent_builder.toml"
printf '\nsandbox_mode = "read-only"\n' >> "$HOST/.codex/agents/sinan_agent_reviewer.toml"
fails_naming "a Codex TOML pinning sandbox_mode is refused" 'must not set sandbox_mode'
cp "$SRC/agents/codex/sinan_agent_reviewer.toml" "$HOST/.codex/agents/sinan_agent_reviewer.toml"
sed -i.bak 's/^developer_instructions =/role_instructions =/' "$HOST/.codex/agents/sinan_agent_reviewer.toml"
rm -f "$HOST/.codex/agents/sinan_agent_reviewer.toml.bak"
fails_naming "a Codex TOML without developer_instructions is refused" 'no developer_instructions'
cp "$SRC/agents/codex/sinan_agent_reviewer.toml" "$HOST/.codex/agents/sinan_agent_reviewer.toml"
bindings '`codex` · `gpt-5.6-terra` · `high`' '`codex` · `gpt-5.6-sol` · `high`'
check "a distinct Codex model is probed through codex exec" \
  bash -c "'$PREFLIGHT' --repo '$HOST' ${ORCH[*]} --branch loop/x >/dev/null 2>&1 && grep -q -- '--sandbox read-only' '$LOG/codex.calls' && [ \"\$(wc -l < '$LOG/codex.calls' | tr -d ' ')\" = 1 ]"
check "the Codex probe carries the bound effort the way sinan-agent-run does" \
  grep -q -- '-c model_reasoning_effort="high"' "$LOG/codex.calls"
FAKE_MODE=unavailable fails_naming "an unavailable Codex model fails" 'probe of codex gpt-5.6-terra · high failed'
FAKE_MODE=failed_turn fails_naming "a Codex probe whose turn fails is a failure" 'turn.failed'
FAKE_MODE=wrong_model fails_naming "a Codex probe whose stream names another model fails" 'not the bound model'
FAKE_MODE=u2028_event check "a Codex probe JSONL stream with literal U+2028/U+2029/U+0085 and blank lines passes" pf
status=0
FAKE_MODE=bare_u2028_line pf || status=$?
check "a Codex probe JSONL stream with a blank line before a bare U+2028 line fails as malformed JSONL" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$status" "$WORK/out" "$WORK/err" <<'PY'
import sys
from pathlib import Path

rc = int(sys.argv[1])
out = Path(sys.argv[2]).read_text(encoding="utf-8")
err = Path(sys.argv[3]).read_text(encoding="utf-8")
if rc != 1:
    raise SystemExit(f"expected exit 1, got {rc}")
if out:
    raise SystemExit(f"failed preflight printed stdout: {out!r}")
if "Traceback" in err:
    raise SystemExit(f"unexpected traceback on stderr: {err!r}")
fails = [line for line in err.split("\n") if line.startswith("sinan-preflight: FAIL ")]
if len(fails) != 1 or not fails[0].startswith(
    "sinan-preflight: FAIL probe of codex gpt-5.6-terra · high returned malformed JSONL:"
):
    raise SystemExit(f"unexpected FAIL lines: {fails!r}")
PY
status=0
FAKE_MODE=u2028_prefixed_json pf || status=$?
check "a Codex probe JSONL record prefixed with literal U+2028 fails as malformed JSONL" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$status" "$WORK/out" "$WORK/err" <<'PY'
import sys
from pathlib import Path

rc = int(sys.argv[1])
out = Path(sys.argv[2]).read_text(encoding="utf-8")
err = Path(sys.argv[3]).read_text(encoding="utf-8")
if rc != 1:
    raise SystemExit(f"expected exit 1, got {rc}")
if out:
    raise SystemExit(f"failed preflight printed stdout: {out!r}")
if "Traceback" in err:
    raise SystemExit(f"unexpected traceback on stderr: {err!r}")
fails = [line for line in err.split("\n") if line.startswith("sinan-preflight: FAIL ")]
if len(fails) != 1 or not fails[0].startswith(
    "sinan-preflight: FAIL probe of codex gpt-5.6-terra · high returned malformed JSONL:"
):
    raise SystemExit(f"unexpected FAIL lines: {fails!r}")
PY
status=0
FAKE_MODE=u2028_unterminated_turn_failed pf || status=$?
check "a zero-exit Codex probe with an unterminated final turn.failed event preserves literal U+2028/U+2029/U+0085" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$status" "$WORK/out" "$WORK/err" <<'PY'
import sys
from pathlib import Path

rc = int(sys.argv[1])
out = Path(sys.argv[2]).read_text(encoding="utf-8")
err = Path(sys.argv[3]).read_text(encoding="utf-8")
if rc != 1:
    raise SystemExit(f"expected exit 1, got {rc}")
if out:
    raise SystemExit(f"failed preflight printed stdout: {out!r}")
if "Traceback" in err:
    raise SystemExit(f"unexpected traceback on stderr: {err!r}")
fails = [line for line in err.split("\n") if line.startswith("sinan-preflight: FAIL ")]
want = "sinan-preflight: FAIL probe of codex gpt-5.6-terra · high reported turn.failed: 'quota\\u2028line\\u2029para\\x85nel'"
if fails != [want]:
    raise SystemExit(f"expected {[want]!r}, got {fails!r}")
PY
status=0
FAKE_MODE=u2028_error_json pf || status=$?
check "a failed Codex probe JSON error payload with literal U+2028/U+2029/U+0085 preserves the full message" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$status" "$WORK/out" "$WORK/err" <<'PY'
import sys
from pathlib import Path

rc = int(sys.argv[1])
out = Path(sys.argv[2]).read_text(encoding="utf-8")
err = Path(sys.argv[3]).read_text(encoding="utf-8")
if rc != 1:
    raise SystemExit(f"expected exit 1, got {rc}")
if out:
    raise SystemExit(f"failed preflight printed stdout: {out!r}")
if "Traceback" in err:
    raise SystemExit(f"unexpected traceback on stderr: {err!r}")
fails = [line for line in err.split("\n") if line.startswith("sinan-preflight: FAIL ")]
want = "sinan-preflight: FAIL probe of codex gpt-5.6-terra · high failed (exit 1): \u2028quota\u2028line\u2029para\u0085"
if fails != [want]:
    raise SystemExit(f"expected {[want]!r}, got {fails!r}")
PY

# --- native Claude path: ambient overrides -------------------------------------------------

ORCH=(--orchestrator-runtime claude --orchestrator-model claude-opus-5 --orchestrator-effort high)
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `xhigh`'
stamp_host
CLAUDE_CODE_SUBAGENT_MODEL=claude-sonnet-5 fails_naming "a conflicting ambient CLAUDE_CODE_SUBAGENT_MODEL fails" 'ambient CLAUDE_CODE_SUBAGENT_MODEL'
CLAUDE_CODE_EFFORT_LEVEL=high fails_naming "an ambient effort that conflicts with one native role fails" "ambient CLAUDE_CODE_EFFORT_LEVEL='high' outranks the native Reviewer"
CLAUDE_CODE_SUBAGENT_MODEL=claude-opus-5 check "an ambient model equal to every native role's binding passes" pf

# --- adapter launches ---------------------------------------------------------------------

bindings '`codex` · `gpt-5.6-sol` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host
check "a Codex adapter role without --sandbox defaults to workspace-write" pf
check "preflight logs the defaulted Codex sandbox" \
  grep -q 'Builder Codex adapter sandbox: workspace-write (default)' "$WORK/err"
check "the paste block prints the adapter launch with exact values" \
  grep -qx '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>' "$WORK/out"
check "adapter roles are marked in the table and trailers" \
  bash -c "grep -qx '| Builder | Codex | gpt-5.6-sol | high | adapter |' '$WORK/out' && grep -qx 'Sinan-Builder-Launch: adapter' '$WORK/out'"
block_is "the adapter block keeps its heading and its order" <<'BLOCK'
Publication: none
Run report: .sinan/runs/<stamp>-loop~x.md

Adapter launches (self-contained prompt on stdin, host-captured output, no foreground cap):
  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>

Sinan-Iteration: <i>/<N>
Sinan-Role: <worker | fixer>
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Codex
Sinan-Builder-Launch: adapter
Sinan-Builder-Model: gpt-5.6-sol
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Claude Code
Sinan-Reviewer-Launch: native
Sinan-Reviewer-Model: claude-opus-5
Sinan-Reviewer-Effort: high
BLOCK
check "an explicit --sandbox overrides the Codex adapter default" pf --sandbox danger-full-access
check "preflight logs the overridden Codex sandbox" \
  grep -q 'Builder Codex adapter sandbox: danger-full-access (override)' "$WORK/err"
check "the paste block prints the explicit --sandbox override" \
  grep -qx '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox danger-full-access --timeout-seconds 1800 --cwd <worktree>' "$WORK/out"

bindings '`codex` · `gpt-5.6-sol` · `high`' '`codex` · `gpt-5.6-sol` · `xhigh`'
check "two Codex adapter roles default without --sandbox" pf
check "both defaulted Codex adapter roles carry workspace-write" \
  bash -c "grep -qx '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>' '$WORK/out' && grep -qx '  reviewer: .sinan/bin/sinan-agent-run --runtime codex --role reviewer --model gpt-5.6-sol --effort xhigh --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>' '$WORK/out'"
check "explicit --sandbox overrides both Codex adapter roles" pf --sandbox read-only
check "explicit --sandbox override reaches both Codex adapter roles" \
  bash -c "grep -qx '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox read-only --timeout-seconds 1800 --cwd <worktree>' '$WORK/out' && grep -qx '  reviewer: .sinan/bin/sinan-agent-run --runtime codex --role reviewer --model gpt-5.6-sol --effort xhigh --sandbox read-only --timeout-seconds 1800 --cwd <worktree>' '$WORK/out'"

bindings '`codex` · `gpt-5.6-sol` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host
chmod -x "$HOST/.sinan/bin/sinan-agent-run"
fails_naming "a non-executable runner fails an adapter role" 'sinan-agent-run is missing or not executable'
chmod +x "$HOST/.sinan/bin/sinan-agent-run"
mv "$FAKE_BIN/codex" "$FAKE_BIN/codex.off"
fails_naming "an adapter role whose target CLI is missing fails" "'codex' is not on PATH"
mv "$FAKE_BIN/codex.off" "$FAKE_BIN/codex"
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host
fails_naming "--sandbox is refused when no Codex adapter role is bound" '--sandbox applies only when a role is a Codex adapter launch' --sandbox workspace-write
check "--sandbox is refused with --stamp" \
  bash -c "! '$PREFLIGHT' --stamp --repo '$HOST' --sandbox workspace-write >/dev/null 2>'$WORK/err' && grep -q -- '--sandbox applies only without --stamp' '$WORK/err'"
ORCH=(--orchestrator-runtime codex --orchestrator-model gpt-5.6-sol --orchestrator-effort high)
bindings '`codex` · `gpt-5.6-sol` · `high`' '`claude` · `claude-opus-5` · `high`'
fails_naming "--sandbox is refused when Codex roles are native rather than adapter" '--sandbox applies only when a role is a Codex adapter launch' --sandbox workspace-write
CLAUDE_CODE_SUBAGENT_MODEL=claude-sonnet-5 check "an adapter Claude role ignores ambient overrides (the adapter replaces them)" pf
check "the Claude adapter launch line carries no sandbox" \
  grep -qx '  reviewer: .sinan/bin/sinan-agent-run --runtime claude --role reviewer --model claude-opus-5 --effort high --timeout-seconds 1800 --cwd <worktree>' "$WORK/out"

# --- Antigravity (agy) orchestrator, definitions, probes, and adapter ----------------------

ORCH=(--orchestrator-runtime agy --orchestrator-model gemini-4-neon-high --orchestrator-effort high)
bindings '`agy` · `gemini-4-neon-high` · `high`' '`agy` · `gemini-4-neon-high` · `high`'
check "all-Antigravity bindings pass" pf
check "Antigravity roles always launch through the adapter, even under an agy orchestrator" \
  bash -c "grep -qx '| Builder | Antigravity | gemini-4-neon-high | high | adapter |' '$WORK/out' && grep -qx '| Reviewer | Antigravity | gemini-4-neon-high | high | adapter |' '$WORK/out'"
check "Antigravity orchestrator row records Antigravity runtime" \
  grep -qx '| Orchestrator | Antigravity | gemini-4-neon-high | high | — |' "$WORK/out"
check "Antigravity adapter launch line carries no sandbox" \
  grep -qx '  builder: .sinan/bin/sinan-agent-run --runtime agy --role builder --model gemini-4-neon-high --effort high --timeout-seconds 1800 --cwd <worktree>' "$WORK/out"
check "Antigravity orchestrator own selection is not probed" [ "$(calls agy)" = 0 ]
fails_naming "--sandbox is refused for Antigravity-only adapter roles" '--sandbox applies only when a role is a Codex adapter launch' --sandbox workspace-write

bindings '`agy` · `gemini-4-neon-high` · `high`' '`agy` · `gemini-4-neon-xhigh` · `xhigh`'
check "distinct Antigravity model/effort passes and probes once" pf
check "distinct Antigravity selection is probed once with plan mode and stream-json" \
  bash -c "[ \"\$(wc -l < '$LOG/agy.calls' | tr -d ' ')\" = 1 ] && grep -q -- '--model gemini-4-neon-xhigh --effort xhigh --mode plan --input-format stream-json --output-format stream-json' '$LOG/agy.calls'"
check "Antigravity probe sends a stream-json user event on stdin" \
  grep -q '"event": "user"' "$LOG/agy.stdin"
FAKE_MODE=unavailable fails_naming "an unavailable Antigravity model fails" 'probe of agy gemini-4-neon-xhigh · xhigh failed'
check "a failed Antigravity probe is never retried" [ "$(calls agy)" = 1 ]
status=0
FAKE_MODE=u2028_unavailable pf || status=$?
check "a failed Antigravity probe JSON error payload with literal U+2028/U+2029/U+0085 preserves the full message" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$status" "$WORK/out" "$WORK/err" <<'PY'
import sys
from pathlib import Path

rc = int(sys.argv[1])
out = Path(sys.argv[2]).read_text(encoding="utf-8")
err = Path(sys.argv[3]).read_text(encoding="utf-8")
if rc != 1:
    raise SystemExit(f"expected exit 1, got {rc}")
if out:
    raise SystemExit(f"failed preflight printed stdout: {out!r}")
if "Traceback" in err:
    raise SystemExit(f"unexpected traceback on stderr: {err!r}")
fails = [line for line in err.split("\n") if line.startswith("sinan-preflight: FAIL ")]
want = "sinan-preflight: FAIL probe of agy gemini-4-neon-xhigh · xhigh failed (exit 1): model gemini-4-neon-xhigh\u2028line\u2029para\u0085 not recognized"
if fails != [want]:
    raise SystemExit(f"expected {[want]!r}, got {fails!r}")
PY
# Direct unit check on probe_detail(): subprocess text=True normalizes CRLF to
# LF before probe_detail() runs, so exercise raw CRLF, unterminated final
# records, horizontal whitespace padding, leading/trailing U+2028/U+2029/U+0085,
# and plain-text stderr fallback directly.
check "probe_detail handles raw CRLF, blank lines, unterminated records, and literal U+2028/U+2029/U+0085" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$PREFLIGHT" <<'PY'
import importlib.util
import sys
from importlib.machinery import SourceFileLoader

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_loader("lp", SourceFileLoader("lp", sys.argv[1]))
lp = importlib.util.module_from_spec(spec)
sys.modules["lp"] = lp
spec.loader.exec_module(lp)

cases = [
    (
        "crlf_codex_error_with_blank_lines",
        ' \t{"type":"turn.failed","error":{"message":"quota\u2028line\u2029para\u0085"}}\t \r\n \t \r\n',
        "",
        ": quota\u2028line\u2029para\u0085",
    ),
    (
        "unterminated_agy_error_after_noise",
        'noise\r\n \t{"event":"result","result":{"status":"ERROR","response":"","error":"agy\u2028line\u2029para\u0085"}}\t ',
        "",
        ": agy\u2028line\u2029para\u0085",
    ),
    (
        "string_error_preserves_leading_and_trailing_unicode_seps",
        '{"error":"\u2028raw\u2029err\u0085"}\n',
        "",
        ": \u2028raw\u2029err\u0085",
    ),
    (
        "escaped_crlf_trimmed_around_unicode_seps",
        '{"type":"turn.failed","error":{"message":"\\r\\n\u2028quota\u2029line\u0085\\r\\n"}}\n',
        "",
        ": \u2028quota\u2029line\u0085",
    ),
    (
        "separator_only_string_error",
        '{"error":"\u2028\u2029\u0085"}\n',
        "",
        ": \u2028\u2029\u0085",
    ),
    (
        "separator_only_dict_error_message",
        '{"type":"turn.failed","error":{"message":"\u2028\u2029\u0085"}}\n',
        "",
        ": \u2028\u2029\u0085",
    ),
    (
        "leading_u2028_not_stripped_into_json",
        '\u2028{"type":"error","message":"smuggled"}\n',
        "",
        ': \u2028{"type":"error","message":"smuggled"}',
    ),
    (
        "whitespace_only_later_json_error_skipped",
        '{"type":"error","message":"earlier\u2028line\u2029para\u0085"}\n{"type":"error","message":" \\t "}\n',
        "",
        ": earlier\u2028line\u2029para\u0085",
    ),
    (
        "plain_text_stderr_fallback_preserves_unicode_seps",
        "noise\n",
        "first\r\n \t\u2028plain\u2029line\u0085\t \r\n \t \r\n",
        ": \u2028plain\u2029line\u0085",
    ),
    (
        "separator_only_plain_text_stderr_fallback",
        "",
        "warning\n\u2028\n",
        ": \u2028",
    ),
    (
        "blank_streams_empty",
        " \t \r\n",
        " \t \r\n\r\n",
        "",
    ),
]
for label, stdout, stderr, expected in cases:
    actual = lp.probe_detail(stdout, stderr)
    if actual != expected:
        raise SystemExit(
            f"probe_detail({label}): expected {expected!r}, got {actual!r}"
        )
PY
FAKE_MODE=error_status fails_naming "an Antigravity probe with ERROR status fails" "non-success status 'ERROR': quota reached"
FAKE_MODE=wrong_model fails_naming "an Antigravity probe answered by another model fails" 'not the bound model'
FAKE_MODE=malformed fails_naming "an Antigravity probe returning malformed stream JSON fails" 'returned malformed stream JSON'
FAKE_MODE=hang fails_naming "a hung Antigravity probe times out by name" 'timed out after 1s' --probe-timeout-seconds 1

bindings '`agy` · `gemini-4-neon` · `high`' '`agy` · `gemini-4-neon` · `xhigh`'
check "unsuffixed versioned Antigravity model ids pass" pf
bindings '`agy` · `gemini-4-neon-low` · `high`' '`agy` · `gemini-4-neon-high` · `high`'
fails_naming "conflicting Antigravity model effort suffix is refused" "conflicts with effort 'high'"
bindings '`agy` · `gemini-4-neon` · `ultra`' '`agy` · `gemini-4-neon` · `ultra`'
fails_naming "effort ultra is refused for Antigravity" "effort 'ultra'"
bindings '`agy` · `gemini` · `high`' '`agy` · `gemini-4-neon-high` · `high`'
fails_naming "bare gemini alias is refused" 'family alias'

bindings '`agy` · `gemini-4-neon-high` · `high`' '`agy` · `gemini-4-neon-high` · `high`'
sed -i.bak '2a\
model: pro
' "$HOST/.agents/agents/sinan-agent-builder/agent.md"
rm -f "$HOST/.agents/agents/sinan-agent-builder/agent.md.bak"
fails_naming "an Antigravity definition pinning model is refused" 'must not set model'
cp "$SRC/agents/agy/sinan-agent-builder/agent.md" "$HOST/.agents/agents/sinan-agent-builder/agent.md"
sed -i.bak '2a\
commandExecutionPolicy: eager
' "$HOST/.agents/agents/sinan-agent-reviewer/agent.md"
rm -f "$HOST/.agents/agents/sinan-agent-reviewer/agent.md.bak"
fails_naming "an Antigravity definition pinning commandExecutionPolicy is refused" 'must not set commandExecutionPolicy'
cp "$SRC/agents/agy/sinan-agent-reviewer/agent.md" "$HOST/.agents/agents/sinan-agent-reviewer/agent.md"
sed -i.bak '/- run_command/d' "$HOST/.agents/agents/sinan-agent-builder/agent.md"
rm -f "$HOST/.agents/agents/sinan-agent-builder/agent.md.bak"
fails_naming "an Antigravity definition missing required tools is refused" 'missing required tools: run_command'
cp "$SRC/agents/agy/sinan-agent-builder/agent.md" "$HOST/.agents/agents/sinan-agent-builder/agent.md"
rm "$HOST/.agents/agents/sinan-agent-reviewer/agent.md"
fails_naming "a missing Antigravity definition is refused" 'sinan-agent-reviewer/agent.md — run install.sh'
cp "$SRC/agents/agy/sinan-agent-reviewer/agent.md" "$HOST/.agents/agents/sinan-agent-reviewer/agent.md"

bindings '`codex` · `gpt-5.6-sol` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host
check "Antigravity orchestrator can dispatch Codex builder and Claude reviewer without --sandbox" pf
check "both cross-runtime roles under Antigravity orchestrator are adapter launches" \
  bash -c "grep -qx 'Sinan-Orchestrator-Runtime: Antigravity' '$WORK/out' && grep -qx 'Sinan-Builder-Launch: adapter' '$WORK/out' && grep -qx 'Sinan-Reviewer-Launch: adapter' '$WORK/out'"

bindings '`claude` · `claude-opus-5` · `high`' '`codex` · `gpt-5.6-sol` · `xhigh`'
stamp_host
check "Antigravity orchestrator accepts --sandbox when only the reviewer is a Codex adapter" pf --sandbox read-only
check "preflight logs the overridden Codex reviewer sandbox" \
  grep -q 'Reviewer Codex adapter sandbox: read-only (override)' "$WORK/err"
check "mixed adapter --sandbox override applies to the Codex reviewer and omits --sandbox on the Claude builder" \
  bash -c "grep -qx '  builder: .sinan/bin/sinan-agent-run --runtime claude --role builder --model claude-opus-5 --effort high --timeout-seconds 1800 --cwd <worktree>' '$WORK/out' && grep -qx '  reviewer: .sinan/bin/sinan-agent-run --runtime codex --role reviewer --model gpt-5.6-sol --effort xhigh --sandbox read-only --timeout-seconds 1800 --cwd <worktree>' '$WORK/out'"

ORCH=(--orchestrator-runtime claude --orchestrator-model claude-opus-5 --orchestrator-effort high)
bindings '`claude` · `claude-opus-5` · `high`' '`agy` · `gemini-4-neon-xhigh` · `xhigh`'
stamp_host
check "Claude orchestrator can dispatch Antigravity reviewer" pf
check "Claude orchestrator marks Antigravity reviewer as adapter" \
  bash -c "grep -qx 'Sinan-Reviewer-Runtime: Antigravity' '$WORK/out' && grep -qx 'Sinan-Reviewer-Launch: adapter' '$WORK/out'"

# --- publication ---------------------------------------------------------------------------

ORCH=(--orchestrator-runtime claude --orchestrator-model claude-opus-5 --orchestrator-effort high)
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`' 'pr'
# A real push can succeed too. The preflight must leave the remote unchanged.
before_push="$(git -C "$ORIGIN" show-ref)"
check "publication pr passes with origin, gh, push permission, and an upstream" pf --branch feat/x
check "the push permission probe leaves origin unchanged" \
  test "$(git -C "$ORIGIN" show-ref)" = "$before_push"
check "the paste block reports the publication" grep -q '^Publication: pr — origin .*, branch feat/x$' "$WORK/out"
check "gh auth is checked against origin's host" grep -qx 'auth status --hostname github.com' "$LOG/gh.calls"
FAKE_GH=fail fails_naming "unauthenticated gh fails" 'gh auth status' --branch feat/x
mv "$FAKE_BIN/gh" "$FAKE_BIN/gh.off"
fails_naming "missing gh fails" 'is not on PATH' --branch feat/x
mv "$FAKE_BIN/gh.off" "$FAKE_BIN/gh"
( cd "$HOST" && git remote set-url origin "$NOWHERE_URL" )
fails_naming "a push the remote cannot take fails" 'git push --dry-run' --branch feat/x
( cd "$HOST" && git remote set-url origin "$ORIGIN_URL" )
( cd "$HOST" && git branch --unset-upstream main )
fails_naming "a default branch with no upstream fails" "default branch 'main' has no upstream" --branch feat/x
( cd "$HOST" && git branch -u origin/main main >/dev/null 2>&1 )
# F10: check_publication() must check the resolved default branch's upstream,
# not hardcoded "main": here main has an upstream while bound develop does not.
( cd "$HOST" && git branch develop )
sed -i.bak 's/^- \*\*Default branch:\*\*.*/- **Default branch:** `develop`/' "$HOST/.sinan/bindings.md"
rm -f "$HOST/.sinan/bindings.md.bak"
fails_naming "publication pr checks the resolved default branch's upstream, not main" "default branch 'develop' has no upstream" --branch feat/x
( cd "$HOST" && git push -q -u origin develop )
check "publication pr passes once the bound default branch tracks its upstream" pf --branch feat/x
check "publication pr logs the bound default branch's upstream" grep -q 'ok   default branch develop tracks origin/develop' "$WORK/err"
( cd "$HOST" && git branch -D develop >/dev/null 2>&1 && git push -q origin :develop >/dev/null 2>&1 )
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`' 'pr'
# a present-but-empty Default branch binding is a named refusal, never a
# silent fall-through to origin/HEAD: the line exists to outrank discovery, so
# a mangled value would check the branch the host bound away from. sinan-land
# refuses the same line, from the same sinan_defs function.
empty_default_binding() {
  sed -i.bak 's/^- \*\*Default branch:\*\*.*/- **Default branch:**/' "$HOST/.sinan/bindings.md"
  rm -f "$HOST/.sinan/bindings.md.bak"
}
empty_default_binding
fails_naming "a present-but-empty Default branch binding is refused" 'present but empty' --branch feat/x
# and refused on a host with no Publication binding at all, which is every
# host by default: the binding is host configuration, not publication state,
# so it cannot be checked only on the `pr` path — that left the ordinary host
# passing preflight, running the whole loop, and hearing about the broken line
# from sinan-land at landing time.
#
# The refusal comes first, and that claim has two halves no single fixture can
# carry. Here the reviewer is bound to a model its installed frontmatter does
# not carry, so stamp_claude_definitions() raises too: the binding is only the
# named failure if it was read before the stamp.
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-sonnet-5` · `high`'
empty_default_binding
fails_naming "the empty binding is refused before the frontmatter stamp" 'present but empty'
# And here the same bindings are stamped into the frontmatter first, so
# nothing stamps and nothing else stops the run: a preflight that got past the
# binding reaches the availability probes, and `calls claude` counts them. The
# reviewer keeps a model of its own — one probe is skipped as the
# orchestrator's own selection, so two matching roles would leave the count at
# 0 whatever the ordering. That is what makes the count an assertion rather
# than a decoration: under the mismatched fixture above it stayed 0 for any
# placement of the binding check, because the stamp raised first either way.
# Measured on this pair, moving check_default_branch(args.repo, bindings) below
# the probe loop in bin/sinan-preflight — 117 passed, 2 failed, this check
# among them; deleting the call outright — 116 passed, 4 failed. Under the
# fixture this replaced, both mutants left it reporting ok.
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-sonnet-5` · `high`'
stamp_host
empty_default_binding
fails_naming "the empty binding is refused with publication none as well" 'present but empty'
check "the empty binding is refused before any availability probe" \
  test "$(calls claude)" = 0
# The skeleton's `Base:` is resolved on every host, so a host that binds no
# default branch, has no origin/HEAD and holds neither main nor master now
# fails here by name — where before only a `pr` host reached the resolution.
# Deliberate: §2 needs the same answer one step later, with the worktree
# already made. A separate host, because the shared one is on main.
NOBASE="$WORK/nobase"
mkdir -p "$NOBASE"
(
  cd "$NOBASE"
  git init -q
  git symbolic-ref HEAD refs/heads/trunk
  git config user.email sinan@example.invalid
  git config user.name  sinan-preflight
  mkdir -p .claude/agents .sinan/bin
  cp "$SRC"/agents/claude/*.md .claude/agents/
  cp "$SRC/bin/sinan-agent-run" "$SRC/bin/sinan_defs.py" .sinan/bin/
  chmod +x .sinan/bin/sinan-agent-run
  {
    printf '# sinan bindings\n\n## sinan settings\n\n'
    printf -- '- **Builder:** `claude` · `claude-opus-5` · `high`\n'
    printf -- '- **Reviewer:** `claude` · `claude-opus-5` · `high`\n'
  } > .sinan/bindings.md
  echo host > README.md
  git add -A && git commit -qm host
) || bad "could not build the no-default-branch host"
"$PREFLIGHT" --stamp --repo "$NOBASE" >/dev/null 2>&1
if "$PREFLIGHT" --repo "$NOBASE" "${ORCH[@]}" --branch loop/x >"$WORK/out" 2>"$WORK/err"; then
  bad "an unresolvable default branch fails by name (exited 0)"
elif ! grep -q 'FAIL cannot resolve the default branch' "$WORK/err"; then
  bad "an unresolvable default branch fails by name — not named: $(grep FAIL "$WORK/err" | head -1)"
elif [[ -s "$WORK/out" ]]; then
  bad "an unresolvable default branch fails by name — it printed a skeleton anyway"
else
  ok "an unresolvable default branch fails by name, on a host that publishes nothing"
fi

# The `Base:` line names a ref §2 hands to `git worktree add`, so it must
# resolve here and now. Both forms are asserted on a host whose default is
# `trunk`, not the shared fixture's `main`: a `Base:` that ignored the
# resolved default and printed a constant would pass every check above.
( cd "$NOBASE" && git branch -m trunk && printf -- '- **Default branch:** `trunk`\n' >> .sinan/bindings.md )
base_line() { # $1 label, $2 expected `Base:` value
  if ! "$PREFLIGHT" --repo "$NOBASE" "${ORCH[@]}" --branch loop/x >"$WORK/out" 2>"$WORK/err"; then
    bad "$1 (preflight failed: $(grep FAIL "$WORK/err" | head -1))"
  else
    check "$1" grep -qxF "**Base:** \`$2\`" "$WORK/out"
  fi
}
# no origin at all — an ordinary publication-none host. `origin/trunk` there is
# a ref `git worktree add` refuses as an invalid reference.
base_line "Base names the local default where no origin/<default> exists" trunk
check "the local-branch base is logged as such on stderr" \
  grep -q 'ok   base branch: trunk (no origin/trunk tracking ref)' "$WORK/err"
( cd "$NOBASE" && git init -q --bare "$WORK/nobase-origin.git" \
    && git remote add origin "$WORK/nobase-origin.git" && git push -q origin trunk )
base_line "Base names origin/<default> once that remote-tracking ref exists" origin/trunk
# the third form is the first self-hosted loop's incident: sinan-setup §3b
# commits bindings to the default and asks for no push, so a base of
# origin/<default> cut that run's worktree from a tip with no bindings and no
# plan, and nothing failed loudly
( cd "$NOBASE" && echo local >> README.md && git commit -qam 'local, unpushed' )
base_line "Base names the local default while it carries commits origin lacks" trunk
check "the unpushed-commit base is logged with its reason" \
  grep -q 'ok   base branch: trunk (carries 1 commit origin/trunk lacks)' "$WORK/err"
( cd "$NOBASE" && git push -q origin trunk )
base_line "Base returns to origin/<default> once the local default is pushed" origin/trunk
( cd "$NOBASE" && git remote remove origin )

# Default-branch existence and shape validation (S7, S12, S13) + S6 positive control
# + F1/F2/F3/F4/F7 regression fixtures.
# Every refusal is anchored on stderr (no traceback, single FAIL line) and asserts
# stdout is empty (no skeleton printed).
make_def_host() { # $1 dir, $2 initial branch, $3 optional Default branch line, $4 optional Reviewer triple
  local dir="$1" br="$2" line="${3-}" rev="${4-\`claude\` · \`claude-opus-5\` · \`high\`}"
  mkdir -p "$dir"
  (
    cd "$dir"
    git init -q
    git symbolic-ref HEAD "refs/heads/$br"
    git config user.email sinan@example.invalid
    git config user.name  sinan-preflight
    mkdir -p .claude/agents .sinan/bin
    cp "$SRC"/agents/claude/*.md .claude/agents/
    cp "$SRC/bin/sinan-agent-run" "$SRC/bin/sinan_defs.py" .sinan/bin/
    chmod +x .sinan/bin/sinan-agent-run
    {
      printf '# sinan bindings\n\n## Repository facts\n\n'
      [[ -n "$line" ]] && printf -- '- **Default branch:** %s\n' "$line"
      printf '\n## sinan settings\n\n'
      printf -- '- **Builder:** `claude` · `claude-opus-5` · `high`\n'
      printf -- '- **Reviewer:** %s\n' "$rev"
    } > .sinan/bindings.md
    echo host > README.md
    git add -A && git commit -qm host
  ) || bad "could not build default-branch fixture host $dir"
  "$PREFLIGHT" --stamp --repo "$dir" >/dev/null 2>&1
  ( cd "$dir" && git add -A && git commit -qm stamp >/dev/null 2>&1 || true )
}
refuses_def_host() { # $1 label, $2 host dir, $3 expected FAIL message substring
  local label="$1" dir="$2" want="$3" status=0 fail_count last_line
  reset_log
  "$PREFLIGHT" --repo "$dir" "${ORCH[@]}" --branch loop/x >"$WORK/out" 2>"$WORK/err" || status=$?
  fail_count="$(grep -c '^sinan-preflight: FAIL ' "$WORK/err" || true)"
  last_line="$(sed -n '$p' "$WORK/err")"
  if (( status != 1 )); then
    bad "$label (exited $status, expected 1)"
  elif [[ -s "$WORK/out" ]]; then
    bad "$label — printed a skeleton on stdout"
  elif grep -q 'Traceback' "$WORK/err"; then
    bad "$label — printed a Python traceback: $(head -3 "$WORK/err")"
  elif grep -vq '^sinan-preflight: ' "$WORK/err"; then
    bad "$label — stray stderr outside sinan-preflight: $(grep -v '^sinan-preflight: ' "$WORK/err" | head -1)"
  elif [[ "$fail_count" != 1 ]]; then
    bad "$label — expected 1 FAIL line, got $fail_count"
  elif grep -qF "$want" <<<"$last_line"; then
    ok "$label"
  else
    bad "$label — FAIL line did not match: $last_line"
  fi
}

# S7: bound default that exists nowhere on the host (neither refs/heads/<name>
# nor refs/remotes/origin/<name>). Stage a tag and a non-origin remote ref of
# the same name so bare rev-parse would falsely pass. Bind Reviewer to a distinct
# selection (`claude-fable-5`, stronger than builder so pair policy passes) so a
# probe WOULD fire if default-branch validation ran late (F7).
S7HOST="$WORK/s7-missing"
make_def_host "$S7HOST" trunk '`nosuchbranch`' '`claude` · `claude-fable-5` · `high`'
( cd "$S7HOST" && git tag nosuchbranch && git update-ref refs/remotes/upstream/nosuchbranch HEAD \
  && sed -i.bak 's/^model: .*/model: claude-opus-5/' .claude/agents/sinan-agent-reviewer.md \
  && rm -f .claude/agents/sinan-agent-reviewer.md.bak )
refuses_def_host \
  "S7: a bound default that exists nowhere fails by name without printing a skeleton" \
  "$S7HOST" \
  "the Default branch binding in .sinan/bindings.md names 'nosuchbranch', which exists nowhere on this host (neither refs/heads/nosuchbranch nor refs/remotes/origin/nosuchbranch) — repair it with the user"
check "S7: refusal happens before frontmatter mutation" \
  grep -qx 'model: claude-opus-5' "$S7HOST/.claude/agents/sinan-agent-reviewer.md"
# Half 2 (F7): stamp the distinct Reviewer frontmatter so stamping passes, then
# prove default-branch refusal still runs before the availability probe loop.
"$PREFLIGHT" --stamp --repo "$S7HOST" >/dev/null 2>&1
refuses_def_host \
  "S7: refusal on a fully stamped host with a distinct Reviewer fails by name" \
  "$S7HOST" \
  "the Default branch binding in .sinan/bindings.md names 'nosuchbranch', which exists nowhere on this host"
check "S7: refusal happens before availability probes on a stamped host with a distinct role" \
  test "$(calls claude)" = 0
# Also check S7 refuses a rev-parse expression (`trunk~0`) and template placeholder (`<name>`),
# and rejects `HEAD` even when `refs/remotes/origin/HEAD` exists.
( cd "$S7HOST" && sed -i.bak 's/`nosuchbranch`/`trunk~0`/' .sinan/bindings.md && rm -f .sinan/bindings.md.bak )
refuses_def_host \
  "S7: a rev-parse expression is refused as a nonexistent default branch" \
  "$S7HOST" \
  "the Default branch binding in .sinan/bindings.md names 'trunk~0', which exists nowhere on this host"
( cd "$S7HOST" && sed -i.bak 's/`trunk~0`/`<name>`/' .sinan/bindings.md && rm -f .sinan/bindings.md.bak )
refuses_def_host \
  "S7: an unfilled <name> placeholder fails existence validation" \
  "$S7HOST" \
  "the Default branch binding in .sinan/bindings.md names '<name>', which exists nowhere on this host"
( cd "$S7HOST" && git update-ref refs/remotes/origin/trunk HEAD \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk \
  && sed -i.bak 's/`<name>`/`HEAD`/' .sinan/bindings.md && rm -f .sinan/bindings.md.bak )
refuses_def_host \
  "S7: binding HEAD is refused even when refs/remotes/origin/HEAD exists" \
  "$S7HOST" \
  "the Default branch binding in .sinan/bindings.md is 'HEAD', which is not a branch name — repair it with the user"

# F3: ASCII stdio codec must emit raw UTF-8 refusal bytes (em-dash and non-ASCII
# branch name), never backslash-escaped `\u2014` or `\xe9` and never UnicodeEncodeError.
UTF8_MISSING="$(printf 'd\303\251ve')"
( cd "$S7HOST" && printf '# sinan bindings\n\n- **Default branch:** `%s`\n- **Builder:** `claude` · `claude-opus-5` · `high`\n- **Reviewer:** `claude` · `claude-opus-5` · `high`\n' "$UTF8_MISSING" > .sinan/bindings.md )
status=0
PYTHONIOENCODING=ascii "$PREFLIGHT" --repo "$S7HOST" "${ORCH[@]}" --branch loop/x >"$WORK/out" 2>"$WORK/err" || status=$?
check "F3: preflight refusal under PYTHONIOENCODING=ascii emits raw UTF-8 without backslash escapes" \
  bash -c "[ '$status' -eq 1 ] && [ ! -s '$WORK/out' ] && grep -qF \"names '$UTF8_MISSING'\" '$WORK/err' && grep -qF ' — repair it with the user' '$WORK/err' && ! grep -q '\\\\u2014' '$WORK/err' && ! grep -q '\\\\xe9' '$WORK/err'"

# S12: no binding, origin/HEAD pointing to a deleted ref (even when main and a
# tag of the deleted name exist — must fail closed naming origin/HEAD, never
# fall through to main or accept the tag). Uses distinct Reviewer (`claude-fable-5`)
# for both pre-mutation and pre-probe ordering assertions (F7).
S12HOST="$WORK/s12-gone"
make_def_host "$S12HOST" main '' '`claude` · `claude-fable-5` · `high`'
( cd "$S12HOST" && git tag gone && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone \
  && sed -i.bak 's/^model: .*/model: claude-opus-5/' .claude/agents/sinan-agent-reviewer.md \
  && rm -f .claude/agents/sinan-agent-reviewer.md.bak )
refuses_def_host \
  "S12: an origin/HEAD naming a deleted ref fails by name without printing a skeleton" \
  "$S12HOST" \
  "origin/HEAD points to refs/remotes/origin/gone, which does not exist on this host — repair it"
check "S12: refusal happens before frontmatter mutation" \
  grep -qx 'model: claude-opus-5' "$S12HOST/.claude/agents/sinan-agent-reviewer.md"
"$PREFLIGHT" --stamp --repo "$S12HOST" >/dev/null 2>&1
refuses_def_host \
  "S12: refusal on a fully stamped host with a distinct Reviewer fails by name" \
  "$S12HOST" \
  "origin/HEAD points to refs/remotes/origin/gone, which does not exist on this host — repair it"
check "S12: refusal happens before availability probes on a stamped host with a distinct role" \
  test "$(calls claude)" = 0
# F1: a surviving local branch (`refs/heads/main`) must NOT mask a deleted
# `origin/HEAD` target (`refs/remotes/origin/main` removed via `git branch -dr`).
( cd "$S12HOST" && git update-ref refs/remotes/origin/main HEAD \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main \
  && git branch -dr origin/main >/dev/null 2>&1 )
refuses_def_host \
  "S12 (F1): deleted origin/HEAD target still fails by name when local branch of same name survives" \
  "$S12HOST" \
  "origin/HEAD points to refs/remotes/origin/main, which does not exist on this host — repair it"
# Non-refs/remotes/origin/ origin/HEAD fails closed even when its target local branch exists.
( cd "$S12HOST" && git symbolic-ref refs/remotes/origin/HEAD refs/heads/main )
refuses_def_host \
  "S12 boundary: an origin/HEAD outside refs/remotes/origin/ fails closed by name" \
  "$S12HOST" \
  "origin/HEAD points to refs/heads/main, which is not a remote-tracking branch under refs/remotes/origin/"

# S13: binding written as origin/<name> is refused as not a branch name, even
# when both trunk and origin/trunk exist.
S13HOST="$WORK/s13-origin-prefix"
make_def_host "$S13HOST" trunk '`origin/trunk`'
( cd "$S13HOST" && git init -q --bare "$WORK/s13-origin.git" \
  && git remote add origin "$WORK/s13-origin.git" && git push -q origin trunk )
refuses_def_host \
  "S13: a binding written as origin/<name> is refused as not a branch name without printing a skeleton" \
  "$S13HOST" \
  "the Default branch binding in .sinan/bindings.md is 'origin/trunk', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user"
check "S13 (F14): origin/trunk refusal does not recommend a concrete (bind '...') value" \
  bash -c "! grep -q \"(bind '\" '$WORK/err'"
# F4/F14: S13 static message never recommends a concrete invalid binding.
( cd "$S13HOST" && sed -i.bak 's/`origin\/trunk`/`origin\/HEAD`/' .sinan/bindings.md && rm -f .sinan/bindings.md.bak )
refuses_def_host \
  "S13 (F14): binding origin/HEAD uses static refusal without recommending HEAD" \
  "$S13HOST" \
  "the Default branch binding in .sinan/bindings.md is 'origin/HEAD', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user"
check "S13 (F14): origin/HEAD refusal does not suggest binding HEAD" \
  bash -c "! grep -q \"bind 'HEAD'\" '$WORK/err'"
( cd "$S13HOST" && sed -i.bak 's/`origin\/HEAD`/`origin\/origin\/release`/' .sinan/bindings.md && rm -f .sinan/bindings.md.bak )
refuses_def_host \
  "S13 (F14): binding origin/origin/release uses static refusal without recommending origin/release" \
  "$S13HOST" \
  "the Default branch binding in .sinan/bindings.md is 'origin/origin/release', which is not a branch name (bind the branch name without the 'origin/' prefix) — repair it with the user"
check "S13 (F14): origin/origin/release refusal does not suggest binding origin/release" \
  bash -c "! grep -q \"bind 'origin/release'\" '$WORK/err'"

# S6 positive control: remote-only bound default (refs/remotes/origin/trunk
# exists, no local refs/heads/trunk) still passes and prints origin/trunk even
# when a tag named `trunk` points at a newer commit.
S6HOST="$WORK/s6-remote-only"
make_def_host "$S6HOST" other '`trunk`'
( cd "$S6HOST" && git update-ref refs/remotes/origin/trunk HEAD \
  && echo newer >> README.md && git commit -qam newer && git tag trunk )
if "$PREFLIGHT" --repo "$S6HOST" "${ORCH[@]}" --branch loop/x >"$WORK/out" 2>"$WORK/err"; then
  check "S6: remote-only bound default passes and prints origin/trunk (ignoring tag trunk)" \
    grep -qxF '**Base:** `origin/trunk`' "$WORK/out"
else
  bad "S6: remote-only bound default failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# F2: ambiguous Base: ref disambiguation — colliding refs must emit unambiguous
# full refs that `git worktree add -b` accepts and checks out at the exact
# intended commit SHA.
# Case (a1): live origin/HEAD -> refs/remotes/origin/trunk with colliding local branch `origin/trunk`
F2A1="$WORK/f2-origin-branch-collision"
make_def_host "$F2A1" trunk
( cd "$F2A1" && c1="$(git rev-parse HEAD)" && git update-ref refs/remotes/origin/trunk "$c1" \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk \
  && echo local-collision >> README.md && git commit -qam local-collision \
  && git branch origin/trunk HEAD && git reset --hard -q "$c1" )
f2a1_want="$(git -C "$F2A1" rev-parse refs/remotes/origin/trunk)"
if "$PREFLIGHT" --repo "$F2A1" "${ORCH[@]}" --branch loop/f2a1 >"$WORK/out" 2>"$WORK/err"; then
  check "F2 (a1): colliding local branch origin/trunk disambiguates Base to refs/remotes/origin/trunk" \
    grep -qxF '**Base:** `refs/remotes/origin/trunk`' "$WORK/out"
  f2a1_base="$(sed -n 's/^\*\*Base:\*\* `\(.*\)`$/\1/p' "$WORK/out")"
  check "F2 (a1): git worktree add accepts emitted Base and checks out origin/trunk commit" \
    bash -c "git -C '$F2A1' worktree add -q -b loop/f2a1 '$WORK/wt-f2a1' '$f2a1_base' && [ \"\$(git -C '$WORK/wt-f2a1' rev-parse HEAD)\" = '$f2a1_want' ]"
else
  bad "F2 (a1): preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# Case (a2): live origin/HEAD -> refs/remotes/origin/trunk with colliding tag `origin/trunk`
F2A2="$WORK/f2-origin-tag-collision"
make_def_host "$F2A2" trunk
( cd "$F2A2" && c1="$(git rev-parse HEAD)" && git update-ref refs/remotes/origin/trunk "$c1" \
  && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk \
  && echo tag-collision >> README.md && git commit -qam tag-collision \
  && git tag origin/trunk HEAD && git reset --hard -q "$c1" )
f2a2_want="$(git -C "$F2A2" rev-parse refs/remotes/origin/trunk)"
if "$PREFLIGHT" --repo "$F2A2" "${ORCH[@]}" --branch loop/f2a2 >"$WORK/out" 2>"$WORK/err"; then
  check "F2 (a2): colliding tag origin/trunk disambiguates Base to refs/remotes/origin/trunk" \
    grep -qxF '**Base:** `refs/remotes/origin/trunk`' "$WORK/out"
  f2a2_base="$(sed -n 's/^\*\*Base:\*\* `\(.*\)`$/\1/p' "$WORK/out")"
  check "F2 (a2): git worktree add accepts emitted Base and checks out origin/trunk commit" \
    bash -c "git -C '$F2A2' worktree add -q -b loop/f2a2 '$WORK/wt-f2a2' '$f2a2_base' && [ \"\$(git -C '$WORK/wt-f2a2' rev-parse HEAD)\" = '$f2a2_want' ]"
else
  bad "F2 (a2): preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# Case (b): local refs/heads/trunk ahead of refs/remotes/origin/trunk with colliding tag `trunk`
F2B="$WORK/f2-local-tag-collision"
make_def_host "$F2B" trunk '`trunk`'
( cd "$F2B" && c1="$(git rev-parse HEAD)" && git update-ref refs/remotes/origin/trunk "$c1" \
  && git tag trunk "$c1" && echo ahead >> README.md && git commit -qam ahead )
f2b_want="$(git -C "$F2B" rev-parse refs/heads/trunk)"
if "$PREFLIGHT" --repo "$F2B" "${ORCH[@]}" --branch loop/f2b >"$WORK/out" 2>"$WORK/err"; then
  check "F2 (b): local ahead with colliding tag trunk disambiguates Base to refs/heads/trunk" \
    grep -qxF '**Base:** `refs/heads/trunk`' "$WORK/out"
  f2b_base="$(sed -n 's/^\*\*Base:\*\* `\(.*\)`$/\1/p' "$WORK/out")"
  check "F2 (b): git worktree add accepts emitted Base and checks out ahead local commit" \
    bash -c "git -C '$F2B' worktree add -q -b loop/f2b '$WORK/wt-f2b' '$f2b_base' && [ \"\$(git -C '$WORK/wt-f2b' rev-parse HEAD)\" = '$f2b_want' ]"
else
  bad "F2 (b): preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# F13: remote-only `origin/trunk` (no local refs/heads/trunk) with a tag literally
# named `refs/heads/trunk` at a different commit must not run `rev-list` against
# that tag or select it as Base.
F13="$WORK/f13-remote-only-heads-tag"
make_def_host "$F13" other '`trunk`'
( cd "$F13" && c1="$(git rev-parse HEAD)" && git update-ref refs/remotes/origin/trunk "$c1" \
  && echo tag-commit >> README.md && git commit -qam tag-commit && git tag refs/heads/trunk HEAD )
f13_want="$(git -C "$F13" show-ref --hash --verify -- refs/remotes/origin/trunk)"
if "$PREFLIGHT" --repo "$F13" "${ORCH[@]}" --branch loop/f13 >"$WORK/out" 2>"$WORK/err"; then
  check "F13: remote-only trunk with tag refs/heads/trunk emits Base origin/trunk" \
    grep -qxF '**Base:** `origin/trunk`' "$WORK/out"
  f13_base="$(sed -n 's/^\*\*Base:\*\* `\(.*\)`$/\1/p' "$WORK/out")"
  check "F13: git worktree add checks out origin/trunk commit, not tag refs/heads/trunk" \
    bash -c "git -C '$F13' worktree add -q -b loop/f13 '$WORK/wt-f13' '$f13_base' && [ \"\$(git -C '$WORK/wt-f13' rev-parse HEAD)\" = '$f13_want' ]"
else
  bad "F13: preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# F16: unique symbolic branches preserve short Base spelling (both local and tracking).
F16="$WORK/f16-symbolic-branch"
make_def_host "$F16" main '`stable`'
( cd "$F16" && git symbolic-ref refs/heads/stable refs/heads/main )
if "$PREFLIGHT" --repo "$F16" "${ORCH[@]}" --branch loop/f16-local >"$WORK/out" 2>"$WORK/err"; then
  check "F16: unique symbolic local branch preserves short Base spelling" \
    grep -qxF '**Base:** `stable`' "$WORK/out"
else
  bad "F16 (local): preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi
( cd "$F16" && git update-ref refs/remotes/origin/main HEAD \
  && git symbolic-ref refs/remotes/origin/stable refs/remotes/origin/main )
if "$PREFLIGHT" --repo "$F16" "${ORCH[@]}" --branch loop/f16-remote >"$WORK/out" 2>"$WORK/err"; then
  check "F16: unique symbolic tracking branch preserves short Base spelling" \
    grep -qxF '**Base:** `origin/stable`' "$WORK/out"
else
  bad "F16 (remote): preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# F19: offline (no origin/<default> tracking ref) local branch + colliding tag
# disambiguates Base to refs/heads/<default> and checks out the local tip SHA.
F19="$WORK/f19-offline-local-tag-collision"
make_def_host "$F19" trunk '`trunk`'
( cd "$F19" && c1="$(git rev-parse HEAD)" && git tag trunk "$c1" \
  && echo tip >> README.md && git commit -qam tip )
f19_want="$(git -C "$F19" rev-parse refs/heads/trunk)"
if "$PREFLIGHT" --repo "$F19" "${ORCH[@]}" --branch loop/f19 >"$WORK/out" 2>"$WORK/err"; then
  check "F19: offline local branch with colliding tag trunk disambiguates Base to refs/heads/trunk" \
    grep -qxF '**Base:** `refs/heads/trunk`' "$WORK/out"
  f19_base="$(sed -n 's/^\*\*Base:\*\* `\(.*\)`$/\1/p' "$WORK/out")"
  check "F19: git worktree add checks out offline local branch tip, not older tag commit" \
    bash -c "git -C '$F19' worktree add -q -b loop/f19 '$WORK/wt-f19' '$f19_base' && [ \"\$(git -C '$WORK/wt-f19' rev-parse HEAD)\" = '$f19_want' ]"
else
  bad "F19: preflight failed unexpectedly: $(grep FAIL "$WORK/err" | head -1)"
fi

# F20: passing preflight under PYTHONIOENCODING=ascii emits UTF-8 skeleton bytes
# (including em dashes) without UnicodeEncodeError.
F20="$WORK/f20-ascii-pass"
make_def_host "$F20" trunk '`trunk`'
status=0
PYTHONIOENCODING=ascii "$PREFLIGHT" --repo "$F20" "${ORCH[@]}" --branch loop/f20 >"$WORK/out" 2>"$WORK/err" || status=$?
check "F20: passing preflight under PYTHONIOENCODING=ascii exits 0 and emits UTF-8 skeleton em dashes" \
  python3 - "$status" "$WORK/out" "$WORK/err" <<'PY'
import sys
from pathlib import Path
rc = int(sys.argv[1])
out = Path(sys.argv[2]).read_bytes()
err = Path(sys.argv[3]).read_bytes()
assert rc == 0, f"expected exit 0, got {rc}: {err!r}"
assert b"**Base:** `trunk`" in out, f"missing Base line in stdout"
assert b"\xe2\x80\x94" in out, f"missing UTF-8 em dash in skeleton stdout"
assert b"UnicodeEncodeError" not in err, f"UnicodeEncodeError in stderr: {err!r}"
PY

# F29: GIT_TRACE=1 stderr must not be mistaken for ref ambiguity in disambiguate_ref().
F29="$WORK/f29-git-trace"
make_def_host "$F29" stable '`stable`'
( cd "$F29" && git tag refs/heads/stable HEAD )
f29_want="$(git -C "$F29" show-ref --hash --verify -- refs/heads/stable)"
if GIT_TRACE=1 "$PREFLIGHT" --repo "$F29" "${ORCH[@]}" --branch loop/f29 >"$WORK/out" 2>"$WORK/err"; then
  check "F29: GIT_TRACE=1 preserves short Base spelling instead of treating trace stderr as ambiguity" \
    grep -qxF '**Base:** `stable`' "$WORK/out"
  f29_base="$(sed -n 's/^\*\*Base:\*\* `\(.*\)`$/\1/p' "$WORK/out")"
  check "F29: git worktree add succeeds with emitted Base under tag refs/heads/stable" \
    bash -c "git -C '$F29' worktree add -q -b loop/f29 '$WORK/wt-f29' '$f29_base' && [ \"\$(git -C '$WORK/wt-f29' rev-parse HEAD)\" = '$f29_want' ]"
else
  bad "F29: preflight failed unexpectedly under GIT_TRACE=1: $(grep FAIL "$WORK/err" | head -1)"
fi

bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
stamp_host  # back to the frontmatter every case below this one assumes
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`' 'pr'
( cd "$HOST" && git remote remove origin )
fails_naming "no origin fails" 'no `origin` remote' --branch feat/x
( cd "$HOST" && git remote add origin "$ORIGIN_URL" && git push -q -u origin main )
check "--no-pr overrides a pr binding" \
  bash -c "pf_out=\$('$PREFLIGHT' --repo '$HOST' ${ORCH[*]} --no-pr --branch loop/x 2>/dev/null) && printf '%s\n' \"\$pf_out\" | grep -qx 'Publication: none'"
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`' 'gh'
fails_naming "publication gh is refused" 'reserved and not implemented'
fails_naming "publication gh is refused with --no-pr absent" 'reserved' --branch feat/x
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
fails_naming "--gh is a named preflight failure, not a usage error" 'publication `gh` (--gh) is reserved' --gh
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`' 'none'
check "--pr overrides a none binding" pf --pr --branch feat/y
check "--pr proves push permission for the named branch" grep -qx "Publication: pr — origin $ORIGIN_URL, branch feat/y" "$WORK/out"
( cd "$HOST" && git remote remove origin )
fails_naming "--pr with no origin fails before any mutation" 'no `origin` remote' --pr --branch feat/y

# --- Auto-land binding and --land / --no-land precedence ------------------------------------

auto_land_binding() { # $1 `Auto-land` value; remaining args passed to pf
  local val="$1" status
  shift
  cp "$HOST/.sinan/bindings.md" "$WORK/bindings.keep"
  printf -- '- **Auto-land:** %s\n' "$val" >> "$HOST/.sinan/bindings.md"
  pf "$@"
  status=$?
  cp "$WORK/bindings.keep" "$HOST/.sinan/bindings.md"
  return $status
}
has_landing_authority() { # $1 expected Landing authority value (unique in header before ## Actors)
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$WORK/out" "$1" <<'PY'
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
want = f"**Landing authority:** {sys.argv[2]}"
matches = [i for i, line in enumerate(lines) if line.startswith("**Landing authority:**")]
actors = [i for i, line in enumerate(lines) if line == "## Actors"]
if len(matches) != 1:
    raise SystemExit(f"expected 1 Landing authority line, got {len(matches)}: {[lines[i] for i in matches]}")
if len(actors) != 1:
    raise SystemExit(f"expected 1 ## Actors heading, got {len(actors)}")
if not (matches[0] < actors[0]):
    raise SystemExit(f"Landing authority at line {matches[0]} is not before ## Actors at line {actors[0]}")
if lines[matches[0]] != want:
    raise SystemExit(f"got {lines[matches[0]]!r}, want {want!r}")
PY
}
refuses_pr_land() { # $1 label, $2 exit status
  local label="$1" status="$2" fail_count last_line
  fail_count="$(grep -c '^sinan-preflight: FAIL ' "$WORK/err" || true)"
  last_line="$(sed -n '$p' "$WORK/err")"
  if (( status != 1 )); then
    bad "$label (exited $status, expected 1)"
  elif [[ -s "$WORK/out" ]]; then
    bad "$label — a failed preflight printed a skeleton"
  elif grep -qvE '^sinan-preflight: ' "$WORK/err"; then
    bad "$label — unexpected stderr output or traceback"
  elif [[ "$fail_count" != 1 ]]; then
    bad "$label — expected exactly one FAIL line, got $fail_count"
  elif ! grep -q '^sinan-preflight: FAIL --land conflicts with Publication: pr' <<<"$last_line"; then
    bad "$label — terminal FAIL line did not match PR/--land conflict: $last_line"
  else
    ok "$label"
  fi
}
refuses_auto_land() { # $1 label, $2 `Auto-land` value; remaining args passed to pf
  local label="$1" val="$2" status=0 fail_count last_line
  shift 2
  auto_land_binding "$val" "$@" || status=$?
  fail_count="$(grep -c '^sinan-preflight: FAIL ' "$WORK/err" || true)"
  last_line="$(sed -n '$p' "$WORK/err")"
  if (( status != 1 )); then
    bad "$label (exited $status, expected 1)"
  elif grep -qvE '^sinan-preflight: ' "$WORK/err"; then
    bad "$label — unexpected stderr output or traceback"
  elif [[ "$fail_count" != 1 ]]; then
    bad "$label — expected exactly one FAIL line, got $fail_count"
  elif ! grep -q '^sinan-preflight: FAIL the Auto-land binding in \.sinan/bindings\.md ' <<<"$last_line"; then
    bad "$label — terminal FAIL line did not match Auto-land refusal: $last_line"
  elif [[ -s "$WORK/out" ]]; then
    bad "$label — a failed preflight printed a skeleton"
  else
    ok "$label"
  fi
}

bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
check "omitted Auto-land defaults to local-only (default)" pf
check "skeleton header carries unique default Landing authority before ## Actors" \
  has_landing_authority 'local-only (default)'
check "preflight logs default landing authority" \
  grep -qxF 'sinan-preflight: ok   landing authority: local-only (default)' "$WORK/err"
check "omitted Auto-land with --no-land resolves to opted out (--no-land)" pf --no-land
check "skeleton header records unique --no-land opt-out before ## Actors" \
  has_landing_authority 'opted out (--no-land)'
check "omitted Auto-land with --land resolves to local-only (--land)" pf --land
check "skeleton header records unique explicit --land before ## Actors" \
  has_landing_authority 'local-only (--land)'

check "Auto-land: off (backticked) passes" auto_land_binding '`off`'
check "Auto-land: off emits unique opted out (Auto-land: off) in skeleton header" \
  has_landing_authority 'opted out (Auto-land: off)'
check "Auto-land: OFF (case-insensitive) passes" auto_land_binding 'OFF'
check "Auto-land: OFF emits unique opted out (Auto-land: off)" \
  has_landing_authority 'opted out (Auto-land: off)'
check "Auto-land: ON (case-insensitive backticked) passes" auto_land_binding '`ON`'
check "Auto-land: ON emits unique local-only (Auto-land: on)" \
  has_landing_authority 'local-only (Auto-land: on)'
check "--land overrides Auto-land: off" auto_land_binding 'off' --land
check "--land override appears uniquely in skeleton header" \
  has_landing_authority 'local-only (--land)'
check "--no-land overrides Auto-land: on" auto_land_binding 'on' --no-land
check "--no-land override appears uniquely in skeleton header" \
  has_landing_authority 'opted out (--no-land)'

# Contradictory --pr --land is refused with exit 1 even before remote/origin or gh checks (with or without Auto-land: off)
status=0
pf --pr --land || status=$?
refuses_pr_land "--pr --land is refused with exit 1, clean stderr, and empty stdout (no origin needed)" "$status"
check "--pr --land makes zero gh calls" [ "$(calls gh)" = 0 ]
status=0
auto_land_binding 'off' --pr --land || status=$?
refuses_pr_land "Auto-land: off with --pr --land is refused with exit 1 before remote/origin checks" "$status"
check "Auto-land: off with --pr --land makes zero gh calls" [ "$(calls gh)" = 0 ]

# Publication: pr stays user-approved regardless of Auto-land, and Publication: pr + --land is refused before mutation
( cd "$HOST" && git remote add origin "$ORIGIN_URL" && git push -q -u origin main )
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`' 'pr'
check "Publication: pr with omitted Auto-land and no landing flags passes" \
  pf --branch feat/pr-al
check "Publication: pr with omitted Auto-land emits unique pr (user-approved) in skeleton header" \
  has_landing_authority 'pr (user-approved)'
check "Publication: pr with omitted Auto-land logs pr (user-approved)" \
  grep -qxF 'sinan-preflight: ok   landing authority: pr (user-approved)' "$WORK/err"
check "Publication: pr with Auto-land: off passes and stays user-approved" \
  auto_land_binding 'off' --branch feat/pr-al
check "Publication: pr skeleton header carries unique pr (user-approved) despite Auto-land: off" \
  has_landing_authority 'pr (user-approved)'
check "Publication: pr logs that Auto-land applies only to local-only runs" \
  grep -qxF 'sinan-preflight: ok   landing authority: pr (user-approved; Auto-land: off applies only to local-only runs)' "$WORK/err"
check "Publication: pr with Auto-land: on stays user-approved" \
  auto_land_binding 'on' --branch feat/pr-al
check "Publication: pr skeleton header carries unique pr (user-approved) despite Auto-land: on" \
  has_landing_authority 'pr (user-approved)'
check "Publication: pr with --no-land passes and stays pr (user-approved)" \
  pf --no-land --branch feat/pr-al
check "Publication: pr with --no-land header stays unique pr (user-approved)" \
  has_landing_authority 'pr (user-approved)'
check "Publication: pr with --no-pr honors Auto-land: off" \
  auto_land_binding 'off' --no-pr --branch loop/pr-nopr
check "Publication: pr with --no-pr and Auto-land: off emits unique opted out (Auto-land: off)" \
  has_landing_authority 'opted out (Auto-land: off)'
check "Publication: pr with --no-pr --land overrides Auto-land: off" \
  auto_land_binding 'off' --no-pr --land --branch loop/pr-nopr
check "Publication: pr with --no-pr --land emits unique local-only (--land)" \
  has_landing_authority 'local-only (--land)'
status=0
pf --land --branch feat/pr-al || status=$?
refuses_pr_land "Publication: pr binding with --land is refused with exit 1 before publication checks" "$status"
check "Publication: pr binding with --land makes zero gh calls" [ "$(calls gh)" = 0 ]
status=0
auto_land_binding 'off' --land --branch feat/pr-al || status=$?
refuses_pr_land "Publication: pr with Auto-land: off and --land is refused with exit 1 before publication checks" "$status"
check "Publication: pr with Auto-land: off and --land makes zero gh calls" [ "$(calls gh)" = 0 ]

# R2-F6: stamped Publication: pr + invalid Auto-land refuses before any gh calls
refuses_auto_land "stamped Publication: pr + invalid Auto-land is refused before publication checks" 'false' --branch feat/pr-al
check "stamped Publication: pr + invalid Auto-land makes zero gh calls" [ "$(calls gh)" = 0 ]

# R1-F1 / R2-F6: bound Publication: pr + --land (omitted Auto-land and Auto-land: off) and
# Publication: pr + invalid Auto-land must refuse BEFORE Claude frontmatter stamping or gh calls
bindings '`claude` · `claude-fable-5` · `high`' '`claude` · `claude-fable-5` · `high`' 'pr'
cp "$HOST/.claude/agents/sinan-agent-builder.md" "$WORK/builder.stale"
cp "$HOST/.claude/agents/sinan-agent-reviewer.md" "$WORK/reviewer.stale"
status=0
pf --land --branch feat/pr-al || status=$?
refuses_pr_land "bound Publication: pr + --land on stale Claude frontmatter refuses before mutation" "$status"
check "stale Claude agent definitions are byte-unchanged after Publication: pr + --land refusal" \
  bash -c "cmp -s '$WORK/builder.stale' '$HOST/.claude/agents/sinan-agent-builder.md' && cmp -s '$WORK/reviewer.stale' '$HOST/.claude/agents/sinan-agent-reviewer.md'"
check "bound Publication: pr + --land on stale Claude frontmatter makes zero gh calls" [ "$(calls gh)" = 0 ]
status=0
auto_land_binding 'off' --land --branch feat/pr-al || status=$?
refuses_pr_land "bound Publication: pr + Auto-land: off + --land on stale Claude frontmatter refuses before mutation" "$status"
check "stale Claude agent definitions are byte-unchanged after Publication: pr + Auto-land: off + --land refusal" \
  bash -c "cmp -s '$WORK/builder.stale' '$HOST/.claude/agents/sinan-agent-builder.md' && cmp -s '$WORK/reviewer.stale' '$HOST/.claude/agents/sinan-agent-reviewer.md'"
check "bound Publication: pr + Auto-land: off + --land on stale Claude frontmatter makes zero gh calls" [ "$(calls gh)" = 0 ]
refuses_auto_land "bound Publication: pr + invalid Auto-land on stale Claude frontmatter refuses before mutation or gh calls" 'false' --branch feat/pr-al
check "stale Claude agent definitions are byte-unchanged after Publication: pr + invalid Auto-land refusal" \
  bash -c "cmp -s '$WORK/builder.stale' '$HOST/.claude/agents/sinan-agent-builder.md' && cmp -s '$WORK/reviewer.stale' '$HOST/.claude/agents/sinan-agent-reviewer.md'"
check "bound Publication: pr + invalid Auto-land on stale Claude frontmatter makes zero gh calls" [ "$(calls gh)" = 0 ]
( cd "$HOST" && git remote remove origin )

# Invalid or empty Auto-land bindings fail closed (exit 1) regardless of CLI flags
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
refuses_auto_land "empty Auto-land binding is refused" ''
refuses_auto_land "empty backticked Auto-land binding is refused" '``'
refuses_auto_land "Auto-land: false is refused" 'false'
refuses_auto_land "Auto-land template placeholder <on | off> is refused" '<on | off>'
refuses_auto_land "Auto-land with trailing text outside backticks is refused" '`off`-ish'
refuses_auto_land "invalid Auto-land is still refused when --no-land is passed" 'bogus' --no-land
refuses_auto_land "invalid Auto-land is still refused when --land is passed" 'bogus' --land

# Usage errors for --land / --no-land
check "--land and --no-land together is a usage error (exit 2)" \
  bash -c "'$PREFLIGHT' --repo '$HOST' ${ORCH[*]} --branch loop/x --land --no-land >/dev/null 2>&1; [ \$? -eq 2 ]"
check "--land with --stamp is a usage error (exit 2)" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' --land >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q -- '--land/--no-land' '$WORK/err'"
check "--no-land with --stamp is a usage error (exit 2)" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' --no-land >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q -- '--land/--no-land' '$WORK/err'"

# --- Timeout and Rounds bindings ------------------------------------------------------------

timeout_rounds_binding() { # $1 `Timeout` value (or - to omit), $2 `Rounds` value (or - to omit); remaining args to pf
  local tval="$1" rval="$2"; shift 2
  sed -i.bak '/^- \*\*Timeout:\*\*/d;/^- \*\*Rounds:\*\*/d' "$HOST/.sinan/bindings.md"
  rm -f "$HOST/.sinan/bindings.md.bak"
  if [[ "$tval" != "-" ]]; then
    printf -- '- **Timeout:** %s\n' "$tval" >> "$HOST/.sinan/bindings.md"
  fi
  if [[ "$rval" != "-" ]]; then
    printf -- '- **Rounds:** %s\n' "$rval" >> "$HOST/.sinan/bindings.md"
  fi
  pf "$@"
}

has_round_budget() { # $1 expected Round budget header value (unique before ## Actors)
  python3 - "$WORK/out" "$1" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
want = f"**Round budget:** {sys.argv[2]}"
matches = [i for i, line in enumerate(lines) if line.startswith("**Round budget:**")]
actors = [i for i, line in enumerate(lines) if line == "## Actors"]
if len(matches) != 1:
    raise SystemExit(f"expected 1 Round budget line, got {len(matches)}: {[lines[i] for i in matches]}")
if lines[matches[0]] != want:
    raise SystemExit(f"expected {want!r}, got {lines[matches[0]]!r}")
if not actors or matches[0] >= actors[0]:
    raise SystemExit(f"Round budget at line {matches[0]} is not before ## Actors")
PY
}

refuses_binding_line() { # $1 label, $2 key (Timeout|Rounds), $3 tval, $4 rval; remaining args to pf
  local label="$1" key="$2" tval="$3" rval="$4"; shift 4
  local status=0
  timeout_rounds_binding "$tval" "$rval" "$@" || status=$?
  local fail_count last_line
  fail_count="$(grep -c '^sinan-preflight: FAIL ' "$WORK/err" || true)"
  last_line="$(sed -n '$p' "$WORK/err")"
  if [[ "$status" -ne 1 ]]; then
    bad "$label — expected exit 1, got $status"
  elif grep -q 'Traceback' "$WORK/err"; then
    bad "$label — printed a Python traceback"
  elif grep -vq '^sinan-preflight: ' "$WORK/err"; then
    bad "$label — stray stderr line: $(grep -v '^sinan-preflight: ' "$WORK/err" | head -1)"
  elif [[ "$fail_count" -ne 1 ]]; then
    bad "$label — expected 1 FAIL line, got $fail_count"
  elif ! grep -q "^sinan-preflight: FAIL the ${key} binding in \.sinan/bindings\.md " <<<"$last_line"; then
    bad "$label — terminal FAIL line did not match ${key} refusal: $last_line"
  elif [[ -s "$WORK/out" ]]; then
    bad "$label — failed preflight wrote stdout"
  else
    ok "$label"
  fi
}

# Omitted Timeout and Rounds keep BOTH stdout AND stderr byte-identical (modulo
# UTC minute stamp and Python patch version) to pre-Timeout/Rounds preflight.
bindings '`codex` · `gpt-5.6-sol` · `high`' '`claude` · `claude-opus-5` · `high`'
check "omitted Timeout and Rounds pass on mixed adapter host" pf
check "omitted Timeout and Rounds keep complete stdout and stderr byte-identical" \
  python3 - "$WORK/out" "$WORK/err" "$FAKE_BIN" <<'PY'
import re
import sys

with open(sys.argv[1], encoding="utf-8", newline="") as handle:
    out_raw = handle.read()
with open(sys.argv[2], encoding="utf-8", newline="") as handle:
    err_raw = handle.read()
fake_bin = sys.argv[3]

report_re = re.compile(r"\.sinan/runs/\d{8}T\d{4}Z-loop~x\.md")
utc_re = re.compile(r"(?m)^\*\*UTC start:\*\* \d{4}-\d{2}-\d{2}T\d{2}:\d{2}Z")
py_re = re.compile(r"(?m)^sinan-preflight: ok   python3 \d+\.\d+\.\d+ \(>= 3\.11\)")

out_norm = utc_re.sub(
    "**UTC start:** <utc>",
    report_re.sub(".sinan/runs/<stamp>-loop~x.md", out_raw),
)
err_norm = py_re.sub(
    "sinan-preflight: ok   python3 <ver> (>= 3.11)",
    report_re.sub(".sinan/runs/<stamp>-loop~x.md", err_raw),
)

expected_out = """# sinan-run — loop/x

**Status:** in progress
**UTC start:** <utc>
**Base:** `main`
**Branch:** `loop/x`
**Run report:** `.sinan/runs/<stamp>-loop~x.md`
**Landing authority:** local-only (default)
**Task:** <the tracker entry id, or the accepted task statement>
**Iteration cap:** <N, and the reason it was chosen>

## Actors

| Role | Runtime | Model | Effort | Launch |
| :--- | :--- | :--- | :--- | :--- |
| Orchestrator | Claude Code | claude-opus-5 | high | — |
| Builder | Codex | gpt-5.6-sol | high | adapter |
| Reviewer | Claude Code | claude-opus-5 | high | native |

## Acceptance contract

<the entry's Done-when, or the criteria accepted for a free-text task>

## Iterations

## Findings history

## Cost

| Round | Wall clock | Suite runs | Tokens | Net diff delta | File-set widening | Defensive share | Contract-case share |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |

## What this run measured about the loop

## Still specific to this task's shape

## Proposed improvements

## Landing

## Provenance

For the skeleton use `Sinan-Iteration: 0/<N>` and `Sinan-Role: orchestrator`. Keep the actor fields below.

```
Publication: none
Run report: .sinan/runs/<stamp>-loop~x.md

Adapter launches (self-contained prompt on stdin, host-captured output, no foreground cap):
  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>

Sinan-Iteration: <i>/<N>
Sinan-Role: <worker | fixer>
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Codex
Sinan-Builder-Launch: adapter
Sinan-Builder-Model: gpt-5.6-sol
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Claude Code
Sinan-Reviewer-Launch: native
Sinan-Reviewer-Model: claude-opus-5
Sinan-Reviewer-Effort: high
```
"""

expected_err = f"""sinan-preflight: ok   python3 <ver> (>= 3.11)
sinan-preflight: ok   orchestrator: claude · claude-opus-5 · high
sinan-preflight: ok   branch loop/x is free
sinan-preflight: ok   report path minted: .sinan/runs/<stamp>-loop~x.md
sinan-preflight: ok   verification gate: none bound
sinan-preflight: ok   default branch bound: main
sinan-preflight: ok   base branch: main (no origin/main tracking ref)
sinan-preflight: ok   worktrees: ../<repo-name>-worktrees/ (root is not a mount point)
sinan-preflight: ok   publication: none (no Publication binding)
sinan-preflight: ok   landing authority: local-only (default)
sinan-preflight: ok   Builder: codex · gpt-5.6-sol · high → adapter
sinan-preflight: ok   Reviewer: claude · claude-opus-5 · high → native
sinan-preflight: Model strength is not ordered for this exact pair; user approval of the pair is required.
sinan-preflight: ok   sinan-agent-reviewer.md frontmatter matches the Reviewer binding (claude-opus-5 · high)
sinan-preflight: ok   sinan_agent_builder.toml has name, description, developer_instructions and pins no execution settings
sinan-preflight: ok   CLAUDE_CODE_SUBAGENT_MODEL is not set
sinan-preflight: ok   CLAUDE_CODE_EFFORT_LEVEL is not set
sinan-preflight: ok   Builder adapter target codex on PATH ({fake_bin}/codex)
sinan-preflight: ok   Builder Codex adapter sandbox: workspace-write (default)
sinan-preflight: ok   probed codex gpt-5.6-sol · high once: available (the JSON stream names no model; availability proven, identity not)
sinan-preflight: ok   Reviewer selection claude-opus-5 · high is the orchestrator's own: proven by the active session
sinan-preflight: ok — preflight passed; stdout is the run report skeleton — write it to .sinan/runs/<stamp>-loop~x.md once the branch exists, and take the commit trailers from its Provenance block
"""

if out_norm != expected_out:
    import difflib
    diff = "".join(difflib.unified_diff(expected_out.splitlines(True), out_norm.splitlines(True), "expected_out", "actual_out"))
    raise SystemExit(f"stdout differed:\n{diff or (repr(expected_out), repr(out_norm))}")
if err_norm != expected_err:
    import difflib
    diff = "".join(difflib.unified_diff(expected_err.splitlines(True), err_norm.splitlines(True), "expected_err", "actual_err"))
    raise SystemExit(f"stderr differed:\n{diff or (repr(expected_err), repr(err_norm))}")
PY

# Valid Timeout values emit resolved --timeout-seconds on adapter launch lines (exact fixed-string match)
check "Timeout: 3600 passes" timeout_rounds_binding '3600' '-'
check "Timeout: 3600 emits --timeout-seconds 3600 on adapter launch line" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 3600 --cwd <worktree>' "$WORK/out"
check "Timeout: 3600 logs binding source on stderr" \
  grep -qxF 'sinan-preflight: ok   adapter timeout: 3600s (Timeout binding)' "$WORK/err"
check "Timeout-only binding emits no round budget stderr diagnostic" \
  bash -c "! grep -q 'round budget:' '$WORK/err'"

check "Timeout: backticked 2400 passes" timeout_rounds_binding '`2400`' '-'
check "Timeout: backticked 2400 emits --timeout-seconds 2400" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 2400 --cwd <worktree>' "$WORK/out"

check "Timeout: float 90.5 passes" timeout_rounds_binding '90.5' '-'
check "Timeout: float 90.5 emits --timeout-seconds 90.5" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 90.5 --cwd <worktree>' "$WORK/out"

check "Timeout: leading-decimal .5 passes" timeout_rounds_binding '.5' '-'
check "Timeout: leading-decimal .5 emits --timeout-seconds 0.5" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 0.5 --cwd <worktree>' "$WORK/out"

check "Timeout: trailing-decimal 1800. normalizes to 1800" timeout_rounds_binding '1800.' '-'
check "Timeout: trailing-decimal 1800. emits --timeout-seconds 1800" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>' "$WORK/out"

check "Timeout: 1800.0 normalizes to 1800" timeout_rounds_binding '1800.0' '-'
check "Timeout: 1800.0 emits --timeout-seconds 1800" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1800 --cwd <worktree>' "$WORK/out"

check "Timeout: scientific 1e3 normalizes to 1000" timeout_rounds_binding '1e3' '-'
check "Timeout: scientific 1e3 emits --timeout-seconds 1000" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1000 --cwd <worktree>' "$WORK/out"

check "Timeout: scientific 3.6e3 normalizes to 3600" timeout_rounds_binding '3.6e3' '-'
check "Timeout: scientific 3.6e3 emits --timeout-seconds 3600" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 3600 --cwd <worktree>' "$WORK/out"

check "Timeout: scientific 1E+3 normalizes to 1000" timeout_rounds_binding '1E+3' '-'
check "Timeout: scientific 1E+3 emits --timeout-seconds 1000" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1000 --cwd <worktree>' "$WORK/out"

check "Timeout: scientific 1e-05 formats without scientific notation" timeout_rounds_binding '1e-05' '-'
check "Timeout: scientific 1e-05 emits --timeout-seconds 0.00001" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 0.00001 --cwd <worktree>' "$WORK/out"

check "Timeout: large integer 1000000 formats without scientific notation" timeout_rounds_binding '1000000' '-'
check "Timeout: 1000000 emits --timeout-seconds 1000000" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 1000000 --cwd <worktree>' "$WORK/out"

check "Timeout: portable max 2147483 passes" timeout_rounds_binding '2147483' '-'
check "Timeout: portable max 2147483 emits --timeout-seconds 2147483" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 2147483 --cwd <worktree>' "$WORK/out"

check "Timeout: small decimal 0.00001 formats without scientific notation" timeout_rounds_binding '0.00001' '-'
check "Timeout: 0.00001 emits --timeout-seconds 0.00001" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 0.00001 --cwd <worktree>' "$WORK/out"

# Two-adapter fixture with BOTH Timeout and Rounds bound: assert exact --timeout-seconds
# on BOTH Builder and Reviewer adapter launch lines plus Round budget header and stderr.
bindings '`codex` · `gpt-5.6-sol` · `high`' '`agy` · `gemini-4-neon-xhigh` · `xhigh`'
check "two-adapter Timeout + Rounds passes" timeout_rounds_binding '`2700`' '`2/5`'
check "two-adapter Timeout + Rounds emits Builder --timeout-seconds 2700" \
  grep -qxF '  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 2700 --cwd <worktree>' "$WORK/out"
check "two-adapter Timeout + Rounds emits Reviewer --timeout-seconds 2700" \
  grep -qxF '  reviewer: .sinan/bin/sinan-agent-run --runtime agy --role reviewer --model gemini-4-neon-xhigh --effort xhigh --timeout-seconds 2700 --cwd <worktree>' "$WORK/out"
check "two-adapter Timeout + Rounds emits exactly two adapter launch lines in ## Provenance" \
  python3 - "$WORK/out" <<'PY'
import sys

with open(sys.argv[1], encoding="utf-8", newline="") as handle:
    lines = handle.read().splitlines()
try:
    prov_idx = lines.index("## Provenance")
except ValueError:
    raise SystemExit("missing ## Provenance heading")
fences = [i for i in range(prov_idx + 1, len(lines)) if lines[i] == "```"]
if len(fences) < 2:
    raise SystemExit(f"missing fenced block under ## Provenance: {fences!r}")
block = lines[fences[0] + 1 : fences[1]]
launch_lines = [line for line in block if line.startswith("  ") or "sinan-agent-run" in line]
expected = [
    "  builder: .sinan/bin/sinan-agent-run --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --timeout-seconds 2700 --cwd <worktree>",
    "  reviewer: .sinan/bin/sinan-agent-run --runtime agy --role reviewer --model gemini-4-neon-xhigh --effort xhigh --timeout-seconds 2700 --cwd <worktree>",
]
if len(launch_lines) != 2 or launch_lines != expected:
    raise SystemExit(f"expected exact 2 launch lines {expected!r}, got {launch_lines!r}")
PY
check "two-adapter Timeout + Rounds emits Round budget header" \
  has_round_budget '2/5 (soft cap 2, hard cap 5; Rounds binding)'
check "two-adapter Timeout + Rounds logs bound timeout on stderr" \
  grep -qxF 'sinan-preflight: ok   adapter timeout: 2700s (Timeout binding)' "$WORK/err"
check "two-adapter Timeout + Rounds logs bound round budget on stderr" \
  grep -qxF 'sinan-preflight: ok   round budget: 2/5 (soft cap 2, hard cap 5; Rounds binding)' "$WORK/err"

# Valid Rounds values surface in skeleton header and stderr without altering the Provenance paste block
bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
check "Rounds: 2/4 passes" timeout_rounds_binding '-' '2/4'
check "Rounds: 2/4 emits unique Round budget line before ## Actors" \
  has_round_budget '2/4 (soft cap 2, hard cap 4; Rounds binding)'
check "Rounds: 2/4 logs binding source on stderr" \
  grep -qxF 'sinan-preflight: ok   round budget: 2/4 (soft cap 2, hard cap 4; Rounds binding)' "$WORK/err"
check "Rounds-only binding emits no adapter timeout stderr diagnostic" \
  bash -c "! grep -q 'adapter timeout:' '$WORK/err'"
block_is "Rounds: 2/4 leaves the Provenance paste block byte-identical" <<'BLOCK'
Publication: none
Run report: .sinan/runs/<stamp>-loop~x.md

Sinan-Iteration: <i>/<N>
Sinan-Role: <worker | fixer>
Sinan-Orchestrator-Runtime: Claude Code
Sinan-Orchestrator-Model: claude-opus-5
Sinan-Orchestrator-Effort: high
Sinan-Builder-Runtime: Claude Code
Sinan-Builder-Launch: native
Sinan-Builder-Model: claude-opus-5
Sinan-Builder-Effort: high
Sinan-Reviewer-Runtime: Claude Code
Sinan-Reviewer-Launch: native
Sinan-Reviewer-Model: claude-opus-5
Sinan-Reviewer-Effort: high
BLOCK

check "Rounds: backticked 1/1 passes (soft == hard == 1)" timeout_rounds_binding '-' '`1/1`'
check "Rounds: 1/1 emits unique Round budget header" \
  has_round_budget '1/1 (soft cap 1, hard cap 1; Rounds binding)'

check "Timeout + Rounds together both resolve on native host" timeout_rounds_binding '`2700`' '`4/8`'
check "Timeout + Rounds logs bound timeout" \
  grep -qxF 'sinan-preflight: ok   adapter timeout: 2700s (Timeout binding)' "$WORK/err"
check "Timeout + Rounds emits Round budget header" \
  has_round_budget '4/8 (soft cap 4, hard cap 8; Rounds binding)'

# Invalid Timeout and Rounds bindings fail closed BEFORE Claude frontmatter stamping or probes
bindings '`claude` · `claude-fable-5` · `high`' '`codex` · `gpt-5.6-sol` · `xhigh`'
cp "$HOST/.claude/agents/sinan-agent-builder.md" "$WORK/builder.tr-stale"
refuses_binding_line "invalid Timeout refuses before Claude stamping or probes" 'Timeout' '0' '-'
check "stale Claude definition is byte-unchanged after invalid Timeout refusal" \
  cmp -s "$WORK/builder.tr-stale" "$HOST/.claude/agents/sinan-agent-builder.md"
check "invalid Timeout makes zero codex probe calls" [ "$(calls codex)" = 0 ]

refuses_binding_line "invalid Rounds refuses before Claude stamping or probes" 'Rounds' '-' '4/3'
check "stale Claude definition is byte-unchanged after invalid Rounds refusal" \
  cmp -s "$WORK/builder.tr-stale" "$HOST/.claude/agents/sinan-agent-builder.md"
check "invalid Rounds makes zero codex probe calls" [ "$(calls codex)" = 0 ]

bindings '`claude` · `claude-opus-5` · `high`' '`claude` · `claude-opus-5` · `high`'
OVERFLOW_NINES="$(python3 -c 'print("9" * 309)')"
for bad_timeout in '' '``' '0' '0.0' '-1' '-1800' '+1800' '.' '.e3' '1e' '1e+' '1e-400' 'nan' 'NaN' 'inf' '-inf' 'infinity' '1800s' 'abc' '<seconds>' '`1800` seconds' '1_800' '2147483.0000000001' '21474830000000001e-10' '2147483.5' '2147484' '2592000' '1e20' '1e309' '1e99999999999999999999' "$OVERFLOW_NINES"; do
  refuses_binding_line "invalid Timeout ${bad_timeout:-<empty>} is refused" 'Timeout' "$bad_timeout" '-'
done
for bad_rounds in '' '``' '0/6' '3/0' '0/0' '-1/6' '3/-6' '4/3' '3' '3/' '/6' '3/6/9' '3 / 6' '3.5/6' '03/06' '<soft>/<hard>' '`2/4` default' 'three/six'; do
  refuses_binding_line "invalid Rounds ${bad_rounds:-<empty>} is refused" 'Rounds' '-' "$bad_rounds"
done

# --- usage --------------------------------------------------------------------------------------

check "missing orchestrator flags is a usage error (exit 2)" \
  bash -c "'$PREFLIGHT' --repo '$HOST' >/dev/null 2>&1; [ \$? -eq 2 ]"
check "a preflight with no --branch is a usage error (exit 2): it names the report" \
  bash -c "'$PREFLIGHT' --repo '$HOST' ${ORCH[*]} >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q -- '--branch' '$WORK/err'"
check "an empty --branch is a usage error too — it would name the report nothing" \
  bash -c "'$PREFLIGHT' --repo '$HOST' ${ORCH[*]} --branch '' >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q -- '--branch' '$WORK/err'"
# the falsiness test covers every required flag, so an empty one is a usage
# error (exit 2, the code install.sh reads as "leave the definitions alone")
# rather than the named preflight failure (exit 1) an empty value used to reach
check "an empty required flag is a usage error, not a named failure" \
  bash -c "'$PREFLIGHT' --repo '$HOST' --orchestrator-runtime claude --orchestrator-model '' --orchestrator-effort high --branch loop/x >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q -- '--orchestrator-model' '$WORK/err'"
check "--branch with --stamp is a usage error: --stamp names no report" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' --branch loop/x >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q -- '--branch' '$WORK/err'"
# Nothing above sinan_defs' version guard may need 3.11: the guard names the
# version and exits 2, which install.sh reads as "leave this host's definitions
# alone" (issue #12), where an ImportError's exit 1 aborts the install instead.
# The shim is the whole simulation — `datetime.UTC` is the 3.11 name that
# reached the module top once, and sys.version_info is what the guard reads.
OLDPY="$WORK/oldpy"; mkdir -p "$OLDPY"
cat > "$OLDPY/sitecustomize.py" <<'OLD310'
import sys, datetime
datetime.__dict__.pop("UTC", None)
sys.version_info = (3, 10, 14, "final", 0)
OLD310
check "a pre-3.11 host is named and exits 2, not an ImportError traceback" \
  bash -c "PYTHONPATH='$OLDPY' '$PREFLIGHT' --stamp --repo '$HOST' >/dev/null 2>'$WORK/err'; [ \$? -eq 2 ] && grep -q 'Python 3.11+ is required' '$WORK/err'"
check "a --stamp run ignores the orchestrator requirement" \
  bash -c "'$PREFLIGHT' --stamp --repo '$HOST' >/dev/null 2>&1"

# --- ASCII locale hardening (20261209-ascii-locale-path-and-stdio-hardening) ---
# F27 + R1-F2: UTF-8 default branch with tracking ref + UTF-8 U+2028/U+2029/U+0085
# probe output both succeed under LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0.
UTF8_DEF="d$(printf '\xc3\xa9')ve"
UTF8_HOST="$WORK/utf8-r$(printf '\xc3\xa9')po"
UTF8_WT="$WORK/utf8-wt"
UTF8_ORIG="$WORK/utf8-origin"
git init -q --bare "$UTF8_ORIG"
mkdir -p "$UTF8_HOST"
( cd "$UTF8_HOST" && git init -q && git symbolic-ref HEAD "refs/heads/$UTF8_DEF" \
  && git config user.email test@example.invalid && git config user.name test \
  && mkdir -p .sinan/bin .claude/agents .codex/agents \
  && cp "$SRC"/agents/claude/*.md .claude/agents/ \
  && cp "$SRC"/agents/codex/*.toml .codex/agents/ \
  && cp "$SRC"/bin/sinan-agent-run "$SRC"/bin/sinan_defs.py .sinan/bin/ \
  && printf '# bindings\n- **Default branch:** `%s`\n- **Builder:** `claude` · `claude-opus-5` · `high`\n- **Reviewer:** `codex` · `gpt-6.3-astra` · `high`\n- **Publication:** none\n' "$UTF8_DEF" > .sinan/bindings.md \
  && git add -A && git commit -qm init \
  && git remote add origin "$UTF8_ORIG" && git push -q -u origin "$UTF8_DEF" \
  && echo local-ahead > ahead.txt && git add ahead.txt && git commit -qm ahead \
  && git worktree add -q -b feat/existing-wt "$UTF8_WT" )
check "preflight handles UTF-8 default branch with tracking ref, non-ASCII primary checkout via linked worktree, and U+2028 probe output under C locale" \
  bash -c "env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii PATH='$FAKE_BIN:$TOOLS' FAKE_LOG='$FAKE_LOG' FAKE_MODE=u2028_event '$PREFLIGHT' --repo '$UTF8_WT' ${ORCH[*]} --branch feat/utf8-c-locale >'$WORK/utf8.out' 2>'$WORK/utf8.err'"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
