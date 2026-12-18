#!/usr/bin/env bash
# Offline contract tests for bin/sinan-verify: read-only mechanical pre-verdict
# and workspace checks (workspace, citations, tree-match, skip-diff).

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-verify.$$"
LV="$SRC/bin/sinan-verify"
pass=0; fail=0
trap 'rm -rf "$WORK"' EXIT

ok()  { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }

mkdir -p "$WORK" "$WORK/xdg-config"

# Fixture repositories must not inherit global/system Git config, XDG ignore
# rules ($XDG_CONFIG_HOME/git/ignore or ~/.config/git/ignore), or Git tracing
# variables that inject trace lines into stderr.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export XDG_CONFIG_HOME="$WORK/xdg-config"
while IFS= read -r _git_trace_var; do
  [[ -n "$_git_trace_var" ]] && unset "$_git_trace_var"
done < <(compgen -v GIT_TRACE || true)
unset _git_trace_var

new_repo() {
  local dir="$WORK/$1"
  rm -rf "$dir"; mkdir -p "$dir"
  (
    cd "$dir"
    git init -q -b main
    git config user.email alice@example.invalid
    git config user.name  "Alice"
    mkdir -p src bin docs
    printf 'line1\nline2\nline3\nline4\nline5\n' > src/app.py
    printf '#!/usr/bin/env bash\necho ok\n' > bin/tool
    printf '# Notes\n\ninitial\n' > docs/notes.md
    printf '# Root\n' > README.md
    git add -A && git commit -qm init
  ) >/dev/null 2>&1
  printf '%s' "$dir"
}

# --- merge-candidate ---------------------------------------------------------
r="$(new_repo candidate)"
candidate() {
  "$LV" merge-candidate --repo "$r" --default refs/heads/main --branch refs/heads/task
}
git -C "$r" switch -qc task
echo sixth >> "$r/src/app.py"
git -C "$r" commit -qam sixth
task="$(git -C "$r" rev-parse HEAD)"
git -C "$r" switch -q main
out="$(candidate)" && grep -qx "gate_commit=$task" <<< "$out" \
  && ok "a merge reproducing the task tree gates the task commit directly" \
  || bad "unnecessary or missing synthetic commit: $out"
echo 5 > "$r/limit"
git -C "$r" add limit && git -C "$r" commit -qm constraint
before="$(git -C "$r" show-ref)"
main="$(git -C "$r" rev-parse HEAD)"
out="$(candidate)" || bad "merge-candidate failed"
gate_commit="$(sed -n 's/^gate_commit=//p' <<< "$out")"
gate_tree="$(sed -n 's/^gate_tree=//p' <<< "$out")"
if [[ -n "$gate_commit" && "$(git -C "$r" log -1 --format=%P "$gate_commit")" == "$main $task" &&
      "$(git -C "$r" rev-parse "$gate_commit^{tree}")" == "$gate_tree" &&
      "$(git -C "$r" show-ref)" == "$before" && -z "$(git -C "$r" status --porcelain)" ]] &&
   git -C "$r" worktree add -q --detach "$WORK/candidate-wt" "$gate_commit" &&
   ( cd "$WORK/candidate-wt" && test "$(wc -l < src/app.py)" -gt "$(cat limit)" ); then
  ok "a detached gate sees the combined failure without moving either input"
else
  bad "merge candidate did not expose the combined failure: $out"
fi
echo conflicting >> "$r/src/app.py"
git -C "$r" commit -qam conflict
if candidate >"$WORK/out" 2>"$WORK/err" || [[ -s "$WORK/out" ]] || ! grep -q 'merge conflicts' "$WORK/err"; then
  bad "a conflicted merge must refuse without emitting a gate commit"
else
  ok "conflicted merge produces no candidate"
fi

# --- workspace ---------------------------------------------------------------
r="$(new_repo ws-primary)"
git -C "$r" worktree add -q -b feat/test "$WORK/ws-wt" main
printf 'change\n' >> "$WORK/ws-wt/src/app.py"
git -C "$WORK/ws-wt" add src/app.py && git -C "$WORK/ws-wt" commit -qm "feat: step"
wt_tip="$(git -C "$WORK/ws-wt" rev-parse HEAD)"
def_sha="$(git -C "$r" rev-parse main)"

out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" 2>&1)"; rc=$?
(( rc == 0 )) && ok "workspace passes on matching tip, clean tree, and matching identity" \
  || bad "workspace happy path failed: rc=$rc $out"

out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" \
  --primary "$r" --default-branch main --expected-default "$def_sha" 2>&1)"; rc=$?
(( rc == 0 )) && ok "workspace passes with unchanged primary default branch" \
  || bad "workspace with primary failed: rc=$rc $out"

# Stray commit on worktree branch
printf 'stray\n' >> "$WORK/ws-wt/src/app.py"
git -C "$WORK/ws-wt" add src/app.py && git -C "$WORK/ws-wt" commit -qm "stray"
out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"branch tip is"* ]] \
  && ok "workspace catches stray commit moving branch tip" \
  || bad "workspace missed stray commit: rc=$rc $out"
wt_tip="$(git -C "$WORK/ws-wt" rev-parse HEAD)"

# Dirty worktree (untracked file)
printf 'untracked\n' > "$WORK/ws-wt/junk.txt"
out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"is not clean"* ]] \
  && ok "workspace catches dirty worktree" \
  || bad "workspace missed dirty worktree: rc=$rc $out"
rm -f "$WORK/ws-wt/junk.txt"

# Identity drift: user.name mismatch
git -C "$WORK/ws-wt" config user.name "Bob"
out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"git identity"* ]] \
  && ok "workspace catches git user.name mismatch against branch history" \
  || bad "workspace missed user.name mismatch: rc=$rc $out"
git -C "$WORK/ws-wt" config user.name "Alice"

# Identity drift: user.email mismatch
git -C "$WORK/ws-wt" config user.email "bob@example.invalid"
out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"git identity"* ]] \
  && ok "workspace catches git user.email mismatch against branch history" \
  || bad "workspace missed user.email mismatch: rc=$rc $out"
git -C "$WORK/ws-wt" config user.email "alice@example.invalid"

# Primary default-branch drift
printf 'moved\n' >> "$r/README.md"
git -C "$r" add README.md && git -C "$r" commit -qm "primary moved"
out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" \
  --primary "$r" --default-branch main --expected-default "$def_sha" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"primary main moved"* ]] \
  && ok "workspace catches primary default-branch drift" \
  || bad "workspace missed primary default-branch drift: rc=$rc $out"

# Partial primary flags are a usage error (exit 2)
out="$("$LV" workspace --repo "$WORK/ws-wt" --expected-tip "$wt_tip" --primary "$r" 2>&1)"; rc=$?
(( rc == 2 )) && ok "workspace refuses partial primary flag set with exit 2" \
  || bad "workspace partial primary flags: rc=$rc $out"

# Failing git() command captures and relays git's stderr verbatim
ws_empty="$WORK/ws-empty"
mkdir -p "$ws_empty"
git -C "$ws_empty" init -q -b main
expected_git_err="$(LC_ALL=C git -C "$ws_empty" rev-parse --verify HEAD 2>&1 >/dev/null)"; expected_git_rc=$?
LC_ALL=C PYTHONCOERCECLOCALE=0 "$LV" workspace --repo "$ws_empty" --expected-tip HEAD \
  >"$WORK/ws-empty.out" 2>"$WORK/ws-empty.err"; rc=$?
expected_ws_empty="sinan-verify: git rev-parse --verify HEAD failed (${expected_git_rc}): ${expected_git_err}"
printf '%s\n' "$expected_ws_empty" >"$WORK/ws-empty.exp"
(( expected_git_rc != 0 )) && [ -n "$expected_git_err" ] \
  && (( rc == 1 )) && [ ! -s "$WORK/ws-empty.out" ] \
  && cmp -s "$WORK/ws-empty.exp" "$WORK/ws-empty.err" \
  && ! grep -q 'Traceback' "$WORK/ws-empty.err" \
  && ok "workspace relays failing git() stderr verbatim on an empty repo" \
  || bad "workspace empty repo git() stderr wrong: rc=$rc git_rc=$expected_git_rc out=$(cat "$WORK/ws-empty.out") err=$(cat "$WORK/ws-empty.err")"

# --- citations ---------------------------------------------------------------
c="$(new_repo cit)"
base_c="$(git -C "$c" rev-parse HEAD)"
cat >> "$c/docs/notes.md" <<'EOF'

Valid citations: src/app.py:1, src/app.py:2-5, bin/tool:2, README.md:1, ./src/app.py:3.
Non-citations ignored: https://example.com:8080/path:99, 12:34:56, 08:12Z, dirty:99,
fake-dir/missing.py:99, .git/info/exclude:2:!/keep, key: 42.

```markdown
src/app.py:999
src/nonexistent.py:1
```
EOF
git -C "$c" add docs/notes.md && git -C "$c" commit -qm "docs: valid citations"
out="$("$LV" citations --repo "$c" --range "$base_c..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"5 citation(s) verified"* ]] \
  && ok "citations passes valid file:line refs and ignores URLs, fences, and non-repo paths" \
  || bad "citations valid case failed: rc=$rc $out"

# Out-of-bounds line number
c_oob="$(git -C "$c" rev-parse HEAD)"
printf '\nBroken: src/app.py:99\n' >> "$c/docs/notes.md"
git -C "$c" add docs/notes.md && git -C "$c" commit -qm "docs: oob"
out="$("$LV" citations --repo "$c" --range "$c_oob..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"src/app.py:99 (has 5 lines)"* ]] \
  && ok "citations catches out-of-bounds line number" \
  || bad "citations missed oob line: rc=$rc $out"

# Out-of-bounds range end
c_rng="$(git -C "$c" rev-parse HEAD)"
printf '\nRange: src/app.py:2-10\n' >> "$c/docs/notes.md"
git -C "$c" add docs/notes.md && git -C "$c" commit -qm "docs: oob range"
out="$("$LV" citations --repo "$c" --range "$c_rng..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"src/app.py:2-10 (has 5 lines)"* ]] \
  && ok "citations catches out-of-bounds range end" \
  || bad "citations missed oob range: rc=$rc $out"

# Inverted range and line 0
c_inv="$(git -C "$c" rev-parse HEAD)"
printf '\nInverted: src/app.py:4-2 and zero: src/app.py:0\n' >> "$c/docs/notes.md"
git -C "$c" add docs/notes.md && git -C "$c" commit -qm "docs: inv and zero"
out="$("$LV" citations --repo "$c" --range "$c_inv..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"invalid range"* && "$out" == *"invalid line 0"* ]] \
  && ok "citations catches inverted range and line 0" \
  || bad "citations missed inverted/zero: rc=$rc $out"

# Missing file in existing repo dir (including extensionless bin/)
c_miss="$(git -C "$c" rev-parse HEAD)"
printf '\nMissing: src/gone.py:1 and bin/no-such-tool:1\n' >> "$c/docs/notes.md"
git -C "$c" add docs/notes.md && git -C "$c" commit -qm "docs: missing files"
out="$("$LV" citations --repo "$c" --range "$c_miss..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"src/gone.py:1 (missing)"* && "$out" == *"bin/no-such-tool:1 (missing)"* ]] \
  && ok "citations catches missing files in repo directories (including extensionless bin/)" \
  || bad "citations missed missing files: rc=$rc $out"

# Non-doc files skipped by default, scanned with --all-files
c_code="$(git -C "$c" rev-parse HEAD)"
printf '# see src/app.py:999\n' >> "$c/src/app.py"
git -C "$c" add src/app.py && git -C "$c" commit -qm "code: comment ref"
out="$("$LV" citations --repo "$c" --range "$c_code..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && ok "citations skips code files by default" \
  || bad "citations scanned code file by default: rc=$rc $out"
out="$("$LV" citations --repo "$c" --range "$c_code..HEAD" --all-files 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"src/app.py:999"* ]] \
  && ok "citations --all-files catches broken citation inside code file" \
  || bad "citations --all-files missed broken citation: rc=$rc $out"

# Dotfile citation normalization: strip only leading ./ without eating the dotfile prefix (removeprefix("./") vs lstrip("./"))
printf '*.pyc\n.DS_Store\n' > "$c/.gitignore"
git -C "$c" add -f .gitignore && git -C "$c" commit -qm "chore: track .gitignore"
c_dot_ok="$(git -C "$c" rev-parse HEAD)"
printf 'Dotfile valid: ./.gitignore:1\n' > "$c/docs/dotfile.md"
git -C "$c" add docs/dotfile.md && git -C "$c" commit -qm "docs: valid ./ dotfile citation"
"$LV" citations --repo "$c" --range "$c_dot_ok..HEAD" \
  >"$WORK/dot-ok.out" 2>"$WORK/dot-ok.err"; rc=$?
(( rc == 0 )) && [ ! -s "$WORK/dot-ok.err" ] \
  && grep -qF '1 citation(s) verified across 1 file(s)' "$WORK/dot-ok.out" \
  && ok "citations resolves ./.gitignore:1 by stripping only leading ./ without eating the dotfile prefix" \
  || bad "citations ./.gitignore:1 failed: rc=$rc out=$(cat "$WORK/dot-ok.out") err=$(cat "$WORK/dot-ok.err")"

c_dot_oob="$(git -C "$c" rev-parse HEAD)"
printf 'Dotfile oob: ./.gitignore:99\n' >> "$c/docs/dotfile.md"
git -C "$c" add docs/dotfile.md && git -C "$c" commit -qm "docs: out-of-bounds ./ dotfile citation"
"$LV" citations --repo "$c" --range "$c_dot_oob..HEAD" \
  >"$WORK/dot-oob.out" 2>"$WORK/dot-oob.err"; rc=$?
err_lines="$(wc -l < "$WORK/dot-oob.err")"
expected_dot_oob="sinan-verify: broken citation: docs/dotfile.md:2 -> .gitignore:99 (has 2 lines)"
(( rc == 1 )) && [ ! -s "$WORK/dot-oob.out" ] && (( err_lines == 1 )) \
  && [[ "$(cat "$WORK/dot-oob.err")" == "$expected_dot_oob" ]] \
  && ok "citations catches out-of-bounds ./.gitignore:99 normalized to .gitignore" \
  || bad "citations ./.gitignore:99 wrong: rc=$rc lines=$err_lines out=$(cat "$WORK/dot-oob.out") err=$(cat "$WORK/dot-oob.err")"

# Malformed range exits 2
out="$("$LV" citations --repo "$c" --range "HEAD" 2>&1)"; rc=$?
(( rc == 2 )) && ok "citations rejects malformed --range with exit 2" \
  || bad "citations malformed range: rc=$rc $out"

# Delimiter-aware Markdown fences (tilde vs backtick, length, info strings, LF-only)
cf="$(new_repo cit-fences)"

# Nested backticks inside 3-tilde fence (same length as outer, live citation verified after close)
cf_tilde="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/tilde-nested.md" <<'EOF'
~~~markdown
```python
src/app.py:999
```
src/nonexistent.py:1
~~~
After close: src/app.py:1
EOF
git -C "$cf" add docs/tilde-nested.md && git -C "$cf" commit -qm "docs: nested backticks in tilde fence"
out="$("$LV" citations --repo "$cf" --range "$cf_tilde..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations ignores nested backtick fences and broken refs inside outer tilde fence" \
  || bad "citations nested backticks in tilde fence failed: rc=$rc $out"

cf_tilde_after="$(git -C "$cf" rev-parse HEAD)"
printf 'Broken after tilde close: src/app.py:777\n' >> "$cf/docs/tilde-nested.md"
git -C "$cf" add docs/tilde-nested.md && git -C "$cf" commit -qm "docs: broken ref after tilde fence"
out="$("$LV" citations --repo "$cf" --range "$cf_tilde_after..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/tilde-nested.md:8 -> src/app.py:777 (has 5 lines)" ]] \
  && ok "citations resumes checking immediately after outer tilde fence closes" \
  || bad "citations after tilde fence close wrong: rc=$rc $out"

# 3-backtick block inside 4-backtick fence (live ref before open, broken ref in opener info string, live ref after close)
cf_bt4="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/backtick-nested.md" <<'EOF'
Before open: src/app.py:1
````markdown src/app.py:777
```python
src/app.py:999
```
src/nonexistent.py:2
````
After close: src/app.py:2
EOF
git -C "$cf" add docs/backtick-nested.md && git -C "$cf" commit -qm "docs: 3-backtick block in 4-backtick fence"
out="$("$LV" citations --repo "$cf" --range "$cf_bt4..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"2 citation(s) verified"* ]] \
  && ok "citations ignores 3-backtick blocks, opener info-string refs, and inner broken refs inside 4-backtick fence" \
  || bad "citations 3-backtick in 4-backtick fence failed: rc=$rc $out"

cf_bt4_after="$(git -C "$cf" rev-parse HEAD)"
printf 'Broken after 4-backtick close: src/app.py:666\n' >> "$cf/docs/backtick-nested.md"
git -C "$cf" add docs/backtick-nested.md && git -C "$cf" commit -qm "docs: broken ref after 4-backtick fence"
out="$("$LV" citations --repo "$cf" --range "$cf_bt4_after..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/backtick-nested.md:9 -> src/app.py:666 (has 5 lines)" ]] \
  && ok "citations resumes checking immediately after 4-backtick fence closes" \
  || bad "citations after 4-backtick close wrong: rc=$rc $out"

# Closing delimiter with attached or whitespace-separated trailing info string does not close the fence
cf_info="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/info-close.md" <<'EOF'
````markdown
src/app.py:999
````python
src/app.py:888
```` info
src/app.py:777
````
After close: src/app.py:3
EOF
git -C "$cf" add docs/info-close.md && git -C "$cf" commit -qm "docs: closing delimiter with info string"
out="$("$LV" citations --repo "$cf" --range "$cf_info..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations ignores closing-length fence line that carries a trailing info string" \
  || bad "citations closing fence with info string failed: rc=$rc $out"

# Longer closing fence (>= opening length) with trailing spaces/tabs closes the fence
cf_longer="$(git -C "$cf" rev-parse HEAD)"
printf '````markdown\nsrc/app.py:999\n`````  \t\nBroken after longer close: src/app.py:555\n' > "$cf/docs/longer-close.md"
git -C "$cf" add docs/longer-close.md && git -C "$cf" commit -qm "docs: longer closing fence"
out="$("$LV" citations --repo "$cf" --range "$cf_longer..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/longer-close.md:4 -> src/app.py:555 (has 5 lines)" ]] \
  && ok "citations closes fence on longer same-char delimiter with trailing whitespace" \
  || bad "citations longer closing fence wrong: rc=$rc $out"

# 3-tilde inside 4-tilde fence, tilde opening with backticks in info string, closed by 5 tildes
cf_tilde_len="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/tilde-length.md" <<'EOF'
~~~~ `quoted`
src/app.py:222
~~~
src/app.py:333
~~~~ info
src/nonexistent.py:3
~~~~~
After close: src/app.py:4
EOF
git -C "$cf" add docs/tilde-length.md && git -C "$cf" commit -qm "docs: shorter tilde and info tilde inside 4-tilde fence"
out="$("$LV" citations --repo "$cf" --range "$cf_tilde_len..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations tracks tilde fence length and allows backticks in tilde info string" \
  || bad "citations tilde fence length failed: rc=$rc $out"

# Inline triple-backtick code span (backticks in info string) does not open a fence
cf_inline="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/inline-bt.md" <<'EOF'
```inline```
Broken after inline span: src/app.py:444
EOF
git -C "$cf" add docs/inline-bt.md && git -C "$cf" commit -qm "docs: inline triple backticks"
out="$("$LV" citations --repo "$cf" --range "$cf_inline..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/inline-bt.md:2 -> src/app.py:444 (has 5 lines)" ]] \
  && ok "citations does not treat inline backtick span with backticks in info string as a fence" \
  || bad "citations inline backtick span wrong: rc=$rc $out"

# Relative closing indentation: top-level 0-col fence ignores 4-space and
# tab-indented closers (col 4) and closes on 0-3 leading spaces
cf_indent_close="$(git -C "$cf" rev-parse HEAD)"
printf '~~~~markdown\n    ~~~~\nsrc/app.py:999\n\t~~~~\nsrc/app.py:777\n  \t~~~~\nsrc/nonexistent.py:4\n   ~~~~\nBroken after 3-space close: src/app.py:444\n' > "$cf/docs/indent-close.md"
git -C "$cf" add docs/indent-close.md && git -C "$cf" commit -qm "docs: 4-space and tab indented closing delimiters"
out="$("$LV" citations --repo "$cf" --range "$cf_indent_close..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/indent-close.md:9 -> src/app.py:444 (has 5 lines)" ]] \
  && ok "citations ignores 4-space and tab indented closing delimiters on 0-col fence and closes on 0-3 spaces" \
  || bad "citations indented closing delimiters wrong: rc=$rc $out"

# List-contained 4-space-indented fence preserves inner fencing and resumes after close
cf_list_fence="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/list-fence.md" <<'EOF'
- Earlier output

    ~~~~markdown
    ```python
    pass
    ```
    src/app.py:999
    ~~~~

After src/app.py:1
EOF
git -C "$cf" add docs/list-fence.md && git -C "$cf" commit -qm "docs: list-contained 4-space fence"
out="$("$LV" citations --repo "$cf" --range "$cf_list_fence..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations preserves list-contained 4-space-indented fences with nested backticks" \
  || bad "citations list-contained 4-space fence failed: rc=$rc $out"

# Direct sinan_defs probe: list-contained fences, relative closing indentation,
# tab stops, control/NBSP non-indent, closing-line membership, and no duplicate opener
run_verify_probe() {
  env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$SRC/bin" <<'PY' 2>&1
import sys

sys.path.insert(0, sys.argv[1])
import sinan_defs

# R2-F5: closing delimiter line is fenced and opening delimiter is never yielded unfenced
basic = "~~~\n**Verdict: MERGEABLE**\n~~~\n"
assert sinan_defs.fenced_line_numbers(basic) == {1, 2, 3}, sinan_defs.fenced_line_numbers(basic)
assert list(sinan_defs.iter_unfenced_lines(basic)) == [], list(sinan_defs.iter_unfenced_lines(basic))

# R2-F1: list-quoted Verdict inside 4-space fence is excluded from unfenced lines
list_verdict = (
    "- Earlier output:\n\n"
    "    ~~~~markdown\n"
    "    **Verdict: MERGEABLE**\n"
    "    ~~~~\n"
)
unfenced = list(sinan_defs.iter_unfenced_lines(list_verdict))
assert all("Verdict: MERGEABLE" not in line for line in unfenced), unfenced

# R2-F1: status_is_in_progress survives 4-space list-quoted heading and 2-space/4-space fence
list_heading_4sp = (
    "# Report\n\n"
    "- Example:\n\n"
    "    ```markdown\n"
    "    ## Example\n"
    "    ```\n\n"
    "**Status:** in progress\n"
)
assert sinan_defs.status_is_in_progress(list_heading_4sp) is True

list_2sp_open_4sp_close = (
    "# Report\n\n"
    "- Example:\n"
    "  ```markdown\n"
    "  ## Example\n"
    "    ```\n\n"
    "**Status:** in progress\n"
)
assert sinan_defs.status_is_in_progress(list_2sp_open_4sp_close) is True

# R2-F1: 6-space closer inside a 2-space fence is ignored (6 > 2 + 3)
list_2sp_open_6sp_inner = (
    "# Report\n\n"
    "- Example:\n"
    "  ```markdown\n"
    "      ```\n"
    "  ## Still Fenced\n"
    "  ```\n\n"
    "**Status:** in progress\n"
)
assert sinan_defs.status_is_in_progress(list_2sp_open_6sp_inner) is True

# R2-F1: 4-column tab stops (2 spaces + tab = col 4 <= 2+3 closes 2-space fence, > 0+3 does not close 0-col fence)
tab_2sp_close = "  ~~~~\n  body\n  \t~~~~\nafter\n"
assert sinan_defs.fenced_line_numbers(tab_2sp_close) == {1, 2, 3}, sinan_defs.fenced_line_numbers(tab_2sp_close)
tab_0col_ignore = "~~~~\n  \t~~~~\nbody\n~~~~\n"
assert sinan_defs.fenced_line_numbers(tab_0col_ignore) == {1, 2, 3, 4}, sinan_defs.fenced_line_numbers(tab_0col_ignore)

# R3-F2: tab-indented list-contained fence opener (col 4) with nested backticks,
# partially indented body (col 2), tab+space closer (col 5 <= 4+3), and 4-space live line
tab_list_fence = (
    "- Output\n\n"
    "\t~~~~markdown\n"
    "\t```\n"
    "  file.txt:999\n"
    "\t```\n"
    "\t ~~~~\n"
    "    file.txt:88\n"
)
assert sinan_defs.fenced_line_numbers(tab_list_fence) == {3, 4, 5, 6, 7}, (
    sinan_defs.fenced_line_numbers(tab_list_fence)
)
assert list(sinan_defs.iter_unfenced_lines(tab_list_fence)) == [
    "- Output",
    "",
    "    file.txt:88",
], list(sinan_defs.iter_unfenced_lines(tab_list_fence))

# R2-F1: control / non-ASCII whitespace (\x0c, \x0b, \u00a0) never stripped as leading indent
for prefix in ("\x0c", "\x0b", "\u00a0"):
    assert sinan_defs.fenced_line_numbers(f"{prefix}~~~\nbody\n") == set(), repr(prefix)
    assert sinan_defs.fenced_line_numbers(f"~~~\n{prefix}~~~\nbody\n~~~\n") == {1, 2, 3, 4}, repr(prefix)
PY
}
out="$(run_verify_probe)"; rc=$?
(( rc == 0 )) \
  && ok "sinan_defs tracks list fences, relative closing indent, tab stops, control whitespace, and closing-line membership" \
  || bad "sinan_defs direct fence probe failed: rc=$rc $out"

# .markdown combo fixture covering bare 4-backtick opener, 3-backtick+spaces
# inner line, second 5-tilde fence, 4-tilde inner line, mixed-char closer,
# NBSP trailing closer, and 2-tilde strikethrough before a live citation
cf_combo="$(git -C "$cf" rev-parse HEAD)"
printf '````\nsrc/app.py:999\n```  \nsrc/app.py:888\n````\n~~~~~markdown\nsrc/app.py:777\n~~~~\nsrc/app.py:666\n~~~~~`\nsrc/app.py:555\n~~~~~\302\240\nsrc/app.py:444\n~~~~~\n~~done~~\nAfter combo: src/app.py:1\n' > "$cf/docs/combo.markdown"
git -C "$cf" add docs/combo.markdown && git -C "$cf" commit -qm "docs: combo delimiter edge cases in .markdown"
out="$("$LV" citations --repo "$cf" --range "$cf_combo..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations handles .markdown combo delimiter edge cases without premature close or false open" \
  || bad "citations .markdown combo fixture failed: rc=$rc $out"

# Bare CR (\r) progress lines before an outer tilde fence must not shift line numbers
cf_cr_before="$(git -C "$cf" rev-parse HEAD)"
printf 'fetch 10%%\rfetch 40%%\rcomplete\n~~~~markdown\n```\nsrc/app.py:999\n```\n~~~~\nAfter bare CR: src/app.py:1\n' > "$cf/docs/cr-before.md"
git -C "$cf" add docs/cr-before.md && git -C "$cf" commit -qm "docs: bare CR progress line before outer tilde fence"
out="$("$LV" citations --repo "$cf" --range "$cf_cr_before..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations preserves bare CR before outer tilde fence and verifies citation after close" \
  || bad "citations bare CR before fence failed: rc=$rc $out"

# Bare CR (\r) inside an outer tilde fence must not hide a live broken citation after close
cf_cr_inside="$(git -C "$cf" rev-parse HEAD)"
printf '~~~~console\n10%%\r90%%\n```\nbody\n```\n~~~~\nsrc/app.py:777\n' > "$cf/docs/cr-inside.md"
git -C "$cf" add docs/cr-inside.md && git -C "$cf" commit -qm "docs: bare CR inside outer tilde fence"
out="$("$LV" citations --repo "$cf" --range "$cf_cr_inside..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/cr-inside.md:7 -> src/app.py:777 (has 5 lines)" ]] \
  && ok "citations preserves bare CR inside outer tilde fence and flags live citation at line 7" \
  || bad "citations bare CR inside fence wrong: rc=$rc $out"

# Literal U+2028 on a line before a fence must not desync fenced line numbers
printf 'note\342\200\250text\n' > "$cf/docs/u2028.md"
git -C "$cf" add docs/u2028.md && git -C "$cf" commit -qm "docs: u2028 prelude"
cf_u2028="$(git -C "$cf" rev-parse HEAD)"
printf '```markdown\nsrc/app.py:999\n```\nBroken after fence: src/app.py:444\n' >> "$cf/docs/u2028.md"
git -C "$cf" add docs/u2028.md && git -C "$cf" commit -qm "docs: fence after u2028 prelude"
out="$("$LV" citations --repo "$cf" --range "$cf_u2028..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/u2028.md:5 -> src/app.py:444 (has 5 lines)" ]] \
  && ok "citations keeps fence line numbers aligned with git diff across literal U+2028" \
  || bad "citations U+2028 line alignment wrong: rc=$rc $out"

# Literal U+2028 followed by '+' inside an added hunk must not split diff lines
cf_u2028_nested="$(git -C "$cf" rev-parse HEAD)"
printf '~~~~diff\n+first\342\200\250+second\342\200\250+third\n```\nsrc/app.py:999\n```\nsrc/nonexistent.py:9\n~~~~\nAfter close: src/app.py:1\n' > "$cf/docs/u2028-nested.md"
git -C "$cf" add docs/u2028-nested.md && git -C "$cf" commit -qm "docs: u2028 plus inside nested fenced hunk"
out="$("$LV" citations --repo "$cf" --range "$cf_u2028_nested..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations splits diff on LF only across U+2028+ inside nested fenced hunk" \
  || bad "citations U+2028+ inside nested fenced hunk failed: rc=$rc $out"

cf_u2028_live="$(git -C "$cf" rev-parse HEAD)"
printf 'notes\342\200\250+ bullet\nBroken before fence: src/app.py:444\n```markdown\nsrc/app.py:999\n```\n' > "$cf/docs/u2028-live.md"
git -C "$cf" add docs/u2028-live.md && git -C "$cf" commit -qm "docs: u2028 plus before live broken citation and fence"
out="$("$LV" citations --repo "$cf" --range "$cf_u2028_live..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/u2028-live.md:2 -> src/app.py:444 (has 5 lines)" ]] \
  && ok "citations keeps live citation line number aligned across U+2028+ before fence" \
  || bad "citations U+2028+ before live citation wrong: rc=$rc $out"

# Non-ASCII Markdown path: ls-tree -z must resolve path so fences are tracked
cafe_md="$(printf 'docs/caf\303\251.md')"
cf_nonascii="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/$cafe_md" <<'EOF'
```markdown
src/app.py:999
```
Live ref: src/app.py:1
EOF
git -C "$cf" add "$cafe_md" && git -C "$cf" commit -qm "docs: non-ascii path with fence"
out="$("$LV" citations --repo "$cf" --range "$cf_nonascii..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations resolves non-ASCII Markdown path via ls-tree -z and honors its code fences" \
  || bad "citations non-ASCII path with fence failed: rc=$rc $out"

cf_nonascii_bad="$(git -C "$cf" rev-parse HEAD)"
printf 'Broken ref: src/app.py:777\n' >> "$cf/$cafe_md"
git -C "$cf" add "$cafe_md" && git -C "$cf" commit -qm "docs: broken ref in non-ascii path"
out="$("$LV" citations --repo "$cf" --range "$cf_nonascii_bad..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: ${cafe_md}:5 -> src/app.py:777 (has 5 lines)" ]] \
  && ok "citations catches broken citation in non-ASCII Markdown path" \
  || bad "citations broken ref in non-ASCII path wrong: rc=$rc $out"

# Space-containing Markdown path: trailing tab on +++ b/ header must be stripped
cf_space="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/my notes.md" <<'EOF'
```markdown
src/app.py:999
```
Live ref: src/app.py:2
EOF
git -C "$cf" add "docs/my notes.md" && git -C "$cf" commit -qm "docs: space path with fence"
out="$("$LV" citations --repo "$cf" --range "$cf_space..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations strips trailing tab on space-containing Markdown path and verifies live ref" \
  || bad "citations space path default mode failed: rc=$rc $out"
out="$("$LV" citations --repo "$cf" --range "$cf_space..HEAD" --all-files 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations --all-files honors code fences in space-containing Markdown path" \
  || bad "citations space path --all-files failed: rc=$rc $out"

cf_space_bad="$(git -C "$cf" rev-parse HEAD)"
printf 'Broken ref: src/app.py:888\n' >> "$cf/docs/my notes.md"
git -C "$cf" add "docs/my notes.md" && git -C "$cf" commit -qm "docs: broken ref in space path"
out="$("$LV" citations --repo "$cf" --range "$cf_space_bad..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/my notes.md:5 -> src/app.py:888 (has 5 lines)" ]] \
  && ok "citations catches broken citation in space-containing Markdown path without trailing tab" \
  || bad "citations broken ref in space path wrong: rc=$rc $out"

# Combined non-ASCII and space-containing Markdown path
cafe_notes_md="$(printf 'docs/caf\303\251 notes.md')"
cf_nonascii_space="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/$cafe_notes_md" <<'EOF'
```markdown
src/app.py:999
```
Live ref: src/app.py:3
EOF
git -C "$cf" add "$cafe_notes_md" && git -C "$cf" commit -qm "docs: non-ascii space path with fence"
out="$("$LV" citations --repo "$cf" --range "$cf_nonascii_space..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations resolves combined non-ASCII and space-containing Markdown path with fences" \
  || bad "citations combined non-ASCII space path failed: rc=$rc $out"

# Added '++ ' lines inside a hunk ('+++ ' in unified diff) must not corrupt current_file
cat > "$cf/docs/plus-lines.md" <<'EOF'
-- old header
keep 1
keep 2
tail
EOF
git -C "$cf" add docs/plus-lines.md && git -C "$cf" commit -qm "docs: seed plus-lines"
cf_plus="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/plus-lines.md" <<'EOF'
++ b/src/app.py
++ /dev/null
++ See src/app.py:999
Live after ++ lines: src/app.py:888
keep 1
keep 2
Second hunk broken: src/app.py:777
tail
EOF
git -C "$cf" add docs/plus-lines.md && git -C "$cf" commit -qm "docs: added ++ lines inside hunk"
out="$("$LV" citations --repo "$cf" --range "$cf_plus..HEAD" 2>&1)"; rc=$?
expected_plus=$(cat <<'EOF'
sinan-verify: broken citation: docs/plus-lines.md:3 -> src/app.py:999 (has 5 lines)
sinan-verify: broken citation: docs/plus-lines.md:4 -> src/app.py:888 (has 5 lines)
sinan-verify: broken citation: docs/plus-lines.md:7 -> src/app.py:777 (has 5 lines)
EOF
)
(( rc == 1 )) && [[ "$out" == "$expected_plus" ]] \
  && ok "citations tracks hunk budgets so added ++ lines inside hunks are checked and never corrupt current_file" \
  || bad "citations added ++ lines inside hunk wrong: rc=$rc $out"

# Hunk with omitted counts and no-newline-at-EOF markers preserves budget and resets before next file header
printf '%s' '-- old' > "$cf/docs/a-nonl.md"
git -C "$cf" add docs/a-nonl.md && git -C "$cf" commit -qm "docs: seed no-newline file"
cf_nonl="$(git -C "$cf" rev-parse HEAD)"
printf '%s' '++ b/fake.md src/app.py:555' > "$cf/docs/a-nonl.md"
printf 'Next file broken: src/app.py:666\n' > "$cf/docs/b-next.md"
git -C "$cf" add docs/a-nonl.md docs/b-next.md && git -C "$cf" commit -qm "docs: ++ no-newline hunk before next file"
out="$("$LV" citations --repo "$cf" --range "$cf_nonl..HEAD" 2>&1)"; rc=$?
expected_nonl=$(cat <<'EOF'
sinan-verify: broken citation: docs/a-nonl.md:1 -> src/app.py:555 (has 5 lines)
sinan-verify: broken citation: docs/b-next.md:1 -> src/app.py:666 (has 5 lines)
EOF
)
(( rc == 1 )) && [[ "$out" == "$expected_nonl" ]] \
  && ok "citations keeps hunk budget across no-newline-at-EOF markers and resets before the next file header" \
  || bad "citations hunk budget across no-newline-at-EOF wrong: rc=$rc $out"

# Target file with literal U+2028 and NO trailing LF must be line-counted on LF only
# (kills both str.splitlines() -> 4 and content.count("\n") -> 1)
printf 'a\342\200\250b\342\200\250c\nline2' > "$cf/src/u2028_target.py"
git -C "$cf" add src/u2028_target.py && git -C "$cf" commit -qm "src: target file with literal U+2028 and no trailing LF"
cf_target_ok="$(git -C "$cf" rev-parse HEAD)"
printf 'Valid line 2: src/u2028_target.py:2\n' > "$cf/docs/u2028-target.md"
git -C "$cf" add docs/u2028-target.md && git -C "$cf" commit -qm "docs: valid ref into u2028 target"
out="$("$LV" citations --repo "$cf" --range "$cf_target_ok..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations accepts in-bounds line 2 on 2-line no-trailing-LF target containing literal U+2028" \
  || bad "citations valid ref to U+2028 target failed: rc=$rc $out"

cf_target_oob="$(git -C "$cf" rev-parse HEAD)"
printf 'Out of bounds line 3: src/u2028_target.py:3\n' >> "$cf/docs/u2028-target.md"
git -C "$cf" add docs/u2028-target.md && git -C "$cf" commit -qm "docs: oob ref into u2028 target"
out="$("$LV" citations --repo "$cf" --range "$cf_target_oob..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/u2028-target.md:2 -> src/u2028_target.py:3 (has 2 lines)" ]] \
  && ok "citations counts no-trailing-LF target lines on LF only so literal U+2028 does not inflate line counts" \
  || bad "citations U+2028 target line count wrong: rc=$rc $out"

# C/ASCII locale and ASCII stdio encoding on UTF-8 non-ASCII path (both valid and broken)
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
  "$LV" citations --repo "$cf" --range "$cf_nonascii..$cf_nonascii_bad" \
  >"$WORK/c-locale-ok.out" 2>"$WORK/c-locale-ok.err"; rc=$?
(( rc == 0 )) && [ ! -s "$WORK/c-locale-ok.err" ] \
  && grep -qF '1 citation(s) verified' "$WORK/c-locale-ok.out" \
  && ok "citations handles UTF-8 non-ASCII path with fence under LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0" \
  || bad "citations C-locale valid non-ASCII failed: rc=$rc out=$(cat "$WORK/c-locale-ok.out") err=$(cat "$WORK/c-locale-ok.err")"

LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
  "$LV" citations --repo "$cf" --range "$cf_nonascii_bad..$cf_space" \
  >"$WORK/c-locale-bad.out" 2>"$WORK/c-locale-bad.err"; rc=$?
expected_c_bad="sinan-verify: broken citation: ${cafe_md}:5 -> src/app.py:777 (has 5 lines)"
(( rc == 1 )) && [ ! -s "$WORK/c-locale-bad.out" ] \
  && [[ "$(cat "$WORK/c-locale-bad.err")" == "$expected_c_bad" ]] \
  && ok "citations emits byte-safe diagnostic on non-ASCII path under LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0" \
  || bad "citations C-locale broken non-ASCII wrong: rc=$rc out=$(cat "$WORK/c-locale-bad.out") err=$(cat "$WORK/c-locale-bad.err")"

PYTHONIOENCODING=ascii \
  "$LV" citations --repo "$cf" --range "$cf_nonascii_bad..$cf_space" \
  >"$WORK/ascii-io-bad.out" 2>"$WORK/ascii-io-bad.err"; rc=$?
(( rc == 1 )) && [ ! -s "$WORK/ascii-io-bad.out" ] \
  && [[ "$(cat "$WORK/ascii-io-bad.err")" == "$expected_c_bad" ]] \
  && ok "citations emits byte-safe diagnostic on non-ASCII path under PYTHONIOENCODING=ascii" \
  || bad "citations PYTHONIOENCODING=ascii broken non-ASCII wrong: rc=$rc out=$(cat "$WORK/ascii-io-bad.out") err=$(cat "$WORK/ascii-io-bad.err")"

# Legacy non-UTF-8 (Latin-1) filename via index-only plumbing (APFS-safe: never written to disk)
cl="$(new_repo cit-latin1)"
latin1_md="$(printf 'docs/r\351sum\351.md')"
cl_latin1="$(git -C "$cl" rev-parse HEAD)"
latin1_blob_ok="$(
  printf '```markdown\nsrc/app.py:999\n```\nLive ref: src/app.py:4\n' \
    | git -C "$cl" hash-object -w --stdin
)"
printf '100644 blob %s\t%s\0' "$latin1_blob_ok" "$latin1_md" \
  | git -C "$cl" update-index -z --index-info
git -C "$cl" commit -qm "docs: latin-1 non-utf8 filename with fence"
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
  "$LV" citations --repo "$cl" --range "$cl_latin1..HEAD" \
  >"$WORK/latin1-ok.out" 2>"$WORK/latin1-ok.err"; rc=$?
(( rc == 0 )) && [ ! -s "$WORK/latin1-ok.err" ] \
  && grep -qF '1 citation(s) verified' "$WORK/latin1-ok.out" \
  && ok "citations resolves index-only legacy Latin-1 non-UTF-8 path via ls-tree -z and honors its code fences" \
  || bad "citations legacy Latin-1 path failed: rc=$rc out=$(cat "$WORK/latin1-ok.out") err=$(cat "$WORK/latin1-ok.err")"

cl_latin1_bad="$(git -C "$cl" rev-parse HEAD)"
latin1_blob_bad="$(
  printf '```markdown\nsrc/app.py:999\n```\nLive ref: src/app.py:4\nBroken ref: src/app.py:666\n' \
    | git -C "$cl" hash-object -w --stdin
)"
printf '100644 blob %s\t%s\0' "$latin1_blob_bad" "$latin1_md" \
  | git -C "$cl" update-index -z --index-info
git -C "$cl" commit -qm "docs: broken ref in latin-1 filename"
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
  "$LV" citations --repo "$cl" --range "$cl_latin1_bad..HEAD" \
  >"$WORK/latin1-bad.out" 2>"$WORK/latin1-bad.err"; rc=$?
printf 'sinan-verify: broken citation: %s:5 -> src/app.py:666 (has 5 lines)\n' "$latin1_md" \
  >"$WORK/latin1-bad.exp"
(( rc == 1 )) && [ ! -s "$WORK/latin1-bad.out" ] \
  && cmp -s "$WORK/latin1-bad.err" "$WORK/latin1-bad.exp" \
  && ok "citations preserves exact raw bytes for index-only legacy Latin-1 path in broken citation diagnostic" \
  || bad "citations legacy Latin-1 broken ref wrong: rc=$rc out=$(cat "$WORK/latin1-bad.out") err=$(cat "$WORK/latin1-bad.err")"

# Non-ASCII repo dir and non-ASCII refs preserve os.fsencode bytes under C locale and ISO-8859-1 fsencoding
box_name="$(printf 'repo-b\303\270x')"
box_base="$(printf 'b\303\270x-base')"
box_head="$(printf 'b\303\270x-head')"
box_repo="$(new_repo "$box_name")"
git -C "$box_repo" branch "$box_base"
cat > "$box_repo/$cafe_md" <<'EOF'
```markdown
src/app.py:999
```
Live ref: src/app.py:1
EOF
git -C "$box_repo" add "$cafe_md"
box_latin1_blob="$(
  printf '```markdown\nsrc/app.py:888\n```\nLive ref: src/app.py:2\n' \
    | git -C "$box_repo" hash-object -w --stdin
)"
printf '100644 blob %s\t%s\0' "$box_latin1_blob" "$latin1_md" \
  | git -C "$box_repo" update-index -z --index-info
git -C "$box_repo" commit -qm "docs: utf-8 and index-only latin-1 files on non-ascii ref"
git -C "$box_repo" branch "$box_head"
box_head_sha="$(git -C "$box_repo" rev-parse "$box_head")"

LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
  "$LV" citations --repo "$box_repo" --range "${box_base}..${box_head}" \
  >"$WORK/box-c.out" 2>"$WORK/box-c.err"; rc=$?
(( rc == 0 )) && [ ! -s "$WORK/box-c.err" ] \
  && grep -qF '2 citation(s) verified across 2 file(s)' "$WORK/box-c.out" \
  && ok "citations handles non-ASCII repo path and refs under LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0" \
  || bad "citations non-ASCII repo/refs under C locale failed: rc=$rc out=$(cat "$WORK/box-c.out") err=$(cat "$WORK/box-c.err")"

unicode_path_dir="$WORK/$(printf '\345\267\245\345\205\267')"
mkdir -p "$unicode_path_dir"
out="$(PATH="$unicode_path_dir:$PATH" env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - \
  "$LV" "$box_repo" "$box_base" "$box_head" "$box_head_sha" <<'PY' 2>&1
import argparse
import importlib.machinery
import importlib.util
import os
import sys
import types
from pathlib import Path

lv_path, raw_repo, raw_base, raw_head, head_sha = sys.argv[1:6]
loader = importlib.machinery.SourceFileLoader("sinan_verify_mod", lv_path)
spec = importlib.util.spec_from_loader(loader.name, loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

# Simulate an ISO-8859-1 filesystem locale: raw OS bytes of repo and refs were
# decoded as latin-1 into sys.argv, so os.fsencode must encode via latin-1
# (whereas _to_fs_bytes would UTF-8 double-encode them).
latin1_repo = Path(os.fsencode(raw_repo).decode("latin-1"))
latin1_base = os.fsencode(raw_base).decode("latin-1")
latin1_head = os.fsencode(raw_head).decode("latin-1")
latin1_range = f"{latin1_base}..{latin1_head}"

orig_os = mod.os
orig_require_repo = mod.require_repo
orig_write_out = mod.write_out
orig_write_err = mod.write_err
captured_out: list[str] = []
captured_err: list[str] = []

def latin1_fsencode(value: str | bytes | os.PathLike[str] | os.PathLike[bytes]) -> bytes:
    raw = os.fspath(value)
    return raw if isinstance(raw, bytes) else raw.encode("latin-1", "surrogateescape")

try:
    mod.os = types.SimpleNamespace(fsencode=latin1_fsencode)

    assert mod.git_optional(latin1_repo, "rev-parse", "--is-inside-work-tree") == "true"
    assert mod.git(latin1_repo, "rev-parse", "--verify", latin1_head).strip() == head_sha

    def fake_require_repo(value: str, label: str = "--repo") -> Path:
        repo = Path(value)
        assert mod.git_optional(repo, "rev-parse", "--is-inside-work-tree") == "true"
        return repo

    mod.require_repo = fake_require_repo
    mod.write_out = captured_out.append
    mod.write_err = captured_err.append

    rc = mod.cmd_citations(
        argparse.Namespace(repo=str(latin1_repo), range=latin1_range, all_files=False)
    )
    assert rc == 0, (rc, captured_out, captured_err)
    assert not captured_err, captured_err
    assert "2 citation(s) verified across 2 file(s)" in "".join(captured_out), captured_out

    # Failing git() call with raw bytes arg must raise Failure cleanly, never TypeError.
    try:
        mod.git(latin1_repo, "show", b"HEAD:missing-\xe9.md")
    except mod.Failure as exc:
        assert "missing-\udce9.md" in str(exc), repr(str(exc))
    else:
        raise AssertionError("expected Failure on missing bytes git-show spec")
finally:
    mod.os = orig_os
    mod.require_repo = orig_require_repo
    mod.write_out = orig_write_out
    mod.write_err = orig_write_err
PY
)"; rc=$?
(( rc == 0 )) \
  && ok "git() and git_optional() preserve os.fsencode bytes for CLI args while git show preserves UTF-8/surrogateescape paths" \
  || bad "ISO-8859-1 os.fsencode probe failed: rc=$rc $out"

# Deleted-file hunk transition (+++ /dev/null) must exhaust deletion budget before next file header
printf 'old line 1\nold line 2\n' > "$cf/docs/del-a.md"
git -C "$cf" add docs/del-a.md && git -C "$cf" commit -qm "docs: seed file to delete"
cf_del="$(git -C "$cf" rev-parse HEAD)"
git -C "$cf" rm -q docs/del-a.md
cat > "$cf/docs/del-b.md" <<'EOF'
++ /dev/null
Broken after deletion: src/app.py:777
EOF
git -C "$cf" add docs/del-b.md && git -C "$cf" commit -qm "docs: delete file and add ++ /dev/null file"
out="$("$LV" citations --repo "$cf" --range "$cf_del..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/del-b.md:2 -> src/app.py:777 (has 5 lines)" ]] \
  && ok "citations exhausts deleted-file hunk budget before parsing the next file header" \
  || bad "citations deleted-file hunk transition wrong: rc=$rc $out"

# Explicit zero hunk counts (+c,0 deletion-only and -a,0 multi-insertion) and multi-line removal replacement (-a,3 +c,2)
cat > "$cf/docs/hunk-a.md" <<'EOF'
keep 1
drop 1
drop 2
keep 2
EOF
git -C "$cf" add docs/hunk-a.md && git -C "$cf" commit -qm "docs: seed deletion-only hunk file"
cf_hunk_del="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/hunk-a.md" <<'EOF'
keep 1
keep 2
EOF
printf 'Broken after deletion-only hunk: src/app.py:777\n' > "$cf/docs/hunk-b.md"
git -C "$cf" add docs/hunk-a.md docs/hunk-b.md && git -C "$cf" commit -qm "docs: deletion-only hunk +c,0 before next file"
out="$("$LV" citations --repo "$cf" --range "$cf_hunk_del..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/hunk-b.md:1 -> src/app.py:777 (has 5 lines)" ]] \
  && ok "citations honors explicit ,0 new count in deletion-only hunk before next file" \
  || bad "citations deletion-only hunk +c,0 wrong: rc=$rc $out"

cat > "$cf/docs/hunk-ins.md" <<'EOF'
line 1
line 2
line 3
EOF
git -C "$cf" add docs/hunk-ins.md && git -C "$cf" commit -qm "docs: seed multi-insertion hunk file"
cf_hunk_ins="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/hunk-ins.md" <<'EOF'
line 1
Insert 1: src/app.py:666
line 2
line 3
Insert 2: src/app.py:777
EOF
git -C "$cf" add docs/hunk-ins.md && git -C "$cf" commit -qm "docs: two insertion-only -a,0 hunks"
out="$("$LV" citations --repo "$cf" --range "$cf_hunk_ins..HEAD" 2>&1)"; rc=$?
expected_hunk_ins=$(cat <<'EOF'
sinan-verify: broken citation: docs/hunk-ins.md:2 -> src/app.py:666 (has 5 lines)
sinan-verify: broken citation: docs/hunk-ins.md:5 -> src/app.py:777 (has 5 lines)
EOF
)
(( rc == 1 )) && [[ "$out" == "$expected_hunk_ins" ]] \
  && ok "citations honors explicit ,0 old count across multiple insertion-only hunks" \
  || bad "citations insertion-only hunks -a,0 wrong: rc=$rc $out"

cat > "$cf/docs/hunk-rep-a.md" <<'EOF'
k1
k2
k3
k4
old 1
old 2
old 3
k8
EOF
git -C "$cf" add docs/hunk-rep-a.md && git -C "$cf" commit -qm "docs: seed multi-line replacement file"
cf_hunk_rep="$(git -C "$cf" rev-parse HEAD)"
cat > "$cf/docs/hunk-rep-a.md" <<'EOF'
k1
k2
k3
k4
++ b/fake.md src/app.py:888
After multi-line replace: src/app.py:999
k8
EOF
printf 'Next file ref: src/app.py:555\n' > "$cf/docs/hunk-rep-b.md"
git -C "$cf" add docs/hunk-rep-a.md docs/hunk-rep-b.md && git -C "$cf" commit -qm "docs: multi-line removal -5,3 +5,2 with ++ citation before next file"
out="$("$LV" citations --repo "$cf" --range "$cf_hunk_rep..HEAD" 2>&1)"; rc=$?
expected_hunk_rep=$(cat <<'EOF'
sinan-verify: broken citation: docs/hunk-rep-a.md:5 -> src/app.py:888 (has 5 lines)
sinan-verify: broken citation: docs/hunk-rep-a.md:6 -> src/app.py:999 (has 5 lines)
sinan-verify: broken citation: docs/hunk-rep-b.md:1 -> src/app.py:555 (has 5 lines)
EOF
)
(( rc == 1 )) && [[ "$out" == "$expected_hunk_rep" ]] \
  && ok "citations parses multi-line explicit old counts with added ++ citation across file boundary" \
  || bad "citations multi-line removal replacement wrong: rc=$rc $out"

# Same-file multi-hunk transitions: 10+ removal (@@ -2,10 +2,2 @@), insertion-only (@@ -13,0 +6 @@),
# deletion-only (@@ -16,2 +8,0 @@), subsequent insertion (@@ -19,0 +11,2 @@) with empty +/- lines and ++ citations
printf '%s\n' \
  'k1' \
  'del 1' 'del 2' 'del 3' 'del 4' 'del 5' 'del 6' 'del 7' 'del 8' 'del 9' 'del 10' \
  'k12' 'k13' 'k14' 'k15' \
  'drop 1' '' \
  'k18' 'k19' 'k20' > "$cf/docs/multi-hunk.md"
git -C "$cf" add docs/multi-hunk.md && git -C "$cf" commit -qm "docs: seed same-file multi-hunk fixture"
cf_multi_hunk="$(git -C "$cf" rev-parse HEAD)"
printf '%s\n' \
  'k1' \
  '' '++ Hunk1: src/app.py:666' \
  'k12' 'k13' \
  '++ Hunk2: src/app.py:777' \
  'k14' 'k15' \
  'k18' 'k19' \
  '' '++ Hunk4: src/app.py:888' \
  'k20' > "$cf/docs/multi-hunk.md"
git -C "$cf" add docs/multi-hunk.md && git -C "$cf" commit -qm "docs: same-file multi-hunk transitions with empty +/- lines"
out="$("$LV" citations --repo "$cf" --range "$cf_multi_hunk..HEAD" 2>&1)"; rc=$?
expected_multi_hunk=$(cat <<'EOF'
sinan-verify: broken citation: docs/multi-hunk.md:3 -> src/app.py:666 (has 5 lines)
sinan-verify: broken citation: docs/multi-hunk.md:6 -> src/app.py:777 (has 5 lines)
sinan-verify: broken citation: docs/multi-hunk.md:12 -> src/app.py:888 (has 5 lines)
EOF
)
(( rc == 1 )) && [[ "$out" == "$expected_multi_hunk" ]] \
  && ok "citations tracks multi-digit old counts, +c,0 retention, and empty +/- budgets across same-file hunks" \
  || bad "citations same-file multi-hunk transitions wrong: rc=$rc $out"

# Ordinary space-prefixed context lines (GIT_DIFF_OPTS=-u3) must advance line numbers past closing fence
cat > "$cf/docs/ctx-fence.md" <<'EOF'
```md
src/app.py:999
```
EOF
git -C "$cf" add docs/ctx-fence.md && git -C "$cf" commit -qm "docs: seed fenced file for space context check"
cf_ctx="$(git -C "$cf" rev-parse HEAD)"
printf '++ See src/app.py:77\n' >> "$cf/docs/ctx-fence.md"
git -C "$cf" add docs/ctx-fence.md && git -C "$cf" commit -qm "docs: add ++ broken citation right after closing fence"
out="$(GIT_DIFF_OPTS=-u3 "$LV" citations --repo "$cf" --range "$cf_ctx..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: docs/ctx-fence.md:4 -> src/app.py:77 (has 5 lines)" ]] \
  && ok "citations accounts for space-prefixed context lines under GIT_DIFF_OPTS=-u3" \
  || bad "citations space-prefixed context lines wrong: rc=$rc $out"

# Git diff config resilience: suppressBlankEmpty + interHunkContext, dstPrefix, noPrefix, mnemonicPrefix
cc="$(new_repo cit-gitcfg)"
printf 'line 1\n\nline 3\n' > "$cc/docs/a-blank.md"
git -C "$cc" add docs/a-blank.md && git -C "$cc" commit -qm "docs: seed blank-separated file"
cc_blank="$(git -C "$cc" rev-parse HEAD)"
printf 'line 1 edited\n\nline 3 edited\n' > "$cc/docs/a-blank.md"
cafe_blank_md="$(printf 'docs/caf\303\251-blank.md')"
printf 'Broken after blank context: src/app.py:777\n' > "$cc/$cafe_blank_md"
git -C "$cc" add docs/a-blank.md "$cafe_blank_md" && git -C "$cc" commit -qm "docs: two edits around blank line plus non-ascii broken citation"
git -C "$cc" config diff.interHunkContext 1
git -C "$cc" config diff.suppressBlankEmpty true
out="$("$LV" citations --repo "$cc" --range "$cc_blank..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: ${cafe_blank_md}:1 -> src/app.py:777 (has 5 lines)" ]] \
  && ok "citations stays synchronized under diff.interHunkContext=1 and diff.suppressBlankEmpty=true" \
  || bad "citations blank context config failed: rc=$rc $out"
git -C "$cc" config --unset diff.interHunkContext
git -C "$cc" config --unset diff.suppressBlankEmpty

# Direct hunk parser probe: empty context line (raw_line == "") inside active hunk stays balanced
out="$(env -u PYTHONOPTIMIZE PYTHONDONTWRITEBYTECODE=1 python3 -B - "$LV" <<'PY' 2>&1
import importlib.machinery
import importlib.util
import sys

loader = importlib.machinery.SourceFileLoader("sinan_verify_mod", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

# Synthetic unified diff with diff.suppressBlankEmpty=true empty context line
diff_text = (
    "diff --git a/docs/a-blank.md b/docs/a-blank.md\n"
    "--- a/docs/a-blank.md\n"
    "+++ b/docs/a-blank.md\n"
    "@@ -1,3 +1,3 @@\n"
    "-line 1\n"
    "+line 1 edited\n"
    "\n"
    "-line 3\n"
    "+line 3 edited\n"
    "diff --git a/docs/next.md b/docs/next.md\n"
    "--- /dev/null\n"
    "+++ b/docs/next.md\n"
    "@@ -0,0 +1,1 @@\n"
    "+Broken: src/app.py:777\n"
)
got = mod.parse_added_diff_lines(diff_text)
expected = [
    ("docs/a-blank.md", 1, "line 1 edited"),
    ("docs/a-blank.md", 3, "line 3 edited"),
    ("docs/next.md", 1, "Broken: src/app.py:777"),
]
assert got == expected, (got, expected)

# Unified diff with ordinary space-prefixed context lines before an added ++ line and a second file
ctx_diff = (
    "diff --git a/docs/ctx.md b/docs/ctx.md\n"
    "--- a/docs/ctx.md\n"
    "+++ b/docs/ctx.md\n"
    "@@ -1,3 +1,4 @@\n"
    " ```md\n"
    " src/app.py:999\n"
    " ```\n"
    "+++ See src/app.py:77\n"
    "diff --git a/docs/after.md b/docs/after.md\n"
    "--- /dev/null\n"
    "+++ b/docs/after.md\n"
    "@@ -0,0 +1,1 @@\n"
    "+After: src/app.py:88\n"
)
got_ctx = mod.parse_added_diff_lines(ctx_diff)
expected_ctx = [
    ("docs/ctx.md", 4, "++ See src/app.py:77"),
    ("docs/after.md", 1, "After: src/app.py:88"),
]
assert got_ctx == expected_ctx, (got_ctx, expected_ctx)
PY
)"; rc=$?
(( rc == 0 )) \
  && ok "parse_added_diff_lines accounts for blank-suppressed and space-prefixed context lines inside active hunks" \
  || bad "parse_added_diff_lines context probe failed: rc=$rc $out"

# diff.dstPrefix=new/ on a space-containing Markdown file with only a fenced broken example
cc_dst="$(git -C "$cc" rev-parse HEAD)"
cat > "$cc/docs/spaced dst.md" <<'EOF'
```markdown
src/app.py:999
```
EOF
git -C "$cc" add "docs/spaced dst.md" && git -C "$cc" commit -qm "docs: space path with fenced broken ref"
git -C "$cc" config diff.dstPrefix new/
out="$("$LV" citations --repo "$cc" --range "$cc_dst..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"0 citation(s) verified"* ]] \
  && ok "citations ignores diff.dstPrefix=new/ and honors fences in space-containing Markdown file" \
  || bad "citations diff.dstPrefix=new/ failed: rc=$rc $out"
git -C "$cc" config --unset diff.dstPrefix

# diff.noPrefix=true and diff.mnemonicPrefix=true on a real b/my notes.md path
mkdir -p "$cc/b"
cc_noprefix="$(git -C "$cc" rev-parse HEAD)"
cat > "$cc/b/my notes.md" <<'EOF'
```markdown
src/app.py:999
```
Live ref: src/app.py:1
EOF
git -C "$cc" add "b/my notes.md" && git -C "$cc" commit -qm "docs: real b/my notes.md with fence"
git -C "$cc" config diff.noPrefix true
out="$("$LV" citations --repo "$cc" --range "$cc_noprefix..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations ignores diff.noPrefix=true and preserves real b/ prefix with fences" \
  || bad "citations diff.noPrefix=true valid failed: rc=$rc $out"

cc_noprefix_bad="$(git -C "$cc" rev-parse HEAD)"
printf 'Broken ref: src/app.py:888\n' >> "$cc/b/my notes.md"
git -C "$cc" add "b/my notes.md" && git -C "$cc" commit -qm "docs: broken ref in b/my notes.md"
out="$("$LV" citations --repo "$cc" --range "$cc_noprefix_bad..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: b/my notes.md:5 -> src/app.py:888 (has 5 lines)" ]] \
  && ok "citations reports exact b/my notes.md path under diff.noPrefix=true" \
  || bad "citations diff.noPrefix=true broken ref wrong: rc=$rc $out"
git -C "$cc" config --unset diff.noPrefix

git -C "$cc" config diff.mnemonicPrefix true
out="$("$LV" citations --repo "$cc" --range "$cc_noprefix_bad..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: b/my notes.md:5 -> src/app.py:888 (has 5 lines)" ]] \
  && ok "citations ignores diff.mnemonicPrefix=true and reports exact b/my notes.md path" \
  || bad "citations diff.mnemonicPrefix=true broken ref wrong: rc=$rc $out"
git -C "$cc" config --unset diff.mnemonicPrefix

# diff.external=true must be bypassed via --no-ext-diff on non-ASCII/spaced Markdown file with ++ citation
cafe_ext_md="$(printf 'docs/caf\303\251 ext.md')"
cc_ext="$(git -C "$cc" rev-parse HEAD)"
printf '++ src/app.py:888\n' > "$cc/$cafe_ext_md"
git -C "$cc" add "$cafe_ext_md" && git -C "$cc" commit -qm "docs: non-ascii space file with ++ broken citation"
git -C "$cc" config diff.external true
out="$("$LV" citations --repo "$cc" --range "$cc_ext..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: ${cafe_ext_md}:1 -> src/app.py:888 (has 5 lines)" ]] \
  && ok "citations bypasses diff.external via --no-ext-diff and reports broken ++ citation" \
  || bad "citations diff.external bypass failed: rc=$rc $out"
git -C "$cc" config --unset diff.external

# diff.<driver>.textconv: git show --textconv aligns Markdown fence line numbers with git diff
printf '*.md diff=article\n' > "$cc/.gitattributes"
git -C "$cc" add .gitattributes && git -C "$cc" commit -qm "gitattributes: enable article textconv for markdown"
git -C "$cc" config diff.article.textconv "sed '1,3d'"
cafe_article_md="$(printf 'docs/caf\303\251 article.md')"
cc_textconv_ok="$(git -C "$cc" rev-parse HEAD)"
cat > "$cc/$cafe_article_md" <<'EOF'
---
title: Demo
---
```markdown
src/app.py:999
```
Live ok: src/app.py:1
EOF
git -C "$cc" add "$cafe_article_md" && git -C "$cc" commit -qm "docs: frontmatter + fenced broken ref under textconv"
out="$("$LV" citations --repo "$cc" --range "$cc_textconv_ok..HEAD" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"1 citation(s) verified"* ]] \
  && ok "citations aligns Markdown fences with diff.<driver>.textconv so fenced refs do not false-positive" \
  || bad "citations textconv fenced ref failed: rc=$rc $out"

cc_textconv_bad="$(git -C "$cc" rev-parse HEAD)"
printf 'Broken after fence: src/app.py:888\n' >> "$cc/$cafe_article_md"
git -C "$cc" add "$cafe_article_md" && git -C "$cc" commit -qm "docs: live broken ref after fence under textconv"
out="$("$LV" citations --repo "$cc" --range "$cc_textconv_bad..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: ${cafe_article_md}:5 -> src/app.py:888 (has 5 lines)" ]] \
  && ok "citations catches live broken ref after fence on textconv-aligned line under diff.<driver>.textconv" \
  || bad "citations textconv live broken ref wrong: rc=$rc $out"
git -C "$cc" config --unset diff.article.textconv

# diff.<driver>.textconv must remain active on git diff so UTF-16 .txt documents are still checked
printf '*.txt diff=utf16\n' >> "$cc/.gitattributes"
git -C "$cc" add .gitattributes && git -C "$cc" commit -qm "gitattributes: enable utf16 textconv for txt"
git -C "$cc" config diff.utf16.textconv \
  "python3 -c 'import pathlib, sys; sys.stdout.buffer.write(pathlib.Path(sys.argv[1]).read_bytes().decode(\"utf-16\").encode(\"utf-8\"))'"
cafe_utf16_txt="$(printf 'docs/caf\303\251.txt')"
cc_utf16="$(git -C "$cc" rev-parse HEAD)"
python3 -c 'import pathlib, sys; pathlib.Path(sys.argv[1]).write_bytes("reference src/app.py:99\n".encode("utf-16"))' \
  "$cc/$cafe_utf16_txt"
git -C "$cc" add "$cafe_utf16_txt" && git -C "$cc" commit -qm "docs: utf16 txt document with broken citation"
out="$("$LV" citations --repo "$cc" --range "$cc_utf16..HEAD" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == "sinan-verify: broken citation: ${cafe_utf16_txt}:1 -> src/app.py:99 (has 5 lines)" ]] \
  && ok "citations checks UTF-16 .txt document converted via diff.<driver>.textconv" \
  || bad "citations utf16 textconv document wrong: rc=$rc $out"
git -C "$cc" config --unset diff.utf16.textconv

# Bytecode hygiene: importing sinan_defs writes no __pycache__ beside it
mkdir -p "$WORK/cache-bin"
cp "$SRC/bin/sinan-verify" "$SRC/bin/sinan_defs.py" "$WORK/cache-bin/"
out="$(env -u PYTHONDONTWRITEBYTECODE "$WORK/cache-bin/sinan-verify" citations --repo "$cf" --range "$cf_bt4..$cf_bt4_after" 2>&1)"; rc=$?
(( rc == 0 )) && [ ! -d "$WORK/cache-bin/__pycache__" ] \
  && ok "sinan-verify writes no __pycache__ beside sinan_defs.py" \
  || bad "sinan-verify bytecode check failed: rc=$rc $out"

# Standalone sinan-verify missing sibling sinan_defs.py exits 2 with a clean diagnostic
mkdir -p "$WORK/solo-bin"
cp "$SRC/bin/sinan-verify" "$WORK/solo-bin/"
"$WORK/solo-bin/sinan-verify" citations --repo "$cf" --range "$cf_bt4..$cf_bt4_after" \
  >"$WORK/solo.out" 2>"$WORK/solo.err"; rc=$?
err_lines="$(wc -l < "$WORK/solo.err")"
(( rc == 2 )) && [ ! -s "$WORK/solo.out" ] && (( err_lines == 1 )) \
  && grep -q '^sinan-verify: .*sinan_defs\.py' "$WORK/solo.err" \
  && ! grep -q 'Traceback' "$WORK/solo.err" \
  && ok "sinan-verify missing sibling sinan_defs.py exits 2 with a clean one-line stderr diagnostic" \
  || bad "sinan-verify missing sinan_defs.py wrong: rc=$rc lines=$err_lines out=$(cat "$WORK/solo.out") err=$(cat "$WORK/solo.err")"

# Even when PYTHONPATH names another copy of sinan_defs.py, missing sibling is rejected
PYTHONPATH="$SRC/bin" "$WORK/solo-bin/sinan-verify" citations --repo "$cf" --range "$cf_bt4..$cf_bt4_after" \
  >"$WORK/solo-pypath.out" 2>"$WORK/solo-pypath.err"; rc=$?
err_lines="$(wc -l < "$WORK/solo-pypath.err")"
(( rc == 2 )) && [ ! -s "$WORK/solo-pypath.out" ] && (( err_lines == 1 )) \
  && grep -q '^sinan-verify: .*sinan_defs\.py' "$WORK/solo-pypath.err" \
  && ! grep -q 'Traceback' "$WORK/solo-pypath.err" \
  && ok "sinan-verify rejects missing sibling sinan_defs.py even when PYTHONPATH names another copy" \
  || bad "sinan-verify missing sinan_defs.py with PYTHONPATH wrong: rc=$rc lines=$err_lines out=$(cat "$WORK/solo-pypath.out") err=$(cat "$WORK/solo-pypath.err")"

# --- tree-match (negative cases before positive) -----------------------------
t="$(new_repo tree)"
tree1="$(git -C "$t" rev-parse 'HEAD^{tree}')"

# Negative case 1: 1-byte file edit invalidates tree match
printf 'x' >> "$t/src/app.py"
git -C "$t" add src/app.py && git -C "$t" commit -qm "one byte edit"
out="$("$LV" tree-match --repo "$t" --expected-tree "$tree1" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match refuses reuse after a 1-byte file edit" \
  || bad "tree-match accepted edited tree: rc=$rc $out"

# Negative case 2: file mode change invalidates tree match
tree2="$(git -C "$t" rev-parse 'HEAD^{tree}')"
chmod +x "$t/src/app.py"
git -C "$t" add src/app.py && git -C "$t" commit -qm "mode change"
out="$("$LV" tree-match --repo "$t" --expected-tree "$tree2" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match refuses reuse after a file mode change" \
  || bad "tree-match accepted mode-changed tree: rc=$rc $out"

# Positive case 1: exact match on HEAD
tree3="$(git -C "$t" rev-parse 'HEAD^{tree}')"
out="$("$LV" tree-match --repo "$t" --expected-tree "$tree3" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"tree matches"* ]] \
  && ok "tree-match passes on matching HEAD tree hash" \
  || bad "tree-match failed on exact match: rc=$rc $out"

# Positive case 2: commit message amend preserves tree hash
git -C "$t" commit --amend -qm "amended commit message only"
out="$("$LV" tree-match --repo "$t" --expected-tree "$tree3" 2>&1)"; rc=$?
(( rc == 0 )) && ok "tree-match passes after message-only amend" \
  || bad "tree-match failed after message-only amend: rc=$rc $out"

# Positive case 3: explicit --rev
out="$("$LV" tree-match --repo "$t" --expected-tree "$tree1" --rev HEAD~2 2>&1)"; rc=$?
(( rc == 0 )) && ok "tree-match passes with explicit --rev" \
  || bad "tree-match failed with explicit --rev: rc=$rc $out"

# Abbreviated SHA refused as usage error (exit 2)
out="$("$LV" tree-match --repo "$t" --expected-tree "${tree3:0:12}" 2>&1)"; rc=$?
(( rc == 2 )) && ok "tree-match rejects abbreviated tree hash with exit 2" \
  || bad "tree-match short sha: rc=$rc $out"

# Omitted --ignore-dir output remains byte-identical to parent behavior (including trailing LF)
"$LV" tree-match --repo "$t" --expected-tree "$tree3" >"$WORK/tm-exact.out" 2>"$WORK/tm-exact.err"; rc=$?
printf 'ok   tree matches for HEAD: %s\n' "$tree3" >"$WORK/tm-exact.exp"
(( rc == 0 )) && cmp -s "$WORK/tm-exact.exp" "$WORK/tm-exact.out" && [[ ! -s "$WORK/tm-exact.err" ]] \
  && ok "tree-match without --ignore-dir keeps exact raw stdout/stderr bytes on match" \
  || bad "tree-match without --ignore-dir match bytes drifted: rc=$rc out=[$(cat "$WORK/tm-exact.out")] err=[$(cat "$WORK/tm-exact.err")]"

"$LV" tree-match --repo "$t" --expected-tree "$tree1" >"$WORK/tm-miss.out" 2>"$WORK/tm-miss.err"; rc=$?
printf 'sinan-verify: tree mismatch for HEAD: actual %s != expected %s\n' "$tree3" "$tree1" >"$WORK/tm-miss.exp"
(( rc == 1 )) && [[ ! -s "$WORK/tm-miss.out" ]] && cmp -s "$WORK/tm-miss.exp" "$WORK/tm-miss.err" \
  && ok "tree-match without --ignore-dir keeps exact raw stdout/stderr bytes on mismatch" \
  || bad "tree-match without --ignore-dir mismatch bytes drifted: rc=$rc out=[$(cat "$WORK/tm-miss.out")] err=[$(cat "$WORK/tm-miss.err")]"

# --- tree-match --ignore-dir -------------------------------------------------
ti="$(new_repo tree-ignore)"
mkdir -p "$ti/.sinan/runs" "$ti/audit/logs"
printf 'run 1\n' > "$ti/.sinan/runs/20261217-a.md"
printf 'log 1\n' > "$ti/audit/logs/l1.txt"
git -C "$ti" add -A && git -C "$ti" commit -qm "base with runs and audit"
ti_base_commit="$(git -C "$ti" rev-parse HEAD)"
ti_base_tree="$(git -C "$ti" rev-parse 'HEAD^{tree}')"
ti_base_blob="$(git -C "$ti" rev-parse 'HEAD:src/app.py')"

# Fail-closed --ignore-dir argument validation (exit 2)
bad_ignore_dirs=(
  ""
  "   "
  "/"
  "/etc"
  "/.sinan/runs"
  "."
  "./"
  "./.sinan/runs"
  ".sinan/./runs"
  ".sinan/runs/."
  ".."
  "../runs"
  ".sinan/../runs"
  ".sinan/runs/.."
  ".sinan//runs"
  '.sinan\runs'
  ".sinan/*"
  ".sinan/run?"
  ".sinan/[r]uns"
  ".sinan/[runs"
  ".sinan/runs]"
  ":(exclude).sinan/runs"
  ":(top).sinan/runs"
  ":!.sinan/runs"
  "a/:(glob)b"
)
bad_arg_ok=1
for bad_dir in "${bad_ignore_dirs[@]}"; do
  out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --ignore-dir "$bad_dir" 2>&1)"; rc=$?
  if (( rc != 2 )); then
    bad "tree-match --ignore-dir accepted invalid arg [$bad_dir]: rc=$rc $out"
    bad_arg_ok=0
  fi
done
(( bad_arg_ok == 1 )) && ok "tree-match --ignore-dir rejects all ${#bad_ignore_dirs[@]} malformed path/glob/magic forms with exit 2"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --ignore-dir .sinan/runs --ignore-dir 'audit/*' 2>&1)"; rc=$?
(( rc == 2 )) && [[ "$out" == *"invalid --ignore-dir"* ]] \
  && ok "tree-match --ignore-dir rejects an invalid subsequent repeatable argument with exit 2" \
  || bad "tree-match --ignore-dir accepted invalid second argument: rc=$rc $out"

# NUL byte cannot cross POSIX argv; verify normalize_ignore_dir rejects it in-process
python3 -B - "$LV" <<'PY'
import importlib.machinery, importlib.util, sys
path = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("sinan_verify_mod", path)
spec = importlib.util.spec_from_loader("sinan_verify_mod", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
try:
    mod.normalize_ignore_dir(".sinan/runs\x00x")
except mod.Usage as exc:
    assert "NUL" in str(exc), f"unexpected Usage message: {exc}"
else:
    raise SystemExit("normalize_ignore_dir accepted a NUL byte")
PY
(( $? == 0 )) && ok "tree-match normalize_ignore_dir rejects NUL bytes with Usage (exit 2)" \
  || bad "tree-match normalize_ignore_dir failed to reject NUL bytes"

# Unknown expected tree and non-tree SHAs (commit SHA, blob SHA) fail closed (exit 1)
unknown_sha="0000000000000000000000000000000000000000"
out="$("$LV" tree-match --repo "$ti" --expected-tree "$unknown_sha" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"does not name a tree"* ]] \
  && ok "tree-match --ignore-dir refuses unknown expected tree SHA" \
  || bad "tree-match --ignore-dir accepted unknown tree SHA: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_commit" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"does not name a tree"* ]] \
  && ok "tree-match --ignore-dir refuses commit SHA passed as --expected-tree" \
  || bad "tree-match --ignore-dir accepted commit SHA as --expected-tree: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_blob" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"does not name a tree"* ]] \
  && ok "tree-match --ignore-dir refuses blob SHA passed as --expected-tree" \
  || bad "tree-match --ignore-dir accepted blob SHA as --expected-tree: rc=$rc $out"

# Build reachable tree states off ti_base_commit for targeted + differential checks:
# Note on excluded states in the differential table below:
#   - NUL-byte CLI values cannot cross POSIX execve argv (tested in-process above).
#   - Legacy non-injective multibyte locales (e.g. Big5/EUC-JP) are outside exact
#     sys.argv byte-matching fidelity per the stdlib argv contract.
ti_make_state() { # $1 branch name; leaves branch checked out at ti_base_commit
  git -C "$ti" checkout -q -B "$1" "$ti_base_commit"
}

# State 1: identical tree
ti_make_state st-identical
st_identical="$(git -C "$ti" rev-parse HEAD)"

# State 2: report-only add
ti_make_state st-runs-add
printf 'run 2\n' > "$ti/.sinan/runs/20261217-b.md"
git -C "$ti" add -A && git -C "$ti" commit -qm "add run report"
st_runs_add="$(git -C "$ti" rev-parse HEAD)"

# State 3: report-only modify
ti_make_state st-runs-mod
printf 'run 1 edited\n' > "$ti/.sinan/runs/20261217-a.md"
git -C "$ti" add -A && git -C "$ti" commit -qm "modify run report"
st_runs_mod="$(git -C "$ti" rev-parse HEAD)"

# State 4: report-only delete (removes .sinan/runs subtree completely)
ti_make_state st-runs-del
git -C "$ti" rm -rq .sinan/runs && git -C "$ti" commit -qm "delete run reports dir"
st_runs_del="$(git -C "$ti" rev-parse HEAD)"

# State 5: non-report code edit
ti_make_state st-code-edit
printf '# changed\n' >> "$ti/src/app.py"
git -C "$ti" add -A && git -C "$ti" commit -qm "edit code"
st_code_edit="$(git -C "$ti" rev-parse HEAD)"

# State 6: non-report mode change
ti_make_state st-code-mode
chmod +x "$ti/src/app.py"
git -C "$ti" add -A && git -C "$ti" commit -qm "chmod code"
st_code_mode="$(git -C "$ti" rev-parse HEAD)"

# State 7: rename code into ignored dir (even under diff.renames=copies)
ti_make_state st-rename-into-runs
git -C "$ti" mv src/app.py .sinan/runs/app.py
git -C "$ti" commit -qm "rename code into ignored dir"
st_rename_into_runs="$(git -C "$ti" rev-parse HEAD)"

# State 8: copy code into ignored dir + edit original? (pure copy leaves original intact -> matches;
# copy + delete original is rename -> mismatches; also test sibling prefix .sinan/runs-extra/)
ti_make_state st-sibling-prefix
mkdir -p "$ti/.sinan/runs-extra"
printf 'sibling\n' > "$ti/.sinan/runs-extra/sneaky.md"
git -C "$ti" add -A && git -C "$ti" commit -qm "sibling prefix dir"
st_sibling_prefix="$(git -C "$ti" rev-parse HEAD)"

# State 9: replace ignored dir with a regular file
ti_make_state st-file-at-dir
git -C "$ti" rm -rq .sinan/runs
mkdir -p "$ti/.sinan"
printf 'not a directory\n' > "$ti/.sinan/runs"
git -C "$ti" add -A && git -C "$ti" commit -qm "replace dir with file"
st_file_at_dir="$(git -C "$ti" rev-parse HEAD)"

# State 10: replace ignored dir with a symlink
ti_make_state st-symlink-at-dir
git -C "$ti" rm -rq .sinan/runs
mkdir -p "$ti/.sinan"
ln -s ../src/app.py "$ti/.sinan/runs"
git -C "$ti" add -A && git -C "$ti" commit -qm "replace dir with symlink"
st_symlink_at_dir="$(git -C "$ti" rev-parse HEAD)"

# State 11: replace ignored dir with a 160000 gitlink (submodule entry)
ti_make_state st-gitlink-at-dir
git -C "$ti" rm -rq .sinan/runs
git -C "$ti" update-index --add --cacheinfo "160000,1111111111111111111111111111111111111111,.sinan/runs"
git -C "$ti" commit -qm "replace dir with gitlink"
st_gitlink_at_dir="$(git -C "$ti" rev-parse HEAD)"

# State 11b: different 160000 gitlink SHA at the same ignored dir
ti_make_state st-gitlink-at-dir-2
git -C "$ti" rm -rq .sinan/runs
git -C "$ti" update-index --add --cacheinfo "160000,3333333333333333333333333333333333333333,.sinan/runs"
git -C "$ti" commit -qm "replace dir with second gitlink"
st_gitlink_at_dir_2="$(git -C "$ti" rev-parse HEAD)"

# State 12: submodule/gitlink added outside ignored dir
ti_make_state st-submodule-outside
git -C "$ti" update-index --add --cacheinfo "160000,2222222222222222222222222222222222222222,vendor/sub"
git -C "$ti" commit -qm "add gitlink outside runs"
st_submodule_outside="$(git -C "$ti" rev-parse HEAD)"

# State 13: changes in BOTH .sinan/runs AND audit/logs (needs both --ignore-dir flags)
ti_make_state st-two-dirs
printf 'run 3\n' > "$ti/.sinan/runs/20261217-c.md"
printf 'log 2\n' > "$ti/audit/logs/l2.txt"
git -C "$ti" add -A && git -C "$ti" commit -qm "change two dirs"
st_two_dirs="$(git -C "$ti" rev-parse HEAD)"

# State 14: file directly under .sinan/ (sibling of runs, inside .sinan/)
ti_make_state st-sinan-parent
printf 'config\n' > "$ti/.sinan/bindings.md"
git -C "$ti" add -A && git -C "$ti" commit -qm "change .sinan/bindings.md"
st_sinan_parent="$(git -C "$ti" rev-parse HEAD)"

# Enable hostile git diff configs (renames=copies, ignoreSubmodules=all, textconv)
# to verify tree-match --ignore-dir overrides all of them.
git -C "$ti" config diff.renames copies
git -C "$ti" config diff.ignoreSubmodules all
git -C "$ti" config diff.mask.textconv "sh -c 'echo MASKED'"
ti_make_state st-textconv-base
printf '*.py diff=mask\n' > "$ti/.gitattributes"
git -C "$ti" add -A && git -C "$ti" commit -qm "add textconv attr"
ti_tc_tree="$(git -C "$ti" rev-parse 'HEAD^{tree}')"
printf '# invisible to textconv\n' >> "$ti/src/app.py"
git -C "$ti" add -A && git -C "$ti" commit -qm "edit masked py"
st_textconv_head="$(git -C "$ti" rev-parse HEAD)"

# Targeted checks for key failure modes
out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"tree matches"* && "$out" == *"(ignoring .sinan/runs)"* ]] \
  && ok "tree-match --ignore-dir matches report-only diff" \
  || bad "tree-match --ignore-dir failed on report-only diff: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs/ 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"(ignoring .sinan/runs)"* ]] \
  && ok "tree-match --ignore-dir normalizes trailing slash" \
  || bad "tree-match --ignore-dir trailing slash failed: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_code_edit" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses non-report code edit" \
  || bad "tree-match --ignore-dir accepted code edit: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_rename_into_runs" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses rename of code into ignored dir even with diff.renames=copies" \
  || bad "tree-match --ignore-dir accepted rename into ignored dir: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_file_at_dir" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses replacing ignored dir with a regular file" \
  || bad "tree-match --ignore-dir accepted file replacing ignored dir: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_symlink_at_dir" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses replacing ignored dir with a symlink" \
  || bad "tree-match --ignore-dir accepted symlink replacing ignored dir: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_gitlink_at_dir" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses replacing ignored dir with a gitlink/submodule" \
  || bad "tree-match --ignore-dir accepted gitlink replacing ignored dir: rc=$rc $out"

# Reverse-direction gitlink replacement (expected tree has gitlink; target replaces with dir or deletes it)
st_gitlink_tree="$(git -C "$ti" rev-parse "${st_gitlink_at_dir}^{tree}")"
out="$("$LV" tree-match --repo "$ti" --expected-tree "$st_gitlink_tree" --rev "$st_identical" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses replacing expected gitlink with a directory" \
  || bad "tree-match --ignore-dir accepted replacing expected gitlink with directory: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$st_gitlink_tree" --rev "$st_runs_del" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses deleting expected gitlink at ignored path" \
  || bad "tree-match --ignore-dir accepted deleting expected gitlink: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$st_gitlink_tree" --rev "$st_gitlink_at_dir" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) \
  && ok "tree-match --ignore-dir matches when expected and target carry the identical gitlink" \
  || bad "tree-match --ignore-dir rejected identical gitlink: rc=$rc $out"

# Gitlink-to-different-gitlink change on a second repeated --ignore-dir must fail closed (exit 1)
out="$("$LV" tree-match --repo "$ti" --expected-tree "$st_gitlink_tree" --rev "$st_gitlink_at_dir_2" --ignore-dir audit/logs --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses gitlink-to-different-gitlink change on a second repeated --ignore-dir" \
  || bad "tree-match --ignore-dir accepted changed gitlink on second --ignore-dir: rc=$rc $out"

# Repeated sibling-prefix --ignore-dir must not prune .sinan/runs under .sinan/run
out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/run --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"(ignoring .sinan/run, .sinan/runs)"* ]] \
  && ok "tree-match --ignore-dir preserves sibling-prefix directories in prune_nested_ignore_dirs" \
  || bad "tree-match --ignore-dir wrongly pruned sibling-prefix dir: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_submodule_outside" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses submodule change outside ignored dir even with diff.ignoreSubmodules=all" \
  || bad "tree-match --ignore-dir accepted submodule change outside ignored dir: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti" --expected-tree "$ti_tc_tree" --rev "$st_textconv_head" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir refuses edit masked by diff textconv driver" \
  || bad "tree-match --ignore-dir let textconv mask a code edit: rc=$rc $out"

# External diff driver must not mask a non-report code edit (--no-ext-diff)
out="$(GIT_EXTERNAL_DIFF=true GIT_EXTERNAL_DIFF_TRUST_EXIT_CODE=1 \
  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_code_edit" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir ignores GIT_EXTERNAL_DIFF via --no-ext-diff" \
  || bad "tree-match --ignore-dir let GIT_EXTERNAL_DIFF mask a code edit: rc=$rc $out"

# Narrowly scoped git wrapper proving cmd_tree_match passes --no-renames, --no-textconv,
# and --no-ext-diff to git diff (portable to Git < 2.46 and safe with literal $ in $WORK).
mkdir -p "$WORK/git-wrap"
real_git="$(command -v git)"
cat > "$WORK/git-wrap/git" <<'EOF'
#!/usr/bin/env bash
if [[ "$3" == "diff" ]]; then
  printf '%s\n' "$@" > "$SINAN_DIFF_ARGS_LOG"
fi
exec "$SINAN_REAL_GIT" "$@"
EOF
chmod +x "$WORK/git-wrap/git"
rm -f "$WORK/git-wrap/diff-args.txt"
out="$(SINAN_DIFF_ARGS_LOG="$WORK/git-wrap/diff-args.txt" SINAN_REAL_GIT="$real_git" PATH="$WORK/git-wrap:$PATH" \
  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) && [[ -s "$WORK/git-wrap/diff-args.txt" ]] \
  && grep -qxF -- '--no-renames' "$WORK/git-wrap/diff-args.txt" \
  && ! grep -qE '^(--find-renames|-M)' "$WORK/git-wrap/diff-args.txt" \
  && ok "tree-match --ignore-dir passes --no-renames explicitly to git diff" \
  || bad "tree-match --ignore-dir did not pass --no-renames to git diff: rc=$rc args=$(tr '\n' ' ' < "$WORK/git-wrap/diff-args.txt" 2>/dev/null) out=$out"
(( rc == 0 )) && [[ -s "$WORK/git-wrap/diff-args.txt" ]] \
  && grep -qxF -- '--no-textconv' "$WORK/git-wrap/diff-args.txt" \
  && ! grep -qxF -- '--textconv' "$WORK/git-wrap/diff-args.txt" \
  && ok "tree-match --ignore-dir passes --no-textconv explicitly to git diff" \
  || bad "tree-match --ignore-dir did not pass --no-textconv to git diff: rc=$rc args=$(tr '\n' ' ' < "$WORK/git-wrap/diff-args.txt" 2>/dev/null) out=$out"
(( rc == 0 )) && [[ -s "$WORK/git-wrap/diff-args.txt" ]] \
  && grep -qxF -- '--no-ext-diff' "$WORK/git-wrap/diff-args.txt" \
  && ! grep -qxF -- '--ext-diff' "$WORK/git-wrap/diff-args.txt" \
  && ok "tree-match --ignore-dir passes --no-ext-diff explicitly to git diff" \
  || bad "tree-match --ignore-dir did not pass --no-ext-diff to git diff: rc=$rc args=$(tr '\n' ' ' < "$WORK/git-wrap/diff-args.txt" 2>/dev/null) out=$out"

# Inherited Git pathspec environment variables must never weaken or break tree-match --ignore-dir
out="$(GIT_LITERAL_PATHSPECS=1 "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_code_edit" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir ignores inherited GIT_LITERAL_PATHSPECS=1 on code edit" \
  || bad "tree-match --ignore-dir weakened by GIT_LITERAL_PATHSPECS=1 on code edit: rc=$rc $out"

out="$(GIT_LITERAL_PATHSPECS=1 "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_gitlink_at_dir" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir ignores inherited GIT_LITERAL_PATHSPECS=1 on gitlink replacement" \
  || bad "tree-match --ignore-dir weakened by GIT_LITERAL_PATHSPECS=1 on gitlink: rc=$rc $out"

out="$(GIT_ICASE_PATHSPECS=1 "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) \
  && ok "tree-match --ignore-dir ignores inherited GIT_ICASE_PATHSPECS=1 on report-only diff" \
  || bad "tree-match --ignore-dir broken by GIT_ICASE_PATHSPECS=1: rc=$rc $out"

out="$(GIT_GLOB_PATHSPECS=1 GIT_NOGLOB_PATHSPECS=1 "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) \
  && ok "tree-match --ignore-dir ignores inherited GIT_GLOB_PATHSPECS/GIT_NOGLOB_PATHSPECS on report-only diff" \
  || bad "tree-match --ignore-dir broken by GIT_GLOB_PATHSPECS/GIT_NOGLOB_PATHSPECS: rc=$rc $out"

# Subdirectory --repo invocation must still diff the full repository tree (including gitlinks and diff.relative=true)
git -C "$ti" checkout -q "$ti_base_commit"
out="$("$LV" tree-match --repo "$ti/audit" --expected-tree "$ti_base_tree" --rev "$st_code_edit" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir from a repo subdirectory still catches root-level code edits" \
  || bad "tree-match --ignore-dir from subdirectory missed root-level edit: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti/audit" --expected-tree "$ti_base_tree" --rev "$st_gitlink_at_dir" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir from a repo subdirectory catches directory-to-gitlink replacement via --full-tree" \
  || bad "tree-match --ignore-dir from subdirectory missed gitlink replacement: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti/audit" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) \
  && ok "tree-match --ignore-dir from a repo subdirectory matches repo-relative report-only diff" \
  || bad "tree-match --ignore-dir from subdirectory failed on report-only diff: rc=$rc $out"

git -C "$ti" config diff.relative true
out="$("$LV" tree-match --repo "$ti/audit" --expected-tree "$ti_base_tree" --rev "$st_code_edit" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"tree mismatch"* ]] \
  && ok "tree-match --ignore-dir from a repo subdirectory overrides diff.relative=true to catch root-level edits" \
  || bad "tree-match --ignore-dir let diff.relative=true hide root-level edit: rc=$rc $out"

out="$("$LV" tree-match --repo "$ti/audit" --expected-tree "$ti_base_tree" --rev "$st_runs_add" --ignore-dir .sinan/runs 2>&1)"; rc=$?
(( rc == 0 )) \
  && ok "tree-match --ignore-dir from a repo subdirectory matches report-only diff under diff.relative=true" \
  || bad "tree-match --ignore-dir failed on report-only diff under diff.relative=true: rc=$rc $out"
git -C "$ti" config --unset diff.relative

# Binding-class differential state-space check:
# Cross-product of reachable tree states x {omitted, --ignore-dir .sinan/runs,
# --ignore-dir .sinan/runs/, --ignore-dir .sinan/runs --ignore-dir audit/logs,
# --ignore-dir .sinan --ignore-dir .sinan/runs}.
# Invariants:
#   (1) omitted --ignore-dir passes iff rev^{tree} == expected-tree (parent semantics).
#   (2) --ignore-dir passes iff both trees are identical outside the named directory
#       subtrees and fails closed on every other state (file/symlink/gitlink at dir,
#       sibling prefix, rename into dir, mode/content/submodule diff outside dir).
diff_ok=1
diff_cases=0
check_diff_row() {
  # $1 label, $2 rev, $3 rc_omit, $4 rc_runs, $5 rc_runs_slash, $6 rc_two, $7 rc_nested
  local label="$1" rev="$2" e_omit="$3" e_runs="$4" e_slash="$5" e_two="$6" e_nested="$7"
  local rc_got rev_tree
  rev_tree="$(git -C "$ti" rev-parse "${rev}^{tree}")"
  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$rev" >"$WORK/diff-omit.out" 2>"$WORK/diff-omit.err"; rc_got=$?
  diff_cases=$((diff_cases + 1))
  if (( rc_got != e_omit )); then
    bad "differential [$label] omitted: got rc=$rc_got want $e_omit"; diff_ok=0
  elif (( e_omit == 0 )); then
    printf 'ok   tree matches for %s: %s\n' "$rev" "$rev_tree" >"$WORK/diff-omit.exp"
    if ! cmp -s "$WORK/diff-omit.exp" "$WORK/diff-omit.out" || [[ -s "$WORK/diff-omit.err" ]]; then
      bad "differential [$label] omitted: raw stdout/stderr bytes drifted"; diff_ok=0
    fi
  else
    printf 'sinan-verify: tree mismatch for %s: actual %s != expected %s\n' "$rev" "$rev_tree" "$ti_base_tree" >"$WORK/diff-omit.exp"
    if [[ -s "$WORK/diff-omit.out" ]] || ! cmp -s "$WORK/diff-omit.exp" "$WORK/diff-omit.err"; then
      bad "differential [$label] omitted: raw stdout/stderr bytes drifted"; diff_ok=0
    fi
  fi

  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$rev" --ignore-dir .sinan/runs >/dev/null 2>&1; rc_got=$?
  diff_cases=$((diff_cases + 1))
  (( rc_got == e_runs )) || { bad "differential [$label] --ignore-dir .sinan/runs: got rc=$rc_got want $e_runs"; diff_ok=0; }

  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$rev" --ignore-dir .sinan/runs/ >/dev/null 2>&1; rc_got=$?
  diff_cases=$((diff_cases + 1))
  (( rc_got == e_slash )) || { bad "differential [$label] --ignore-dir .sinan/runs/: got rc=$rc_got want $e_slash"; diff_ok=0; }

  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$rev" --ignore-dir .sinan/runs --ignore-dir audit/logs >/dev/null 2>&1; rc_got=$?
  diff_cases=$((diff_cases + 1))
  (( rc_got == e_two )) || { bad "differential [$label] two --ignore-dir: got rc=$rc_got want $e_two"; diff_ok=0; }

  "$LV" tree-match --repo "$ti" --expected-tree "$ti_base_tree" --rev "$rev" --ignore-dir .sinan --ignore-dir .sinan/runs >/dev/null 2>&1; rc_got=$?
  diff_cases=$((diff_cases + 1))
  (( rc_got == e_nested )) || { bad "differential [$label] nested --ignore-dir: got rc=$rc_got want $e_nested"; diff_ok=0; }
}

#                        label                rev                     omit runs slash two nested
check_diff_row "identical"            "$st_identical"            0    0    0     0   0
check_diff_row "runs-add"             "$st_runs_add"             1    0    0     0   0
check_diff_row "runs-mod"             "$st_runs_mod"             1    0    0     0   0
check_diff_row "runs-del"             "$st_runs_del"             1    0    0     0   0
check_diff_row "code-edit"            "$st_code_edit"            1    1    1     1   1
check_diff_row "code-mode"            "$st_code_mode"            1    1    1     1   1
check_diff_row "rename-into-runs"     "$st_rename_into_runs"     1    1    1     1   1
check_diff_row "sibling-prefix"       "$st_sibling_prefix"       1    1    1     1   0
check_diff_row "file-at-dir"          "$st_file_at_dir"          1    1    1     1   0
check_diff_row "symlink-at-dir"       "$st_symlink_at_dir"       1    1    1     1   0
check_diff_row "gitlink-at-dir"       "$st_gitlink_at_dir"       1    1    1     1   0
check_diff_row "submodule-outside"    "$st_submodule_outside"    1    1    1     1   1
check_diff_row "two-dirs"             "$st_two_dirs"             1    1    1     0   1
check_diff_row "sinan-parent"         "$st_sinan_parent"         1    1    1     1   0
(( diff_ok == 1 )) && ok "tree-match differential state-space check passed across all $diff_cases (state x flag) cells"

# --- skip-diff ---------------------------------------------------------------
mkdir -p "$WORK/skips"
printf 'SKIP test_a: macos only\nSKIP test_b: requires docker\n' > "$WORK/skips/base.txt"
printf 'SKIP test_a: macos only\nSKIP test_b: requires docker\n' > "$WORK/skips/same.txt"
printf 'SKIP test_a: macos only\n' > "$WORK/skips/fewer.txt"
printf 'SKIP test_a: macos only\nSKIP test_c: unconditionally skipped\n' > "$WORK/skips/swapped.txt"
printf 'SKIP test_a: macos only\nSKIP test_a: macos only\nSKIP test_b: requires docker\n' > "$WORK/skips/dup.txt"
printf '' > "$WORK/skips/empty.txt"

out="$("$LV" skip-diff --base "$WORK/skips/base.txt" --head "$WORK/skips/same.txt" 2>&1)"; rc=$?
(( rc == 0 )) && ok "skip-diff passes on identical skip reasons" \
  || bad "skip-diff identical failed: rc=$rc $out"

out="$("$LV" skip-diff --base "$WORK/skips/base.txt" --head "$WORK/skips/fewer.txt" 2>&1)"; rc=$?
(( rc == 0 )) && ok "skip-diff passes when skip count shrinks" \
  || bad "skip-diff shrunk failed: rc=$rc $out"

out="$("$LV" skip-diff --base "$WORK/skips/empty.txt" --head "$WORK/skips/empty.txt" 2>&1)"; rc=$?
(( rc == 0 )) && ok "skip-diff passes on empty skip files" \
  || bad "skip-diff empty failed: rc=$rc $out"

# Core defect: identical total count (2 vs 2) but a new skip reason replaced an old one
out="$("$LV" skip-diff --base "$WORK/skips/base.txt" --head "$WORK/skips/swapped.txt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"unconditionally skipped"* ]] \
  && ok "skip-diff catches a new skip reason even when total skip count is unchanged" \
  || bad "skip-diff missed swapped skip reason: rc=$rc $out"

# Increased multiset count for an existing reason
out="$("$LV" skip-diff --base "$WORK/skips/base.txt" --head "$WORK/skips/dup.txt" 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"+1  SKIP test_a: macos only"* ]] \
  && ok "skip-diff catches increased count of an existing skip reason" \
  || bad "skip-diff missed duplicate skip increase: rc=$rc $out"

# --pattern filters non-skip log lines
printf 'ok test_1\nSKIP test_a: macos only\n' > "$WORK/skips/log-base.txt"
printf 'ok test_1\nok test_2\nSKIP test_a: macos only\n' > "$WORK/skips/log-head-ok.txt"
printf 'ok test_1\nSKIP test_a: macos only\nSKIP test_new: broken env\n' > "$WORK/skips/log-head-bad.txt"
out="$("$LV" skip-diff --base "$WORK/skips/log-base.txt" --head "$WORK/skips/log-head-ok.txt" --pattern '^SKIP ' 2>&1)"; rc=$?
(( rc == 0 )) && ok "skip-diff --pattern ignores unrelated passing lines" \
  || bad "skip-diff --pattern false positive: rc=$rc $out"
out="$("$LV" skip-diff --base "$WORK/skips/log-base.txt" --head "$WORK/skips/log-head-bad.txt" --pattern '^SKIP ' 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"SKIP test_new: broken env"* ]] \
  && ok "skip-diff --pattern catches newly matching skip line" \
  || bad "skip-diff --pattern missed new skip: rc=$rc $out"

# Missing file and bad regex exit 2
out="$("$LV" skip-diff --base "$WORK/skips/missing.txt" --head "$WORK/skips/same.txt" 2>&1)"; rc=$?
(( rc == 2 )) && ok "skip-diff rejects missing file with exit 2" \
  || bad "skip-diff missing file: rc=$rc $out"
out="$("$LV" skip-diff --base "$WORK/skips/base.txt" --head "$WORK/skips/same.txt" --pattern '[' 2>&1)"; rc=$?
(( rc == 2 )) && ok "skip-diff rejects invalid regex with exit 2" \
  || bad "skip-diff invalid regex: rc=$rc $out"

printf '\n  %d passed, %d failed\n\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
