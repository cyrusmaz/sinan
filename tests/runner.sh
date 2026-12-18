#!/usr/bin/env bash
# Offline contract tests for bin/sinan-agent-run using fake runtime CLIs.

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-runner.$$"
HOST="$WORK/host"
FAKE_BIN="$WORK/fake-bin"
LOG="$WORK/log"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok() { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

mkdir -p "$HOST/.claude/agents" "$HOST/.codex/agents" "$HOST/.agents/agents" "$FAKE_BIN" "$LOG" "$WORK/xdg-config"
# Fixture repositories must not inherit a developer's global/system Git config
# (such as GIT_CONFIG, core.excludesFile ignoring .codex/, XDG git/ignore, or
# commit.gpgSign) or repository-selection variables (such as GIT_DIR /
# GIT_INDEX_FILE from a Git shell alias) that could redirect fixture Git
# commands to the caller's repo or config file.
unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export XDG_CONFIG_HOME="$WORK/xdg-config"

# Assert exact consecutive [flag, value] pairs in a newline-delimited args file
# (splitting on LF bytes only so Unicode line separators / spaces stay intact).
assert_flag_values() {
  local args_file="$1" flag="$2"
  shift 2
  python3 - "$args_file" "$flag" "$@" <<'PY'
import sys

args_file, flag = sys.argv[1], sys.argv[2]
expected = sys.argv[3:]
raw = open(args_file, "rb").read()
lines = raw.split(b"\n")
if lines and lines[-1] == b"":
    lines.pop()
argv = [b.decode("utf-8", "surrogateescape") for b in lines]
found = []
i = 0
while i < len(argv):
    if argv[i] == flag:
        if i + 1 >= len(argv):
            raise SystemExit(f"dangling {flag!r} at end of argv: {argv!r}")
        found.append(argv[i + 1])
        i += 2
    else:
        i += 1
if found != expected:
    raise SystemExit(f"{flag}: expected {expected!r}, got {found!r} (argv={argv!r})")
PY
}

check_codex_run() {
  local err_file="$1" expected_sandbox="$2" expected_source="$3"
  shift 3
  local runner_args=()
  while (( $# )) && [[ "$1" != "--" ]]; do
    runner_args+=("$1")
    shift
  done
  [[ "${1:-}" == "--" ]] && shift
  "$RUNNER" "${runner_args[@]}" <"$WORK/prompt.md" >/dev/null 2>"$err_file" \
    && assert_flag_values "$LOG/codex.args" "--sandbox" "$expected_sandbox" \
    && assert_flag_values "$LOG/codex.args" "--add-dir" "$@" \
    && grep -q "\"sandbox\": \"$expected_sandbox\"" "$err_file" \
    && grep -q "\"sandbox_source\": \"$expected_source\"" "$err_file"
}

assert_codex_git_env_clean() {
  local env_file="$1"
  grep -qx 'GIT_DIR=' "$env_file" \
    && grep -qx 'GIT_WORK_TREE=' "$env_file" \
    && grep -qx 'GIT_COMMON_DIR=' "$env_file" \
    && grep -qx 'GIT_INDEX_FILE=' "$env_file" \
    && grep -qx 'GIT_OBJECT_DIRECTORY=' "$env_file" \
    && grep -qx 'GIT_ALTERNATE_OBJECT_DIRECTORIES=' "$env_file" \
    && grep -qx 'GIT_AUTHOR_NAME=SET:Preserved Author' "$env_file"
}

check_codex_run_with_git_env() {
  (
    rm -f "$LOG/codex.args" "$LOG/codex.git_env"
    export GIT_DIR="$WT_SPECIAL_GIT_DIR"
    export GIT_WORK_TREE="$GIT_WT_SPECIAL"
    export GIT_COMMON_DIR="$WORK/caller-common-dir"
    export GIT_INDEX_FILE="$WORK/caller-index"
    export GIT_OBJECT_DIRECTORY="$WORK/caller-objects"
    export GIT_ALTERNATE_OBJECT_DIRECTORIES="$WORK/caller-alt-objects"
    export GIT_AUTHOR_NAME="Preserved Author"
    check_codex_run "$@"
  ) && assert_codex_git_env_clean "$LOG/codex.git_env"
}
cp "$SRC"/agents/claude/*.md "$HOST/.claude/agents/"
cp "$SRC"/agents/codex/*.toml "$HOST/.codex/agents/"
cp -R "$SRC"/agents/agy/* "$HOST/.agents/agents/"
printf 'acceptance contract only\n' > "$WORK/prompt.md"

cat > "$FAKE_BIN/claude" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$@" > "$FAKE_LOG/claude.args"
printf '%s\n' "${CLAUDE_CODE_SUBAGENT_MODEL-}" > "$FAKE_LOG/claude.model"
printf '%s\n' "${CLAUDE_CODE_EFFORT_LEVEL-}" > "$FAKE_LOG/claude.effort"
printf '%s\n' "${BASH_DEFAULT_TIMEOUT_MS-}" > "$FAKE_LOG/claude.bash_default"
printf '%s\n' "${BASH_MAX_TIMEOUT_MS-}" > "$FAKE_LOG/claude.bash_max"
pwd > "$FAKE_LOG/claude.cwd"
cat > "$FAKE_LOG/claude.prompt"
case "${FAKE_MODE-}" in
  fail) exit 7 ;;
  malformed) printf 'not-json\n'; exit 0 ;;
  omitted_payload)
    printf '%s\n' '{"result":"Two findings reported (details in the findings payload).","is_error":false,"modelUsage":{"claude-opus-5":{"inputTokens":4}}}'
    exit 0
    ;;
  wrong_model)
    printf '%s\n' '{"result":"claude final","is_error":false,"modelUsage":{"claude-sonnet-5":{"inputTokens":4}}}'
    exit 0
    ;;
  timeout) sleep 5; exit 0 ;;
  mcp_noise)
    printf '%s\n' '{"result":"claude final","is_error":false,"modelUsage":{"claude-opus-5":{"inputTokens":4}}}'
    echo 'Client.listTools() called but server does not advertise tools capability - returning empty list'
    exit 0
    ;;
  u2028_mcp_noise)
    printf '{"result":"claude\xe2\x80\xa8line\xe2\x80\xa9para\xc2\x85nel","is_error":false,"modelUsage":{"claude-opus-5":{"inputTokens":4}}}\r\n'
    printf 'Client.listTools() called but server does not advertise tools capability - returning empty list\r\n'
    exit 0
    ;;
  leader_exit_grace_sigint)
    exec python3 -c '
import os, subprocess, sys
r_fd, w_fd = os.pipe()
leader_pid = os.getpid()
gc_code = (
    "import os, signal, sys, time\n"
    "fd = os.open(sys.argv[1], os.O_WRONLY)\n"
    "def _on_term(signum, frame):\n"
    "    os.write(fd, b\"got_term\\n\")\n"
    "signal.signal(signal.SIGTERM, _on_term)\n"
    "os.close(int(sys.argv[3]))\n"
    "leader_pid = int(sys.argv[4])\n"
    "while os.getppid() == leader_pid:\n"
    "    time.sleep(0.01)\n"
    "os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\n\".encode(\"ascii\"))\n"
    "time.sleep(10)\n"
    "with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\n"
    "    fh.write(\"survived\")\n"
)
subprocess.Popen(
    [
        sys.executable,
        "-c",
        gc_code,
        os.environ["FAKE_FIFO"],
        os.environ["FAKE_MARKER"],
        str(w_fd),
        str(leader_pid),
    ],
    pass_fds=(w_fd,),
)
os.close(w_fd)
os.read(r_fd, 1)
os.close(r_fd)
'
    ;;
  leader_exit_partial_utf8)
    exec python3 -c '
import os, subprocess, sys
r_fd, w_fd = os.pipe()
leader_pid = os.getpid()
gc_code = (
    "import os, sys, time\n"
    "fd = os.open(sys.argv[1], os.O_WRONLY)\n"
    "sys.stderr.buffer.write(b\"progress: \\xc3\")\n"
    "sys.stderr.buffer.flush()\n"
    "sys.stdout.buffer.write(b\"A\" * 4095 + b\"\\xe2\")\n"
    "sys.stdout.buffer.flush()\n"
    "os.close(int(sys.argv[3]))\n"
    "leader_pid = int(sys.argv[4])\n"
    "while os.getppid() == leader_pid:\n"
    "    time.sleep(0.01)\n"
    "os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\n\".encode(\"ascii\"))\n"
    "time.sleep(10)\n"
    "with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\n"
    "    fh.write(\"survived\")\n"
)
subprocess.Popen(
    [
        sys.executable,
        "-c",
        gc_code,
        os.environ["FAKE_FIFO"],
        os.environ["FAKE_MARKER"],
        str(w_fd),
        str(leader_pid),
    ],
    pass_fds=(w_fd,),
)
os.close(w_fd)
os.read(r_fd, 1)
os.close(r_fd)
'
    ;;
esac
printf '%s\n' '{"result":"claude final","is_error":false,"modelUsage":{"claude-opus-5":{"inputTokens":4}},"usage":{"input_tokens":4},"total_cost_usd":0.01}'
EOF

cat > "$FAKE_BIN/codex" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$@" > "$FAKE_LOG/codex.args"
pwd > "$FAKE_LOG/codex.cwd"
{
  printf 'GIT_DIR=%s\n' "${GIT_DIR+SET:$GIT_DIR}"
  printf 'GIT_WORK_TREE=%s\n' "${GIT_WORK_TREE+SET:$GIT_WORK_TREE}"
  printf 'GIT_COMMON_DIR=%s\n' "${GIT_COMMON_DIR+SET:$GIT_COMMON_DIR}"
  printf 'GIT_INDEX_FILE=%s\n' "${GIT_INDEX_FILE+SET:$GIT_INDEX_FILE}"
  printf 'GIT_OBJECT_DIRECTORY=%s\n' "${GIT_OBJECT_DIRECTORY+SET:$GIT_OBJECT_DIRECTORY}"
  printf 'GIT_ALTERNATE_OBJECT_DIRECTORIES=%s\n' "${GIT_ALTERNATE_OBJECT_DIRECTORIES+SET:$GIT_ALTERNATE_OBJECT_DIRECTORIES}"
  printf 'GIT_AUTHOR_NAME=%s\n' "${GIT_AUTHOR_NAME+SET:$GIT_AUTHOR_NAME}"
} > "$FAKE_LOG/codex.git_env"
cat > "$FAKE_LOG/codex.prompt"
final=""
while (( $# )); do
  if [[ "$1" == "--output-last-message" ]]; then
    shift; final="$1"
  fi
  shift
done
case "${FAKE_MODE-}" in
  fail) exit 9 ;;
  malformed) printf 'not-jsonl\n'; printf 'codex final\n' > "$final"; exit 0 ;;
  u2028_event)
    printf 'codex final\n' > "$final"
    printf '{"type":"item.completed","text":"git -C .../git-wt-\xe2\x80\xa8sep\xc2\xa0"}\n'
    printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":2}}'
    exit 0
    ;;
  timeout) sleep 5; exit 0 ;;
esac
printf 'codex final\n' > "$final"
printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":2}}'
EOF

cat > "$FAKE_BIN/agy" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$@" > "$FAKE_LOG/agy.args"
pwd > "$FAKE_LOG/agy.cwd"
cat > "$FAKE_LOG/agy.stdin"
model=""; agent=""
while (( $# )); do
  if [[ "$1" == "--model" ]]; then shift; model="$1"; fi
  if [[ "$1" == "--agent" ]]; then shift; agent="$1"; fi
  shift
done
case "${FAKE_MODE-}" in
  fail) exit 11 ;;
  malformed) printf 'not-jsonl\n'; exit 0 ;;
  no_result)
    printf '{"event":"init","conversation_id":"conv-1","init":{"model":"%s","agent":"%s","permission_mode":"request-review"}}\n' "$model" "$agent"
    exit 0
    ;;
  error_status)
    printf '{"event":"init","conversation_id":"conv-1","init":{"model":"%s","agent":"%s","permission_mode":"request-review"}}\n' "$model" "$agent"
    printf '{"event":"result","result":{"conversation_id":"conv-1","status":"ERROR","response":"","error":"quota exceeded","usage":{"input_tokens":0}}}\n'
    exit 0
    ;;
  wrong_model)
    printf '{"event":"init","conversation_id":"conv-1","init":{"model":"gemini-4-carbon-high","agent":"%s","permission_mode":"request-review"}}\n' "$agent"
    printf '{"event":"result","result":{"conversation_id":"conv-1","status":"SUCCESS","response":"agy final","usage":{"input_tokens":6,"output_tokens":3}}}\n'
    exit 0
    ;;
  wrong_agent)
    printf '{"event":"init","conversation_id":"conv-1","init":{"model":"%s","agent":"wrong-agent","permission_mode":"request-review"}}\n' "$model"
    printf '{"event":"result","result":{"conversation_id":"conv-1","status":"SUCCESS","response":"agy final","usage":{"input_tokens":6,"output_tokens":3}}}\n'
    exit 0
    ;;
  omitted_payload)
    printf '{"event":"init","conversation_id":"conv-1","init":{"model":"%s","agent":"%s","permission_mode":"request-review"}}\n' "$model" "$agent"
    printf '{"event":"result","result":{"conversation_id":"conv-1","status":"SUCCESS","response":"Two findings reported (details in the findings payload).","usage":{"input_tokens":6,"output_tokens":3}}}\n'
    exit 0
    ;;
  u2028_event)
    printf '{"event":"init","conversation_id":"conv-1","init":{"model":"%s","agent":"%s","permission_mode":"request-review"}}\r\n' "$model" "$agent"
    printf '\r\n'
    printf '{"event":"step_update","step_update":{"step_index":0,"state":"DONE","text":"u2028\xe2\x80\xa8u2029\xe2\x80\xa9u0085\xc2\x85"}}\r\n'
    printf '{"event":"result","result":{"conversation_id":"conv-1","status":"SUCCESS","response":"agy\xe2\x80\xa8line\xe2\x80\xa9para\xc2\x85nel","duration_seconds":1.2,"usage":{"input_tokens":6,"output_tokens":3}}}\r\n'
    exit 0
    ;;
  timeout) sleep 5; exit 0 ;;
esac
printf '{"event":"init","conversation_id":"conv-1","init":{"model":"%s","agent":"%s","permission_mode":"request-review"}}\n' "$model" "$agent"
printf '{"event":"step_update","step_update":{"step_index":0,"state":"DONE","step_type":"agent_response"}}\n'
printf '{"event":"result","result":{"conversation_id":"conv-1","status":"SUCCESS","response":"agy final","duration_seconds":1.2,"usage":{"input_tokens":6,"output_tokens":3}}}\n'
EOF
chmod +x "$FAKE_BIN/claude" "$FAKE_BIN/codex" "$FAKE_BIN/agy"

export PATH="$FAKE_BIN:$PATH"
export FAKE_LOG="$LOG"
RUNNER="$SRC/bin/sinan-agent-run"

export CLAUDE_CODE_SUBAGENT_MODEL=ambient-model-that-must-not-win
for role in builder reviewer; do
  role_model=claude-opus-5
  if "$RUNNER" --runtime claude --role "$role" --model "$role_model" \
       --effort high --cwd "$HOST" <"$WORK/prompt.md" \
       >"$WORK/claude.out" 2>"$WORK/claude.err"; then
    ok "Claude $role adapter exits successfully"
  else
    bad "Claude $role adapter exits successfully"
  fi
  check "Claude $role returns only the final response on stdout" \
    grep -qx 'claude final' "$WORK/claude.out"
  check "Claude $role selects the installed named agent" \
    grep -qx "sinan-agent-$role" "$LOG/claude.args"
done
check "Claude forwards the exact model" grep -qx 'claude-opus-5' "$LOG/claude.args"
check "Claude enforces child-scoped model" grep -qx 'claude-opus-5' "$LOG/claude.model"
check "Claude forwards the declared effort flag" grep -qx 'high' "$LOG/claude.args"
check "Claude enforces child-scoped effort" grep -qx 'high' "$LOG/claude.effort"
check "Claude child's Bash default timeout is the adapter budget" grep -qx '1800000' "$LOG/claude.bash_default"
check "Claude child's Bash ceiling is the adapter budget" grep -qx '1800000' "$LOG/claude.bash_max"
check "Claude grants non-interactive edit permission" \
  grep -qx 'acceptEdits' "$LOG/claude.args"
check "Claude grants the builder and reviewer shell access" \
  grep -qx 'Bash(\*)' "$LOG/claude.args"
check "Claude grants non-interactive file tools" \
  sh -c "grep -qx 'Edit' '$LOG/claude.args' && grep -qx 'Write' '$LOG/claude.args'"
check "Claude runs in the requested working directory" grep -qx "$HOST" "$LOG/claude.cwd"
check "Claude receives only the prompt stdin content" cmp -s "$WORK/prompt.md" "$LOG/claude.prompt"
check "Claude emits requested-model metadata" grep -q '"requested_model": "claude-opus-5"' "$WORK/claude.err"
check "Claude emits permission metadata" grep -q '"permission_mode": "acceptEdits"' "$WORK/claude.err"
check "Claude emits the budget it forwarded" grep -q '"bash_timeout_ms": 1800000' "$WORK/claude.err"

# An explicit budget must reach the child as itself: the ceiling is the run.
"$RUNNER" --runtime claude --role builder --model claude-opus-5 --effort high \
  --cwd "$HOST" --timeout-seconds 2.5 <"$WORK/prompt.md" >/dev/null 2>&1
check "Claude child's Bash ceiling follows an explicit --timeout-seconds" grep -qx '2500' "$LOG/claude.bash_max"
check "Claude child's Bash default follows an explicit --timeout-seconds" grep -qx '2500' "$LOG/claude.bash_default"

if FAKE_MODE=wrong_model "$RUNNER" --runtime claude --role builder \
     --model claude-opus-5 --effort high --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/wrong-model.out" 2>"$WORK/wrong-model.err"; then
  bad "Claude rejects a result from the wrong model"
else
  check "Claude rejects a result from the wrong model" \
    grep -q "requested model 'claude-opus-5' was not used" "$WORK/wrong-model.err"
fi

if FAKE_MODE=omitted_payload "$RUNNER" --runtime claude --role reviewer \
     --model claude-opus-5 --effort high --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/omitted.out" 2>"$WORK/omitted.err"; then
  bad "Claude rejects a reviewer verdict with an omitted findings payload"
else
  check "Claude rejects a reviewer verdict with an omitted findings payload" \
    grep -q 'omitted findings payload' "$WORK/omitted.err"
fi

# the CLI leaks MCP client diagnostics onto stdout beside the result object
# (measured 2026-08-25); the adapter reads the result, not the noise
if FAKE_MODE=mcp_noise "$RUNNER" --runtime claude --role builder \
     --model claude-opus-5 --effort high --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/mcp-noise.out" 2>"$WORK/mcp-noise.err"; then
  ok "Claude tolerates an MCP diagnostic line beside the result object"
else
  bad "Claude tolerates an MCP diagnostic line beside the result object"
fi
check "the MCP diagnostic stays out of the role's stdout" \
  grep -qx 'claude final' "$WORK/mcp-noise.out"

if FAKE_MODE=u2028_mcp_noise "$RUNNER" --runtime claude --role builder \
     --model claude-opus-5 --effort high --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/claude-u2028.out" 2>"$WORK/claude-u2028.err"; then
  ok "Claude parses CRLF JSON beside MCP noise with literal U+2028/U+2029/U+0085"
else
  bad "Claude parses CRLF JSON beside MCP noise with literal U+2028/U+2029/U+0085"
fi
printf 'claude\xe2\x80\xa8line\xe2\x80\xa9para\xc2\x85nel\n' > "$WORK/claude-u2028.expected"
check "Claude U+2028/U+2029/U+0085 payload preserves exact stdout without MCP noise" \
  cmp -s "$WORK/claude-u2028.expected" "$WORK/claude-u2028.out"

for role in builder reviewer; do
  if "$RUNNER" --runtime codex --role "$role" --model gpt-5.6-sol \
       --effort high --cwd "$HOST" \
       <"$WORK/prompt.md" >"$WORK/codex.out" 2>"$WORK/codex.err"; then
    ok "Codex $role adapter exits successfully with defaulted sandbox"
  else
    bad "Codex $role adapter exits successfully with defaulted sandbox"
  fi
  check "Codex $role returns only the final response on stdout" \
    grep -qx 'codex final' "$WORK/codex.out"
  check "Codex $role defaults sandbox to consecutive --sandbox workspace-write" \
    assert_flag_values "$LOG/codex.args" "--sandbox" "workspace-write"
  check "Codex $role records defaulted workspace-write sandbox metadata" \
    bash -c "grep -q '\"sandbox\": \"workspace-write\"' '$WORK/codex.err' && grep -q '\"sandbox_source\": \"default\"' '$WORK/codex.err'"
done
check "Codex forwards the exact model" grep -qx 'gpt-5.6-sol' "$LOG/codex.args"
check "Codex forwards the exact effort" grep -q 'model_reasoning_effort="high"' "$LOG/codex.args"
check "Codex forwards role developer instructions" grep -q 'You are the adversarial reviewer' "$LOG/codex.args"
check "Codex runs in the requested working directory" grep -qx "$HOST" "$LOG/codex.cwd"
check "Codex receives only the prompt stdin content" cmp -s "$WORK/prompt.md" "$LOG/codex.prompt"
check "Codex emits usage metadata" grep -q '"input_tokens": 5' "$WORK/codex.err"

if "$RUNNER" --runtime codex --role builder --model gpt-5.6-sol \
     --effort high --sandbox danger-full-access --cwd "$HOST" \
     <"$WORK/prompt.md" >"$WORK/codex-explicit.out" 2>"$WORK/codex-explicit.err"; then
  ok "Codex builder honors an explicit --sandbox danger-full-access override"
else
  bad "Codex builder honors an explicit --sandbox danger-full-access override"
fi
check "Codex builder forwards consecutive --sandbox danger-full-access" \
  assert_flag_values "$LOG/codex.args" "--sandbox" "danger-full-access"
check "Codex builder records explicit danger-full-access sandbox metadata" \
  bash -c "grep -q '\"sandbox\": \"danger-full-access\"' '$WORK/codex-explicit.err' && grep -q '\"sandbox_source\": \"explicit\"' '$WORK/codex-explicit.err'"

for role in builder reviewer; do
  check "Codex $role honors an explicit --sandbox read-only override without widening" \
    check_codex_run "$WORK/codex-ro-$role.err" read-only explicit \
      --runtime codex --role "$role" --model gpt-5.6-sol --effort high \
      --sandbox read-only --cwd "$HOST" --
done

# Git worktree --add-dir behavior for workspace-write Codex builders vs reviewers.
GIT_REPO="$WORK/git-repo"
GIT_WT="$WORK/git-wt"
GIT_WT_SPECIAL="$WORK/$(printf 'git-wt-\xe2\x80\xa8sep\xc2\xa0')"
if ! {
  mkdir -p "$GIT_REPO/.codex/agents" \
    && cp "$SRC"/agents/codex/*.toml "$GIT_REPO/.codex/agents/" \
    && git -C "$GIT_REPO" init -q -b main \
    && git -C "$GIT_REPO" config user.name "Test" \
    && git -C "$GIT_REPO" config user.email "test@example.com" \
    && git -C "$GIT_REPO" config commit.gpgSign false \
    && git -C "$GIT_REPO" add -f . \
    && git -C "$GIT_REPO" commit -q --no-gpg-sign -m "init" \
    && git -C "$GIT_REPO" worktree add -q -b feat/wt "$GIT_WT" main \
    && git -C "$GIT_REPO" worktree add -q -b feat/wt-special "$GIT_WT_SPECIAL" main
}; then
  bad "could not build the git worktree fixture"
  exit 1
fi
REPO_GIT_DIR="$(cd "$GIT_REPO/.git" && pwd -P)"
WT_GIT_DIR="$(cd "$GIT_REPO/.git/worktrees/git-wt" && pwd -P)"
WT_SPECIAL_GIT_DIR="$(cd "$GIT_REPO/.git/worktrees/$(basename "$GIT_WT_SPECIAL")" && pwd -P)"

check "Codex workspace-write builder in a primary checkout passes exact --add-dir pair for .git once" \
  check_codex_run "$WORK/codex-primary.err" workspace-write default \
    --runtime codex --role builder --model gpt-5.6-sol --effort high --cwd "$GIT_REPO" \
    -- "$REPO_GIT_DIR"
check "Codex workspace-write builder in a linked worktree passes exact --add-dir pairs for git-common-dir and git-dir" \
  check_codex_run "$WORK/codex-wt.err" workspace-write default \
    --runtime codex --role builder --model gpt-5.6-sol --effort high --cwd "$GIT_WT" \
    -- "$REPO_GIT_DIR" "$WT_GIT_DIR"
check "Codex explicit --sandbox workspace-write builder in a linked worktree also passes exact git --add-dir pairs" \
  check_codex_run "$WORK/codex-wt-exp.err" workspace-write explicit \
    --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox workspace-write --cwd "$GIT_WT" \
    -- "$REPO_GIT_DIR" "$WT_GIT_DIR"
check "Codex workspace-write builder in a linked worktree preserves U+2028 and trailing U+00A0 in --add-dir paths" \
  check_codex_run "$WORK/codex-wt-special.err" workspace-write default \
    --runtime codex --role builder --model gpt-5.6-sol --effort high --cwd "$GIT_WT_SPECIAL" \
    -- "$REPO_GIT_DIR" "$WT_SPECIAL_GIT_DIR"
check "Codex builder ignores inherited GIT_* repo-selection vars and clears them for the child while preserving unrelated Git env vars" \
  bash -c '
    export GIT_DIR="$1"
    export GIT_WORK_TREE="$2"
    export GIT_COMMON_DIR="$3"
    export GIT_INDEX_FILE="$4"
    export GIT_OBJECT_DIRECTORY="$5"
    export GIT_ALTERNATE_OBJECT_DIRECTORIES="$6"
    export GIT_AUTHOR_NAME="Preserved Author"
    "$7" --runtime codex --role builder --model gpt-5.6-sol --effort high --cwd "$8" <"$9" >/dev/null 2>"${10}"
  ' _ \
    "$WT_SPECIAL_GIT_DIR" \
    "$GIT_WT_SPECIAL" \
    "$WORK/caller-common-dir" \
    "$WORK/caller-index" \
    "$WORK/caller-objects" \
    "$WORK/caller-alt-objects" \
    "$RUNNER" \
    "$GIT_WT" \
    "$WORK/prompt.md" \
    "$WORK/codex-wt-git-env.err"
check "Codex builder under inherited GIT_DIR still passes --cwd git --add-dir pairs" \
  assert_flag_values "$LOG/codex.args" "--add-dir" "$REPO_GIT_DIR" "$WT_GIT_DIR"
check "Codex child clears inherited Git repo-selection vars and preserves GIT_AUTHOR_NAME" \
  assert_codex_git_env_clean "$LOG/codex.git_env"
if FAKE_MODE=u2028_event "$RUNNER" --runtime codex --role builder --model gpt-5.6-sol \
     --effort high --cwd "$GIT_WT_SPECIAL" <"$WORK/prompt.md" \
     >"$WORK/codex-u2028.out" 2>"$WORK/codex-u2028.err"; then
  ok "Codex adapter parses valid JSONL events containing literal U+2028"
else
  bad "Codex adapter parses valid JSONL events containing literal U+2028"
fi
check "Codex U+2028 JSONL event preserves stdout and counts both events" \
  bash -c "grep -qx 'codex final' '$WORK/codex-u2028.out' && grep -q '\"event_count\": 2' '$WORK/codex-u2028.err'"
check "Codex danger-full-access builder in a linked worktree forwards sandbox and omits --add-dir" \
  check_codex_run "$WORK/codex-wt-dfa.err" danger-full-access explicit \
    --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox danger-full-access --cwd "$GIT_WT" --
check "Codex read-only builder in a linked worktree forwards read-only and omits --add-dir" \
  check_codex_run "$WORK/codex-wt-ro.err" read-only explicit \
    --runtime codex --role builder --model gpt-5.6-sol --effort high --sandbox read-only --cwd "$GIT_WT" --
check "Codex reviewer in a linked worktree defaults to workspace-write and omits --add-dir" \
  check_codex_run "$WORK/codex-wt-rev.err" workspace-write default \
    --runtime codex --role reviewer --model gpt-5.6-sol --effort high --cwd "$GIT_WT" --
check "Codex reviewer in a linked worktree honors explicit --sandbox workspace-write, omits --add-dir, and clears inherited Git repo-selection vars" \
  check_codex_run_with_git_env "$WORK/codex-wt-rev-exp.err" workspace-write explicit \
    --runtime codex --role reviewer --model gpt-5.6-sol --effort high --sandbox workspace-write --cwd "$GIT_WT" --
check "Codex reviewer in a linked worktree honors explicit --sandbox read-only and omits --add-dir" \
  check_codex_run "$WORK/codex-wt-rev-ro.err" read-only explicit \
    --runtime codex --role reviewer --model gpt-5.6-sol --effort high --sandbox read-only --cwd "$GIT_WT" --

if "$RUNNER" --runtime claude --role builder --model claude-opus-5 --effort high \
     --sandbox workspace-write --cwd "$HOST" <"$WORK/prompt.md" >/dev/null 2>"$WORK/claude-sandbox.err"; then
  bad "Claude rejects Codex-only --sandbox"
else
  check "Claude rejects Codex-only --sandbox" \
    grep -q -- '--sandbox applies only to the Codex adapter' "$WORK/claude-sandbox.err"
fi

printf '\nmodel = "forbidden"\n' >> "$HOST/.codex/agents/sinan_agent_builder.toml"
if "$RUNNER" --runtime codex --role builder --model gpt-5.6-sol --effort high \
     --sandbox workspace-write --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/reject.out" 2>"$WORK/reject.err"; then
  bad "Codex rejects execution settings in the role TOML"
else
  check "Codex rejects execution settings in the role TOML" \
    grep -q 'must not set model' "$WORK/reject.err"
fi
cp "$SRC/agents/codex/sinan_agent_builder.toml" "$HOST/.codex/agents/sinan_agent_builder.toml"

sed -i.bak 's/^model:.*/model: claude-fable-5/' "$HOST/.claude/agents/sinan-agent-builder.md"
rm -f "$HOST/.claude/agents/sinan-agent-builder.md.bak"
if "$RUNNER" --runtime claude --role builder --model claude-opus-5 --effort high \
     --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/claude-reject.out" 2>"$WORK/claude-reject.err"; then
  bad "Claude rejects binding/frontmatter drift"
else
  check "Claude rejects binding/frontmatter drift" \
    grep -q "expected 'claude-opus-5'" "$WORK/claude-reject.err"
fi
cp "$SRC/agents/claude/sinan-agent-builder.md" "$HOST/.claude/agents/sinan-agent-builder.md"

FAKE_MODE=fail "$RUNNER" --runtime claude --role builder --model claude-opus-5 \
  --effort high --cwd "$HOST" <"$WORK/prompt.md" \
  >"$WORK/fail.out" 2>"$WORK/fail.err"
[[ $? -eq 7 ]] && ok "child failure status is propagated" || bad "child failure status is propagated"

FAKE_MODE=malformed "$RUNNER" --runtime codex --role builder --model gpt-5.6-sol \
  --effort high --sandbox workspace-write --cwd "$HOST" \
  <"$WORK/prompt.md" >"$WORK/malformed.out" 2>"$WORK/malformed.err"
[[ $? -eq 2 ]] && ok "malformed runtime output fails closed" || bad "malformed runtime output fails closed"

FAKE_MODE=timeout "$RUNNER" --runtime claude --role builder --model claude-opus-5 \
  --effort high --cwd "$HOST" --timeout-seconds 0.05 <"$WORK/prompt.md" \
  >"$WORK/timeout.out" 2>"$WORK/timeout.err"
[[ $? -eq 2 ]] && ok "timeout fails closed" || bad "timeout fails closed"
check "timeout reports process cleanup" grep -q 'child timed out' "$WORK/timeout.err"

# R1-F1: sinan-agent-run enforces 0 < --timeout-seconds <= ADAPTER_MAX_TIMEOUT_SECONDS
# (and math.isfinite) before spawning any child, accepts 2147483 cleanly, and
# terminates + reaps the child process group on any unexpected BaseException after Popen.
for bad_timeout in 0 -1 1e-400 nan NaN inf -inf 2147483.0000000001 21474830000000001e-10 2147483.5 2147484 2592000 1e20 1e309 1e99999999999999999999; do
  rm -f "$LOG/claude.args"
  status=0
  "$RUNNER" --runtime claude --role builder --model claude-opus-5 \
    --effort high --cwd "$HOST" --timeout-seconds "$bad_timeout" \
    <"$WORK/prompt.md" >"$WORK/bad-to.out" 2>"$WORK/bad-to.err" || status=$?
  check "sinan-agent-run rejects --timeout-seconds $bad_timeout with exit 2 before spawn" \
    bash -c "[ '$status' -eq 2 ] && [ ! -e '$LOG/claude.args' ] && grep -q -- '--timeout-seconds' '$WORK/bad-to.err'"
done

rm -f "$LOG/claude.bash_max" "$LOG/claude.bash_default"
check "sinan-agent-run accepts portable max --timeout-seconds 2147483" \
  bash -c "'$RUNNER' --runtime claude --role builder --model claude-opus-5 --effort high --cwd '$HOST' --timeout-seconds 2147483 <'$WORK/prompt.md' >'$WORK/max-to.out' 2>'$WORK/max-to.err' && grep -qx 'claude final' '$WORK/max-to.out' && grep -qx '2147483000' '$LOG/claude.bash_max' && grep -qx '2147483000' '$LOG/claude.bash_default'"

check "sinan-agent-run run_child terminates and reaps child process group on unexpected BaseException" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
assert spec is not None
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

work_dir = Path(sys.argv[3])
fifo_path = work_dir / "pg-grandchild.fifo"
marker_file = work_dir / "pg-grandchild.survived"
for p in (fifo_path, marker_file):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_path, 0o600)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

grandchild_code = (
    "import os, sys, time\n"
    "fd = os.open(sys.argv[1], os.O_WRONLY)\n"
    "os.write(fd, f'{os.getpid()}\\n'.encode('ascii'))\n"
    "time.sleep(10)\n"
    "with open(sys.argv[2], 'w', encoding='utf-8') as fh:\n"
    "    fh.write('survived')\n"
)
leader_code = (
    "import subprocess, sys, time\n"
    "subprocess.Popen([sys.executable, '-c', sys.argv[1], sys.argv[2], sys.argv[3]])\n"
    "time.sleep(30)\n"
)

spawned = {}
gc_gone = False
orig_popen = subprocess.Popen


class FaultyPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned["proc"] = self
        spawned["pid"] = self.pid

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            deadline = time.monotonic() + 5.0
            buf = b""
            while b"\n" not in buf:
                if time.monotonic() >= deadline:
                    raise RuntimeError("timed out waiting for grandchild readiness")
                if self.poll() is not None:
                    raise RuntimeError("leader exited before grandchild readiness")
                try:
                    chunk = os.read(fifo_rd, 64)
                except BlockingIOError:
                    chunk = b""
                if chunk:
                    buf += chunk
                else:
                    time.sleep(0.02)
            gc_pid = int(buf.split(b"\n", 1)[0].decode("ascii"))
            if self.poll() is not None:
                raise RuntimeError("leader exited before injected BaseException")
            if os.getpgid(gc_pid) != self.pid:
                raise RuntimeError(
                    f"grandchild {gc_pid} pgid {os.getpgid(gc_pid)} != leader {self.pid}"
                )
            try:
                extra = os.read(fifo_rd, 1)
            except BlockingIOError:
                pass
            else:
                raise RuntimeError(
                    f"grandchild closed liveness pipe before injected BaseException (read={extra!r})"
                )
            spawned["grandchild_pid"] = gc_pid
            raise OverflowError("synthetic timeout overflow")
        return super().communicate(input=input, timeout=timeout)


def _force_cleanup():
    gc_pid = spawned.get("grandchild_pid")
    if gc_pid is not None and not gc_gone:
        try:
            os.kill(gc_pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    proc = spawned.get("proc")
    if proc is not None and proc.poll() is None:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()


mod.subprocess.Popen = FaultyPopen
try:
    try:
        raised = False
        try:
            mod.run_child(
                [sys.executable, "-c", leader_code, grandchild_code, str(fifo_path), str(marker_file)],
                cwd=Path(sys.argv[2]),
                prompt="",
                env=os.environ.copy(),
                timeout_seconds=10.0,
            )
        except OverflowError:
            raised = True
    finally:
        mod.subprocess.Popen = orig_popen

    if not raised:
        raise SystemExit("expected OverflowError to propagate from run_child")
    proc = spawned.get("proc")
    pid = spawned.get("pid")
    gc_pid = spawned.get("grandchild_pid")
    if proc is None or pid is None or gc_pid is None:
        raise SystemExit("leader or grandchild process was never spawned")
    if proc.poll() is None:
        raise SystemExit(f"leader process {pid} was not reaped after BaseException")
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    else:
        raise SystemExit(f"leader process {pid} still exists after run_child cleanup")

    # Wait briefly for the kernel to close the SIGTERM-killed grandchild's
    # write-end FD (EOF on the FIFO). Observing FIFO EOF verifies grandchild
    # termination directly without relying on PID 1 / a subreaper to reap the
    # orphan. A leader-only kill leaves the grandchild alive for its 10s sleep,
    # keeping the write end open (BlockingIOError) past this deadline.
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            data = os.read(fifo_rd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            gc_gone = True
            break
        raise SystemExit(
            f"unexpected data {data!r} on grandchild liveness pipe after cleanup"
        )
    if not gc_gone:
        raise SystemExit(
            f"same-group grandchild {gc_pid} survived run_child BaseException cleanup"
        )
    if marker_file.exists():
        raise SystemExit("same-group grandchild survived long enough to write its post-sleep marker")
finally:
    _force_cleanup()
    os.close(fifo_rd)
    fifo_path.unlink(missing_ok=True)
PY

check "sinan-agent-run run_child terminates surviving same-group descendant after leader exit on BaseException" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])
orig_popen = subprocess.Popen

for stream_name in ("stdout", "stderr"):
    fifo_path = work_dir / f"pg-leader-exit-exc-{stream_name}.fifo"
    marker_file = work_dir / f"pg-leader-exit-exc-{stream_name}.survived"
    for p in (fifo_path, marker_file):
        p.unlink(missing_ok=True)
    os.mkfifo(fifo_path, 0o600)
    fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

    if stream_name == "stdout":
        output_writes = (
            "sys.stdout.buffer.write(b'\\xff\\xfe')\n"
            "sys.stdout.buffer.flush()\n"
            "sys.stderr.buffer.write(b'ok\\n')\n"
            "sys.stderr.buffer.flush()\n"
        )
    else:
        output_writes = (
            "sys.stdout.buffer.write(b'ok\\n')\n"
            "sys.stdout.buffer.flush()\n"
            "sys.stderr.buffer.write(b'\\xff\\xfe')\n"
            "sys.stderr.buffer.flush()\n"
        )

    leader_code = (
        "import os, subprocess, sys\n"
        "r_fd, w_fd = os.pipe()\n"
        "gc_code = (\n"
        "    'import os, sys, time\\n'\n"
        "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
        "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
        "    'os.close(int(sys.argv[3]))\\n'\n"
        "    'time.sleep(10)\\n'\n"
        "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
        "    '    fh.write(\"survived\")\\n'\n"
        ")\n"
        "subprocess.Popen(\n"
        "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd)],\n"
        "    stdin=subprocess.DEVNULL,\n"
        "    stdout=subprocess.DEVNULL,\n"
        "    stderr=subprocess.DEVNULL,\n"
        "    pass_fds=(w_fd,),\n"
        ")\n"
        "os.close(w_fd)\n"
        "os.read(r_fd, 1)\n"
        "os.close(r_fd)\n"
        + output_writes
    )

    spawned = {}
    gc_gone = False

    class RecordPopen(orig_popen):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            spawned["proc"] = self
            spawned["pid"] = self.pid

    def _force_cleanup():
        gc_pid = spawned.get("grandchild_pid")
        if gc_pid is not None and not gc_gone:
            try:
                os.kill(gc_pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        proc = spawned.get("proc")
        if proc is not None:
            if not gc_gone or proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            if proc.poll() is None:
                proc.wait()

    mod.subprocess.Popen = RecordPopen
    try:
        try:
            raised = False
            try:
                mod.run_child(
                    [sys.executable, "-c", leader_code, str(fifo_path), str(marker_file)],
                    cwd=host_dir,
                    prompt="",
                    env=os.environ.copy(),
                    timeout_seconds=10.0,
                )
            except UnicodeDecodeError:
                raised = True
        finally:
            mod.subprocess.Popen = orig_popen

        if not raised:
            raise SystemExit(
                f"expected UnicodeDecodeError to propagate from run_child for invalid {stream_name}"
            )
        proc = spawned.get("proc")
        pid = spawned.get("pid")
        if proc is None or pid is None:
            raise SystemExit(f"leader process was never spawned ({stream_name})")
        if proc.returncode != 0:
            raise SystemExit(
                f"expected leader process {pid} to have exited cleanly (rc=0) for {stream_name}, got {proc.returncode!r}"
            )
        for s in (proc.stdin, proc.stdout, proc.stderr):
            if s is not None and not s.closed:
                raise SystemExit(f"process pipe left open after {stream_name} UnicodeDecodeError")

        # Read the readiness line written by the grandchild before leader exit,
        # then verify EOF arrives promptly because terminate_process_group() killed it.
        deadline = time.monotonic() + 2.0
        buf = b""
        while time.monotonic() < deadline:
            try:
                chunk = os.read(fifo_rd, 64)
            except BlockingIOError:
                time.sleep(0.02)
                continue
            if chunk == b"":
                gc_gone = True
                break
            buf += chunk
        if b"\n" not in buf:
            raise SystemExit(f"grandchild never reported pid/pgid on FIFO for {stream_name} (buf={buf!r})")
        line, trailing = buf.split(b"\n", 1)
        gc_pid_str, gc_pgid_str = line.decode("ascii").split()
        gc_pid = int(gc_pid_str)
        gc_pgid = int(gc_pgid_str)
        spawned["grandchild_pid"] = gc_pid
        if gc_pgid != pid:
            raise SystemExit(f"grandchild {gc_pid} pgid {gc_pgid} != leader {pid} ({stream_name})")
        if trailing:
            raise SystemExit(f"unexpected trailing data {trailing!r} on grandchild FIFO ({stream_name})")
        if not gc_gone:
            raise SystemExit(
                f"same-group grandchild {gc_pid} survived run_child BaseException cleanup after leader exit ({stream_name})"
            )
        if marker_file.exists():
            raise SystemExit(
                f"same-group grandchild survived long enough to write its post-sleep marker ({stream_name})"
            )
    finally:
        _force_cleanup()
        os.close(fifo_rd)
        fifo_path.unlink(missing_ok=True)
PY

check "sinan-agent-run run_child terminates SIGTERM-ignoring surviving descendant after leader exit on timeout and handles empty group" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

work_dir = Path(sys.argv[3])
fifo_path = work_dir / "pg-leader-exit-timeout.fifo"
marker_file = work_dir / "pg-leader-exit-timeout.survived"
for p in (fifo_path, marker_file):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_path, 0o600)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

# Grandchild stays in the leader's process group, inherits stdout/stderr pipes
# (blocking communicate() after leader exit), ignores SIGTERM (requiring
# SIGKILL escalation), and holds fifo_path open until killed.
leader_code = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'os.close(int(sys.argv[3]))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd)],\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)

spawned = {}
gc_gone = False
orig_popen = subprocess.Popen
orig_grace = getattr(mod, "TERMINATE_GRACE_SECONDS", None)


class ExitedLeaderTimeoutPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned["proc"] = self
        spawned["pid"] = self.pid

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            deadline = time.monotonic() + 5.0
            buf = b""
            while b"\n" not in buf:
                if time.monotonic() >= deadline:
                    raise RuntimeError("timed out waiting for grandchild readiness")
                try:
                    chunk = os.read(fifo_rd, 64)
                except BlockingIOError:
                    chunk = b""
                if chunk:
                    buf += chunk
                else:
                    time.sleep(0.02)
            line = buf.split(b"\n", 1)[0].decode("ascii")
            gc_pid_str, gc_pgid_str = line.split()
            gc_pid = int(gc_pid_str)
            gc_pgid = int(gc_pgid_str)
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned["grandchild_pid"] = gc_pid
            # Wait for the leader to exit in the kernel (leaving it as an unreaped
            # zombie when os.waitid/WNOWAIT is available) so process.poll() is
            # already non-None before TimeoutExpired triggers terminate_process_group().
            if hasattr(os, "waitid") and hasattr(os, "WNOWAIT"):
                os.waitid(os.P_PID, self.pid, os.WEXITED | os.WNOWAIT)
            else:
                self.wait(timeout=5.0)
            signal.alarm(5)
            return super().communicate(input=input, timeout=timeout)
        return super().communicate(input=input, timeout=timeout)


def _alarm_handler(signum, frame):
    raise TimeoutError("run_child hung waiting on surviving grandchild after leader exit")


def _force_cleanup():
    signal.alarm(0)
    gc_pid = spawned.get("grandchild_pid")
    if gc_pid is not None and not gc_gone:
        try:
            os.kill(gc_pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    proc = spawned.get("proc")
    if proc is not None:
        if not gc_gone or proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        if proc.poll() is None:
            proc.wait()


prev_alarm = signal.signal(signal.SIGALRM, _alarm_handler)
mod.subprocess.Popen = ExitedLeaderTimeoutPopen
if orig_grace is not None:
    mod.TERMINATE_GRACE_SECONDS = 0.2
try:
    try:
        err_msg = None
        try:
            mod.run_child(
                [sys.executable, "-c", leader_code, str(fifo_path), str(marker_file)],
                cwd=Path(sys.argv[2]),
                prompt="",
                env=os.environ.copy(),
                timeout_seconds=0.05,
            )
        except mod.RunnerError as exc:
            err_msg = str(exc)
    finally:
        signal.alarm(0)
        mod.subprocess.Popen = orig_popen
        if orig_grace is not None:
            mod.TERMINATE_GRACE_SECONDS = orig_grace

    if err_msg is None or "child timed out" not in err_msg:
        raise SystemExit(f"expected RunnerError('child timed out ...'), got {err_msg!r}")
    proc = spawned.get("proc")
    if proc is None or proc.returncode != 0:
        raise SystemExit(f"expected exited leader to be reaped with rc=0, got {None if proc is None else proc.returncode!r}")

    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            data = os.read(fifo_rd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            gc_gone = True
            break
        raise SystemExit(f"unexpected data {data!r} on grandchild FIFO after cleanup")
    if not gc_gone:
        raise SystemExit(
            f"SIGTERM-ignoring grandchild {spawned.get('grandchild_pid')} survived leader-exited timeout cleanup"
        )
    if marker_file.exists():
        raise SystemExit("SIGTERM-ignoring grandchild survived long enough to write its post-sleep marker")

    # Verify terminate_process_group() also stops cleanly when ProcessLookupError
    # confirms no members remain after the leader has already exited and been reaped,
    # without issuing any subsequent SIGKILL.
    empty_proc = subprocess.Popen(
        [sys.executable, "-c", "pass"],
        cwd=Path(sys.argv[2]),
        start_new_session=True,
    )
    empty_proc.wait(timeout=5.0)
    if empty_proc.poll() is None:
        raise SystemExit("empty-group leader did not exit")
    empty_calls: list[tuple[int, bool]] = []
    orig_killpg = os.killpg

    def _spy_empty_killpg(pgid: int, sig: int) -> None:
        try:
            orig_killpg(pgid, sig)
        except ProcessLookupError:
            empty_calls.append((sig, True))
            raise
        empty_calls.append((sig, False))

    mod.os.killpg = _spy_empty_killpg
    try:
        t0 = time.monotonic()
        mod.terminate_process_group(empty_proc)
        elapsed = time.monotonic() - t0
    finally:
        mod.os.killpg = orig_killpg
    if elapsed > 1.0:
        raise SystemExit(f"terminate_process_group on empty group took too long: {elapsed:.2f}s")
    if empty_calls != [(signal.SIGTERM, True)]:
        raise SystemExit(
            f"expected empty-group terminate_process_group to stop after initial SIGTERM ProcessLookupError, got {empty_calls!r}"
        )
finally:
    signal.signal(signal.SIGALRM, prev_alarm)
    _force_cleanup()
    os.close(fifo_rd)
    fifo_path.unlink(missing_ok=True)
PY

check "sinan-agent-run terminate_process_group escalates to SIGKILL and reaps on KeyboardInterrupt during grace wait" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
signal.signal(signal.SIGINT, signal.default_int_handler)
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])


def _read_fifo_line(fd: int, timeout: float = 5.0) -> bytes:
    deadline = time.monotonic() + timeout
    buf = b""
    while b"\n" not in buf:
        if time.monotonic() >= deadline:
            raise RuntimeError(f"timed out waiting for FIFO line (buf={buf!r})")
        try:
            chunk = os.read(fd, 64)
        except BlockingIOError:
            chunk = b""
        if chunk:
            buf += chunk
        else:
            orig_sleep(0.01)
    return buf.split(b"\n", 1)[0]


def _wait_fifo_eof(fd: int, timeout: float = 2.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            data = os.read(fd, 1)
        except BlockingIOError:
            orig_sleep(0.02)
            continue
        if data == b"":
            return True
        raise SystemExit(f"unexpected FIFO data {data!r} after cleanup")
    return False


orig_sleep = time.sleep


# Case A: leader already exited, SIGTERM-ignoring surviving descendant holding pipes,
# SIGINT delivered mid-grace-wait during time.sleep().
fifo_a = work_dir / "pg-grace-int-sleep.fifo"
marker_a = work_dir / "pg-grace-int-sleep.survived"
for p in (fifo_a, marker_a):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_a, 0o600)
fifo_rd_a = os.open(fifo_a, os.O_RDONLY | os.O_NONBLOCK)

leader_a = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'os.close(int(sys.argv[3]))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd)],\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)

spawned_a = {}
gc_gone_a = False
orig_popen = subprocess.Popen
orig_grace = mod.TERMINATE_GRACE_SECONDS
sleep_armed = False
sleep_interrupted = False


class ReapedLeaderPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned_a["proc"] = self
        spawned_a["pid"] = self.pid

    def communicate(self, input=None, timeout=None):
        global sleep_armed
        if timeout is not None:
            line = _read_fifo_line(fifo_rd_a).decode("ascii")
            gc_pid, gc_pgid = (int(x) for x in line.split())
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned_a["grandchild_pid"] = gc_pid
            self.wait(timeout=5.0)
            sleep_armed = True
        return super().communicate(input=input, timeout=timeout)


def _interrupting_sleep(secs: float) -> None:
    global sleep_interrupted
    if sleep_armed and not sleep_interrupted:
        sleep_interrupted = True
        os.kill(os.getpid(), signal.SIGINT)
    orig_sleep(secs)


mod.subprocess.Popen = ReapedLeaderPopen
mod.time.sleep = _interrupting_sleep
mod.TERMINATE_GRACE_SECONDS = 2.0
try:
    t0 = time.monotonic()
    interrupted = False
    try:
        mod.run_child(
            [sys.executable, "-c", leader_a, str(fifo_a), str(marker_a)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except KeyboardInterrupt:
        interrupted = True
    finally:
        mod.subprocess.Popen = orig_popen
        mod.time.sleep = orig_sleep
        mod.TERMINATE_GRACE_SECONDS = orig_grace
    elapsed = time.monotonic() - t0
    if not interrupted or not sleep_interrupted:
        raise SystemExit(
            f"expected KeyboardInterrupt during grace sleep (interrupted={interrupted}, sleep_interrupted={sleep_interrupted})"
        )
    if elapsed >= 1.5:
        raise SystemExit(f"grace-wait interruption stalled for {elapsed:.2f}s")
    proc_a = spawned_a["proc"]
    if proc_a.poll() is None:
        raise SystemExit("leader was not reaped after grace-sleep KeyboardInterrupt")
    for s in (proc_a.stdin, proc_a.stdout, proc_a.stderr):
        if s is not None and not s.closed:
            raise SystemExit("process pipe was left open after grace-sleep KeyboardInterrupt")
    gc_gone_a = _wait_fifo_eof(fifo_rd_a)
    if not gc_gone_a:
        raise SystemExit("SIGTERM-ignoring descendant survived KeyboardInterrupt during grace sleep")
    if marker_a.exists():
        raise SystemExit("descendant survived long enough to write marker after grace-sleep KeyboardInterrupt")
finally:
    if not gc_gone_a and "grandchild_pid" in spawned_a:
        try:
            os.kill(spawned_a["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned_a and spawned_a["proc"].poll() is None:
        try:
            os.killpg(spawned_a["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned_a["proc"].wait()
    os.close(fifo_rd_a)
    fifo_a.unlink(missing_ok=True)

# Case B: live SIGTERM-ignoring leader + SIGTERM-ignoring descendant,
# SIGINT delivered mid-grace-wait during process.wait(timeout=remaining).
fifo_b = work_dir / "pg-grace-int-wait.fifo"
marker_b = work_dir / "pg-grace-int-wait.survived"
for p in (fifo_b, marker_b):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_b, 0o600)
fifo_rd_b = os.open(fifo_b, os.O_RDONLY | os.O_NONBLOCK)

leader_b = (
    "import os, signal, subprocess, sys, time\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen([sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2]])\n"
    "time.sleep(10)\n"
)

spawned_b = {}
gc_gone_b = False
wait_interrupted = False


class InterruptingWaitPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned_b["proc"] = self
        spawned_b["pid"] = self.pid

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            line = _read_fifo_line(fifo_rd_b).decode("ascii")
            gc_pid, gc_pgid = (int(x) for x in line.split())
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned_b["grandchild_pid"] = gc_pid
        return super().communicate(input=input, timeout=timeout)

    def wait(self, timeout=None):
        global wait_interrupted
        if timeout is not None and not wait_interrupted:
            wait_interrupted = True
            os.kill(os.getpid(), signal.SIGINT)
        return super().wait(timeout=timeout)


mod.subprocess.Popen = InterruptingWaitPopen
mod.TERMINATE_GRACE_SECONDS = 2.0
try:
    t0 = time.monotonic()
    interrupted = False
    try:
        mod.run_child(
            [sys.executable, "-c", leader_b, str(fifo_b), str(marker_b)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except KeyboardInterrupt:
        interrupted = True
    finally:
        mod.subprocess.Popen = orig_popen
        mod.TERMINATE_GRACE_SECONDS = orig_grace
    elapsed = time.monotonic() - t0
    if not interrupted or not wait_interrupted:
        raise SystemExit(
            f"expected KeyboardInterrupt during leader process.wait (interrupted={interrupted}, wait_interrupted={wait_interrupted})"
        )
    if elapsed >= 1.5:
        raise SystemExit(f"leader-wait interruption stalled for {elapsed:.2f}s")
    proc_b = spawned_b["proc"]
    pid_b = spawned_b["pid"]
    if proc_b.poll() is None:
        raise SystemExit(f"live leader {pid_b} was not reaped after grace-wait KeyboardInterrupt")
    try:
        os.kill(pid_b, 0)
    except ProcessLookupError:
        pass
    else:
        raise SystemExit(f"live leader {pid_b} still exists after grace-wait KeyboardInterrupt")
    for s in (proc_b.stdin, proc_b.stdout, proc_b.stderr):
        if s is not None and not s.closed:
            raise SystemExit("process pipe was left open after leader-wait KeyboardInterrupt")
    gc_gone_b = _wait_fifo_eof(fifo_rd_b)
    if not gc_gone_b:
        raise SystemExit("SIGTERM-ignoring descendant survived KeyboardInterrupt during leader process.wait")
    if marker_b.exists():
        raise SystemExit("descendant survived long enough to write marker after leader-wait KeyboardInterrupt")
finally:
    if not gc_gone_b and "grandchild_pid" in spawned_b:
        try:
            os.kill(spawned_b["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned_b and spawned_b["proc"].poll() is None:
        try:
            os.killpg(spawned_b["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned_b["proc"].wait()
    os.close(fifo_rd_b)
    fifo_b.unlink(missing_ok=True)

# Case C: live SIGTERM-ignoring leader + SIGTERM-ignoring descendant,
# SIGINT delivered right at the boundary immediately before final SIGKILL escalation.
fifo_c = work_dir / "pg-grace-int-sigkill-boundary.fifo"
marker_c = work_dir / "pg-grace-int-sigkill-boundary.survived"
for p in (fifo_c, marker_c):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_c, 0o600)
fifo_rd_c = os.open(fifo_c, os.O_RDONLY | os.O_NONBLOCK)

spawned_c = {}
gc_gone_c = False
orig_killpg = os.killpg
sigkill_interrupted = False
sigkill_executed = 0


class BoundarySigkillPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned_c["proc"] = self
        spawned_c["pid"] = self.pid

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            line = _read_fifo_line(fifo_rd_c).decode("ascii")
            gc_pid, gc_pgid = (int(x) for x in line.split())
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned_c["grandchild_pid"] = gc_pid
        return super().communicate(input=input, timeout=timeout)


def _interrupt_before_sigkill(pgid: int, sig: int) -> None:
    global sigkill_interrupted, sigkill_executed
    if sig == signal.SIGKILL and pgid == spawned_c.get("pid"):
        if not sigkill_interrupted:
            sigkill_interrupted = True
            os.kill(os.getpid(), signal.SIGINT)
        sigkill_executed += 1
    orig_killpg(pgid, sig)


mod.subprocess.Popen = BoundarySigkillPopen
mod.os.killpg = _interrupt_before_sigkill
mod.TERMINATE_GRACE_SECONDS = 0.05
try:
    interrupted_c = False
    try:
        mod.run_child(
            [sys.executable, "-c", leader_b, str(fifo_c), str(marker_c)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except KeyboardInterrupt:
        interrupted_c = True
    finally:
        mod.subprocess.Popen = orig_popen
        mod.os.killpg = orig_killpg
        mod.TERMINATE_GRACE_SECONDS = orig_grace
    if not interrupted_c or not sigkill_interrupted:
        raise SystemExit(
            f"expected KeyboardInterrupt right before final SIGKILL (interrupted={interrupted_c}, sigkill_interrupted={sigkill_interrupted})"
        )
    if sigkill_executed < 1:
        raise SystemExit("KeyboardInterrupt before final SIGKILL bypassed SIGKILL escalation")
    proc_c = spawned_c["proc"]
    pid_c = spawned_c["pid"]
    if proc_c.poll() is None:
        raise SystemExit(f"live leader {pid_c} was not reaped after pre-SIGKILL KeyboardInterrupt")
    try:
        os.kill(pid_c, 0)
    except ProcessLookupError:
        pass
    else:
        raise SystemExit(f"live leader {pid_c} still exists after pre-SIGKILL KeyboardInterrupt")
    for s in (proc_c.stdin, proc_c.stdout, proc_c.stderr):
        if s is not None and not s.closed:
            raise SystemExit("process pipe was left open after pre-SIGKILL KeyboardInterrupt")
    gc_gone_c = _wait_fifo_eof(fifo_rd_c)
    if not gc_gone_c:
        raise SystemExit("SIGTERM-ignoring descendant survived pre-SIGKILL KeyboardInterrupt")
    if marker_c.exists():
        raise SystemExit("descendant survived long enough to write marker after pre-SIGKILL KeyboardInterrupt")
finally:
    if not gc_gone_c and "grandchild_pid" in spawned_c:
        try:
            os.kill(spawned_c["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned_c and spawned_c["proc"].poll() is None:
        try:
            orig_killpg(spawned_c["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned_c["proc"].wait()
    os.close(fifo_rd_c)
    fifo_c.unlink(missing_ok=True)
PY

check "sinan-agent-run run_child handles KeyboardInterrupt during initial communicate stdin flush without AttributeError" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
signal.signal(signal.SIGINT, signal.default_int_handler)
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])
fifo_path = work_dir / "pg-early-stdin-flush-int.fifo"
marker_file = work_dir / "pg-early-stdin-flush-int.survived"
for p in (fifo_path, marker_file):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_path, 0o600)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

leader_code = (
    "import os, subprocess, sys, time\n"
    "gc_code = (\n"
    "    'import os, sys, time\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen([sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2]])\n"
    "time.sleep(10)\n"
)


def _read_fifo_line(fd: int, timeout: float = 5.0) -> bytes:
    deadline = time.monotonic() + timeout
    buf = b""
    while b"\n" not in buf:
        if time.monotonic() >= deadline:
            raise RuntimeError("timed out waiting for grandchild readiness")
        try:
            chunk = os.read(fd, 64)
        except BlockingIOError:
            chunk = b""
        if chunk:
            buf += chunk
        else:
            time.sleep(0.01)
    return buf.split(b"\n", 1)[0]


def _wait_fifo_eof(fd: int, timeout: float = 2.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            data = os.read(fd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            return True
        raise SystemExit(f"unexpected FIFO data {data!r}")
    return False


spawned = {}
gc_gone = False
flush_interrupted = False
orig_popen = subprocess.Popen


class _InterruptingFlushStream:
    def __init__(self, wrapped, proc):
        self._wrapped = wrapped
        self._proc = proc

    def flush(self):
        global flush_interrupted
        if not flush_interrupted:
            line = _read_fifo_line(fifo_rd).decode("ascii")
            gc_pid, gc_pgid = (int(x) for x in line.split())
            if gc_pgid != self._proc.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self._proc.pid}")
            spawned["grandchild_pid"] = gc_pid
            flush_interrupted = True
            os.kill(os.getpid(), signal.SIGINT)
        return self._wrapped.flush()

    def __getattr__(self, name):
        return getattr(self._wrapped, name)


class EarlyStdinFlushInterruptPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned["proc"] = self
        spawned["pid"] = self.pid
        spawned["real_stdin"] = self.stdin
        if self.stdin is not None:
            self.stdin = _InterruptingFlushStream(self.stdin, self)


mod.subprocess.Popen = EarlyStdinFlushInterruptPopen
try:
    err_msg = None
    try:
        mod.run_child(
            [sys.executable, "-c", leader_code, str(fifo_path), str(marker_file)],
            cwd=host_dir,
            prompt="hello\n",
            env=os.environ.copy(),
            timeout_seconds=10.0,
        )
    except mod.RunnerError as exc:
        err_msg = str(exc)
    finally:
        mod.subprocess.Popen = orig_popen

    if not flush_interrupted:
        raise SystemExit("never reached initial communicate stdin.flush() interruption point")
    if err_msg != "interrupted; child process group terminated":
        raise SystemExit(f"expected interrupted RunnerError, got {err_msg!r}")
    proc = spawned["proc"]
    pid = spawned["pid"]
    if not getattr(proc, "_communication_started", False):
        raise SystemExit("expected _communication_started=True after interrupted initial communicate")
    if hasattr(proc, "_fileobj2output"):
        raise SystemExit("expected _fileobj2output to be uninitialized when interrupted during stdin.flush()")
    if proc.poll() is None:
        raise SystemExit(f"leader {pid} was not reaped after early stdin-flush KeyboardInterrupt")
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    else:
        raise SystemExit(f"leader {pid} still exists after early stdin-flush KeyboardInterrupt")
    for s in (spawned.get("real_stdin"), proc.stdout, proc.stderr):
        if s is not None and not s.closed:
            raise SystemExit("process pipe was left open after early stdin-flush KeyboardInterrupt")
    gc_gone = _wait_fifo_eof(fifo_rd)
    if not gc_gone:
        raise SystemExit("same-group descendant survived early stdin-flush KeyboardInterrupt")
    if marker_file.exists():
        raise SystemExit("descendant survived long enough to write marker after early stdin-flush KeyboardInterrupt")
finally:
    if not gc_gone and "grandchild_pid" in spawned:
        try:
            os.kill(spawned["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned and spawned["proc"].poll() is None:
        try:
            os.killpg(spawned["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned["proc"].wait()
    os.close(fifo_rd)
    fifo_path.unlink(missing_ok=True)
PY

check "sinan-agent-run CLI kills SIGTERM-ignoring surviving descendant when SIGINT arrives mid-grace-period" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$RUNNER" "$HOST" "$WORK" <<'PY'
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

signal.signal(signal.SIGINT, signal.default_int_handler)
runner, host_dir, work_dir = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
fifo_path = work_dir / "cli-grace-sigint.fifo"
marker_file = work_dir / "cli-grace-sigint.survived"
for p in (fifo_path, marker_file):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_path, 0o600)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

env = os.environ.copy()
env["FAKE_MODE"] = "leader_exit_grace_sigint"
env["FAKE_FIFO"] = str(fifo_path)
env["FAKE_MARKER"] = str(marker_file)

stdin_fh = open(work_dir / "prompt.md", "rb")
proc = subprocess.Popen(
    [
        runner,
        "--runtime",
        "claude",
        "--role",
        "builder",
        "--model",
        "claude-opus-5",
        "--effort",
        "high",
        "--cwd",
        str(host_dir),
        "--timeout-seconds",
        "1",
    ],
    stdin=stdin_fh,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    env=env,
)
stdin_fh.close()
gc_pid = None
gc_gone = False
try:
    # Wait for two lines on FIFO: first "<gc_pid> <gc_pgid>" after leader exit,
    # then "got_term" confirming sinan-agent-run sent SIGTERM and is inside grace wait.
    deadline = time.monotonic() + 8.0
    buf = b""
    lines: list[bytes] = []
    while len(lines) < 2:
        if time.monotonic() >= deadline:
            raise SystemExit(f"timed out waiting for readiness + got_term on FIFO (lines={lines!r}, buf={buf!r})")
        try:
            chunk = os.read(fifo_rd, 64)
        except BlockingIOError:
            chunk = b""
        if chunk:
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                lines.append(line)
                if len(lines) == 1:
                    parts = line.decode("ascii").split()
                    if len(parts) == 2 and parts[0].isdigit():
                        gc_pid = int(parts[0])
        else:
            time.sleep(0.01)

    if gc_pid is None:
        raise SystemExit(f"expected '<pid> <pgid>' readiness line first on FIFO, got {lines[0]!r}")
    if lines[1] != b"got_term":
        raise SystemExit(f"expected got_term signal line on FIFO, got {lines[1]!r}")

    t0 = time.monotonic()
    proc.send_signal(signal.SIGINT)
    proc.wait(timeout=5.0)
    elapsed = time.monotonic() - t0
    if proc.returncode == 0:
        raise SystemExit("expected non-zero CLI exit when SIGINT interrupted grace wait")
    if elapsed >= 1.5:
        raise SystemExit(f"CLI did not escalate promptly on mid-grace SIGINT ({elapsed:.2f}s)")

    # Wait for FIFO EOF confirming the SIGTERM-ignoring descendant was SIGKILLed.
    eof_deadline = time.monotonic() + 2.0
    while time.monotonic() < eof_deadline:
        try:
            data = os.read(fifo_rd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            gc_gone = True
            break
        raise SystemExit(f"unexpected trailing FIFO data {data!r}")
    if not gc_gone:
        raise SystemExit(f"SIGTERM-ignoring descendant {gc_pid} survived CLI mid-grace SIGINT")
    if marker_file.exists():
        raise SystemExit("descendant survived long enough to write marker after CLI mid-grace SIGINT")
finally:
    if gc_pid is not None and not gc_gone:
        try:
            os.kill(gc_pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if proc.poll() is None:
        proc.kill()
        proc.wait()
    for s in (proc.stdout, proc.stderr):
        if s is not None:
            s.close()
    os.close(fifo_rd)
    fifo_path.unlink(missing_ok=True)
PY

check "sinan-agent-run run_child post-termination drain survives incomplete UTF-8 on TimeoutExpired and KeyboardInterrupt" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import io
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
signal.signal(signal.SIGINT, signal.default_int_handler)
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])

leader_code = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "leader_pid = os.getpid()\n"
    "gc_code = (\n"
    "    'import os, sys, time\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'sys.stderr.buffer.write(b\"progress: \\\\xc3\")\\n'\n"
    "    'sys.stderr.buffer.flush()\\n'\n"
    "    'sys.stdout.buffer.write(b\"A\" * 4095 + b\"\\\\xe2\")\\n'\n"
    "    'sys.stdout.buffer.flush()\\n'\n"
    "    'os.close(int(sys.argv[3]))\\n'\n"
    "    'leader_pid = int(sys.argv[4])\\n'\n"
    "    'while os.getppid() == leader_pid:\\n'\n"
    "    '    time.sleep(0.01)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd), str(leader_pid)],\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)


def _read_fifo_line(fd: int, timeout: float = 5.0) -> bytes:
    deadline = time.monotonic() + timeout
    buf = b""
    while b"\n" not in buf:
        if time.monotonic() >= deadline:
            raise RuntimeError("timed out waiting for grandchild readiness")
        try:
            chunk = os.read(fd, 64)
        except BlockingIOError:
            chunk = b""
        if chunk:
            buf += chunk
        else:
            time.sleep(0.01)
    return buf.split(b"\n", 1)[0]


def _wait_fifo_eof(fd: int, timeout: float = 2.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            data = os.read(fd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            return True
        raise SystemExit(f"unexpected FIFO data {data!r}")
    return False


orig_popen = subprocess.Popen
orig_grace = mod.TERMINATE_GRACE_SECONDS

# Case A: TimeoutExpired with incomplete UTF-8 on stdout and stderr.
fifo_to = work_dir / "pg-utf8-timeout.fifo"
marker_to = work_dir / "pg-utf8-timeout.survived"
for p in (fifo_to, marker_to):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_to, 0o600)
fifo_rd_to = os.open(fifo_to, os.O_RDONLY | os.O_NONBLOCK)
spawned_to = {}
gc_gone_to = False


class TimeoutUtf8Popen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned_to["proc"] = self

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            line = _read_fifo_line(fifo_rd_to).decode("ascii")
            spawned_to["grandchild_pid"] = int(line.split()[0])
        return super().communicate(input=input, timeout=timeout)


captured_stderr = io.StringIO()
orig_stderr = sys.stderr
mod.subprocess.Popen = TimeoutUtf8Popen
mod.TERMINATE_GRACE_SECONDS = 0.2
try:
    sys.stderr = captured_stderr
    err_msg = None
    try:
        mod.run_child(
            [sys.executable, "-c", leader_code, str(fifo_to), str(marker_to)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except mod.RunnerError as exc:
        err_msg = str(exc)
    finally:
        sys.stderr = orig_stderr
        mod.subprocess.Popen = orig_popen
        mod.TERMINATE_GRACE_SECONDS = orig_grace

    if err_msg != "child timed out after 0.05 seconds":
        raise SystemExit(f"expected timeout RunnerError, got {err_msg!r}")
    forwarded = captured_stderr.getvalue()
    if "progress: \ufffd" not in forwarded:
        raise SystemExit(f"expected best-effort decoded stderr in forwarded output, got {forwarded[:120]!r}")
    if ("A" * 4095 + "\ufffd") not in forwarded:
        raise SystemExit("expected best-effort decoded 4095-byte + truncated UTF-8 stdout in forwarded output")
    proc_to = spawned_to["proc"]
    if proc_to.returncode != 0:
        raise SystemExit(f"expected leader reaped with rc=0, got {proc_to.returncode!r}")
    for s in (proc_to.stdin, proc_to.stdout, proc_to.stderr):
        if s is not None and not s.closed:
            raise SystemExit("pipe left open after TimeoutExpired incomplete-UTF-8 drain")
    gc_gone_to = _wait_fifo_eof(fifo_rd_to)
    if not gc_gone_to or marker_to.exists():
        raise SystemExit("descendant survived TimeoutExpired incomplete-UTF-8 cleanup")
finally:
    if not gc_gone_to and "grandchild_pid" in spawned_to:
        try:
            os.kill(spawned_to["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned_to and spawned_to["proc"].poll() is None:
        try:
            os.killpg(spawned_to["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned_to["proc"].wait()
    os.close(fifo_rd_to)
    fifo_to.unlink(missing_ok=True)

# Case B: KeyboardInterrupt with incomplete UTF-8 on stdout and stderr.
fifo_ki = work_dir / "pg-utf8-ki.fifo"
marker_ki = work_dir / "pg-utf8-ki.survived"
for p in (fifo_ki, marker_ki):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_ki, 0o600)
fifo_rd_ki = os.open(fifo_ki, os.O_RDONLY | os.O_NONBLOCK)
spawned_ki = {}
gc_gone_ki = False


def _send_sigint_on_alrm(signum, frame):
    os.kill(os.getpid(), signal.SIGINT)


class InterruptUtf8Popen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned_ki["proc"] = self

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            line = _read_fifo_line(fifo_rd_ki).decode("ascii")
            spawned_ki["grandchild_pid"] = int(line.split()[0])
            signal.setitimer(signal.ITIMER_REAL, 0.05)
        return super().communicate(input=input, timeout=timeout)


prev_alrm = signal.signal(signal.SIGALRM, _send_sigint_on_alrm)
mod.subprocess.Popen = InterruptUtf8Popen
mod.TERMINATE_GRACE_SECONDS = 0.2
try:
    err_msg = None
    try:
        mod.run_child(
            [sys.executable, "-c", leader_code, str(fifo_ki), str(marker_ki)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=10.0,
        )
    except mod.RunnerError as exc:
        err_msg = str(exc)
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, prev_alrm)
        mod.subprocess.Popen = orig_popen
        mod.TERMINATE_GRACE_SECONDS = orig_grace

    if err_msg != "interrupted; child process group terminated":
        raise SystemExit(f"expected interrupted RunnerError, got {err_msg!r}")
    proc_ki = spawned_ki["proc"]
    if proc_ki.returncode != 0:
        raise SystemExit(f"expected leader reaped with rc=0, got {proc_ki.returncode!r}")
    for s in (proc_ki.stdin, proc_ki.stdout, proc_ki.stderr):
        if s is not None and not s.closed:
            raise SystemExit("pipe left open after KeyboardInterrupt incomplete-UTF-8 drain")
    gc_gone_ki = _wait_fifo_eof(fifo_rd_ki)
    if not gc_gone_ki or marker_ki.exists():
        raise SystemExit("descendant survived KeyboardInterrupt incomplete-UTF-8 cleanup")
finally:
    if not gc_gone_ki and "grandchild_pid" in spawned_ki:
        try:
            os.kill(spawned_ki["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned_ki and spawned_ki["proc"].poll() is None:
        try:
            os.killpg(spawned_ki["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned_ki["proc"].wait()
    os.close(fifo_rd_ki)
    fifo_ki.unlink(missing_ok=True)
PY

check "sinan-agent-run CLI exits 2 without traceback on TimeoutExpired and KeyboardInterrupt with incomplete UTF-8" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$RUNNER" "$HOST" "$WORK" <<'PY'
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

signal.signal(signal.SIGINT, signal.default_int_handler)
runner, host_dir, work_dir = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])


def _read_fifo_line(fd: int, timeout: float = 5.0) -> bytes:
    deadline = time.monotonic() + timeout
    buf = b""
    while b"\n" not in buf:
        if time.monotonic() >= deadline:
            raise SystemExit(f"timed out waiting for FIFO readiness line (buf={buf!r})")
        try:
            chunk = os.read(fd, 64)
        except BlockingIOError:
            chunk = b""
        if chunk:
            buf += chunk
        else:
            time.sleep(0.01)
    return buf.split(b"\n", 1)[0]


def _wait_fifo_eof(fd: int, timeout: float = 2.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            data = os.read(fd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            return True
        raise SystemExit(f"unexpected FIFO data {data!r}")
    return False


# CLI Case A: TimeoutExpired with incomplete UTF-8 from leader-exited descendant.
prompt_file = work_dir / "prompt.md"
fifo_to = work_dir / "cli-utf8-timeout.fifo"
marker_to = work_dir / "cli-utf8-timeout.survived"
for p in (fifo_to, marker_to):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_to, 0o600)
fifo_rd_to = os.open(fifo_to, os.O_RDONLY | os.O_NONBLOCK)
env_to = os.environ.copy()
env_to["FAKE_MODE"] = "leader_exit_partial_utf8"
env_to["FAKE_FIFO"] = str(fifo_to)
env_to["FAKE_MARKER"] = str(marker_to)
stdin_to = open(prompt_file, "rb")
proc_to = subprocess.Popen(
    [
        runner,
        "--runtime",
        "claude",
        "--role",
        "builder",
        "--model",
        "claude-opus-5",
        "--effort",
        "high",
        "--cwd",
        str(host_dir),
        "--timeout-seconds",
        "1",
    ],
    stdin=stdin_to,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    env=env_to,
)
stdin_to.close()
gc_pid_to = None
gc_gone_to = False
try:
    gc_pid_to = int(_read_fifo_line(fifo_rd_to).decode("ascii").split()[0])
    out_to, err_to = proc_to.communicate(timeout=8.0)
    err_text_to = err_to.decode("utf-8", errors="strict")
    if proc_to.returncode != 2:
        raise SystemExit(f"CLI timeout with incomplete UTF-8 exited {proc_to.returncode}, expected 2 (stderr={err_text_to!r})")
    if out_to:
        raise SystemExit(f"expected empty stdout on CLI timeout, got {out_to!r}")
    if "Traceback" in err_text_to or "UnicodeDecodeError" in err_text_to:
        raise SystemExit(f"CLI timeout leaked traceback/UnicodeDecodeError: {err_text_to!r}")
    if "sinan-agent-run: child timed out after 1 seconds" not in err_text_to:
        raise SystemExit(f"CLI timeout missing expected RunnerError diagnostic: {err_text_to!r}")
    if "progress: \ufffd" not in err_text_to or ("A" * 4095 + "\ufffd") not in err_text_to:
        raise SystemExit("CLI timeout did not forward best-effort decoded partial output")
    gc_gone_to = _wait_fifo_eof(fifo_rd_to)
    if not gc_gone_to or marker_to.exists():
        raise SystemExit("descendant survived CLI timeout with incomplete UTF-8")
finally:
    if gc_pid_to is not None and not gc_gone_to:
        try:
            os.kill(gc_pid_to, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if proc_to.poll() is None:
        proc_to.kill()
        proc_to.wait()
    for s in (proc_to.stdout, proc_to.stderr):
        if s is not None:
            s.close()
    os.close(fifo_rd_to)
    fifo_to.unlink(missing_ok=True)

# CLI Case B: KeyboardInterrupt with incomplete UTF-8 from leader-exited descendant.
fifo_ki = work_dir / "cli-utf8-ki.fifo"
marker_ki = work_dir / "cli-utf8-ki.survived"
for p in (fifo_ki, marker_ki):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_ki, 0o600)
fifo_rd_ki = os.open(fifo_ki, os.O_RDONLY | os.O_NONBLOCK)
env_ki = os.environ.copy()
env_ki["FAKE_MODE"] = "leader_exit_partial_utf8"
env_ki["FAKE_FIFO"] = str(fifo_ki)
env_ki["FAKE_MARKER"] = str(marker_ki)
stdin_ki = open(prompt_file, "rb")
proc_ki = subprocess.Popen(
    [
        runner,
        "--runtime",
        "claude",
        "--role",
        "builder",
        "--model",
        "claude-opus-5",
        "--effort",
        "high",
        "--cwd",
        str(host_dir),
        "--timeout-seconds",
        "10",
    ],
    stdin=stdin_ki,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    env=env_ki,
)
stdin_ki.close()
gc_pid_ki = None
gc_gone_ki = False
try:
    gc_pid_ki = int(_read_fifo_line(fifo_rd_ki).decode("ascii").split()[0])
    proc_ki.send_signal(signal.SIGINT)
    out_ki, err_ki = proc_ki.communicate(timeout=5.0)
    err_text_ki = err_ki.decode("utf-8", errors="strict")
    if proc_ki.returncode != 2:
        raise SystemExit(f"CLI SIGINT with incomplete UTF-8 exited {proc_ki.returncode}, expected 2 (stderr={err_text_ki!r})")
    if out_ki:
        raise SystemExit(f"expected empty stdout on CLI SIGINT, got {out_ki!r}")
    if err_text_ki != "sinan-agent-run: interrupted; child process group terminated\n":
        raise SystemExit(f"unexpected CLI SIGINT stderr: {err_text_ki!r}")
    gc_gone_ki = _wait_fifo_eof(fifo_rd_ki)
    if not gc_gone_ki or marker_ki.exists():
        raise SystemExit("descendant survived CLI SIGINT with incomplete UTF-8")
finally:
    if gc_pid_ki is not None and not gc_gone_ki:
        try:
            os.kill(gc_pid_ki, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if proc_ki.poll() is None:
        proc_ki.kill()
        proc_ki.wait()
    for s in (proc_ki.stdout, proc_ki.stderr):
        if s is not None:
            s.close()
    os.close(fifo_rd_ki)
    fifo_ki.unlink(missing_ok=True)
PY

check "sinan-agent-run terminates SIGTERM-ignoring surviving descendant via SIGKILL when leader is already reaped" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])
fifo_path = work_dir / "pg-reaped-sigkill.fifo"
marker_file = work_dir / "pg-reaped-sigkill.survived"
for p in (fifo_path, marker_file):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_path, 0o600)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

leader_code = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'os.close(int(sys.argv[3]))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd)],\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)

spawned = {}
gc_gone = False
orig_popen = subprocess.Popen
orig_grace = mod.TERMINATE_GRACE_SECONDS


class AlreadyReapedLeaderPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned["proc"] = self

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            deadline = time.monotonic() + 5.0
            buf = b""
            while b"\n" not in buf:
                if time.monotonic() >= deadline:
                    raise RuntimeError("timed out waiting for grandchild readiness")
                try:
                    chunk = os.read(fifo_rd, 64)
                except BlockingIOError:
                    chunk = b""
                if chunk:
                    buf += chunk
                else:
                    time.sleep(0.01)
            gc_pid, gc_pgid = (int(x) for x in buf.split(b"\n", 1)[0].decode("ascii").split())
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned["grandchild_pid"] = gc_pid
            # Explicitly reap the leader so self.returncode is already non-None
            # BEFORE TimeoutExpired triggers terminate_process_group().
            self.wait(timeout=5.0)
            if self.returncode != 0:
                raise RuntimeError(f"expected reaped leader rc=0, got {self.returncode!r}")
            signal.alarm(5)
        return super().communicate(input=input, timeout=timeout)


def _alarm_handler(signum, frame):
    raise TimeoutError("run_child hung on SIGTERM-ignoring descendant after reaped leader")


prev_alarm = signal.signal(signal.SIGALRM, _alarm_handler)
mod.subprocess.Popen = AlreadyReapedLeaderPopen
mod.TERMINATE_GRACE_SECONDS = 0.15
try:
    err_msg = None
    try:
        mod.run_child(
            [sys.executable, "-c", leader_code, str(fifo_path), str(marker_file)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except mod.RunnerError as exc:
        err_msg = str(exc)
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, prev_alarm)
        mod.subprocess.Popen = orig_popen
        mod.TERMINATE_GRACE_SECONDS = orig_grace

    if err_msg != "child timed out after 0.05 seconds":
        raise SystemExit(f"expected timeout RunnerError, got {err_msg!r}")
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            data = os.read(fifo_rd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            gc_gone = True
            break
        raise SystemExit(f"unexpected FIFO data {data!r}")
    if not gc_gone:
        raise SystemExit("SIGTERM-ignoring descendant survived SIGKILL escalation after reaped leader")
    if marker_file.exists():
        raise SystemExit("descendant survived long enough to write marker after reaped leader")
finally:
    if not gc_gone and "grandchild_pid" in spawned:
        try:
            os.kill(spawned["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned and spawned["proc"].poll() is None:
        try:
            os.killpg(spawned["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned["proc"].wait()
    os.close(fifo_rd)
    fifo_path.unlink(missing_ok=True)
PY

check "Darwin retries transient process-group denial and preserves persistent denial" \
  python3 -B - "$RUNNER" <<'PY'
import runpy
import signal
import sys
from unittest.mock import Mock, patch

terminate = runpy.run_path(sys.argv[1])["terminate_process_group"]
with patch("sys.platform", "darwin"), patch("os.killpg") as send:
    child = Mock(pid=123)
    child.poll.return_value = 0
    send.side_effect = [None, PermissionError(), ProcessLookupError()]
    terminate(child)
    if [call.args[1] for call in send.call_args_list] != [signal.SIGTERM, 0, 0]:
        raise SystemExit("cleanup did not recheck the disappearing group")
    send.side_effect = PermissionError()
    try:
        terminate(child)
    except PermissionError:
        pass
    else:
        raise SystemExit("permanent signal denial was mistaken for an empty group")
PY

check "sinan-agent-run terminate_process_group handles post-SIGTERM ProcessLookupError at grace probe and before final SIGKILL" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import errno
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])


def _read_fifo_line(fd: int, timeout: float = 5.0) -> bytes:
    deadline = time.monotonic() + timeout
    buf = b""
    while b"\n" not in buf:
        if time.monotonic() >= deadline:
            raise RuntimeError("timed out waiting for grandchild readiness")
        try:
            chunk = os.read(fd, 64)
        except BlockingIOError:
            chunk = b""
        if chunk:
            buf += chunk
        else:
            time.sleep(0.01)
    return buf.split(b"\n", 1)[0]


def _wait_fifo_eof(fd: int, timeout: float = 2.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            data = os.read(fd, 1)
        except BlockingIOError:
            time.sleep(0.02)
            continue
        if data == b"":
            return True
        raise SystemExit(f"unexpected FIFO data {data!r}")
    return False


orig_killpg = os.killpg
orig_popen = subprocess.Popen
orig_grace = mod.TERMINATE_GRACE_SECONDS

# Part (a): group disappears during os.killpg(pgid, 0) grace probe —
# must return promptly without waiting the full grace window or issuing SIGKILL.
fifo_a = work_dir / "pg-probe-esrch.fifo"
marker_a = work_dir / "pg-probe-esrch.survived"
for p in (fifo_a, marker_a):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_a, 0o600)
fifo_rd_a = os.open(fifo_a, os.O_RDONLY | os.O_NONBLOCK)

leader_a = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'signal.signal(signal.SIGTERM, signal.SIG_DFL)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'os.close(int(sys.argv[3]))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd)],\n"
    "    stdin=subprocess.DEVNULL,\n"
    "    stdout=subprocess.DEVNULL,\n"
    "    stderr=subprocess.DEVNULL,\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)

proc_a = subprocess.Popen(
    [sys.executable, "-c", leader_a, str(fifo_a), str(marker_a)],
    cwd=host_dir,
    start_new_session=True,
)
gc_pid_a = None
gc_gone_a = False
calls_a: list[tuple[int, bool]] = []


def _spy_killpg_a(pgid: int, sig: int) -> None:
    global gc_gone_a
    if sig == 0 and pgid == proc_a.pid:
        try:
            orig_killpg(pgid, 0)
        except ProcessLookupError:
            calls_a.append((sig, True))
            raise
        # Under a delayed orphan subreaper, the SIGTERM-killed grandchild can
        # remain an unreaped zombie in pgid after closing its FDs; once FIFO
        # EOF proves the grandchild has exited, expose the empty-group ESRCH
        # deterministically without depending on host reaper latency.
        if not gc_gone_a:
            try:
                data = os.read(fifo_rd_a, 1)
            except BlockingIOError:
                calls_a.append((sig, False))
                return
            if data != b"":
                raise RuntimeError(f"unexpected FIFO data {data!r} during probe")
            gc_gone_a = True
        calls_a.append((sig, True))
        raise ProcessLookupError(errno.ESRCH, "No such process")
    try:
        orig_killpg(pgid, sig)
    except ProcessLookupError:
        calls_a.append((sig, True))
        raise
    calls_a.append((sig, False))


try:
    gc_pid_a, gc_pgid_a = (int(x) for x in _read_fifo_line(fifo_rd_a).decode("ascii").split())
    if gc_pgid_a != proc_a.pid:
        raise SystemExit(f"grandchild {gc_pid_a} pgid {gc_pgid_a} != leader {proc_a.pid}")
    proc_a.wait(timeout=5.0)
    if proc_a.returncode != 0:
        raise SystemExit(f"expected leader rc=0, got {proc_a.returncode!r}")

    mod.os.killpg = _spy_killpg_a
    mod.TERMINATE_GRACE_SECONDS = 2.0
    try:
        t0 = time.monotonic()
        mod.terminate_process_group(proc_a)
        elapsed_a = time.monotonic() - t0
    finally:
        mod.os.killpg = orig_killpg
        mod.TERMINATE_GRACE_SECONDS = orig_grace

    if elapsed_a >= 1.0:
        raise SystemExit(f"terminate_process_group waited {elapsed_a:.2f}s instead of returning on probe ProcessLookupError")
    if (signal.SIGTERM, False) not in calls_a:
        raise SystemExit(f"expected initial SIGTERM to succeed, got calls={calls_a!r}")
    if (0, True) not in calls_a:
        raise SystemExit(f"expected grace probe os.killpg(pgid, 0) to observe ProcessLookupError, got calls={calls_a!r}")
    if any(sig == signal.SIGKILL for sig, _ in calls_a):
        raise SystemExit(f"unexpected SIGKILL after grace probe confirmed empty group: calls={calls_a!r}")
    if not gc_gone_a:
        gc_gone_a = _wait_fifo_eof(fifo_rd_a)
    if not gc_gone_a or marker_a.exists():
        raise SystemExit("descendant survived SIGTERM during probe-disappearance test")
finally:
    if gc_pid_a is not None and not gc_gone_a:
        try:
            os.kill(gc_pid_a, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if proc_a.poll() is None:
        try:
            orig_killpg(proc_a.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc_a.wait()
    os.close(fifo_rd_a)
    fifo_a.unlink(missing_ok=True)

# Part (b): group disappears immediately before final os.killpg(pgid, SIGKILL) —
# must ignore ProcessLookupError and preserve the original timeout RunnerError.
fifo_b = work_dir / "pg-sigkill-esrch.fifo"
marker_b = work_dir / "pg-sigkill-esrch.survived"
for p in (fifo_b, marker_b):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_b, 0o600)
fifo_rd_b = os.open(fifo_b, os.O_RDONLY | os.O_NONBLOCK)

leader_b = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'os.close(int(sys.argv[3]))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[2], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], str(w_fd)],\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)

spawned_b = {}
gc_gone_b = False
sigkill_esrch_triggered = False


class DisappearBeforeSigkillPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned_b["proc"] = self

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            gc_pid, gc_pgid = (int(x) for x in _read_fifo_line(fifo_rd_b).decode("ascii").split())
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned_b["grandchild_pid"] = gc_pid
            self.wait(timeout=5.0)
        return super().communicate(input=input, timeout=timeout)


def _disappear_before_sigkill(pgid: int, sig: int) -> None:
    global gc_gone_b, sigkill_esrch_triggered
    if sig == signal.SIGKILL and pgid == spawned_b["proc"].pid:
        try:
            os.kill(spawned_b["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
        if not _wait_fifo_eof(fifo_rd_b, timeout=2.0):
            raise RuntimeError("grandchild did not exit before final SIGKILL probe")
        gc_gone_b = True
        try:
            orig_killpg(pgid, sig)
        except ProcessLookupError:
            sigkill_esrch_triggered = True
            raise
        # Delayed subreaper may still hold the already-exited orphan zombie;
        # raise ESRCH directly so the final SIGKILL handler is deterministically
        # exercised and sigkill_esrch_triggered is only set when ESRCH is raised.
        sigkill_esrch_triggered = True
        raise ProcessLookupError(errno.ESRCH, "No such process")
    orig_killpg(pgid, sig)


mod.subprocess.Popen = DisappearBeforeSigkillPopen
mod.os.killpg = _disappear_before_sigkill
mod.TERMINATE_GRACE_SECONDS = 0.08
try:
    err_msg = None
    try:
        mod.run_child(
            [sys.executable, "-c", leader_b, str(fifo_b), str(marker_b)],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except mod.RunnerError as exc:
        err_msg = str(exc)
    finally:
        mod.subprocess.Popen = orig_popen
        mod.os.killpg = orig_killpg
        mod.TERMINATE_GRACE_SECONDS = orig_grace

    if not sigkill_esrch_triggered:
        raise SystemExit("test never triggered ProcessLookupError at final SIGKILL escalation")
    if err_msg != "child timed out after 0.05 seconds":
        raise SystemExit(f"expected timeout RunnerError to be preserved, got {err_msg!r}")
    if not gc_gone_b:
        gc_gone_b = _wait_fifo_eof(fifo_rd_b)
    if not gc_gone_b or marker_b.exists():
        raise SystemExit("descendant survived pre-SIGKILL disappearance test")
finally:
    if not gc_gone_b and "grandchild_pid" in spawned_b:
        try:
            os.kill(spawned_b["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned_b and spawned_b["proc"].poll() is None:
        try:
            orig_killpg(spawned_b["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned_b["proc"].wait()
    os.close(fifo_rd_b)
    fifo_b.unlink(missing_ok=True)
PY

check "sinan-agent-run terminate_process_group sends SIGTERM first and honors grace period for leader-exited descendant cleanup" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1 python3 -B - "$SRC/bin/sinan-agent-run" "$HOST" "$WORK" <<'PY'
import errno
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("sinan_agent_run_test", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None:
    raise SystemExit("could not load bin/sinan-agent-run module spec")
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

host_dir = Path(sys.argv[2])
work_dir = Path(sys.argv[3])
fifo_path = work_dir / "pg-graceful-term.fifo"
cleanup_marker = work_dir / "pg-graceful-term.cleaned"
survived_marker = work_dir / "pg-graceful-term.survived"
for p in (fifo_path, cleanup_marker, survived_marker):
    p.unlink(missing_ok=True)
os.mkfifo(fifo_path, 0o600)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

leader_code = (
    "import os, subprocess, sys\n"
    "r_fd, w_fd = os.pipe()\n"
    "gc_code = (\n"
    "    'import os, signal, sys, time\\n'\n"
    "    'def _on_term(signum, frame):\\n'\n"
    "    '    time.sleep(0.15)\\n'\n"
    "    '    tmp = sys.argv[2] + \".tmp\"\\n'\n"
    "    '    with open(tmp, \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '        fh.write(\"graceful-term\")\\n'\n"
    "    '    os.replace(tmp, sys.argv[2])\\n'\n"
    "    '    os._exit(0)\\n'\n"
    "    'signal.signal(signal.SIGTERM, _on_term)\\n'\n"
    "    'fd = os.open(sys.argv[1], os.O_WRONLY)\\n'\n"
    "    'os.write(fd, f\"{os.getpid()} {os.getpgid(0)}\\\\n\".encode(\"ascii\"))\\n'\n"
    "    'os.close(int(sys.argv[4]))\\n'\n"
    "    'time.sleep(10)\\n'\n"
    "    'with open(sys.argv[3], \"w\", encoding=\"utf-8\") as fh:\\n'\n"
    "    '    fh.write(\"survived\")\\n'\n"
    ")\n"
    "subprocess.Popen(\n"
    "    [sys.executable, '-c', gc_code, sys.argv[1], sys.argv[2], sys.argv[3], str(w_fd)],\n"
    "    pass_fds=(w_fd,),\n"
    ")\n"
    "os.close(w_fd)\n"
    "os.read(r_fd, 1)\n"
    "os.close(r_fd)\n"
)

spawned = {}
gc_gone = False
orig_popen = subprocess.Popen
orig_killpg = os.killpg
orig_grace = mod.TERMINATE_GRACE_SECONDS
signals_sent: list[int] = []


class GracefulCleanupPopen(orig_popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        spawned["proc"] = self

    def communicate(self, input=None, timeout=None):
        if timeout is not None:
            deadline = time.monotonic() + 5.0
            buf = b""
            while b"\n" not in buf:
                if time.monotonic() >= deadline:
                    raise RuntimeError("timed out waiting for grandchild readiness")
                try:
                    chunk = os.read(fifo_rd, 64)
                except BlockingIOError:
                    chunk = b""
                if chunk:
                    buf += chunk
                else:
                    time.sleep(0.01)
            gc_pid, gc_pgid = (int(x) for x in buf.split(b"\n", 1)[0].decode("ascii").split())
            if gc_pgid != self.pid:
                raise RuntimeError(f"grandchild {gc_pid} pgid {gc_pgid} != leader {self.pid}")
            spawned["grandchild_pid"] = gc_pid
            self.wait(timeout=5.0)
        return super().communicate(input=input, timeout=timeout)


def _record_killpg(pgid: int, sig: int) -> None:
    global gc_gone
    signals_sent.append(sig)
    if sig == 0 and pgid == spawned["proc"].pid:
        try:
            orig_killpg(pgid, 0)
        except ProcessLookupError:
            raise
        # Under a delayed orphan subreaper, the exited orphan remains a zombie
        # after closing its FDs. Only report ESRCH once FIFO EOF confirms the
        # descendant actually exited (blocking while it runs its SIGTERM handler).
        if not gc_gone:
            try:
                data = os.read(fifo_rd, 1)
            except BlockingIOError:
                return
            if data != b"":
                raise RuntimeError(f"unexpected FIFO data {data!r} during graceful SIGTERM probe")
            gc_gone = True
        raise ProcessLookupError(errno.ESRCH, "No such process")
    orig_killpg(pgid, sig)


mod.subprocess.Popen = GracefulCleanupPopen
mod.os.killpg = _record_killpg
mod.TERMINATE_GRACE_SECONDS = 1.5
try:
    t0 = time.monotonic()
    err_msg = None
    try:
        mod.run_child(
            [
                sys.executable,
                "-c",
                leader_code,
                str(fifo_path),
                str(cleanup_marker),
                str(survived_marker),
            ],
            cwd=host_dir,
            prompt="",
            env=os.environ.copy(),
            timeout_seconds=0.05,
        )
    except mod.RunnerError as exc:
        err_msg = str(exc)
    finally:
        mod.subprocess.Popen = orig_popen
        mod.os.killpg = orig_killpg
        mod.TERMINATE_GRACE_SECONDS = orig_grace
    elapsed = time.monotonic() - t0

    if err_msg != "child timed out after 0.05 seconds":
        raise SystemExit(f"expected timeout RunnerError, got {err_msg!r}")
    if not cleanup_marker.is_file() or cleanup_marker.read_text(encoding="utf-8") != "graceful-term":
        raise SystemExit("leader-exited descendant did not complete graceful SIGTERM cleanup within grace period")
    if survived_marker.exists():
        raise SystemExit("descendant survived past timeout instead of exiting on SIGTERM")
    if signal.SIGTERM not in signals_sent:
        raise SystemExit(f"expected SIGTERM to be sent first, got signals={signals_sent!r}")
    if signal.SIGKILL in signals_sent:
        raise SystemExit(f"unexpected SIGKILL when descendant exited gracefully within grace period: signals={signals_sent!r}")
    if elapsed >= 1.2:
        raise SystemExit(f"graceful SIGTERM exit waited too long ({elapsed:.2f}s for 1.5s grace window)")
    if not gc_gone:
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            try:
                data = os.read(fifo_rd, 1)
            except BlockingIOError:
                time.sleep(0.02)
                continue
            if data == b"":
                gc_gone = True
                break
            raise SystemExit(f"unexpected FIFO data {data!r}")
    if not gc_gone:
        raise SystemExit("descendant FIFO did not reach EOF after graceful SIGTERM exit")
finally:
    if not gc_gone and "grandchild_pid" in spawned:
        try:
            os.kill(spawned["grandchild_pid"], signal.SIGKILL)
        except ProcessLookupError:
            pass
    if "proc" in spawned and spawned["proc"].poll() is None:
        try:
            orig_killpg(spawned["proc"].pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        spawned["proc"].wait()
    os.close(fifo_rd)
    fifo_path.unlink(missing_ok=True)
PY

for role in builder reviewer; do
  if "$RUNNER" --runtime agy --role "$role" --model gemini-4-neon-xhigh \
       --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
       >"$WORK/agy.out" 2>"$WORK/agy.err"; then
    ok "Antigravity $role adapter exits successfully"
  else
    bad "Antigravity $role adapter exits successfully"
  fi
  check "Antigravity $role returns only the final response on stdout" \
    grep -qx 'agy final' "$WORK/agy.out"
  check "Antigravity $role selects the installed named agent" \
    grep -qx "sinan-agent-$role" "$LOG/agy.args"
done
check "Antigravity forwards the exact model" grep -qx 'gemini-4-neon-xhigh' "$LOG/agy.args"
check "Antigravity forwards the declared effort flag" grep -qx 'xhigh' "$LOG/agy.args"
check "Antigravity grants non-interactive edit mode" grep -qx 'accept-edits' "$LOG/agy.args"
check "Antigravity grants command(*) permission via --settings" \
  grep -qxF '{"permissions":{"allow":["command(*)"]}}' "$LOG/agy.args"
check "Antigravity uses stream-json for stdin and stdout" \
  bash -c "grep -qx -- '--input-format' '$LOG/agy.args' && grep -qx -- '--output-format' '$LOG/agy.args' && [ \"\$(grep -cx 'stream-json' '$LOG/agy.args')\" = 2 ]"
check "Antigravity runs in the requested working directory" grep -qx "$HOST" "$LOG/agy.cwd"
check "Antigravity wraps stdin prompt in a stream-json user event" \
  python3 - "$LOG/agy.stdin" "$WORK/prompt.md" <<'PY'
import json, sys
event = json.loads(open(sys.argv[1], encoding="utf-8").read())
prompt = open(sys.argv[2], encoding="utf-8").read()
assert event == {"event": "user", "message": {"content": prompt}}, event
PY
check "Antigravity emits requested-model metadata" grep -q '"requested_model": "gemini-4-neon-xhigh"' "$WORK/agy.err"
check "Antigravity emits usage metadata" grep -q '"input_tokens": 6' "$WORK/agy.err"

check "Antigravity accepts an unsuffixed versioned model id" \
  bash -c "'$RUNNER' --runtime agy --role builder --model gemini-4-neon --effort high --cwd '$HOST' <'$WORK/prompt.md' >'$WORK/agy-base.out' 2>'$WORK/agy-base.err' && grep -qx 'agy final' '$WORK/agy-base.out'"

if "$RUNNER" --runtime agy --role builder --model gemini-4-neon-low --effort high \
     --cwd "$HOST" <"$WORK/prompt.md" >/dev/null 2>"$WORK/agy-conflict.err"; then
  bad "Antigravity rejects a conflicting model effort suffix"
else
  check "Antigravity rejects a conflicting model effort suffix" \
    grep -q "conflicts with --effort 'high'" "$WORK/agy-conflict.err"
fi

if "$RUNNER" --runtime agy --role builder --model gemini-4-neon --effort ultra \
     --cwd "$HOST" <"$WORK/prompt.md" >/dev/null 2>"$WORK/agy-ultra.err"; then
  bad "Antigravity rejects unsupported effort ultra"
else
  check "Antigravity rejects unsupported effort ultra" \
    grep -q "Antigravity does not support effort 'ultra'" "$WORK/agy-ultra.err"
fi

if "$RUNNER" --runtime agy --role builder --model gemini-4-neon-high --effort high \
     --sandbox workspace-write --cwd "$HOST" <"$WORK/prompt.md" >/dev/null 2>"$WORK/agy-sandbox.err"; then
  bad "Antigravity rejects Codex-only --sandbox"
else
  check "Antigravity rejects Codex-only --sandbox" \
    grep -q -- '--sandbox applies only to the Codex adapter' "$WORK/agy-sandbox.err"
fi

if FAKE_MODE=wrong_model "$RUNNER" --runtime agy --role builder \
     --model gemini-4-neon-xhigh --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/agy-wrong-model.out" 2>"$WORK/agy-wrong-model.err"; then
  bad "Antigravity rejects a result from the wrong model"
else
  check "Antigravity rejects a result from the wrong model" \
    grep -q "requested model 'gemini-4-neon-xhigh' was not used" "$WORK/agy-wrong-model.err"
fi

if FAKE_MODE=wrong_agent "$RUNNER" --runtime agy --role builder \
     --model gemini-4-neon-xhigh --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/agy-wrong-agent.out" 2>"$WORK/agy-wrong-agent.err"; then
  bad "Antigravity rejects a result from the wrong agent"
else
  check "Antigravity rejects a result from the wrong agent" \
    grep -q "requested agent 'sinan-agent-builder' was not used" "$WORK/agy-wrong-agent.err"
fi

if FAKE_MODE=error_status "$RUNNER" --runtime agy --role builder \
     --model gemini-4-neon-xhigh --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/agy-status.out" 2>"$WORK/agy-status.err"; then
  bad "Antigravity rejects a non-SUCCESS stream result"
else
  check "Antigravity rejects a non-SUCCESS stream result" \
    grep -q "non-success status 'ERROR': quota exceeded" "$WORK/agy-status.err"
fi

if FAKE_MODE=omitted_payload "$RUNNER" --runtime agy --role reviewer \
     --model gemini-4-neon-xhigh --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/agy-omitted.out" 2>"$WORK/agy-omitted.err"; then
  bad "Antigravity rejects a reviewer verdict with an omitted findings payload"
else
  check "Antigravity rejects a reviewer verdict with an omitted findings payload" \
    grep -q 'omitted findings payload' "$WORK/agy-omitted.err"
fi

if FAKE_MODE=u2028_event "$RUNNER" --runtime agy --role builder \
     --model gemini-4-neon-xhigh --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
     >"$WORK/agy-u2028.out" 2>"$WORK/agy-u2028.err"; then
  ok "Antigravity parses CRLF stream-json events with literal U+2028/U+2029/U+0085"
else
  bad "Antigravity parses CRLF stream-json events with literal U+2028/U+2029/U+0085"
fi
printf 'agy\xe2\x80\xa8line\xe2\x80\xa9para\xc2\x85nel\n' > "$WORK/agy-u2028.expected"
check "Antigravity U+2028/U+2029/U+0085 stream preserves exact stdout and counts all 3 events" \
  bash -c "cmp -s '$WORK/agy-u2028.expected' '$WORK/agy-u2028.out' && grep -Eq '\"event_count\": 3[,}]' '$WORK/agy-u2028.err'"

FAKE_MODE=malformed "$RUNNER" --runtime agy --role builder --model gemini-4-neon-xhigh \
  --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
  >"$WORK/agy-malformed.out" 2>"$WORK/agy-malformed.err"
[[ $? -eq 2 ]] && ok "Antigravity malformed stream JSON fails closed" || bad "Antigravity malformed stream JSON fails closed"

FAKE_MODE=no_result "$RUNNER" --runtime agy --role builder --model gemini-4-neon-xhigh \
  --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
  >"$WORK/agy-no-result.out" 2>"$WORK/agy-no-result.err"
[[ $? -eq 2 ]] && ok "Antigravity stream without result event fails closed" || bad "Antigravity stream without result event fails closed"

FAKE_MODE=fail "$RUNNER" --runtime agy --role builder --model gemini-4-neon-xhigh \
  --effort xhigh --cwd "$HOST" <"$WORK/prompt.md" \
  >"$WORK/agy-fail.out" 2>"$WORK/agy-fail.err"
[[ $? -eq 11 ]] && ok "Antigravity child failure status is propagated" || bad "Antigravity child failure status is propagated"

FAKE_MODE=timeout "$RUNNER" --runtime agy --role builder --model gemini-4-neon-xhigh \
  --effort xhigh --cwd "$HOST" --timeout-seconds 0.05 <"$WORK/prompt.md" \
  >"$WORK/agy-timeout.out" 2>"$WORK/agy-timeout.err"
[[ $? -eq 2 ]] && ok "Antigravity timeout fails closed" || bad "Antigravity timeout fails closed"

sed -i.bak '2a\
model: pro
' "$HOST/.agents/agents/sinan-agent-builder/agent.md"
rm -f "$HOST/.agents/agents/sinan-agent-builder/agent.md.bak"
if "$RUNNER" --runtime agy --role builder --model gemini-4-neon-xhigh --effort xhigh \
     --cwd "$HOST" <"$WORK/prompt.md" >/dev/null 2>"$WORK/agy-pinned.err"; then
  bad "Antigravity rejects execution settings pinned in agent.md"
else
  check "Antigravity rejects execution settings pinned in agent.md" \
    grep -q 'must not set model' "$WORK/agy-pinned.err"
fi
cp "$SRC/agents/agy/sinan-agent-builder/agent.md" "$HOST/.agents/agents/sinan-agent-builder/agent.md"

# Direct helper checks on bin/sinan_defs.py (subprocess text=True normalizes
# \r\n to \n before the parsers run, so call the helpers directly on raw CRLF,
# unterminated final records, horizontal whitespace padding, and literal
# U+2028/U+2029/U+0085 inside JSON strings). Use explicit conditional failures
# (never `assert`) and unset PYTHONOPTIMIZE so checks stay enforced under -O.
check "sinan_defs.split_lf_lines splits strictly on LF with optional single CR removal" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$SRC/bin" <<'PY'
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs

cases = [
    ("", []),
    ("a\r\n\r\nb\r\n", ["a", "", "b"]),
    ("a\r\nb\u2028c\u2029d\u0085e", ["a", "b\u2028c\u2029d\u0085e"]),
    ("a\r\r\n", ["a\r"]),
]
for raw, expected in cases:
    actual = sinan_defs.split_lf_lines(raw)
    if actual != expected:
        raise SystemExit(
            f"split_lf_lines({raw!r}): expected {expected!r}, got {actual!r}"
        )
PY

check "sinan_defs.claude_result_payload handles raw CRLF, unterminated final records, space/tab padding, and U+2028/U+2029/U+0085" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$SRC/bin" <<'PY'
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs

text = "claude\u2028line\u2029para\u0085nel"
expected = {
    "result": text,
    "is_error": False,
}
crlf_padded = (
    f' \t{{"result":"{text}","is_error":false}}\t \r\n'
    "Client.listTools() diagnostic\r\n"
)
unterminated = (
    "Client.listTools() diagnostic\r\n"
    f' \t{{"result":"{text}","is_error":false}}\t '
)
for label, raw in (("crlf_padded", crlf_padded), ("unterminated", unterminated)):
    actual = sinan_defs.claude_result_payload(raw)
    if actual != expected:
        raise SystemExit(
            f"claude_result_payload({label}): expected {expected!r}, got {actual!r}"
        )
PY

check "sinan_defs.agy_stream_result handles raw CRLF, blank CRLF and space/tab lines, unterminated final records, and U+2028/U+2029/U+0085" \
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$SRC/bin" <<'PY'
import json
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs

text = "agy\u2028line\u2029para\u0085nel"
init_line = json.dumps(
    {
        "event": "init",
        "conversation_id": "conv-1",
        "init": {"model": "gemini-4-neon-xhigh", "agent": "sinan-agent-builder"},
    },
    ensure_ascii=False,
)
step_line = json.dumps(
    {
        "event": "step_update",
        "step_update": {"step_index": 0, "state": "DONE", "text": text},
    },
    ensure_ascii=False,
)
result_line = json.dumps(
    {
        "event": "result",
        "result": {
            "conversation_id": "conv-1",
            "status": "SUCCESS",
            "response": text,
        },
    },
    ensure_ascii=False,
)
for label, line in (("step_line", step_line), ("result_line", result_line)):
    if not ("\u2028" in line and "\u2029" in line and "\u0085" in line):
        raise SystemExit(
            f"{label} did not preserve literal Unicode separators: {line!r}"
        )
body = f"{init_line}\r\n\r\n \t \r\n{step_line}\r\n{result_line}"
expected_init = {
    "model": "gemini-4-neon-xhigh",
    "agent": "sinan-agent-builder",
}
expected_result = {
    "conversation_id": "conv-1",
    "status": "SUCCESS",
    "response": text,
}

for stream in (body, body + "\r\n"):
    init_payload, result_payload, event_count = sinan_defs.agy_stream_result(stream)
    if init_payload != expected_init:
        raise SystemExit(
            f"init_payload: expected {expected_init!r}, got {init_payload!r}"
        )
    if result_payload != expected_result:
        raise SystemExit(
            f"result_payload: expected {expected_result!r}, got {result_payload!r}"
        )
    if event_count != 3:
        raise SystemExit(f"event_count: expected 3, got {event_count!r}")
PY

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
