#!/usr/bin/env bash
# Offline contract tests for bin/sinan-uninstall: default uninstall, --dry-run,
# --purge, modified/untracked/ignored/skip-worktree/assume-unchanged refusal +
# --force, non-sinan file preservation, linked-worktree warnings, symlink/layout
# safety, nested git repo/worktree refusal, non-UTF-8 locale safety, and
# self-deletion of .sinan/bin/sinan-uninstall.

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)" || exit 1
TEMP_BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "${TEMP_BASE%/}/sinan-uninstall.XXXXXX")" || {
  printf 'FAIL: could not create temporary workspace in %s\n' "$TEMP_BASE" >&2
  exit 1
}
WORK="$(cd -P "$WORK" && pwd -P)" || exit 1
UNINSTALL="$SRC/bin/sinan-uninstall"
pass=0; fail=0

cleanup() {
  if [[ -n "${WORK:-}" && -d "$WORK" ]]; then
    chmod -R u+rwx "$WORK" 2>/dev/null || true
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

ok()   { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
skip() { printf '  \033[33mskip\033[0m %s\n' "$1"; }
check() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

# Fixture repositories must not inherit a developer's global or system git
# configuration, global ignore rules, repository-selection variables, or
# pathspec environment variables (matches tests/runner.sh & tests/portability.sh).
unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
export HOME="$WORK/home"
export XDG_CONFIG_HOME="$WORK/xdg-config"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$XDG_CONFIG_HOME" || exit 1

fs_is_case_sensitive() {
  local probe_dir="$1"
  mkdir -p "$probe_dir" || return 1
  printf 'a\n' > "$probe_dir/case-probe" || return 1
  printf 'b\n' > "$probe_dir/CASE-PROBE" || return 1
  [[ -f "$probe_dir/case-probe" && -f "$probe_dir/CASE-PROBE" ]] \
    && ! [[ "$probe_dir/case-probe" -ef "$probe_dir/CASE-PROBE" ]]
}

file_sha256() {
  python3 -B - "$1" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], "rb") as fh:
    for chunk in iter(lambda: fh.read(65536), b""):
        h.update(chunk)
print(h.hexdigest())
PY
}

check_file_sha256() {
  local label="$1" path="$2" expected="$3"
  local actual
  if [[ -z "$expected" ]]; then
    bad "$label (empty expected digest)"
    return 1
  fi
  if ! actual="$(file_sha256 "$path" 2>/dev/null)" || [[ -z "$actual" ]]; then
    bad "$label (missing or unreadable: $path)"
    return 1
  fi
  if [[ "$actual" == "$expected" ]]; then
    ok "$label"
  else
    bad "$label"
  fi
}

# Capture full file, symlink, and directory inventory plus file SHA-256 hashes
# (excluding only the repo's top-level .git directory, while keeping any nested
# .git markers inside subdirectories).
host_snapshot() {
  python3 -B - "$1" <<'PY'
import hashlib, os, stat, sys
root = sys.argv[1]
entries = []
for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
    rel_dir = os.path.relpath(dirpath, root)
    if rel_dir == ".":
        dirnames[:] = sorted(d for d in dirnames if d != ".git")
    else:
        dirnames.sort()
    filenames.sort()
    for d in dirnames:
        full = os.path.join(dirpath, d)
        rel = os.path.relpath(full, root)
        st = os.lstat(full)
        if stat.S_ISLNK(st.st_mode):
            entries.append(("L", rel, os.readlink(full)))
        else:
            entries.append(("D", rel, ""))
    for f in filenames:
        full = os.path.join(dirpath, f)
        rel = os.path.relpath(full, root)
        st = os.lstat(full)
        if stat.S_ISLNK(st.st_mode):
            entries.append(("L", rel, os.readlink(full)))
        elif stat.S_ISREG(st.st_mode):
            h = hashlib.sha256()
            with open(full, "rb") as fh:
                for chunk in iter(lambda: fh.read(65536), b""):
                    h.update(chunk)
            entries.append(("F", rel, h.hexdigest()))
        else:
            entries.append(("O", rel, oct(st.st_mode)))
for kind, rel, meta in sorted(entries):
    sys.stdout.buffer.write(
        f"{kind}\t{rel}\t{meta}\n".encode("utf-8", "surrogateescape")
    )
PY
}

check_snapshot_unchanged() {
  local label="$1" dir="$2" snap="$3"
  if host_snapshot "$dir" | cmp -s - "$snap"; then
    ok "$label"
  else
    bad "$label"
  fi
}

# Build a fresh throwaway host repo with Sinan installed and committed.
# $1: directory path
# $2: optional "with-host-extras" to seed non-sinan files & host state
make_host() {
  local dir="$1" mode="${2:-plain}"
  rm -rf "$dir"
  mkdir -p "$dir" || { bad "could not create host directory $dir"; return 1; }
  (
    cd "$dir" || exit 1
    git init -q || exit 1
    git symbolic-ref HEAD refs/heads/main || exit 1
    git config user.email sinan@example.invalid || exit 1
    git config user.name  sinan-test || exit 1
    printf '# Host CLAUDE\n' > CLAUDE.md
    printf '# Host AGENTS\n' > AGENTS.md
    printf '__pycache__/\n' > .gitignore
    mkdir -p docs/lessons src || exit 1
    printf '# Lesson 1\n' > docs/lessons/note.md
    printf 'print("hi")\n' > src/app.py
    if [[ "$mode" == with-host-extras ]]; then
      mkdir -p .claude/skills/host-skill .claude/agents \
               .agents/skills/host-skill .agents/agents/host-agent \
               .codex/agents || exit 1
      printf '# host claude skill\n' > .claude/skills/host-skill/SKILL.md
      printf '# host claude agent\n' > .claude/agents/host-agent.md
      printf '# host agy skill\n' > .agents/skills/host-skill/SKILL.md
      printf '# host agy agent\n' > .agents/agents/host-agent/agent.md
      printf 'name = "host_agent"\n' > .codex/agents/host_agent.toml
    fi
    git add -A && git commit -qm "initial host"
  ) || { bad "could not create host fixture $dir"; return 1; }

  bash "$SRC/install.sh" "$dir" >"$WORK/install.log" 2>&1 \
    || { bad "install.sh failed on $dir: $(cat "$WORK/install.log")"; return 1; }

  if [[ "$mode" == with-host-extras ]]; then
    (
      cd "$dir" || exit 1
      printf -- '- **Default branch:** `main`\n' >> .sinan/bindings.md
      mkdir -p .sinan/todo/done .sinan/runs || exit 1
      printf '# todo item\n' > .sinan/todo/20261217-host-item.md
      printf '# run report\n' > .sinan/runs/20261217T0000Z-sample.md
      # Host custom file inside a sinan skill directory and inside .sinan/bin/
      # must survive default uninstall untouched.
      printf '# host note\n' > .claude/skills/sinan-run/host-note.md
      printf '#!/usr/bin/env bash\necho host-helper\n' > .sinan/bin/host-helper.sh
    ) || { bad "could not seed host extras in $dir"; return 1; }
  fi

  ( cd "$dir" || exit 1; git add -A && git commit -qm "install sinan" ) \
    || { bad "could not commit installed sinan in $dir"; return 1; }
}

# --- 1. Default uninstall with non-sinan files and host state -----------------
H1="$WORK/h1"
make_host "$H1" with-host-extras
claude_before="$(file_sha256 "$H1/CLAUDE.md")"
agents_before="$(file_sha256 "$H1/AGENTS.md")"
gitignore_before="$(file_sha256 "$H1/.gitignore")"
lesson_before="$(file_sha256 "$H1/docs/lessons/note.md")"
bindings_before="$(file_sha256 "$H1/.sinan/bindings.md")"
helper_before="$(file_sha256 "$H1/.sinan/bin/host-helper.sh")"

# Invoke via the installed .sinan/bin/sinan-uninstall to exercise self-deletion.
if ( cd "$H1" && .sinan/bin/sinan-uninstall >"$WORK/h1.out" 2>"$WORK/h1.err" ); then
  ok "default uninstall succeeds via .sinan/bin/sinan-uninstall"
else
  bad "default uninstall failed: $(cat "$WORK/h1.err")"
fi

check "no linked-worktree warning when only primary checkout exists" \
  bash -c "! grep -q 'linked worktree' '$WORK/h1.err'"
check "real default uninstall does not instruct running --purge after self-deletion" \
  bash -c "! grep -q -- '--purge' '$WORK/h1.out'"
check "self-deletion: .sinan/bin/sinan-uninstall removed itself" \
  test ! -e "$H1/.sinan/bin/sinan-uninstall"
check "self-deletion: .sinan/bin/sinan_defs.py removed" \
  test ! -e "$H1/.sinan/bin/sinan_defs.py"
check_file_sha256 "non-sinan file in .sinan/bin/ preserved untouched" \
  "$H1/.sinan/bin/host-helper.sh" "$helper_before"
check ".sinan/version removed" \
  test ! -e "$H1/.sinan/version"

# Every shipped skill, agent, and script is gone
missing_check=0
for skill_dir in "$SRC"/skills/*; do
  sname="$(basename "$skill_dir")"
  if [[ "$sname" != "sinan-run" ]]; then
    [[ ! -e "$H1/.claude/skills/$sname" ]] || missing_check=1
  else
    [[ ! -e "$H1/.claude/skills/sinan-run/SKILL.md" ]] || missing_check=1
  fi
  [[ ! -e "$H1/.agents/skills/$sname" ]] || missing_check=1
done
for f in "$SRC"/agents/claude/*.md; do
  [[ ! -e "$H1/.claude/agents/$(basename "$f")" ]] || missing_check=1
done
for f in "$SRC"/agents/codex/*.toml; do
  [[ ! -e "$H1/.codex/agents/$(basename "$f")" ]] || missing_check=1
done
for f in "$SRC"/agents/agy/*/agent.md; do
  [[ ! -e "$H1/.agents/agents/$(basename "$(dirname "$f")")" ]] || missing_check=1
done
check "all shipped sinan skills, agents, and empty sinan dirs removed" test "$missing_check" -eq 0

# Non-sinan files and host state are untouched
check_file_sha256 "CLAUDE.md untouched" "$H1/CLAUDE.md" "$claude_before"
check_file_sha256 "AGENTS.md untouched" "$H1/AGENTS.md" "$agents_before"
check_file_sha256 ".gitignore untouched" "$H1/.gitignore" "$gitignore_before"
check_file_sha256 "docs/lessons/note.md untouched" "$H1/docs/lessons/note.md" "$lesson_before"
check "host .claude/skills/host-skill/SKILL.md preserved" test -f "$H1/.claude/skills/host-skill/SKILL.md"
check "host .claude/agents/host-agent.md preserved" test -f "$H1/.claude/agents/host-agent.md"
check "host .agents/skills/host-skill/SKILL.md preserved" test -f "$H1/.agents/skills/host-skill/SKILL.md"
check "host .agents/agents/host-agent/agent.md preserved" test -f "$H1/.agents/agents/host-agent/agent.md"
check "host .codex/agents/host_agent.toml preserved" test -f "$H1/.codex/agents/host_agent.toml"
check "host custom file inside sinan-run skill dir preserved" test -f "$H1/.claude/skills/sinan-run/host-note.md"
check_file_sha256 ".sinan/bindings.md preserved by default" "$H1/.sinan/bindings.md" "$bindings_before"
check ".sinan/todo/ preserved by default" test -f "$H1/.sinan/todo/20261217-host-item.md"
check ".sinan/runs/ preserved by default" test -f "$H1/.sinan/runs/20261217T0000Z-sample.md"

# --- 2. Default uninstall prunes empty .claude/.agents/.codex/.sinan/bin ------
H2="$WORK/h2"
make_host "$H2" plain
if ( cd "$H2" && .sinan/bin/sinan-uninstall >"$WORK/h2.out" 2>"$WORK/h2.err" ); then
  ok "default uninstall succeeds on plain host"
else
  bad "default uninstall failed on plain host: $(cat "$WORK/h2.err")"
fi
check "empty .claude/ pruned" test ! -e "$H2/.claude"
check "empty .agents/ pruned" test ! -e "$H2/.agents"
check "empty .codex/ pruned" test ! -e "$H2/.codex"
check ".sinan/ kept because .sinan/bindings.md remains" test -f "$H2/.sinan/bindings.md"
check "empty .sinan/bin/ pruned" test ! -e "$H2/.sinan/bin"

# Idempotency: running again reports nothing to remove and exits 0
if "$UNINSTALL" --repo "$H2" >"$WORK/h2-again.out" 2>"$WORK/h2-again.err"; then
  grep -q 'nothing to remove' "$WORK/h2-again.out" \
    && ok "second uninstall is a clean no-op" \
    || bad "second uninstall did not report nothing to remove: $(cat "$WORK/h2-again.out")"
else
  bad "second uninstall failed: $(cat "$WORK/h2-again.err")"
fi

# Unrelated empty .claude/, .claude/agents/, and .codex/agents/ dirs with no
# Sinan content are left untouched.
mkdir -p "$H2/.claude/agents" "$H2/.codex/agents" || exit 1
if "$UNINSTALL" --repo "$H2" >"$WORK/h2-empty.out" 2>"$WORK/h2-empty.err"; then
  check "unrelated empty .claude/, .claude/agents/, .codex/agents/ not pruned when nothing from sinan is installed" \
    bash -c "grep -q 'nothing to remove' '$WORK/h2-empty.out' && test -d '$H2/.claude/agents' && test -d '$H2/.codex/agents'"
else
  bad "uninstall with unrelated empty .claude/ failed: $(cat "$WORK/h2-empty.err")"
fi

# Existing .sinan/bin/ holding only a host helper must NOT count as Sinan artifacts
# or trigger pruning of unrelated empty .claude/agents/ and .codex/agents/.
H2_HELPER="$WORK/h2-host-bin"
make_host "$H2_HELPER" plain
printf '#!/usr/bin/env bash\necho host-helper\n' > "$H2_HELPER/.sinan/bin/host-helper"
( cd "$H2_HELPER" || exit 1; git add -A && git commit -qm "add host helper in .sinan/bin" )
if ( cd "$H2_HELPER" && .sinan/bin/sinan-uninstall >"$WORK/h2-helper1.out" 2>"$WORK/h2-helper1.err" ); then
  ok "default uninstall preserving .sinan/bin/host-helper succeeds"
else
  bad "default uninstall preserving .sinan/bin/host-helper failed: $(cat "$WORK/h2-helper1.err")"
fi
mkdir -p "$H2_HELPER/.claude/agents" "$H2_HELPER/.codex/agents" || exit 1
if "$UNINSTALL" --repo "$H2_HELPER" >"$WORK/h2-helper2.out" 2>"$WORK/h2-helper2.err"; then
  check ".sinan/bin/host-helper does not trigger pruning of unrelated empty .claude/agents/ and .codex/agents/" \
    bash -c "grep -q 'nothing to remove' '$WORK/h2-helper2.out' && test -d '$H2_HELPER/.claude' && test -d '$H2_HELPER/.claude/agents' && test -d '$H2_HELPER/.codex' && test -d '$H2_HELPER/.codex/agents' && test -f '$H2_HELPER/.sinan/bin/host-helper'"
else
  bad "re-running uninstall with .sinan/bin/host-helper failed: $(cat "$WORK/h2-helper2.err")"
fi

# Host-only files inside recognized Sinan item dirs (.claude/skills/sinan-run/note.md
# or .agents/agents/sinan-agent-builder/style.md) must NOT trigger pruning of
# unrelated empty flat-agent dirs (.claude/agents/, .codex/agents/).
H2_SKILL_NOTE="$WORK/h2-skill-note"
make_host "$H2_SKILL_NOTE" plain
printf '# host note\n' > "$H2_SKILL_NOTE/.claude/skills/sinan-run/note.md"
( cd "$H2_SKILL_NOTE" || exit 1; git add -A && git commit -qm "add host note in sinan-run" )
if ( cd "$H2_SKILL_NOTE" && .sinan/bin/sinan-uninstall >"$WORK/h2-sn1.out" 2>"$WORK/h2-sn1.err" ); then
  ok "default uninstall preserving .claude/skills/sinan-run/note.md succeeds"
else
  bad "default uninstall preserving .claude/skills/sinan-run/note.md failed: $(cat "$WORK/h2-sn1.err")"
fi
( cd "$H2_SKILL_NOTE" || exit 1; git add -A && git commit -qm "commit uninstall" )
mkdir -p "$H2_SKILL_NOTE/.claude/agents" "$H2_SKILL_NOTE/.codex/agents" || exit 1
host_snapshot "$H2_SKILL_NOTE" >"$WORK/h2-sn2.before"
if "$UNINSTALL" --repo "$H2_SKILL_NOTE" >"$WORK/h2-sn2.out" 2>"$WORK/h2-sn2.err"; then
  check ".claude/skills/sinan-run/note.md does not trigger pruning of unrelated empty .claude/agents/ and .codex/agents/" \
    bash -c "grep -q 'nothing to remove' '$WORK/h2-sn2.out' && test -d '$H2_SKILL_NOTE/.claude/agents' && test -d '$H2_SKILL_NOTE/.codex/agents' && test -f '$H2_SKILL_NOTE/.claude/skills/sinan-run/note.md'"
  check_snapshot_unchanged ".claude/skills/sinan-run/note.md re-run leaves full fixture untouched" "$H2_SKILL_NOTE" "$WORK/h2-sn2.before"
else
  bad "re-running uninstall with .claude/skills/sinan-run/note.md failed: $(cat "$WORK/h2-sn2.err")"
fi

H2_AGY_NOTE="$WORK/h2-agy-note"
make_host "$H2_AGY_NOTE" plain
printf '# host agent style\n' > "$H2_AGY_NOTE/.agents/agents/sinan-agent-builder/style.md"
( cd "$H2_AGY_NOTE" || exit 1; git add -A && git commit -qm "add host style in sinan-agent-builder" )
if ( cd "$H2_AGY_NOTE" && .sinan/bin/sinan-uninstall >"$WORK/h2-an1.out" 2>"$WORK/h2-an1.err" ); then
  ok "default uninstall preserving .agents/agents/sinan-agent-builder/style.md succeeds"
else
  bad "default uninstall preserving .agents/agents/sinan-agent-builder/style.md failed: $(cat "$WORK/h2-an1.err")"
fi
( cd "$H2_AGY_NOTE" || exit 1; git add -A && git commit -qm "commit uninstall" )
mkdir -p "$H2_AGY_NOTE/.claude/agents" "$H2_AGY_NOTE/.codex/agents" || exit 1
host_snapshot "$H2_AGY_NOTE" >"$WORK/h2-an2.before"
if "$UNINSTALL" --repo "$H2_AGY_NOTE" >"$WORK/h2-an2.out" 2>"$WORK/h2-an2.err"; then
  check ".agents/agents/sinan-agent-builder/style.md does not trigger pruning of unrelated empty .claude/agents/ and .codex/agents/" \
    bash -c "grep -q 'nothing to remove' '$WORK/h2-an2.out' && test -d '$H2_AGY_NOTE/.claude/agents' && test -d '$H2_AGY_NOTE/.codex/agents' && test -f '$H2_AGY_NOTE/.agents/agents/sinan-agent-builder/style.md'"
  check_snapshot_unchanged ".agents/agents/sinan-agent-builder/style.md re-run leaves full fixture untouched" "$H2_AGY_NOTE" "$WORK/h2-an2.before"
else
  bad "re-running uninstall with .agents/agents/sinan-agent-builder/style.md failed: $(cat "$WORK/h2-an2.err")"
fi

# Interrupted-uninstall retry prunes empty flat agent containers (.claude/agents, .codex/agents)
H2_RETRY="$WORK/h2-retry"
make_host "$H2_RETRY" plain
chmod 555 "$H2_RETRY/.sinan/bin"
if rm -f "$H2_RETRY/.sinan/bin/sinan-agent-run" 2>/dev/null; then
  chmod 755 "$H2_RETRY/.sinan/bin"
  skip "chmod 555 on .sinan/bin does not block unlink here (running as root or mode-ignoring fs)"
else
  rc=0
  ( cd "$H2_RETRY" && .sinan/bin/sinan-uninstall >"$WORK/h2-retry1.out" 2>"$WORK/h2-retry1.err" ) || rc=$?
  chmod 755 "$H2_RETRY/.sinan/bin"
  check "interrupted uninstall at read-only .sinan/bin exits 2" test "$rc" -eq 2
  check "interrupted uninstall left empty .claude/agents and .codex/agents dirs before retry" \
    bash -c "test -d '$H2_RETRY/.claude/agents' && test -d '$H2_RETRY/.codex/agents' && test ! -e '$H2_RETRY/.claude/agents/sinan-agent-builder.md' && test ! -e '$H2_RETRY/.codex/agents/sinan_agent_builder.toml'"
  if ( cd "$H2_RETRY" && .sinan/bin/sinan-uninstall >"$WORK/h2-retry2.out" 2>"$WORK/h2-retry2.err" ); then
    ok "interrupted-uninstall retry succeeds after restoring permissions"
  else
    bad "interrupted-uninstall retry failed: $(cat "$WORK/h2-retry2.err")"
  fi
  check "interrupted-uninstall retry prunes empty .claude/agents/, .claude/, .codex/agents/, .codex/, and .sinan/bin/" \
    bash -c "test ! -e '$H2_RETRY/.claude/agents' && test ! -e '$H2_RETRY/.claude' && test ! -e '$H2_RETRY/.codex/agents' && test ! -e '$H2_RETRY/.codex' && test ! -e '$H2_RETRY/.agents' && test ! -e '$H2_RETRY/.sinan/bin'"
fi

# --- 3. --dry-run, self-deletion ordering, and --dry-run --force --------------
H3="$WORK/h3"
make_host "$H3" plain
host_snapshot "$H3" >"$WORK/h3.before"
if ( cd "$H3" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h3.out" 2>"$WORK/h3.err" ); then
  ok "--dry-run exits 0 on clean host"
else
  bad "--dry-run failed: $(cat "$WORK/h3.err")"
fi
check "--dry-run lists .sinan/bin/sinan-uninstall" grep -qxF 'would remove .sinan/bin/sinan-uninstall' "$WORK/h3.out"
check "--dry-run lists .claude/skills/sinan-run/SKILL.md" grep -qxF 'would remove .claude/skills/sinan-run/SKILL.md' "$WORK/h3.out"
check "--dry-run lists pruned directories" grep -qxF 'would prune .sinan/bin/' "$WORK/h3.out"
check "--dry-run still notes --purge option for .sinan/" grep -q -- '--purge' "$WORK/h3.out"
check_snapshot_unchanged "--dry-run leaves full host inventory untouched" "$H3" "$WORK/h3.before"

# Self-deletion ordering in --dry-run output: sinan_defs.py second-to-last, sinan-uninstall last
last_two="$(grep '^would remove ' "$WORK/h3.out" | tail -n 2)"
expected_last_two="$(printf 'would remove .sinan/bin/sinan_defs.py\nwould remove .sinan/bin/sinan-uninstall')"
check "self-deletion order: sinan_defs.py second-to-last and sinan-uninstall last" \
  test "$last_two" = "$expected_last_two"

# Interrupted-removal check: an earlier unlink failure leaves both self-files intact
H3_INT="$WORK/h3-int"
make_host "$H3_INT" plain
chmod 555 "$H3_INT/.claude/skills/sinan-branch-review"
if rm -f "$H3_INT/.claude/skills/sinan-branch-review/SKILL.md" 2>/dev/null; then
  chmod 755 "$H3_INT/.claude/skills/sinan-branch-review"
  skip "chmod 555 does not block unlink here (running as root or mode-ignoring fs)"
else
  rc=0
  ( cd "$H3_INT" && .sinan/bin/sinan-uninstall >"$WORK/h3-int.out" 2>"$WORK/h3-int.err" ) || rc=$?
  chmod 755 "$H3_INT/.claude/skills/sinan-branch-review"
  check "interrupted earlier unlink exits 2" test "$rc" -eq 2
  check "interrupted earlier unlink leaves sinan_defs.py and sinan-uninstall intact" \
    bash -c "test -f '$H3_INT/.sinan/bin/sinan_defs.py' && test -f '$H3_INT/.sinan/bin/sinan-uninstall'"
fi

# Interrupted-removal ordering check on a target sorting AFTER .sinan/bin/
# (.sinan/todo/item.md during --purge): catches reversing or lexicographic sorting
# of the real unlink loop.
H3_AFTER="$WORK/h3-int-after"
make_host "$H3_AFTER" with-host-extras
chmod 555 "$H3_AFTER/.sinan/todo"
if rm -f "$H3_AFTER/.sinan/todo/20261217-host-item.md" 2>/dev/null; then
  chmod 755 "$H3_AFTER/.sinan/todo"
  skip "chmod 555 on .sinan/todo does not block unlink here"
else
  rc=0
  ( cd "$H3_AFTER" && .sinan/bin/sinan-uninstall --purge >"$WORK/h3-after.out" 2>"$WORK/h3-after.err" ) || rc=$?
  chmod 755 "$H3_AFTER/.sinan/todo"
  check "interrupted --purge on .sinan/todo/ (sorting after .sinan/bin/) exits 2" test "$rc" -eq 2
  check "interrupted --purge on .sinan/todo/ leaves sinan_defs.py and sinan-uninstall intact" \
    bash -c "test -f '$H3_AFTER/.sinan/bin/sinan_defs.py' && test -f '$H3_AFTER/.sinan/bin/sinan-uninstall'"
fi

# --dry-run --force on a dirty host previews without deleting anything
H3F="$WORK/h3-dry-force"
make_host "$H3F" plain
printf '\n<!-- dirty -->\n' >> "$H3F/.claude/skills/sinan-run/SKILL.md"
( cd "$H3F" && git rm -q --cached .codex/agents/sinan_agent_builder.toml && git commit -qm "untrack one" )
host_snapshot "$H3F" >"$WORK/h3f.before"
if ( cd "$H3F" && .sinan/bin/sinan-uninstall --dry-run --force >"$WORK/h3f.out" 2>"$WORK/h3f.err" ); then
  ok "--dry-run --force exits 0 on dirty host"
else
  bad "--dry-run --force failed on dirty host: $(cat "$WORK/h3f.err")"
fi
check "--dry-run --force prints preview removals" grep -qxF 'would remove .claude/skills/sinan-run/SKILL.md' "$WORK/h3f.out"
check_snapshot_unchanged "--dry-run --force leaves dirty host completely untouched" "$H3F" "$WORK/h3f.before"

# --dry-run --purge --force on a dirty host previews .sinan/ purge without deleting
printf '\n# dirty binding\n' >> "$H3F/.sinan/bindings.md"
host_snapshot "$H3F" >"$WORK/h3pf.before"
if ( cd "$H3F" && .sinan/bin/sinan-uninstall --dry-run --purge --force >"$WORK/h3pf.out" 2>"$WORK/h3pf.err" ); then
  ok "--dry-run --purge --force exits 0 on dirty host"
else
  bad "--dry-run --purge --force failed on dirty host: $(cat "$WORK/h3pf.err")"
fi
check "--dry-run --purge --force lists .sinan/bindings.md and .sinan/ prune" \
  bash -c "grep -qxF 'would remove .sinan/bindings.md' '$WORK/h3pf.out' && grep -qxF 'would prune .sinan/' '$WORK/h3pf.out'"
check_snapshot_unchanged "--dry-run --purge --force leaves dirty host completely untouched" "$H3F" "$WORK/h3pf.before"

# --- 4. --purge removes .sinan/ host state while keeping non-sinan files ------
H4="$WORK/h4"
make_host "$H4" with-host-extras
if ( cd "$H4" && .sinan/bin/sinan-uninstall --purge >"$WORK/h4.out" 2>"$WORK/h4.err" ); then
  ok "--purge succeeds via .sinan/bin/sinan-uninstall"
else
  bad "--purge failed: $(cat "$WORK/h4.err")"
fi
check "--purge removes .sinan/ directory completely" test ! -e "$H4/.sinan"
check "--purge still preserves CLAUDE.md and AGENTS.md" \
  bash -c "test -f '$H4/CLAUDE.md' && test -f '$H4/AGENTS.md'"
check "--purge still preserves docs/lessons/note.md" test -f "$H4/docs/lessons/note.md"
check "--purge still preserves non-sinan files in .claude/.agents/.codex" \
  bash -c "test -f '$H4/.claude/skills/host-skill/SKILL.md' && test -f '$H4/.agents/agents/host-agent/agent.md' && test -f '$H4/.codex/agents/host_agent.toml'"

# --purge on plain host returns tree cleanly to no .claude/.agents/.codex/.sinan
H4B="$WORK/h4b"
make_host "$H4B" plain
if ( cd "$H4B" && .sinan/bin/sinan-uninstall --purge >"$WORK/h4b.out" 2>"$WORK/h4b.err" ); then
  ok "--purge on plain host exits 0"
else
  bad "--purge on plain host failed: $(cat "$WORK/h4b.err")"
fi
check "--purge on plain host removes all four sinan roots" \
  bash -c "test ! -e '$H4B/.claude' && test ! -e '$H4B/.agents' && test ! -e '$H4B/.codex' && test ! -e '$H4B/.sinan'"

# --- 5. Modified file refusal (unstaged & staged) + --force -------------------
H5="$WORK/h5"
make_host "$H5" plain
printf '\n<!-- local edit -->\n' >> "$H5/.claude/skills/sinan-run/SKILL.md"
host_snapshot "$H5" >"$WORK/h5.before"
rc=0
( cd "$H5" && .sinan/bin/sinan-uninstall >"$WORK/h5.out" 2>"$WORK/h5.err" ) || rc=$?
check "unstaged modification refuses with exit 1" test "$rc" -eq 1
check "refusal names modified file" grep -qE '\.claude/skills/sinan-run/SKILL\.md.*\(modified\)' "$WORK/h5.err"
check_snapshot_unchanged "unstaged refusal leaves full fixture unchanged" "$H5" "$WORK/h5.before"

# --dry-run on modified file also refuses without deleting
rc=0
( cd "$H5" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h5-dry.out" 2>"$WORK/h5-dry.err" ) || rc=$?
check "--dry-run also refuses on modified file" test "$rc" -eq 1
check_snapshot_unchanged "--dry-run refusal leaves full fixture unchanged" "$H5" "$WORK/h5.before"

# Staged modification also refuses
git -C "$H5" add .claude/skills/sinan-run/SKILL.md
host_snapshot "$H5" >"$WORK/h5-staged.before"
rc=0
( cd "$H5" && .sinan/bin/sinan-uninstall >"$WORK/h5-staged.out" 2>"$WORK/h5-staged.err" ) || rc=$?
check "staged modification refuses with exit 1" test "$rc" -eq 1
check_snapshot_unchanged "staged refusal leaves full fixture unchanged" "$H5" "$WORK/h5-staged.before"

# --force overrides modification refusal
if ( cd "$H5" && .sinan/bin/sinan-uninstall --force >"$WORK/h5-force.out" 2>"$WORK/h5-force.err" ); then
  ok "--force overrides modified-file refusal"
else
  bad "--force failed on modified file: $(cat "$WORK/h5-force.err")"
fi
check "--force removed modified file and self-deleted" \
  bash -c "test ! -e '$H5/.claude/skills/sinan-run/SKILL.md' && test ! -e '$H5/.sinan/bin/sinan-uninstall'"
check "plain --force without index flags omits git update-index note" \
  bash -c "! grep -q 'git update-index' '$WORK/h5-force.out'"

# --- 6. Untracked file refusal + --force --------------------------------------
H6="$WORK/h6"
make_host "$H6" plain
( cd "$H6" && git rm -q --cached .codex/agents/sinan_agent_builder.toml && git commit -qm "untrack one" )
host_snapshot "$H6" >"$WORK/h6.before"
rc=0
( cd "$H6" && .sinan/bin/sinan-uninstall >"$WORK/h6.out" 2>"$WORK/h6.err" ) || rc=$?
check "untracked planned file refuses with exit 1" test "$rc" -eq 1
check "untracked refusal names file" grep -qE '\.codex/agents/sinan_agent_builder\.toml.*\(untracked\)' "$WORK/h6.err"
check_snapshot_unchanged "untracked refusal leaves full fixture unchanged" "$H6" "$WORK/h6.before"

# Fresh uncommitted install (all installed files untracked)
H6B="$WORK/h6b"
mkdir -p "$H6B" || exit 1
(
  cd "$H6B" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo x > a.txt && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H6B" >/dev/null 2>&1
host_snapshot "$H6B" >"$WORK/h6b.before"
rc=0
( cd "$H6B" && .sinan/bin/sinan-uninstall >"$WORK/h6b.out" 2>"$WORK/h6b.err" ) || rc=$?
check "fresh uncommitted install refuses without --force" test "$rc" -eq 1
check_snapshot_unchanged "fresh uncommitted install refusal leaves full fixture unchanged" "$H6B" "$WORK/h6b.before"
if ( cd "$H6B" && .sinan/bin/sinan-uninstall --force >"$WORK/h6b-f.out" 2>"$WORK/h6b-f.err" ); then
  ok "--force removes fresh uncommitted install"
else
  bad "--force failed on uncommitted install: $(cat "$WORK/h6b-f.err")"
fi
check "--force removed untracked files and self-deleted" \
  bash -c "test ! -e '$H6B/.claude' && test ! -e '$H6B/.sinan/bin'"

# core.ignorecase=true case-colliding untracked files refuse in default & --purge
if fs_is_case_sensitive "$WORK/case-probe-def"; then
  H6IC_DEF="$WORK/h6-ignorecase-def"
  make_host "$H6IC_DEF" plain
  (
    cd "$H6IC_DEF" || exit 1
    git mv .sinan/version .sinan/VERSION || exit 1
    git commit -qm "track uppercase VERSION" || exit 1
    git config core.ignorecase true || exit 1
    printf 'untracked lowercase version\n' > .sinan/version
  ) || exit 1
  if [[ -f "$H6IC_DEF/.sinan/VERSION" && -f "$H6IC_DEF/.sinan/version" ]] \
      && ! [[ "$H6IC_DEF/.sinan/VERSION" -ef "$H6IC_DEF/.sinan/version" ]]; then
    host_snapshot "$H6IC_DEF" >"$WORK/h6ic-def.before"
    rc=0
    ( cd "$H6IC_DEF" && .sinan/bin/sinan-uninstall >"$WORK/h6ic-def.out" 2>"$WORK/h6ic-def.err" ) || rc=$?
    check "core.ignorecase=true default mode refuses case-colliding untracked .sinan/version" test "$rc" -eq 1
    check "core.ignorecase=true default refusal names .sinan/version as (untracked)" \
      grep -qE '\.sinan/version.*\(untracked\)' "$WORK/h6ic-def.err"
    check_snapshot_unchanged "core.ignorecase=true default refusal leaves full fixture unchanged" "$H6IC_DEF" "$WORK/h6ic-def.before"
  else
    skip "case-insensitive filesystem cannot hold distinct .sinan/VERSION and .sinan/version"
  fi
else
  skip "case-insensitive filesystem cannot hold distinct .sinan/VERSION and .sinan/version"
fi

if fs_is_case_sensitive "$WORK/case-probe-purge"; then
  H6IC_PURGE="$WORK/h6-ignorecase-purge"
  make_host "$H6IC_PURGE" plain
  (
    cd "$H6IC_PURGE" || exit 1
    git config core.ignorecase true || exit 1
    printf '# untracked uppercase bindings\n' > .sinan/BINDINGS.md
  ) || exit 1
  if [[ -f "$H6IC_PURGE/.sinan/bindings.md" && -f "$H6IC_PURGE/.sinan/BINDINGS.md" ]] \
      && ! [[ "$H6IC_PURGE/.sinan/bindings.md" -ef "$H6IC_PURGE/.sinan/BINDINGS.md" ]]; then
    host_snapshot "$H6IC_PURGE" >"$WORK/h6ic-p.before"
    rc=0
    ( cd "$H6IC_PURGE" && .sinan/bin/sinan-uninstall --purge >"$WORK/h6ic-p.out" 2>"$WORK/h6ic-p.err" ) || rc=$?
    check "core.ignorecase=true --purge refuses case-colliding untracked .sinan/BINDINGS.md" test "$rc" -eq 1
    check "core.ignorecase=true --purge refusal names .sinan/BINDINGS.md as (untracked)" \
      grep -qE '\.sinan/BINDINGS\.md.*\(untracked\)' "$WORK/h6ic-p.err"
    check_snapshot_unchanged "core.ignorecase=true --purge refusal leaves full fixture unchanged" "$H6IC_PURGE" "$WORK/h6ic-p.before"
    if ( cd "$H6IC_PURGE" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h6ic-pf.out" 2>"$WORK/h6ic-pf.err" ); then
      ok "core.ignorecase=true --purge --force succeeds"
    else
      bad "core.ignorecase=true --purge --force failed: $(cat "$WORK/h6ic-pf.err")"
    fi
    check "core.ignorecase=true --purge --force removed .sinan/" test ! -e "$H6IC_PURGE/.sinan"
  else
    skip "case-insensitive filesystem cannot hold distinct .sinan/bindings.md and .sinan/BINDINGS.md"
  fi
else
  skip "case-insensitive filesystem cannot hold distinct .sinan/bindings.md and .sinan/BINDINGS.md"
fi

# Untracked FIFO under .sinan/runs/ refuses --purge without --force
H6FIFO="$WORK/h6-fifo"
make_host "$H6FIFO" plain
mkdir -p "$H6FIFO/.sinan/runs" || exit 1
if mkfifo "$H6FIFO/.sinan/runs/live.pipe" 2>/dev/null; then
  host_snapshot "$H6FIFO" >"$WORK/h6fifo.before"
  rc=0
  ( cd "$H6FIFO" && .sinan/bin/sinan-uninstall --purge >"$WORK/h6fifo.out" 2>"$WORK/h6fifo.err" ) || rc=$?
  check "untracked FIFO under .sinan/runs/ refuses --purge with exit 1" test "$rc" -eq 1
  check "untracked FIFO refusal names file as (untracked)" \
    grep -qE '\.sinan/runs/live\.pipe.*\(untracked\)' "$WORK/h6fifo.err"
  check_snapshot_unchanged "untracked FIFO refusal leaves full fixture unchanged" "$H6FIFO" "$WORK/h6fifo.before"
else
  skip "mkfifo unavailable in this environment"
fi

# --- 7. Host state dirtiness & multi-batch (>200 files) --purge refusal -------
H7="$WORK/h7"
make_host "$H7" with-host-extras
printf '\n# uncommitted binding change\n' >> "$H7/.sinan/bindings.md"
printf '# untracked todo\n' > "$H7/.sinan/todo/20261217-untracked.md"
host_snapshot "$H7" >"$WORK/h7.before"

rc=0
( cd "$H7" && .sinan/bin/sinan-uninstall --purge >"$WORK/h7-p.out" 2>"$WORK/h7-p.err" ) || rc=$?
check "--purge refuses when .sinan/ host state is modified/untracked" test "$rc" -eq 1
check "--purge refusal names dirty .sinan/ host state" \
  bash -c "grep -q '\.sinan/bindings\.md' '$WORK/h7-p.err' && grep -q '\.sinan/todo/20261217-untracked\.md' '$WORK/h7-p.err'"
check_snapshot_unchanged "--purge refusal leaves full fixture unchanged" "$H7" "$WORK/h7.before"

# Default mode does NOT touch .sinan/bindings.md or .sinan/todo/, so it succeeds
if ( cd "$H7" && .sinan/bin/sinan-uninstall >"$WORK/h7-def.out" 2>"$WORK/h7-def.err" ); then
  ok "dirty .sinan/ host state does not block default uninstall"
else
  bad "default uninstall blocked by host state: $(cat "$WORK/h7-def.err")"
fi
check "dirty .sinan/ host state preserved after default uninstall" \
  bash -c "test -f '$H7/.sinan/bindings.md' && test -f '$H7/.sinan/todo/20261217-untracked.md'"

# --purge --force removes remaining dirty .sinan/ host state
if "$UNINSTALL" --repo "$H7" --purge --force >"$WORK/h7-pf.out" 2>"$WORK/h7-pf.err"; then
  ok "--purge --force removes remaining dirty .sinan/ host state"
else
  bad "--purge --force failed: $(cat "$WORK/h7-pf.err")"
fi
check "--purge --force removed .sinan/ completely" test ! -e "$H7/.sinan"

# Multi-batch (>200 files) --purge refusal: sole modified file sits past index 200
H7B="$WORK/h7-batch"
make_host "$H7B" plain
mkdir -p "$H7B/.sinan/runs" || exit 1
python3 -B - "$H7B/.sinan/runs" <<'PY'
import pathlib, sys
d = pathlib.Path(sys.argv[1])
for i in range(1, 231):
    (d / f"batch-{i:03d}.md").write_text(f"run {i}\n", encoding="utf-8")
PY
( cd "$H7B" && git add -A && git commit -qm "seed 230 run files" )
printf 'local edit\n' >> "$H7B/.sinan/runs/batch-230.md"
host_snapshot "$H7B" >"$WORK/h7b.before"
rc=0
( cd "$H7B" && .sinan/bin/sinan-uninstall --purge >"$WORK/h7b.out" 2>"$WORK/h7b.err" ) || rc=$?
check "multi-batch (>200 files) --purge refuses when sole dirty file is past index 200" test "$rc" -eq 1
check "multi-batch refusal names .sinan/runs/batch-230.md" \
  grep -qE '\.sinan/runs/batch-230\.md.*\(modified\)' "$WORK/h7b.err"
check_snapshot_unchanged "multi-batch refusal leaves full fixture unchanged" "$H7B" "$WORK/h7b.before"

# Multi-batch (>200 files) --purge refusal when sole dirty file is in the FIRST batch
git -C "$H7B" checkout -- .sinan/runs/batch-230.md
printf '\n<!-- first-batch dirty -->\n' >> "$H7B/.agents/agents/sinan-agent-builder/agent.md"
host_snapshot "$H7B" >"$WORK/h7b-first.before"
rc=0
( cd "$H7B" && .sinan/bin/sinan-uninstall --purge >"$WORK/h7b-first.out" 2>"$WORK/h7b-first.err" ) || rc=$?
check "multi-batch (>200 files) --purge refuses when sole dirty file is in first batch" test "$rc" -eq 1
check "multi-batch first-batch refusal names .agents/agents/sinan-agent-builder/agent.md" \
  grep -qE '\.agents/agents/sinan-agent-builder/agent\.md.*\(modified\)' "$WORK/h7b-first.err"
check_snapshot_unchanged "multi-batch first-batch refusal leaves full fixture unchanged" "$H7B" "$WORK/h7b-first.before"

# --- 8. Ignored files and .sinan/version obey uniform git-safety rules --------
H8="$WORK/h8"
mkdir -p "$H8" || exit 1
(
  cd "$H8" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && printf '.sinan/version\n' > .gitignore \
    && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H8" >/dev/null 2>&1
( cd "$H8" && git add -A && git commit -qm "install with ignored stamp" )
printf 'local note\n' >> "$H8/.sinan/version"
host_snapshot "$H8" >"$WORK/h8.before"
rc=0
( cd "$H8" && .sinan/bin/sinan-uninstall >"$WORK/h8.out" 2>"$WORK/h8.err" ) || rc=$?
check "ignored .sinan/version refuses without --force" test "$rc" -eq 1
check "ignored .sinan/version refusal names file as (ignored)" \
  grep -qE '\.sinan/version.*\(ignored\)' "$WORK/h8.err"
check_snapshot_unchanged "ignored .sinan/version refusal leaves full fixture unchanged" "$H8" "$WORK/h8.before"
if ( cd "$H8" && .sinan/bin/sinan-uninstall --force >"$WORK/h8f.out" 2>"$WORK/h8f.err" ); then
  ok "--force removes ignored .sinan/version"
else
  bad "--force failed on ignored .sinan/version: $(cat "$WORK/h8f.err")"
fi
check "--force removed ignored .sinan/version" test ! -e "$H8/.sinan/version"

# Tracked modified .sinan/version refuses
H8V="$WORK/h8-ver-mod"
make_host "$H8V" plain
printf 'edited-version\n' >> "$H8V/.sinan/version"
host_snapshot "$H8V" >"$WORK/h8v.before"
rc=0
( cd "$H8V" && .sinan/bin/sinan-uninstall >"$WORK/h8v.out" 2>"$WORK/h8v.err" ) || rc=$?
check "tracked modified .sinan/version refuses with exit 1" test "$rc" -eq 1
check "tracked modified .sinan/version named as (modified)" \
  grep -qE '\.sinan/version.*\(modified\)' "$WORK/h8v.err"
check_snapshot_unchanged "tracked modified .sinan/version refusal leaves full fixture unchanged" "$H8V" "$WORK/h8v.before"

# Ignored non-version file refuses
H8B="$WORK/h8b"
make_host "$H8B" plain
(
  cd "$H8B" || exit 1
  git rm -q --cached .claude/skills/sinan-config/SKILL.md || exit 1
  printf '.claude/skills/sinan-config/SKILL.md\n' >> .gitignore
  git add .gitignore && git commit -qm "ignore one skill"
) || exit 1
host_snapshot "$H8B" >"$WORK/h8b.before"
rc=0
( cd "$H8B" && .sinan/bin/sinan-uninstall >"$WORK/h8b.out" 2>"$WORK/h8b.err" ) || rc=$?
check "ignored non-version file refuses with exit 1" test "$rc" -eq 1
check "ignored refusal names file as (ignored)" \
  grep -qE '\.claude/skills/sinan-config/SKILL\.md.*\(ignored\)' "$WORK/h8b.err"
check_snapshot_unchanged "ignored non-version refusal leaves full fixture unchanged" "$H8B" "$WORK/h8b.before"

# --- 9. --skip-worktree and --assume-unchanged Git index flags ----------------
H9S="$WORK/h9-skip"
make_host "$H9S" plain
git -C "$H9S" update-index --skip-worktree .claude/skills/sinan-run/SKILL.md
printf '\n<!-- skip-worktree edit -->\n' >> "$H9S/.claude/skills/sinan-run/SKILL.md"
host_snapshot "$H9S" >"$WORK/h9s.before"
rc=0
( cd "$H9S" && .sinan/bin/sinan-uninstall >"$WORK/h9s.out" 2>"$WORK/h9s.err" ) || rc=$?
check "--skip-worktree edited file refuses with exit 1" test "$rc" -eq 1
check "--skip-worktree refusal names file and reason" \
  grep -qE '\.claude/skills/sinan-run/SKILL\.md.*\(skip-worktree\)' "$WORK/h9s.err"
check "--skip-worktree refusal notes hidden git status state and clear command" \
  bash -c "grep -q 'git status' '$WORK/h9s.err' && grep -qF '\`git update-index --no-skip-worktree -- <path>\`' '$WORK/h9s.err'"
check_snapshot_unchanged "--skip-worktree refusal leaves full fixture unchanged" "$H9S" "$WORK/h9s.before"
if ( cd "$H9S" && .sinan/bin/sinan-uninstall --force >"$WORK/h9sf.out" 2>"$WORK/h9sf.err" ); then
  ok "--force overrides --skip-worktree refusal"
else
  bad "--force failed on --skip-worktree: $(cat "$WORK/h9sf.err")"
fi
check "--force removed --skip-worktree file and self-deleted" \
  bash -c "test ! -e '$H9S/.claude/skills/sinan-run/SKILL.md' && test ! -e '$H9S/.sinan/bin/sinan-uninstall'"
check "--force completion notes clearing --no-skip-worktree before git add/commit" \
  bash -c "grep -qF '\`git update-index --no-skip-worktree -- <path>\`' '$WORK/h9sf.out' && grep -q 'git add' '$WORK/h9sf.out'"

H9A="$WORK/h9-assume"
make_host "$H9A" plain
git -C "$H9A" update-index --assume-unchanged .claude/skills/sinan-config/SKILL.md
printf '\n<!-- assume-unchanged edit -->\n' >> "$H9A/.claude/skills/sinan-config/SKILL.md"
host_snapshot "$H9A" >"$WORK/h9a.before"
rc=0
( cd "$H9A" && .sinan/bin/sinan-uninstall >"$WORK/h9a.out" 2>"$WORK/h9a.err" ) || rc=$?
check "--assume-unchanged edited file refuses with exit 1" test "$rc" -eq 1
check "--assume-unchanged refusal names file and reason" \
  grep -qE '\.claude/skills/sinan-config/SKILL\.md.*\(assume-unchanged\)' "$WORK/h9a.err"
check "--assume-unchanged refusal notes hidden git status state and clear command" \
  bash -c "grep -q 'git status' '$WORK/h9a.err' && grep -qF '\`git update-index --no-assume-unchanged -- <path>\`' '$WORK/h9a.err'"
check_snapshot_unchanged "--assume-unchanged refusal leaves full fixture unchanged" "$H9A" "$WORK/h9a.before"
if ( cd "$H9A" && .sinan/bin/sinan-uninstall --force >"$WORK/h9af.out" 2>"$WORK/h9af.err" ); then
  ok "--force overrides --assume-unchanged refusal"
else
  bad "--force failed on --assume-unchanged: $(cat "$WORK/h9af.err")"
fi
check "--force removed --assume-unchanged file and self-deleted" \
  bash -c "test ! -e '$H9A/.claude/skills/sinan-config/SKILL.md' && test ! -e '$H9A/.sinan/bin/sinan-uninstall'"
check "--force completion notes clearing --no-assume-unchanged before git add/commit" \
  bash -c "grep -qF '\`git update-index --no-assume-unchanged -- <path>\`' '$WORK/h9af.out' && grep -q 'git add' '$WORK/h9af.out'"

# Single file carrying BOTH --skip-worktree AND --assume-unchanged (`s` in git ls-files -v)
H9B="$WORK/h9-both-same-file"
make_host "$H9B" plain
git -C "$H9B" update-index --skip-worktree .claude/skills/sinan-run/SKILL.md
git -C "$H9B" update-index --assume-unchanged .claude/skills/sinan-run/SKILL.md
printf '\n<!-- combined s-flag edit -->\n' >> "$H9B/.claude/skills/sinan-run/SKILL.md"
host_snapshot "$H9B" >"$WORK/h9b.before"
rc=0
( cd "$H9B" && .sinan/bin/sinan-uninstall >"$WORK/h9b.out" 2>"$WORK/h9b.err" ) || rc=$?
check "combined --skip-worktree + --assume-unchanged (s) refuses with exit 1" test "$rc" -eq 1
check "combined (s) refusal classifies file with both skip-worktree and assume-unchanged" \
  grep -qE '\.claude/skills/sinan-run/SKILL\.md.*\(skip-worktree, assume-unchanged\)' "$WORK/h9b.err"
check "combined (s) refusal prints two separate executable git update-index commands (no /)" \
  bash -c "grep -qF '\`git update-index --no-skip-worktree -- <path>\`' '$WORK/h9b.err' && grep -qF '\`git update-index --no-assume-unchanged -- <path>\`' '$WORK/h9b.err' && ! grep -q -- '--no-skip-worktree / --no-assume-unchanged' '$WORK/h9b.err'"
check_snapshot_unchanged "combined (s) refusal leaves full fixture unchanged" "$H9B" "$WORK/h9b.before"
if ( cd "$H9B" && .sinan/bin/sinan-uninstall --force >"$WORK/h9bf.out" 2>"$WORK/h9bf.err" ); then
  ok "--force overrides combined (s) refusal"
else
  bad "--force failed on combined (s) file: $(cat "$WORK/h9bf.err")"
fi
check "--force removed combined (s) file and self-deleted" \
  bash -c "test ! -e '$H9B/.claude/skills/sinan-run/SKILL.md' && test ! -e '$H9B/.sinan/bin/sinan-uninstall'"
check "combined (s) --force prints two separate executable git update-index commands (no /)" \
  bash -c "grep -qF '\`git update-index --no-skip-worktree -- <path>\`' '$WORK/h9bf.out' && grep -qF '\`git update-index --no-assume-unchanged -- <path>\`' '$WORK/h9bf.out' && ! grep -q -- '--no-skip-worktree / --no-assume-unchanged' '$WORK/h9bf.out'"
# Executing the exact printed clear commands must clear both flags so git add -A stages deletion
if python3 -B - "$H9B" "$WORK/h9bf.out" ".claude/skills/sinan-run/SKILL.md" <<'PY'
import re, shlex, subprocess, sys
repo, out_file, target = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(out_file, encoding="utf-8").read()
cmds = re.findall(r"`(git update-index [^`]+)`", text)
if len(cmds) != 2:
    raise SystemExit(f"expected 2 executable commands, got {cmds!r}")
for raw in cmds:
    argv = [target if tok == "<path>" else tok for tok in shlex.split(raw)]
    subprocess.run(argv, cwd=repo, check=True)
ls = subprocess.run(
    ["git", "ls-files", "-v", "--", target],
    cwd=repo, capture_output=True, text=True, check=True,
).stdout.strip()
if not ls.startswith("H "):
    raise SystemExit(f"expected cleared normal H tag, got {ls!r}")
subprocess.run(["git", "add", "-A"], cwd=repo, check=True)
st = subprocess.run(
    ["git", "status", "--porcelain", "--", target],
    cwd=repo, capture_output=True, text=True, check=True,
).stdout.splitlines()
if st != [f"D  {target}"]:
    raise SystemExit(f"expected staged deletion, got {st!r}")
PY
then
  ok "printed commands for combined (s) file execute cleanly and let git add -A stage deletion"
else
  bad "printed commands for combined (s) file did not clear both flags cleanly"
fi

# Both index flags across separate files under --purge on host state
H9P="$WORK/h9-purge-flags"
make_host "$H9P" with-host-extras
git -C "$H9P" update-index --skip-worktree .sinan/bindings.md
git -C "$H9P" update-index --assume-unchanged .sinan/todo/20261217-host-item.md
printf '\n# local binding\n' >> "$H9P/.sinan/bindings.md"
printf '\n# local todo\n' >> "$H9P/.sinan/todo/20261217-host-item.md"
host_snapshot "$H9P" >"$WORK/h9p.before"
rc=0
( cd "$H9P" && .sinan/bin/sinan-uninstall --purge >"$WORK/h9p.out" 2>"$WORK/h9p.err" ) || rc=$?
check "--purge refuses on --skip-worktree and --assume-unchanged host state" test "$rc" -eq 1
check "--purge refusal names skip-worktree and assume-unchanged files" \
  bash -c "grep -qE '\.sinan/bindings\.md.*\(skip-worktree\)' '$WORK/h9p.err' && grep -qE '\.sinan/todo/20261217-host-item\.md.*\(assume-unchanged\)' '$WORK/h9p.err'"
check "--purge refusal prints two separate executable git update-index commands (no /)" \
  bash -c "grep -qF '\`git update-index --no-skip-worktree -- <path>\`' '$WORK/h9p.err' && grep -qF '\`git update-index --no-assume-unchanged -- <path>\`' '$WORK/h9p.err' && ! grep -q -- '--no-skip-worktree / --no-assume-unchanged' '$WORK/h9p.err'"
check_snapshot_unchanged "--purge index-flag refusal leaves full fixture unchanged" "$H9P" "$WORK/h9p.before"
if ( cd "$H9P" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h9pf.out" 2>"$WORK/h9pf.err" ); then
  ok "--purge --force overrides index-flag refusal"
else
  bad "--purge --force failed on index-flag host state: $(cat "$WORK/h9pf.err")"
fi
check "--purge --force removed both flagged host-state files and .sinan/" \
  bash -c "test ! -e '$H9P/.sinan/bindings.md' && test ! -e '$H9P/.sinan/todo/20261217-host-item.md' && test ! -e '$H9P/.sinan'"
check "--purge --force completion prints two separate executable git update-index commands (no /)" \
  bash -c "grep -qF '\`git update-index --no-skip-worktree -- <path>\`' '$WORK/h9pf.out' && grep -qF '\`git update-index --no-assume-unchanged -- <path>\`' '$WORK/h9pf.out' && ! grep -q -- '--no-skip-worktree / --no-assume-unchanged' '$WORK/h9pf.out'"
if python3 -B - "$H9P" "$WORK/h9pf.out" ".sinan/bindings.md" ".sinan/todo/20261217-host-item.md" <<'PY'
import re, shlex, subprocess, sys
repo, out_file, skip_target, assume_target = sys.argv[1:5]
text = open(out_file, encoding="utf-8").read()
cmds = re.findall(r"`(git update-index [^`]+)`", text)
if len(cmds) != 2:
    raise SystemExit(f"expected 2 executable commands, got {cmds!r}")
for raw in cmds:
    target = skip_target if "--no-skip-worktree" in raw else assume_target
    argv = [target if tok == "<path>" else tok for tok in shlex.split(raw)]
    subprocess.run(argv, cwd=repo, check=True)
subprocess.run(["git", "add", "-A"], cwd=repo, check=True)
for target in (skip_target, assume_target):
    st = subprocess.run(
        ["git", "status", "--porcelain", "--", target],
        cwd=repo, capture_output=True, text=True, check=True,
    ).stdout.splitlines()
    if st != [f"D  {target}"]:
        raise SystemExit(f"expected staged deletion for {target}, got {st!r}")
PY
then
  ok "printed commands for separate-file index flags execute cleanly and stage both deletions"
else
  bad "printed commands for separate-file index flags failed to clear flags cleanly"
fi

# --- 10. Linked worktree warning (including prunable & refusal exits) ---------
H10="$WORK/h10"
WT10="$WORK/h10-wt"
make_host "$H10" plain
git -C "$H10" worktree add -q -b feat/wt "$WT10"

host_snapshot "$H10" >"$WORK/h10-dry.before"
host_snapshot "$WT10" >"$WORK/wt10-dry.before"
if ( cd "$H10" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h10-dry.out" 2>"$WORK/h10-dry.err" ); then
  ok "--dry-run with linked worktree exits 0"
else
  bad "--dry-run with linked worktree failed: $(cat "$WORK/h10-dry.err")"
fi
check "linked worktree warning emitted on stderr during --dry-run" \
  bash -c "grep -q 'linked worktree' '$WORK/h10-dry.err' && grep -q 'h10-wt' '$WORK/h10-dry.err'"
check_snapshot_unchanged "linked worktree --dry-run leaves primary checkout untouched" "$H10" "$WORK/h10-dry.before"
check_snapshot_unchanged "linked worktree --dry-run leaves linked worktree untouched" "$WT10" "$WORK/wt10-dry.before"

# Linked worktree + git-safety refusal still emits warning on both real and --dry-run
printf '\n<!-- dirty -->\n' >> "$H10/.claude/skills/sinan-run/SKILL.md"
host_snapshot "$H10" >"$WORK/h10-dirty.before"
rc=0
( cd "$H10" && .sinan/bin/sinan-uninstall >"$WORK/h10-ref.out" 2>"$WORK/h10-ref.err" ) || rc=$?
check "dirty host with linked worktree refuses with exit 1" test "$rc" -eq 1
check "linked worktree warning emitted before git-safety refusal" \
  bash -c "grep -q 'linked worktree' '$WORK/h10-ref.err' && grep -q 'h10-wt' '$WORK/h10-ref.err'"
check_snapshot_unchanged "linked worktree refusal leaves full fixture unchanged" "$H10" "$WORK/h10-dirty.before"

rc=0
( cd "$H10" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h10-dryref.out" 2>"$WORK/h10-dryref.err" ) || rc=$?
check "--dry-run dirty refusal with linked worktree exits 1" test "$rc" -eq 1
check "linked worktree warning emitted before --dry-run refusal" \
  bash -c "grep -q 'linked worktree' '$WORK/h10-dryref.err' && grep -q 'h10-wt' '$WORK/h10-dryref.err'"
check_snapshot_unchanged "--dry-run dirty refusal with linked worktree leaves full fixture unchanged" "$H10" "$WORK/h10-dirty.before"
git -C "$H10" checkout -- .claude/skills/sinan-run/SKILL.md

# Linked worktree + layout conflict still emits warning
rm "$H10/.sinan/version" && mkdir "$H10/.sinan/version"
host_snapshot "$H10" >"$WORK/h10-lay.before"
rc=0
( cd "$H10" && .sinan/bin/sinan-uninstall >"$WORK/h10-lay.out" 2>"$WORK/h10-lay.err" ) || rc=$?
check "layout conflict with linked worktree refuses with exit 1" test "$rc" -eq 1
check "linked worktree warning emitted before layout refusal" \
  bash -c "grep -q 'linked worktree' '$WORK/h10-lay.err' && grep -q 'h10-wt' '$WORK/h10-lay.err'"
check_snapshot_unchanged "linked worktree layout refusal leaves full fixture unchanged" "$H10" "$WORK/h10-lay.before"
rmdir "$H10/.sinan/version" && git -C "$H10" checkout -- .sinan/version

if ( cd "$H10" && .sinan/bin/sinan-uninstall >"$WORK/h10.out" 2>"$WORK/h10.err" ); then
  ok "uninstall with linked worktree succeeds"
else
  bad "uninstall with linked worktree failed: $(cat "$WORK/h10.err")"
fi
check "linked worktree warning emitted on stderr during real uninstall" \
  bash -c "grep -q 'linked worktree' '$WORK/h10.err' && grep -q 'h10-wt' '$WORK/h10.err'"
check "linked worktree's own checkout was not mutated" \
  test -f "$WT10/.sinan/bin/sinan-uninstall"

# Running from inside the linked worktree also warns (naming primary) and preserves snapshots
host_snapshot "$H10" >"$WORK/h10-after.before"
host_snapshot "$WT10" >"$WORK/wt10-run.before"
if ( cd "$WT10" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/wt10.out" 2>"$WORK/wt10.err" ); then
  grep -q 'linked worktree' "$WORK/wt10.err" && grep -q 'h10' "$WORK/wt10.err" \
    && ok "running from linked worktree warns about primary checkout" \
    || bad "linked worktree invocation missed warning: $(cat "$WORK/wt10.err")"
else
  bad "linked worktree dry-run failed: $(cat "$WORK/wt10.err")"
fi
check_snapshot_unchanged "running --dry-run from linked worktree leaves worktree untouched" "$WT10" "$WORK/wt10-run.before"
check_snapshot_unchanged "running --dry-run from linked worktree leaves primary untouched" "$H10" "$WORK/h10-after.before"

# Prunable linked worktree registration is annotated as (prunable), not active
H10P="$WORK/h10-prunable"
WT10P="$WORK/h10-prunable-wt"
make_host "$H10P" plain
git -C "$H10P" worktree add -q -b feat/stale "$WT10P"
rm -rf "$WT10P"
host_snapshot "$H10P" >"$WORK/h10p.before"
if ( cd "$H10P" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h10p.out" 2>"$WORK/h10p.err" ); then
  ok "--dry-run with prunable linked worktree exits 0"
else
  bad "--dry-run with prunable linked worktree failed: $(cat "$WORK/h10p.err")"
fi
check "prunable worktree warning avoids calling it active and annotates (prunable)" \
  bash -c "grep -q 'registered linked worktree' '$WORK/h10p.err' && ! grep -q 'are active' '$WORK/h10p.err' && grep -qE 'h10-prunable-wt.*\(prunable\)' '$WORK/h10p.err'"
check_snapshot_unchanged "prunable worktree --dry-run leaves fixture untouched" "$H10P" "$WORK/h10p.before"

# --- 11. Symlinks, layout safety, pruning, cycles, nested repos/worktrees -----
# 11a. Shared skills tree inside repo (.agents/skills -> ../.claude/skills)
H11A="$WORK/h11a"
mkdir -p "$H11A/.claude/skills" "$H11A/.agents" || exit 1
ln -s ../.claude/skills "$H11A/.agents/skills"
(
  cd "$H11A" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H11A" >/dev/null 2>&1
( cd "$H11A" || exit 1; git add -A && git commit -qm install ) || exit 1
if ( cd "$H11A" && .sinan/bin/sinan-uninstall >"$WORK/h11a.out" 2>"$WORK/h11a.err" ); then
  ok "shared symlinked skills tree (.agents/skills -> ../.claude/skills) uninstalls cleanly"
else
  bad "shared symlinked skills tree failed: $(cat "$WORK/h11a.err")"
fi
check "shared skills symlink itself preserved and still resolves (-L and -d)" \
  bash -c "test -L '$H11A/.agents/skills' && test -d '$H11A/.agents/skills' && test -d '$H11A/.claude/skills'"
check "shared skill files and sinan-* subdirs removed" test ! -e "$H11A/.claude/skills/sinan-run"
( cd "$H11A" || exit 1; git add -A && git commit -qm uninstall ) || exit 1
if bash "$SRC/install.sh" "$H11A" >"$WORK/h11a-reinstall.log" 2>&1; then
  ok "shared symlinked skills tree (.agents/skills -> ../.claude/skills) reinstalls cleanly"
else
  bad "reinstall after .agents/skills -> ../.claude/skills uninstall failed: $(cat "$WORK/h11a-reinstall.log")"
fi

# 11a2. Reverse shared skills tree (.claude/skills -> ../.agents/skills)
H11A2="$WORK/h11a2"
mkdir -p "$H11A2/.agents/skills" "$H11A2/.claude" || exit 1
ln -s ../.agents/skills "$H11A2/.claude/skills"
(
  cd "$H11A2" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H11A2" >/dev/null 2>&1
( cd "$H11A2" || exit 1; git add -A && git commit -qm install ) || exit 1
if ( cd "$H11A2" && .sinan/bin/sinan-uninstall >"$WORK/h11a2.out" 2>"$WORK/h11a2.err" ); then
  ok "reverse shared skills tree (.claude/skills -> ../.agents/skills) uninstalls cleanly"
else
  bad "reverse shared skills tree failed: $(cat "$WORK/h11a2.err")"
fi
check ".claude/skills -> ../.agents/skills target survives and symlink still resolves (-L and -d)" \
  bash -c "test -L '$H11A2/.claude/skills' && test -d '$H11A2/.claude/skills' && test -d '$H11A2/.agents/skills'"
check "sinan-* subdirs pruned inside .agents/skills" \
  bash -c "test ! -e '$H11A2/.agents/skills/sinan-run' && test ! -e '$H11A2/.agents/skills/sinan-config'"
( cd "$H11A2" || exit 1; git add -A && git commit -qm uninstall ) || exit 1
if bash "$SRC/install.sh" "$H11A2" >"$WORK/h11a2-reinstall.log" 2>&1; then
  ok "reverse shared skills tree (.claude/skills -> ../.agents/skills) reinstalls cleanly"
else
  bad "reinstall after .claude/skills -> ../.agents/skills uninstall failed: $(cat "$WORK/h11a2-reinstall.log")"
fi

# 11b. Leading symlink resolving outside repo is refused
H11B="$WORK/h11b"
OUTSIDE="$WORK/outside-skills"
mkdir -p "$OUTSIDE/sinan-run" "$H11B/.claude" || exit 1
echo secret > "$OUTSIDE/sinan-run/SKILL.md"
ln -s "$OUTSIDE" "$H11B/.claude/skills"
(
  cd "$H11B" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
host_snapshot "$H11B" >"$WORK/h11b.before"
rc=0
"$UNINSTALL" --repo "$H11B" --force >"$WORK/h11b.out" 2>"$WORK/h11b.err" || rc=$?
check "leading symlink outside repo refused with exit 1 even under --force" test "$rc" -eq 1
check "outside file untouched" test -f "$OUTSIDE/sinan-run/SKILL.md"
check_snapshot_unchanged "outside-symlink refusal leaves full fixture unchanged" "$H11B" "$WORK/h11b.before"

# 11c. Symlinked .sinan refused on --purge and --dry-run does not recommend --purge
H11C="$WORK/h11c"
make_host "$H11C" plain
mkdir -p "$H11C/external-sinan" || exit 1
mv "$H11C/.sinan"/* "$H11C/external-sinan/"
rmdir "$H11C/.sinan"
ln -s external-sinan "$H11C/.sinan"
( cd "$H11C" || exit 1; git add -A && git commit -qm "symlink sinan" ) || exit 1
host_snapshot "$H11C" >"$WORK/h11c.before"
if ( cd "$H11C" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h11c-dry.out" 2>"$WORK/h11c-dry.err" ); then
  ok "symlinked .sinan --dry-run exits 0"
else
  bad "symlinked .sinan --dry-run failed: $(cat "$WORK/h11c-dry.err")"
fi
check "symlinked .sinan --dry-run does not recommend --purge and notes symlink preservation" \
  bash -c "! grep -q -- '--purge' '$WORK/h11c-dry.out' && grep -q 'symlink' '$WORK/h11c-dry.out' && grep -q 'preserved' '$WORK/h11c-dry.out'"
check_snapshot_unchanged "symlinked .sinan --dry-run leaves full fixture unchanged" "$H11C" "$WORK/h11c.before"
rc=0
"$UNINSTALL" --repo "$H11C" --purge --force >"$WORK/h11c.out" 2>"$WORK/h11c.err" || rc=$?
check "symlinked .sinan refused on --purge" test "$rc" -eq 1
check_snapshot_unchanged "symlinked .sinan --purge refusal leaves full fixture unchanged" "$H11C" "$WORK/h11c.before"

# 11c2. Preserved runtime symlink targeting inside .sinan/ (.claude/skills -> ../.sinan/skills)
H11C2="$WORK/h11c2-runtime-into-sinan"
mkdir -p "$H11C2/.sinan/skills" "$H11C2/.claude" || exit 1
ln -s ../.sinan/skills "$H11C2/.claude/skills"
(
  cd "$H11C2" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H11C2" >/dev/null 2>&1
( cd "$H11C2" || exit 1; git add -A && git commit -qm install ) || exit 1
host_snapshot "$H11C2" >"$WORK/h11c2.before"
if ( cd "$H11C2" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h11c2-dry.out" 2>"$WORK/h11c2-dry.err" ); then
  ok ".claude/skills -> ../.sinan/skills --dry-run exits 0"
else
  bad ".claude/skills -> ../.sinan/skills --dry-run failed: $(cat "$WORK/h11c2-dry.err")"
fi
check ".claude/skills -> ../.sinan/skills --dry-run avoids recommending --purge" \
  bash -c "! grep -q -- '--purge' '$WORK/h11c2-dry.out' && grep -q '\.claude/skills' '$WORK/h11c2-dry.out'"
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills --dry-run leaves fixture unchanged" "$H11C2" "$WORK/h11c2.before"
rc=0
( cd "$H11C2" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11c2-p.out" 2>"$WORK/h11c2-p.err" ) || rc=$?
check ".claude/skills -> ../.sinan/skills refuses --purge with exit 1" test "$rc" -eq 1
check ".claude/skills -> ../.sinan/skills --purge refusal names symlink" \
  grep -q '\.claude/skills' "$WORK/h11c2-p.err"
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills --purge refusal leaves full fixture unchanged" "$H11C2" "$WORK/h11c2.before"
rc=0
( cd "$H11C2" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h11c2-pf.out" 2>"$WORK/h11c2-pf.err" ) || rc=$?
check ".claude/skills -> ../.sinan/skills refuses --purge --force with exit 1" test "$rc" -eq 1
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills --purge --force refusal leaves full fixture unchanged" "$H11C2" "$WORK/h11c2.before"
if ( cd "$H11C2" && .sinan/bin/sinan-uninstall >"$WORK/h11c2-def.out" 2>"$WORK/h11c2-def.err" ); then
  ok ".claude/skills -> ../.sinan/skills default uninstall succeeds"
else
  bad ".claude/skills -> ../.sinan/skills default uninstall failed: $(cat "$WORK/h11c2-def.err")"
fi
check ".claude/skills -> ../.sinan/skills default uninstall preserves symlink and .sinan/skills/ while removing sinan skills" \
  bash -c "test -L '$H11C2/.claude/skills' && test -d '$H11C2/.claude/skills' && test -d '$H11C2/.sinan/skills' && test ! -e '$H11C2/.sinan/skills/sinan-run' && test -f '$H11C2/.sinan/bindings.md'"
( cd "$H11C2" || exit 1; git add -A && git commit -qm uninstall ) || exit 1
host_snapshot "$H11C2" >"$WORK/h11c2-after.before"
rc=0
"$UNINSTALL" --repo "$H11C2" --purge --force >"$WORK/h11c2-postp.out" 2>"$WORK/h11c2-postp.err" || rc=$?
check ".claude/skills -> ../.sinan/skills still refuses --purge --force after default uninstall" test "$rc" -eq 1
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills post-uninstall --purge refusal leaves fixture unchanged" "$H11C2" "$WORK/h11c2-after.before"
if bash "$SRC/install.sh" "$H11C2" >"$WORK/h11c2-reinstall.log" 2>&1; then
  ok ".claude/skills -> ../.sinan/skills reinstalls cleanly after default uninstall"
else
  bad ".claude/skills -> ../.sinan/skills reinstall failed: $(cat "$WORK/h11c2-reinstall.log")"
fi

# 11c3. Preserved runtime symlink chaining through .sinan/ (.claude/skills -> ../.sinan/skills -> ../.agents/skills)
H11C3="$WORK/h11c3-claude-chain-sinan"
mkdir -p "$H11C3/.agents/skills" "$H11C3/.sinan" "$H11C3/.claude" || exit 1
ln -s ../.agents/skills "$H11C3/.sinan/skills"
ln -s ../.sinan/skills "$H11C3/.claude/skills"
(
  cd "$H11C3" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H11C3" >/dev/null 2>&1
( cd "$H11C3" || exit 1; git add -A && git commit -qm install ) || exit 1
host_snapshot "$H11C3" >"$WORK/h11c3.before"
if ( cd "$H11C3" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h11c3-dry.out" 2>"$WORK/h11c3-dry.err" ); then
  ok ".claude/skills -> ../.sinan/skills -> ../.agents/skills --dry-run exits 0"
else
  bad ".claude/skills -> ../.sinan/skills -> ../.agents/skills --dry-run failed: $(cat "$WORK/h11c3-dry.err")"
fi
check ".claude/skills -> ../.sinan/skills -> ../.agents/skills --dry-run avoids recommending --purge" \
  bash -c "! grep -q -- '--purge' '$WORK/h11c3-dry.out' && grep -q '\.claude/skills' '$WORK/h11c3-dry.out'"
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills -> ../.agents/skills --dry-run leaves fixture unchanged" "$H11C3" "$WORK/h11c3.before"
rc=0
( cd "$H11C3" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11c3-p.out" 2>"$WORK/h11c3-p.err" ) || rc=$?
check ".claude/skills -> ../.sinan/skills -> ../.agents/skills refuses --purge with exit 1" test "$rc" -eq 1
check ".claude/skills -> ../.sinan/skills -> ../.agents/skills --purge refusal names symlink" \
  grep -q '\.claude/skills' "$WORK/h11c3-p.err"
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills -> ../.agents/skills --purge refusal leaves full fixture unchanged" "$H11C3" "$WORK/h11c3.before"
rc=0
( cd "$H11C3" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h11c3-pf.out" 2>"$WORK/h11c3-pf.err" ) || rc=$?
check ".claude/skills -> ../.sinan/skills -> ../.agents/skills refuses --purge --force with exit 1" test "$rc" -eq 1
check_snapshot_unchanged ".claude/skills -> ../.sinan/skills -> ../.agents/skills --purge --force refusal leaves full fixture unchanged" "$H11C3" "$WORK/h11c3.before"
if ( cd "$H11C3" && .sinan/bin/sinan-uninstall >"$WORK/h11c3-def.out" 2>"$WORK/h11c3-def.err" ); then
  ok ".claude/skills -> ../.sinan/skills -> ../.agents/skills default uninstall succeeds"
else
  bad ".claude/skills -> ../.sinan/skills -> ../.agents/skills default uninstall failed: $(cat "$WORK/h11c3-def.err")"
fi
check ".claude/skills -> ../.sinan/skills -> ../.agents/skills default uninstall preserves symlink chain" \
  bash -c "test -L '$H11C3/.claude/skills' && test -d '$H11C3/.claude/skills' && test -L '$H11C3/.sinan/skills' && test -d '$H11C3/.agents/skills' && test ! -e '$H11C3/.agents/skills/sinan-run'"
( cd "$H11C3" || exit 1; git add -A && git commit -qm uninstall ) || exit 1
if bash "$SRC/install.sh" "$H11C3" >"$WORK/h11c3-reinstall.log" 2>&1; then
  ok ".claude/skills -> ../.sinan/skills -> ../.agents/skills reinstalls cleanly after default uninstall"
else
  bad ".claude/skills -> ../.sinan/skills -> ../.agents/skills reinstall failed: $(cat "$WORK/h11c3-reinstall.log")"
fi

# 11c4. Symmetric chain (.agents/skills -> ../.sinan/skills -> ../.claude/skills)
H11C4="$WORK/h11c4-agents-chain-sinan"
mkdir -p "$H11C4/.claude/skills" "$H11C4/.sinan" "$H11C4/.agents" || exit 1
ln -s ../.claude/skills "$H11C4/.sinan/skills"
ln -s ../.sinan/skills "$H11C4/.agents/skills"
(
  cd "$H11C4" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H11C4" >/dev/null 2>&1
( cd "$H11C4" || exit 1; git add -A && git commit -qm install ) || exit 1
host_snapshot "$H11C4" >"$WORK/h11c4.before"
if ( cd "$H11C4" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h11c4-dry.out" 2>"$WORK/h11c4-dry.err" ); then
  ok ".agents/skills -> ../.sinan/skills -> ../.claude/skills --dry-run exits 0"
else
  bad ".agents/skills -> ../.sinan/skills -> ../.claude/skills --dry-run failed: $(cat "$WORK/h11c4-dry.err")"
fi
check ".agents/skills -> ../.sinan/skills -> ../.claude/skills --dry-run avoids recommending --purge" \
  bash -c "! grep -q -- '--purge' '$WORK/h11c4-dry.out' && grep -q '\.agents/skills' '$WORK/h11c4-dry.out'"
check_snapshot_unchanged ".agents/skills -> ../.sinan/skills -> ../.claude/skills --dry-run leaves fixture unchanged" "$H11C4" "$WORK/h11c4.before"
rc=0
( cd "$H11C4" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11c4-p.out" 2>"$WORK/h11c4-p.err" ) || rc=$?
check ".agents/skills -> ../.sinan/skills -> ../.claude/skills refuses --purge with exit 1" test "$rc" -eq 1
check ".agents/skills -> ../.sinan/skills -> ../.claude/skills --purge refusal names symlink" \
  grep -q '\.agents/skills' "$WORK/h11c4-p.err"
check_snapshot_unchanged ".agents/skills -> ../.sinan/skills -> ../.claude/skills --purge refusal leaves full fixture unchanged" "$H11C4" "$WORK/h11c4.before"
rc=0
( cd "$H11C4" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h11c4-pf.out" 2>"$WORK/h11c4-pf.err" ) || rc=$?
check ".agents/skills -> ../.sinan/skills -> ../.claude/skills refuses --purge --force with exit 1" test "$rc" -eq 1
check_snapshot_unchanged ".agents/skills -> ../.sinan/skills -> ../.claude/skills --purge --force refusal leaves full fixture unchanged" "$H11C4" "$WORK/h11c4.before"
if ( cd "$H11C4" && .sinan/bin/sinan-uninstall >"$WORK/h11c4-def.out" 2>"$WORK/h11c4-def.err" ); then
  ok ".agents/skills -> ../.sinan/skills -> ../.claude/skills default uninstall succeeds"
else
  bad ".agents/skills -> ../.sinan/skills -> ../.claude/skills default uninstall failed: $(cat "$WORK/h11c4-def.err")"
fi
check ".agents/skills -> ../.sinan/skills -> ../.claude/skills default uninstall preserves symlink chain" \
  bash -c "test -L '$H11C4/.agents/skills' && test -d '$H11C4/.agents/skills' && test -L '$H11C4/.sinan/skills' && test -d '$H11C4/.claude/skills' && test ! -e '$H11C4/.claude/skills/sinan-run'"
( cd "$H11C4" || exit 1; git add -A && git commit -qm uninstall ) || exit 1
if bash "$SRC/install.sh" "$H11C4" >"$WORK/h11c4-reinstall.log" 2>&1; then
  ok ".agents/skills -> ../.sinan/skills -> ../.claude/skills reinstalls cleanly after default uninstall"
else
  bad ".agents/skills -> ../.sinan/skills -> ../.claude/skills reinstall failed: $(cat "$WORK/h11c4-reinstall.log")"
fi

# 11d. Gitlink / submodule at .claude refused
H11D="$WORK/h11d"
SUB="$WORK/sub-repo"
mkdir -p "$SUB" || exit 1
(
  cd "$SUB" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && mkdir -p skills/sinan-run && echo sub > skills/sinan-run/SKILL.md \
    && git add -A && git commit -qm sub
) || exit 1
sub_sha="$(git -C "$SUB" rev-parse HEAD)"
make_host "$H11D" plain
rm -rf "$H11D/.claude"
(
  cd "$H11D" || exit 1
  git rm -q -r .claude || exit 1
  git update-index --add --cacheinfo "160000,$sub_sha,.claude" || exit 1
  git commit -qm "claude gitlink"
) || exit 1
host_snapshot "$H11D" >"$WORK/h11d.before"
rc=0
( cd "$H11D" && .sinan/bin/sinan-uninstall --force >"$WORK/h11d.out" 2>"$WORK/h11d.err" ) || rc=$?
check "gitlink under planned root refused with exit 1" test "$rc" -eq 1
check_snapshot_unchanged "gitlink refusal leaves full fixture unchanged" "$H11D" "$WORK/h11d.before"

# 11e. Expected file replaced with a directory is refused
H11E="$WORK/h11e"
make_host "$H11E" plain
rm "$H11E/.sinan/version" && mkdir "$H11E/.sinan/version" && echo x > "$H11E/.sinan/version/file"
host_snapshot "$H11E" >"$WORK/h11e.before"
rc=0
( cd "$H11E" && .sinan/bin/sinan-uninstall --force >"$WORK/h11e.out" 2>"$WORK/h11e.err" ) || rc=$?
check "directory at file target refused with exit 1" test "$rc" -eq 1
check_snapshot_unchanged "directory-at-file refusal leaves full fixture unchanged" "$H11E" "$WORK/h11e.before"

# 11f. .claude -> . (root-link layout supported by install.sh)
H11F="$WORK/h11f-rootlink"
mkdir -p "$H11F/.agents" || exit 1
ln -s . "$H11F/.claude"
ln -s ../.claude/skills "$H11F/.agents/skills"
(
  cd "$H11F" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo host > README.md \
    && git add -A && git commit -qm "host with .claude -> ."
) || exit 1
bash "$SRC/install.sh" "$H11F" >/dev/null 2>&1
( cd "$H11F" || exit 1; git add -A && git commit -qm "install through .claude -> ." ) || exit 1
if ( cd "$H11F" && .sinan/bin/sinan-uninstall >"$WORK/h11f.out" 2>"$WORK/h11f.err" ); then
  ok ".claude -> . layout uninstalls cleanly"
else
  bad ".claude -> . layout failed: $(cat "$WORK/h11f.err")"
fi
check ".claude -> . symlink preserved and resolves" \
  bash -c "test -L '$H11F/.claude' && test -d '$H11F/.claude'"
check ".agents/skills symlink preserved and still resolves (-L and -d)" \
  bash -c "test -L '$H11F/.agents/skills' && test -d '$H11F/.agents/skills' && test -d '$H11F/skills'"
check "skills/sinan-* and unlinked agents/ removed while skills/ target stays valid" \
  bash -c "test ! -e '$H11F/skills/sinan-run' && test ! -e '$H11F/agents'"
check "repo root and host README.md preserved under .claude -> ." test -f "$H11F/README.md"

# 11f2. .sinan/bin -> .. (supported by install.sh) uninstalls cleanly while .sinan -> . is refused
H11F2="$WORK/h11f2-sinan-bin-root"
mkdir -p "$H11F2/.sinan" || exit 1
ln -s .. "$H11F2/.sinan/bin"
(
  cd "$H11F2" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo host > README.md \
    && git add -A && git commit -qm "host with .sinan/bin -> .."
) || exit 1
bash "$SRC/install.sh" "$H11F2" >/dev/null 2>&1
( cd "$H11F2" || exit 1; git add -A && git commit -qm "install through .sinan/bin -> .." ) || exit 1
if ( cd "$H11F2" && .sinan/bin/sinan-uninstall >"$WORK/h11f2.out" 2>"$WORK/h11f2.err" ); then
  ok ".sinan/bin -> .. layout uninstalls cleanly"
else
  bad ".sinan/bin -> .. layout failed: $(cat "$WORK/h11f2.err")"
fi
check ".sinan/bin -> .. symlink preserved" test -L "$H11F2/.sinan/bin"
check ".sinan/bin -> .. removed shipped scripts from repo root" \
  bash -c "test ! -e '$H11F2/sinan-uninstall' && test ! -e '$H11F2/sinan_defs.py' && test ! -e '$H11F2/sinan-agent-run'"
check ".sinan/bin -> .. preserved repo root, README.md, and .sinan/bindings.md" \
  bash -c "test -f '$H11F2/README.md' && test -f '$H11F2/.sinan/bindings.md'"

H11F3="$WORK/h11f3-sinan-root"
mkdir -p "$H11F3" || exit 1
ln -s . "$H11F3/.sinan"
(
  cd "$H11F3" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo host > README.md \
    && git add -A && git commit -qm "host with .sinan -> ."
) || exit 1
host_snapshot "$H11F3" >"$WORK/h11f3.before"
rc=0
"$UNINSTALL" --repo "$H11F3" --force >"$WORK/h11f3.out" 2>"$WORK/h11f3.err" || rc=$?
check ".sinan -> . still refuses with exit 1 even under --force" test "$rc" -eq 1
check_snapshot_unchanged ".sinan -> . refusal leaves full fixture unchanged" "$H11F3" "$WORK/h11f3.before"

# 11g. Redirected Sinan skill-dir symlink refused (does not delete host skill)
H11G="$WORK/h11g-skill-link"
make_host "$H11G" with-host-extras
rm -rf "$H11G/.claude/skills/sinan-config"
ln -s host-skill "$H11G/.claude/skills/sinan-config"
( cd "$H11G" && git add -A && git commit -qm "redirect sinan-config symlink" )
host_snapshot "$H11G" >"$WORK/h11g.before"
rc=0
( cd "$H11G" && .sinan/bin/sinan-uninstall >"$WORK/h11g.out" 2>"$WORK/h11g.err" ) || rc=$?
check "redirected skill-dir symlink refuses with exit 1" test "$rc" -eq 1
check_snapshot_unchanged "redirected skill-dir symlink leaves full fixture unchanged" "$H11G" "$WORK/h11g.before"
rc=0
( cd "$H11G" && .sinan/bin/sinan-uninstall --force >"$WORK/h11gf.out" 2>"$WORK/h11gf.err" ) || rc=$?
check "redirected skill-dir symlink still refuses under --force" test "$rc" -eq 1
check_snapshot_unchanged "redirected skill-dir symlink --force leaves host skill untouched" "$H11G" "$WORK/h11g.before"

# 11h. Pre-existing file symlink at shipped leaf path refused
H11H="$WORK/h11h-file-link"
make_host "$H11H" plain
mkdir -p "$H11H/shared" || exit 1
printf '# shared host doc\n' > "$H11H/shared/run.md"
rm "$H11H/.claude/skills/sinan-run/SKILL.md"
ln -s ../../../shared/run.md "$H11H/.claude/skills/sinan-run/SKILL.md"
( cd "$H11H" || exit 1; git add -A && git commit -qm "symlink shipped leaf" ) || exit 1
host_snapshot "$H11H" >"$WORK/h11h.before"
rc=0
( cd "$H11H" && .sinan/bin/sinan-uninstall --force >"$WORK/h11h.out" 2>"$WORK/h11h.err" ) || rc=$?
check "shipped leaf file symlink refuses with exit 1 even under --force" test "$rc" -eq 1
check_snapshot_unchanged "shipped leaf symlink refusal leaves full fixture unchanged" "$H11H" "$WORK/h11h.before"

# 11i. Partial install: already-empty sinan skill dir is pruned
H11I="$WORK/h11i-partial"
make_host "$H11I" plain
git -C "$H11I" rm -q .claude/skills/sinan-lessons/SKILL.md
git -C "$H11I" commit -qm "remove one skill file"
mkdir -p "$H11I/.claude/skills/sinan-lessons" || exit 1
if ( cd "$H11I" && .sinan/bin/sinan-uninstall >"$WORK/h11i.out" 2>"$WORK/h11i.err" ); then
  ok "partial-install uninstall succeeds"
else
  bad "partial-install uninstall failed: $(cat "$WORK/h11i.err")"
fi
check "empty partial-install .claude/skills/sinan-lessons/ and .claude/ pruned" \
  bash -c "test ! -e '$H11I/.claude/skills/sinan-lessons' && test ! -e '$H11I/.claude'"

# 11j. Symlinked container roots prune empty sinan dirs without pruning host ancestors
H11J="$WORK/h11j-symlink-prune"
mkdir -p "$H11J/tools/skills" "$H11J/config" "$H11J/tools/sinan" "$H11J/.agents" || exit 1
ln -s config "$H11J/.claude"
ln -s ../tools/skills "$H11J/.agents/skills"
ln -s tools/sinan "$H11J/.sinan"
(
  cd "$H11J" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md \
    && git add -A && git commit -qm "symlinked container roots"
) || exit 1
bash "$SRC/install.sh" "$H11J" >/dev/null 2>&1
( cd "$H11J" || exit 1; git add -A && git commit -qm "install into symlinked containers" ) || exit 1
host_snapshot "$H11J" >"$WORK/h11j.before"
if ( cd "$H11J" && .sinan/bin/sinan-uninstall --dry-run >"$WORK/h11j-dry.out" 2>"$WORK/h11j-dry.err" ); then
  ok "symlinked container roots --dry-run exits 0"
else
  bad "symlinked container roots --dry-run failed: $(cat "$WORK/h11j-dry.err")"
fi
h11j_last_two="$(grep '^would remove ' "$WORK/h11j-dry.out" | tail -n 2)"
h11j_expected_last_two="$(printf 'would remove tools/sinan/bin/sinan_defs.py\nwould remove tools/sinan/bin/sinan-uninstall')"
check "symlinked .sinan -> tools/sinan preview orders sinan_defs.py and sinan-uninstall last" \
  test "$h11j_last_two" = "$h11j_expected_last_two"
check_snapshot_unchanged "symlinked container roots --dry-run leaves fixture unchanged" "$H11J" "$WORK/h11j.before"
if ( cd "$H11J" && .sinan/bin/sinan-uninstall >"$WORK/h11j.out" 2>"$WORK/h11j.err" ); then
  ok "symlinked container roots uninstall cleanly"
else
  bad "symlinked container roots failed: $(cat "$WORK/h11j.err")"
fi
check "empty tools/skills/sinan-* pruned inside symlink target" \
  bash -c "test ! -e '$H11J/tools/skills/sinan-run' && test ! -e '$H11J/tools/skills/sinan-lessons'"
check "host ancestor tools/skills and tools preserved" \
  bash -c "test -d '$H11J/tools/skills' && test -d '$H11J/tools' && test -L '$H11J/.agents/skills'"
check "empty config/skills/sinan-*, config/skills, config/agents pruned" \
  bash -c "test ! -e '$H11J/config/skills' && test ! -e '$H11J/config/agents'"
check "host ancestor config and .claude -> config preserved" \
  bash -c "test -d '$H11J/config' && test -L '$H11J/.claude'"
check "empty tools/sinan/bin pruned while tools/sinan, bindings.md, and .sinan symlink preserved" \
  bash -c "test ! -e '$H11J/tools/sinan/bin' && test -d '$H11J/tools/sinan' && test -f '$H11J/tools/sinan/bindings.md' && test -L '$H11J/.sinan'"

# 11j2. Symlinked .sinan/bin -> ../tools ordered in self-deletion tail during --purge
H11J2="$WORK/h11j2-symlink-bin-purge"
mkdir -p "$H11J2/tools" "$H11J2/.sinan/todo" || exit 1
ln -s ../tools "$H11J2/.sinan/bin"
printf '# committed todo\n' > "$H11J2/.sinan/todo/item.md"
(
  cd "$H11J2" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md \
    && git add -A && git commit -qm "init with symlinked .sinan/bin"
) || exit 1
bash "$SRC/install.sh" "$H11J2" >/dev/null 2>&1
( cd "$H11J2" || exit 1; git add -A && git commit -qm "install into symlinked .sinan/bin" ) || exit 1
if ( cd "$H11J2" && .sinan/bin/sinan-uninstall --dry-run --purge >"$WORK/h11j2-dry.out" 2>"$WORK/h11j2-dry.err" ); then
  ok "symlinked .sinan/bin --dry-run --purge exits 0"
else
  bad "symlinked .sinan/bin --dry-run --purge failed: $(cat "$WORK/h11j2-dry.err")"
fi
h11j2_last_three="$(grep '^would remove ' "$WORK/h11j2-dry.out" | tail -n 3)"
h11j2_expected_last_three="$(printf 'would remove tools/sinan_defs.py\nwould remove tools/sinan-uninstall\nwould remove .sinan/bin')"
check "symlinked .sinan/bin --purge preview orders defs, uninstall, then .sinan/bin last" \
  test "$h11j2_last_three" = "$h11j2_expected_last_three"
chmod 555 "$H11J2/.sinan/todo"
if rm -f "$H11J2/.sinan/todo/item.md" 2>/dev/null; then
  chmod 755 "$H11J2/.sinan/todo"
  skip "chmod 555 on .sinan/todo does not block unlink here"
else
  rc=0
  ( cd "$H11J2" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11j2-int.out" 2>"$WORK/h11j2-int.err" ) || rc=$?
  chmod 755 "$H11J2/.sinan/todo"
  check "interrupted --purge with symlinked .sinan/bin exits 2" test "$rc" -eq 2
  check "interrupted --purge leaves .sinan/bin symlink and self-scripts reachable for retry" \
    bash -c "test -L '$H11J2/.sinan/bin' && test -f '$H11J2/tools/sinan_defs.py' && test -f '$H11J2/tools/sinan-uninstall'"
  if ( cd "$H11J2" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11j2-retry.out" 2>"$WORK/h11j2-retry.err" ); then
    ok "retry --purge via symlinked .sinan/bin succeeds after restoring permissions"
  else
    bad "retry --purge via symlinked .sinan/bin failed: $(cat "$WORK/h11j2-retry.err")"
  fi
  check "retry --purge removed .sinan/ and all shipped scripts in tools/ while preserving tools/" \
    bash -c "test ! -e '$H11J2/.sinan' && test -d '$H11J2/tools' && test ! -e '$H11J2/tools/sinan-uninstall' && test ! -e '$H11J2/tools/sinan-agent-run'"
fi

# 11j3. Chained intermediate symlink inside .sinan/ (.sinan/bin -> current/bin, .sinan/current -> ../tools)
H11J3="$WORK/h11j3-chained-sinan-links"
mkdir -p "$H11J3/tools/bin" "$H11J3/.sinan/todo" || exit 1
ln -s ../tools "$H11J3/.sinan/current"
ln -s current/bin "$H11J3/.sinan/bin"
printf '# committed todo\n' > "$H11J3/.sinan/todo/item.md"
(
  cd "$H11J3" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md \
    && git add -A && git commit -qm "init with chained .sinan/bin -> current/bin -> ../tools"
) || exit 1
bash "$SRC/install.sh" "$H11J3" >/dev/null 2>&1
( cd "$H11J3" || exit 1; git add -A && git commit -qm "install through chained .sinan links" ) || exit 1
if ( cd "$H11J3" && .sinan/bin/sinan-uninstall --dry-run --purge >"$WORK/h11j3-dry.out" 2>"$WORK/h11j3-dry.err" ); then
  ok "chained .sinan/bin -> current/bin --dry-run --purge exits 0"
else
  bad "chained .sinan/bin -> current/bin --dry-run --purge failed: $(cat "$WORK/h11j3-dry.err")"
fi
h11j3_last_four="$(grep '^would remove ' "$WORK/h11j3-dry.out" | tail -n 4)"
h11j3_expected_last_four="$(printf 'would remove tools/bin/sinan_defs.py\nwould remove tools/bin/sinan-uninstall\nwould remove .sinan/bin\nwould remove .sinan/current')"
check "chained .sinan/bin --purge orders defs, uninstall, .sinan/bin, and .sinan/current last" \
  test "$h11j3_last_four" = "$h11j3_expected_last_four"
chmod 555 "$H11J3/.sinan/todo"
if rm -f "$H11J3/.sinan/todo/item.md" 2>/dev/null; then
  chmod 755 "$H11J3/.sinan/todo"
  skip "chmod 555 on .sinan/todo does not block unlink here"
else
  rc=0
  ( cd "$H11J3" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11j3-int.out" 2>"$WORK/h11j3-int.err" ) || rc=$?
  chmod 755 "$H11J3/.sinan/todo"
  check "interrupted --purge with chained .sinan/bin -> current/bin exits 2" test "$rc" -eq 2
  check "interrupted --purge preserves both .sinan/bin and .sinan/current so uninstaller stays reachable" \
    bash -c "test -L '$H11J3/.sinan/bin' && test -L '$H11J3/.sinan/current' && test -f '$H11J3/.sinan/bin/sinan_defs.py' && test -f '$H11J3/.sinan/bin/sinan-uninstall'"
  if ( cd "$H11J3" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11j3-retry.out" 2>"$WORK/h11j3-retry.err" ); then
    ok "retry --purge via chained .sinan/bin -> current/bin succeeds after restoring permissions"
  else
    bad "retry --purge via chained .sinan/bin -> current/bin failed: $(cat "$WORK/h11j3-retry.err")"
  fi
  check "retry --purge removed .sinan/ and all shipped scripts in tools/bin/ while preserving tools/bin/" \
    bash -c "test ! -e '$H11J3/.sinan' && test -d '$H11J3/tools/bin' && test -z \"\$(ls -A '$H11J3/tools/bin')\""
fi

# 11k. Mutual symlink cycle exits 1 cleanly without Python traceback
H11K="$WORK/h11k-cycle"
mkdir -p "$H11K/.claude" "$H11K/.agents" || exit 1
ln -s ../.claude/skills "$H11K/.agents/skills"
ln -s ../.agents/skills "$H11K/.claude/skills"
(
  cd "$H11K" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm "symlink cycle"
) || exit 1
host_snapshot "$H11K" >"$WORK/h11k.before"
rc=0
"$UNINSTALL" --repo "$H11K" --force >"$WORK/h11k.out" 2>"$WORK/h11k.err" || rc=$?
check "mutual symlink cycle exits 1 cleanly" test "$rc" -eq 1
check "mutual symlink cycle reports cycle with zero Python traceback" \
  bash -c "grep -q 'symlink cycle' '$WORK/h11k.err' && ! grep -q 'Traceback' '$WORK/h11k.err'"
check_snapshot_unchanged "symlink cycle refusal leaves full fixture unchanged" "$H11K" "$WORK/h11k.before"

# 11l. Linked worktree nested under .sinan/worktrees/ refused on --purge & --force
H11L="$WORK/h11l-nested-wt"
make_host "$H11L" plain
mkdir -p "$H11L/.sinan/worktrees" || exit 1
git -C "$H11L" worktree add -q -b feat/nested "$H11L/.sinan/worktrees/nested"
printf 'unsaved worktree edit\n' >> "$H11L/.sinan/worktrees/nested/src/app.py"
host_snapshot "$H11L" >"$WORK/h11l.before"
rc=0
( cd "$H11L" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11l.out" 2>"$WORK/h11l.err" ) || rc=$?
check "nested linked worktree under .sinan/worktrees/ refuses --purge" test "$rc" -eq 1
check_snapshot_unchanged "nested worktree --purge refusal leaves full fixture unchanged" "$H11L" "$WORK/h11l.before"
rc=0
( cd "$H11L" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h11lf.out" 2>"$WORK/h11lf.err" ) || rc=$?
check "nested linked worktree under .sinan/worktrees/ refuses --purge --force" test "$rc" -eq 1
check_snapshot_unchanged "nested worktree --purge --force leaves worktree untouched" "$H11L" "$WORK/h11l.before"

# 11l2. Registry-only nested worktree (.git pointer removed while still registered)
rm -f "$H11L/.sinan/worktrees/nested/.git"
host_snapshot "$H11L" >"$WORK/h11l2.before"
rc=0
( cd "$H11L" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h11l2.out" 2>"$WORK/h11l2.err" ) || rc=$?
check "registry-only nested worktree (without .git file) refuses --purge --force" test "$rc" -eq 1
check_snapshot_unchanged "registry-only nested worktree refusal leaves full fixture unchanged" "$H11L" "$WORK/h11l2.before"

# 11m. Nested git repo under .sinan/runs/ refused on --purge & --purge --force
H11M="$WORK/h11m-nested-sinan"
make_host "$H11M" plain
mkdir -p "$H11M/.sinan/runs/nested-repo" || exit 1
(
  cd "$H11M/.sinan/runs/nested-repo" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo secret > notes.md && git add notes.md && git commit -qm init \
    && echo dirty >> notes.md
) || exit 1
host_snapshot "$H11M" >"$WORK/h11m.before"
rc=0
( cd "$H11M" && .sinan/bin/sinan-uninstall --purge >"$WORK/h11m.out" 2>"$WORK/h11m.err" ) || rc=$?
check "nested git repo under .sinan/ refuses --purge" test "$rc" -eq 1
check_snapshot_unchanged "nested git repo under .sinan/ leaves full fixture unchanged" "$H11M" "$WORK/h11m.before"
rc=0
( cd "$H11M" && .sinan/bin/sinan-uninstall --purge --force >"$WORK/h11mf.out" 2>"$WORK/h11mf.err" ) || rc=$?
check "nested git repo under .sinan/ refuses --purge --force" test "$rc" -eq 1
check_snapshot_unchanged "nested git repo under .sinan/ --force leaves full fixture unchanged" "$H11M" "$WORK/h11m.before"

# 11n. Nested git repo under .claude/skills/sinan-run/ refused on default & --force
H11N="$WORK/h11n-nested-skill"
make_host "$H11N" plain
(
  cd "$H11N/.claude/skills/sinan-run" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && git add -A && git commit -qm nested \
    && echo local >> SKILL.md
) || exit 1
host_snapshot "$H11N" >"$WORK/h11n.before"
rc=0
( cd "$H11N" && .sinan/bin/sinan-uninstall >"$WORK/h11n.out" 2>"$WORK/h11n.err" ) || rc=$?
check "nested git repo at .claude/skills/sinan-run/ refuses default uninstall" test "$rc" -eq 1
check_snapshot_unchanged "nested git repo in skill dir leaves full fixture unchanged" "$H11N" "$WORK/h11n.before"
rc=0
( cd "$H11N" && .sinan/bin/sinan-uninstall --force >"$WORK/h11nf.out" 2>"$WORK/h11nf.err" ) || rc=$?
check "nested git repo at .claude/skills/sinan-run/ refuses --force" test "$rc" -eq 1
check_snapshot_unchanged "nested git repo in skill dir --force leaves full fixture unchanged" "$H11N" "$WORK/h11n.before"

# 11o. Nested .git on physical ancestor of symlinked container (.claude/skills -> ../shared/skills)
H11O="$WORK/h11o-symlink-ancestor-git"
make_host "$H11O" plain
mkdir -p "$H11O/shared/skills/sinan-run" || exit 1
printf '# shared repo skill\n' > "$H11O/shared/skills/sinan-run/SKILL.md"
(
  cd "$H11O/shared" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && git add -A && git commit -qm "nested shared repo"
) || exit 1
rm -rf "$H11O/.claude/skills"
ln -s ../shared/skills "$H11O/.claude/skills"
host_snapshot "$H11O" >"$WORK/h11o.before"
rc=0
( cd "$H11O" && .sinan/bin/sinan-uninstall >"$WORK/h11o.out" 2>"$WORK/h11o.err" ) || rc=$?
check "nested .git on physical ancestor of symlinked container refuses default uninstall" test "$rc" -eq 1
check_snapshot_unchanged "nested .git ancestor refusal leaves full fixture unchanged" "$H11O" "$WORK/h11o.before"
rc=0
( cd "$H11O" && .sinan/bin/sinan-uninstall --force >"$WORK/h11of.out" 2>"$WORK/h11of.err" ) || rc=$?
check "nested .git on physical ancestor of symlinked container refuses --force" test "$rc" -eq 1
check_snapshot_unchanged "nested .git ancestor --force refusal leaves full fixture unchanged" "$H11O" "$WORK/h11o.before"

# --- 12. Non-UTF-8 locale (LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0) -------
# 12a. --purge with untracked UTF-8 filename under C locale
H12A="$WORK/h12a-utf8-purge"
make_host "$H12A" with-host-extras
PYTHONUTF8=1 python3 -B - "$H12A" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]) / ".sinan" / "todo" / "caf\u00e9.md"
p.write_text("# utf8 untracked todo\n", encoding="utf-8")
PY
host_snapshot "$H12A" >"$WORK/h12a.before"
rc=0
( cd "$H12A" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 .sinan/bin/sinan-uninstall --purge >"$WORK/h12a.out" 2>"$WORK/h12a.err" ) || rc=$?
check "LC_ALL=C PYTHONUTF8=0 --purge refuses untracked UTF-8 file without crashing" test "$rc" -eq 1
check "LC_ALL=C PYTHONUTF8=0 --purge produces zero Python traceback" \
  bash -c "! grep -q 'Traceback' '$WORK/h12a.err'"
check_snapshot_unchanged "LC_ALL=C --purge refusal leaves full fixture unchanged" "$H12A" "$WORK/h12a.before"
if ( cd "$H12A" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 .sinan/bin/sinan-uninstall --purge --force >"$WORK/h12af.out" 2>"$WORK/h12af.err" ); then
  ok "LC_ALL=C PYTHONUTF8=0 --purge --force removes UTF-8 file cleanly"
else
  bad "LC_ALL=C --purge --force failed: $(cat "$WORK/h12af.err")"
fi
check "LC_ALL=C --purge --force removed .sinan/ completely" test ! -e "$H12A/.sinan"

# 12b. Default mode with UTF-8 symlink target and edited SKILL.md under C locale
H12B="$WORK/h12b-utf8-default"
PYTHONUTF8=1 python3 -B - "$H12B" <<'PY'
import os, pathlib, sys
root = pathlib.Path(sys.argv[1])
target = root / "r\u00e9pertoire" / "skills"
target.mkdir(parents=True)
(root / ".claude").mkdir(parents=True)
(root / ".agents").mkdir(parents=True)
os.symlink("../r\u00e9pertoire/skills", root / ".claude" / "skills")
os.symlink("../r\u00e9pertoire/skills", root / ".agents" / "skills")
PY
(
  cd "$H12B" || exit 1
  git init -q && git config user.email a@b.c && git config user.name t \
    && echo hi > README.md && git add -A && git commit -qm init
) || exit 1
bash "$SRC/install.sh" "$H12B" >/dev/null 2>&1
( cd "$H12B" || exit 1; git add -A && git commit -qm install ) || exit 1
PYTHONUTF8=1 python3 -B - "$H12B" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]) / "r\u00e9pertoire" / "skills" / "sinan-run" / "SKILL.md"
with p.open("a", encoding="utf-8") as fh:
    fh.write("\n<!-- utf8 local edit -->\n")
PY
host_snapshot "$H12B" >"$WORK/h12b.before"
rc=0
( cd "$H12B" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 .sinan/bin/sinan-uninstall >"$WORK/h12b.out" 2>"$WORK/h12b.err" ) || rc=$?
check "LC_ALL=C PYTHONUTF8=0 default mode refuses modified file behind UTF-8 symlink" test "$rc" -eq 1
check "LC_ALL=C PYTHONUTF8=0 default mode produces zero Python traceback" \
  bash -c "! grep -q 'Traceback' '$WORK/h12b.err'"
check_snapshot_unchanged "LC_ALL=C default refusal leaves full fixture unchanged" "$H12B" "$WORK/h12b.before"

# 12c. Non-ASCII filename (café.md) with --assume-unchanged under C locale
H12C="$WORK/h12c-utf8-assume"
make_host "$H12C" with-host-extras
PYTHONUTF8=1 python3 -B - "$H12C" <<'PY'
import pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
rel = ".sinan/todo/caf\u00e9.md"
p = root / rel
p.write_text("# committed utf8 todo\n", encoding="utf-8")
subprocess.run(["git", "-C", str(root), "add", "--", rel], check=True)
subprocess.run(["git", "-C", str(root), "commit", "-qm", "add utf8 todo"], check=True)
subprocess.run(["git", "-C", str(root), "update-index", "--assume-unchanged", "--", rel], check=True)
with p.open("a", encoding="utf-8") as fh:
    fh.write("\n# hidden edit\n")
PY
host_snapshot "$H12C" >"$WORK/h12c.before"
rc=0
( cd "$H12C" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 .sinan/bin/sinan-uninstall --purge >"$WORK/h12c.out" 2>"$WORK/h12c.err" ) || rc=$?
check "LC_ALL=C PYTHONUTF8=0 --purge refuses non-ASCII --assume-unchanged file with exit 1" test "$rc" -eq 1
check "LC_ALL=C non-ASCII --assume-unchanged refusal names assume-unchanged and zero traceback" \
  bash -c "grep -q '(assume-unchanged)' '$WORK/h12c.err' && grep -q -- '--no-assume-unchanged' '$WORK/h12c.err' && ! grep -q 'Traceback' '$WORK/h12c.err'"
check_snapshot_unchanged "LC_ALL=C non-ASCII --assume-unchanged refusal leaves full fixture unchanged" "$H12C" "$WORK/h12c.before"
if ( cd "$H12C" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 .sinan/bin/sinan-uninstall --purge --force >"$WORK/h12cf.out" 2>"$WORK/h12cf.err" ); then
  ok "LC_ALL=C non-ASCII --assume-unchanged --purge --force succeeds"
else
  bad "LC_ALL=C non-ASCII --assume-unchanged --purge --force failed: $(cat "$WORK/h12cf.err")"
fi
check "LC_ALL=C non-ASCII --purge --force notes --no-assume-unchanged and removes .sinan/" \
  bash -c "grep -q -- '--no-assume-unchanged' '$WORK/h12cf.out' && test ! -e '$H12C/.sinan'"

# --- 13. Subdirectory invocation, --repo, stderr hygiene, errors --------------
# 13a. Subdirectory invocation resolves repo root
H13A="$WORK/h13a"
make_host "$H13A" plain
if ( cd "$H13A/src" && ../.sinan/bin/sinan-uninstall >"$WORK/h13a.out" 2>"$WORK/h13a.err" ); then
  ok "invocation from subdirectory resolves repository root"
else
  bad "subdirectory invocation failed: $(cat "$WORK/h13a.err")"
fi
check "subdirectory invocation removed installed files at root" test ! -e "$H13A/.claude"

# 13b. --repo flag operates on target without touching cwd (even with GIT_DIR/GIT_WORK_TREE set)
H13B="$WORK/h13b"
H13B_CWD="$WORK/h13b-cwd"
make_host "$H13B" plain
make_host "$H13B_CWD" plain
if ( cd "$H13B_CWD" && "$UNINSTALL" --repo "$H13B" >"$WORK/h13b.out" 2>"$WORK/h13b.err" ); then
  ok "--repo flag uninstalls target repo"
else
  bad "--repo flag failed: $(cat "$WORK/h13b.err")"
fi
check "--repo uninstalled target" test ! -e "$H13B/.claude"
check "--repo left cwd repo untouched" test -f "$H13B_CWD/.sinan/bin/sinan-uninstall"

H13B_ENV="$WORK/h13b-env-target"
make_host "$H13B_ENV" plain
# Make foreign index disagree with clean target: --skip-worktree on .sinan/version
# in foreign repo would cause a false refusal if GIT_DIR or GIT_INDEX_FILE leaked.
git -C "$H13B_CWD" update-index --skip-worktree .sinan/version
host_snapshot "$H13B_CWD" >"$WORK/h13b-cwd.before"
if GIT_DIR="$H13B_CWD/.git" GIT_WORK_TREE="$H13B_CWD" GIT_INDEX_FILE="$H13B_CWD/.git/index" \
    "$H13B_CWD/.sinan/bin/sinan-uninstall" --repo "$H13B_ENV" >"$WORK/h13b-env.out" 2>"$WORK/h13b-env.err"; then
  ok "--repo ignores inherited GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE (foreign --skip-worktree does not leak)"
else
  bad "--repo with inherited GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE failed: $(cat "$WORK/h13b-env.err")"
fi
check "--repo with inherited git env uninstalled target checkout" test ! -e "$H13B_ENV/.claude"
check_snapshot_unchanged "--repo with inherited git env left GIT_DIR checkout completely untouched" "$H13B_CWD" "$WORK/h13b-cwd.before"

# Opposite disagreement: target has untracked .sinan/version while foreign index tracks it cleanly.
H13B_ENV2="$WORK/h13b-env-target2"
H13B_FOREIGN2="$WORK/h13b-foreign2"
make_host "$H13B_ENV2" plain
make_host "$H13B_FOREIGN2" plain
( cd "$H13B_ENV2" || exit 1; git rm -q --cached .sinan/version && git commit -qm "untrack version" ) || exit 1
host_snapshot "$H13B_ENV2" >"$WORK/h13b-env2.before"
host_snapshot "$H13B_FOREIGN2" >"$WORK/h13b-foreign2.before"
rc=0
GIT_DIR="$H13B_FOREIGN2/.git" GIT_WORK_TREE="$H13B_FOREIGN2" GIT_INDEX_FILE="$H13B_FOREIGN2/.git/index" \
  "$H13B_FOREIGN2/.sinan/bin/sinan-uninstall" --repo "$H13B_ENV2" >"$WORK/h13b-env2.out" 2>"$WORK/h13b-env2.err" || rc=$?
check "--repo with clean foreign GIT_DIR/GIT_INDEX_FILE still refuses target's untracked .sinan/version" test "$rc" -eq 1
check "--repo refusal names target's untracked .sinan/version" \
  grep -qE '\.sinan/version.*\(untracked\)' "$WORK/h13b-env2.err"
check_snapshot_unchanged "--repo foreign-index refusal left target untouched" "$H13B_ENV2" "$WORK/h13b-env2.before"
check_snapshot_unchanged "--repo foreign-index refusal left foreign checkout untouched" "$H13B_FOREIGN2" "$WORK/h13b-foreign2.before"

# 13c. Benign git stderr warning does NOT cause false refusal
H13C="$WORK/h13c"
make_host "$H13C" plain
# A negative pattern in .gitattributes makes git emit a benign warning on stderr
printf '!badpattern text\n' > "$H13C/.gitattributes"
( cd "$H13C" || exit 1; git add .gitattributes && git commit -qm "benign gitattributes warning" ) 2>/dev/null || exit 1
if ( cd "$H13C" && .sinan/bin/sinan-uninstall >"$WORK/h13c.out" 2>"$WORK/h13c.err" ); then
  ok "benign git status stderr warning does not cause false refusal"
else
  bad "benign git stderr caused false refusal: $(cat "$WORK/h13c.err")"
fi

# 13d. Unreadable directory fails closed (skip if chmod 000 does not bite)
H13D="$WORK/h13d"
make_host "$H13D" plain
host_snapshot "$H13D" >"$WORK/h13d.before"
chmod 000 "$H13D/.claude/skills/sinan-run"
if ls "$H13D/.claude/skills/sinan-run" >/dev/null 2>&1; then
  chmod 755 "$H13D/.claude/skills/sinan-run"
  skip "chmod 000 does not restrict reads here (running as root or mode-ignoring fs)"
else
  rc=0
  ( cd "$H13D" && .sinan/bin/sinan-uninstall >"$WORK/h13d.out" 2>"$WORK/h13d.err" ) || rc=$?
  chmod 755 "$H13D/.claude/skills/sinan-run"
  check "unreadable directory fails closed with exit 1" test "$rc" -eq 1
  check_snapshot_unchanged "unreadable directory refusal leaves full fixture unchanged" "$H13D" "$WORK/h13d.before"
fi

# 13e. Non-git directory exits 2 (isolated from any enclosing repo via GIT_CEILING_DIRECTORIES)
NONGIT="$WORK/not-a-repo"
mkdir -p "$NONGIT" || exit 1
rc=0
GIT_CEILING_DIRECTORIES="$WORK" "$UNINSTALL" --repo "$NONGIT" >"$WORK/nongit.out" 2>"$WORK/nongit.err" || rc=$?
check "non-git directory exits 2" test "$rc" -eq 2

# 13f. Missing sinan_defs.py exits 2 cleanly
ORPHAN="$WORK/orphan-bin"
mkdir -p "$ORPHAN" || exit 1
cp "$UNINSTALL" "$ORPHAN/sinan-uninstall"
chmod +x "$ORPHAN/sinan-uninstall"
rc=0
"$ORPHAN/sinan-uninstall" --repo "$H13B_CWD" >"$WORK/orphan.out" 2>"$WORK/orphan.err" || rc=$?
check "missing sinan_defs.py exits 2" test "$rc" -eq 2
check "missing sinan_defs.py explains what is missing" grep -q 'sinan_defs.py is missing' "$WORK/orphan.err"

printf '\n=== uninstall: %d passed, %d failed ===\n' "$pass" "$fail"
exit "$fail"
