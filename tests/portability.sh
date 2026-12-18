#!/usr/bin/env bash
# sinan portability harness.
#
# The project's central claim is that these skills carry no knowledge of the
# repository they came from. This asserts it mechanically, offline, in seconds.
#
#   Layer 1  static  — structure, leaked provenance, cross-file coupling
#   Layer 2  install — a throwaway host repo, installed into and inspected
#   Layer 3  live    — the end-to-end run; needs an agent, scaffolded not run
#
# Usage: tests/portability.sh [-v]  (PORTABILITY_STATIC_ONLY=1 stops at Layer 1)

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$SRC/tests/.scratch"
VERBOSE="${1:-}"

# Fixture repositories must not inherit a developer's global ignore rules.
# Disabling the global config isolates core.excludesFile; the controlled XDG
# home also suppresses Git's default $XDG_CONFIG_HOME/git/ignore file.
export GIT_CONFIG_GLOBAL=/dev/null
export XDG_CONFIG_HOME="$SCRATCH/xdg-config"
rm -rf "$XDG_CONFIG_HOME"
mkdir -p "$XDG_CONFIG_HOME"

pass=0; fail=0; warn=0
ok ()   { pass=$((pass+1)); [[ "$VERBOSE" == "-v" ]] && printf '  \033[32mok\033[0m   %s\n' "$1"; return 0; }
bad ()  { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }
note () { warn=$((warn+1)); printf '  \033[33mwarn\033[0m %s\n' "$1"; }
head_ () { printf '\n\033[1m%s\033[0m\n' "$1"; }

# Static scopes skip throwaway host installs and the live fixture.
STATIC_ONLY="${PORTABILITY_STATIC_ONLY:-}"

summary () {
  head_ "Summary"
  printf '  %d passed, %d failed, %d warnings\n' "$pass" "$fail" "$warn"
  [[ -z "$STATIC_ONLY" ]] \
    || printf '  \033[33mPORTABILITY_STATIC_ONLY set — layers 2 and 3 did NOT run; this is not the gate\033[0m\n'
  [[ "$VERBOSE" != "-v" ]] && printf '  (run with -v to see every check)\n'
  echo
  (( fail == 0 ))
}

# --- Layer 1: static ---------------------------------------------------------

head_ "Layer 1 — static"

SKILLS=()
while IFS= read -r d; do SKILLS+=("$d"); done < <(find "$SRC/skills" -mindepth 1 -maxdepth 1 -type d | sort)

if (( ${#SKILLS[@]} == 0 )); then bad "no skills found under skills/"; fi

for dir in "${SKILLS[@]}"; do
  name="$(basename "$dir")"
  f="$dir/SKILL.md"

  [[ -f "$f" ]] || { bad "$name: no SKILL.md"; continue; }
  ok "$name: SKILL.md present"

  # frontmatter must exist, be closed, and carry name + description — a
  # missing terminator would make a real loader skip the skill silently. A
  # skill body may legitimately contain '---' at column 0 (sinan-todo-add shows
  # a tracker entry's own frontmatter), so accepting the first one found would
  # let a deleted terminator pass with the body swallowed as frontmatter. The
  # block is therefore flat `key: value` lines and nothing else. Blank lines,
  # '#' comments and indented continuations are legal YAML, but each is also
  # the first line of an ordinary skill body — a markdown heading cannot be
  # told from a YAML comment, nor an indented body line from a block
  # continuation — so admitting them reopens exactly the hole this closes for
  # any skill whose body happens to open with one. Every skill's frontmatter
  # is two flat scalars, so the strict rule costs nothing. One pass answers
  # both questions and says which failed.
  FRONTMATTER='
    NR == 1                      { next }
    /^---$/                      { closed = 1; exit }
    !/^[A-Za-z_][A-Za-z0-9_-]*:/ { notyaml = 1; exit }
    END { exit notyaml ? 2 : (closed ? 0 : 1) }'
  awk "$FRONTMATTER" "$f"; fm_status=$?
  if [[ "$(head -1 "$f")" != "---" ]]; then
    bad "$name: no YAML frontmatter"
  elif (( fm_status == 1 )); then
    bad "$name: frontmatter never closed — a real loader would skip this skill"
  elif (( fm_status == 2 )); then
    bad "$name: frontmatter holds a line that is not \`key: value\` — either its terminator is missing or the block is not flat YAML"
  else
    fm="$(awk 'NR>1 && /^---$/{exit} NR>1' "$f")"
    fm_name="$(printf '%s\n' "$fm" | sed -n 's/^name:[[:space:]]*//p' | tr -d '"' | head -1)"
    if [[ -n "$fm_name" ]]; then
      ok "$name: has name"
      [[ "$fm_name" == "$name" ]] \
        && ok "$name: name matches directory" \
        || bad "$name: frontmatter name '$fm_name' != directory '$name'"
    else
      bad "$name: frontmatter missing 'name'"
    fi
    printf '%s\n' "$fm" | grep -q '^description:' \
      && ok "$name: has description" || bad "$name: frontmatter missing 'description'"
  fi

  # sinan's structural invariant: a skill references no other sinan file.
  # There is no _shared/; if a skill needs a fact it discovers it or reads
  # .sinan/bindings.md or the host's CLAUDE.md. A reference in ANY spelling
  # means an abstraction crept back in: '../' doc references, markdown links,
  # or sinan-tree paths
  # (skills/<name>/SKILL.md, _shared/, or source-tree agents/<runtime>/ files).
  # Conventional installed paths such as .claude/agents/ and .agents/skills/,
  # and sinan's own host-state directory .sinan/ (bindings.md, version),
  # are part of the contract and are therefore allowed. Relative
  # paths in shell commands (worktree locations) are legitimate, so bare '../'
  # is not matched.
  XREF='\.\./[A-Za-z0-9_./-]*\.md|\]\(\.{1,2}/|_shared/|skills/[a-z][a-z0-9-]*/SKILL\.md|agents/(claude|codex|agy)/sinan-agent-[A-Za-z0-9_./-]*'
  if grep -qE "$XREF" "$f"; then
    bad "$name: references another sinan file (see D9)"
  else
    ok "$name: no cross-file path references"
  fi

  # a resource file beside SKILL.md (sinan-run's publication-pr.md) is read
  # only when SKILL.md names it by bare filename — so a resource nothing names
  # is dead weight, and the resource is held to the same no-cross-file rule
  # as the skill body. The reverse direction (a named file that does not
  # exist) is checked per reference below.
  while IFS= read -r res; do
    rn="$(basename "$res")"
    grep -qF "$rn" "$f" \
      && ok "$name: resource $rn is named by SKILL.md" \
      || bad "$name: resource $rn is not named by SKILL.md — an orphan resource"
    if grep -qE "$XREF" "$res"; then
      bad "$name: resource $rn references another sinan file (see D9)"
    else
      ok "$name: resource $rn has no cross-file path references"
    fi
  done < <(find "$dir" -mindepth 1 -type f ! -name SKILL.md | sort)
done

# Match operative phrases independently of Markdown line wrapping. Read
# the whole input before matching (grep -q in a pipeline can cause SIGPIPE).
has_phrases() {
  local file="$1" body phrase
  shift
  body="$(tr -s '[:space:]' ' ' < "$file")" || return 1
  for phrase in "$@"; do
    [[ "$body" == *"$phrase"* ]] || { printf 'Missing in %s: %s\n' "$file" "$phrase" >&2; return 1; }
  done
}

for field in \
  Sinan-Iteration Sinan-Role \
  Sinan-Orchestrator-Runtime Sinan-Orchestrator-Model Sinan-Orchestrator-Effort \
  Sinan-Builder-Runtime Sinan-Builder-Launch Sinan-Builder-Model Sinan-Builder-Effort \
  Sinan-Reviewer-Runtime Sinan-Reviewer-Launch Sinan-Reviewer-Model Sinan-Reviewer-Effort; do
  grep -q "^${field}:" "$SRC/skills/sinan-run/SKILL.md" \
    && ok "sinan-run records $field" \
    || bad "sinan-run omits provenance field $field"
done

for native_spawn_field in 'reasoning_effort' 'fork_turns="none"' 'task_name'; do
  grep -q "$native_spawn_field" "$SRC/skills/sinan-run/runtime-boundaries.md" \
    && ok "sinan-run's runtime-boundaries.md requires native Codex $native_spawn_field" \
    || bad "sinan-run's runtime-boundaries.md omits native Codex $native_spawn_field"
done
has_phrases "$SRC/skills/sinan-run/runtime-boundaries.md" \
  'stop with the named blocker `native agent capacity unavailable`' \
  'Save completed returns and model/effort evidence in the durable run report.' \
  && ok "sinan-run preserves native results and names capacity refusals" \
  || bad "sinan-run omits result preservation or the named capacity refusal"
capacity_scenario="$(python3 "$SRC/tests/fixtures/native_capacity_scenario.py" 2>&1)"; capacity_scenario_status=$?
[[ "$capacity_scenario_status" == 0 ]] \
  && grep -qF 'PASS retained: capacity=2; launched=6; distinct=6; preserved=6; retained=6' <<<"$capacity_scenario" \
  && grep -qF 'BLOCK explicit total-thread limit: limit=1; retained=1; preserved=1' <<<"$capacity_scenario" \
  && grep -qF 'REFUSED native agent capacity unavailable: branch=intact; diagnostic=agent thread limit reached; preserved=1; missing=review-a-state:not-run' <<<"$capacity_scenario" \
  && ok "native-capacity scenario covers retained records, explicit limits, and a refused angle" \
  || bad "native-capacity scenario did not preserve its recorded protocol outcomes"
grep -q 'pass the self-contained role prompt only on stdin' \
  "$SRC/skills/sinan-run/SKILL.md" \
  && grep -q 'never write prompt, stdout' \
    "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run uses artifact-free adapter handoffs" \
  || bad "sinan-run permits adapter prompt/capture artifacts"
has_phrases "$SRC/skills/sinan-run/SKILL.md" \
    "orchestrator's own runtime, exact model id, and effort" \
    'Use host-provided session metadata first' \
    'report the mismatch and record the session values' \
  && ok "sinan-run resolves orchestrator provenance before dispatch" \
  || bad "sinan-run permits guessed orchestrator provenance"
grep -q 'one minimal, read-only' "$SRC/skills/sinan-run/SKILL.md" \
  && grep -q 'Probe once only' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run probes unproven models once before mutation" \
  || bad "sinan-run does not fail early on unavailable models"
grep -q 'the expected report file exists' "$SRC/skills/sinan-run/SKILL.md" \
  && grep -q 'branch tip contains' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run verifies the committed report before final response" \
  || bad "sinan-run can silently omit its final report"
grep -q 'before Builder dispatch, create and' "$SRC/skills/sinan-run/SKILL.md" \
  && grep -q 'commit the run report skeleton' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run makes its report durable before builder work" \
  || bad "sinan-run defers all reporting until context exhaustion risk"
# The fake CLIs in runner.sh exercise both adapters. These instructions
# must also reach the orchestrator and reviewers on native launches.
for runtime in Claude Antigravity; do
  grep -qF "$runtime adapter itself fails closed unless" "$SRC/skills/sinan-run/runtime-boundaries.md" \
    && ok "runtime-boundaries documents $runtime model verification" \
    || bad "runtime-boundaries lost $runtime model verification"
done
# The role-body comparison below enforces these rules on all three runtimes.
has_phrases "$SRC/agents/claude/sinan-agent-reviewer.md" 'There is no separate findings payload' \
  && grep -q 'omitted finding details as malformed output' \
    "$SRC/skills/sinan-run/SKILL.md" \
  && ok "reviewers return complete inline verdicts or fail closed" \
  || bad "reviewers may hide findings in an omitted payload"
# deferral pressure is the path of least resistance out of a hard subtask, and
# sinan-todo-add's "not a place to park work you were asked to do" is prose that
# nothing reviews. The reviewer angle is the enforcement; pin its sentence.
# Normalized like the gate-discovery check below: the sentence wraps. The
# sentence lives in review-angles.md, which owns what every reviewer brief
# carries; SKILL.md §3.3 names that resource and the resource-is-named check
# above holds the pointer.
has_phrases "$SRC/skills/sinan-run/review-angles.md" 'whose content falls inside the task statement is a finding, not a deferral' \
  && ok "sinan-run reviews in-scope deferrals as findings" \
  || bad "sinan-run no longer treats an in-scope filed entry as a finding — deferring in-scope work becomes invisible"
# Parked reviewers returned empty verdicts. A failed cd also sent work
# into the shared checkout. Check both roles against those incidents.
for role in builder reviewer; do
  has_phrases "$SRC/agents/claude/sinan-agent-$role.md" \
    'never park on background work' 'git -C "$ABS"' \
    'Anchor every read, command, and launched agent to the workspace' \
    && ok "$role works in the foreground in the assigned workspace" \
    || bad "$role lost foreground or workspace isolation rules"
done
# The orchestrator's half: §3.5 re-derives tip and identity before
# adjudicating — the 2026-08-27 stray commit left the tree clean, so
# cleanliness proves nothing and no diff shows either surface.
grep -qF 'First verify the workspace is still yours' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run adjudication verifies tip and identity first" \
  || bad "sinan-run §3.5 lost its tip-and-identity check — a stray commit leaves the tree clean and .git/config is untracked"
# the gate compares the branch's failures against the merge base's: without
# that, a host whose suite is already red gets NOT MERGEABLE for every branch
# (issue #29, .sinan/todo/done/20260824-branch-review-red-baseline.md).
grep -qF 'A failure is a blocker only if the branch introduced it.' \
    "$SRC/skills/sinan-branch-review/SKILL.md" \
  && ok "sinan-branch-review blocks only on introduced failures" \
  || bad "sinan-branch-review lost its merge-base baseline — a red host fails every branch forever"

# Scripts under bin/ ship into hosts as .sinan/bin/ (AGENTS.md, "Scripts
# under bin/"): Python is standard library only — never a package, never a
# venv — and bash holds git and shell sequences with no JSON/TOML parsing.
# The allowlist is the interpreter's own sys.stdlib_module_names plus the
# shared sinan_defs module, so a third-party import
# fails here before it fails on a host that lacks it.
for f in "$SRC"/bin/*; do
  n="$(basename "$f")"
  [[ -x "$f" ]] && ok "$n: executable" || bad "$n: not executable"
  case "$(head -1 "$f")" in
    '#!/usr/bin/env python3')
      if audit="$(python3 - "$f" 2>&1 <<'PYTHON'
import ast, importlib.util, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read(), filename=sys.argv[1])
stdlib = sys.stdlib_module_names


def import_module_name(node):
    if not (
        isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and isinstance(node.func.value, ast.Name)
        and node.func.value.id == "importlib"
        and node.func.attr == "import_module"
    ):
        return None
    name_arg = (
        node.args[0]
        if node.args
        else next((kw.value for kw in node.keywords if kw.arg == "name"), None)
    )
    if not (isinstance(name_arg, ast.Constant) and isinstance(name_arg.value, str)):
        return None
    name = name_arg.value
    if not name.startswith("."):
        return name
    pkg_arg = (
        node.args[1]
        if len(node.args) > 1
        else next((kw.value for kw in node.keywords if kw.arg == "package"), None)
    )
    if not (
        isinstance(pkg_arg, ast.Constant)
        and isinstance(pkg_arg.value, str)
        and pkg_arg.value
        and all(pkg_arg.value.split("."))
    ):
        return name
    try:
        resolved = importlib.util.resolve_name(name, pkg_arg.value)
    except (ImportError, ValueError):
        return name
    if not resolved or not all(resolved.split(".")):
        return name
    return resolved


foreign = set()
for node in ast.walk(tree):
    if isinstance(node, ast.Import):
        names = [alias.name for alias in node.names]
    elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
        names = [node.module]
    elif (dyn := import_module_name(node)) is not None:
        names = [dyn]
    else:
        continue
    for name in names:
        root = name.split(".")[0]
        if root not in stdlib and root != "sinan_defs":
            foreign.add(name)
if foreign:
    sys.exit("non-standard imports: " + ", ".join(sorted(foreign)))

# A 3.11-only import before the guard aborts installation on older hosts
# (issue #12). preflight.sh also probes names like datetime.UTC.
allowed = {"__future__", "argparse", "collections", "datetime", "json", "os",
           "pathlib", "re", "shutil", "signal", "subprocess", "sys", "tempfile", "typing"}
# Exact match only: importlib itself is pre-3.11, but submodules like
# importlib.resources.abc were added in 3.11 and must stay blocked above the guard.
exact_allowed = {"importlib"}


early, guarded = [], False
for node in tree.body:
    # the guard itself, or the import that runs it: below either, 3.11 is proven
    if isinstance(node, ast.ImportFrom) and node.module == "sinan_defs":
        guarded = True
        break
    if isinstance(node, ast.Import) and any(a.name == "sinan_defs" for a in node.names):
        guarded = True
        break
    if isinstance(node, (ast.Assign, ast.AnnAssign, ast.Expr)) and import_module_name(node.value) == "sinan_defs":
        guarded = True
        break
    if isinstance(node, ast.If) and "sys.version_info" in ast.unparse(node.test):
        guarded = True
        break
    if isinstance(node, ast.Import):
        names = [alias.name for alias in node.names]
    elif isinstance(node, ast.ImportFrom):
        names = [node.module or ""]
    elif isinstance(node, (ast.Assign, ast.AnnAssign, ast.Expr)) and (dyn := import_module_name(node.value)) is not None:
        names = [dyn]
    else:
        continue
    early += [n for n in names if n not in exact_allowed and n.split(".")[0] not in allowed]
if not guarded:
    print("neither holds the version guard nor imports sinan_defs at module level")
    sys.exit(1)
if early:
    print("imports " + ", ".join(sorted(set(early)))
          + " above sinan_defs' version guard")
    sys.exit(1)
PYTHON
      )"; then
        ok "$n: valid Python, standard library and guarded imports"
      else
        bad "$n: invalid Python or imports ($audit)"
      fi
      ;;
    '#!/usr/bin/env bash')
      bash -n "$f" 2>/dev/null && ok "$n: bash syntax" || bad "$n: bash syntax error"
      ;;
    *)
      bad "$n: shebang must be python3 (standard library only) or bash (git and shell sequences)"
      ;;
  esac
done

# bin/sinan-clone carries a Bash copy of bin/sinan_defs.py's
# is_unreadable_status_line (shared by bin/sinan-land and
# bin/sinan-land-squash), because sinan-clone stays standalone Bash.
# tests/land.sh stages a fixture for every shape the classifier matches;
# tests/clone.sh stages only the two an unreadable directory reaches, so
# dropping the symlink-loop tail or the warning/error/fatal prefix guard from
# bin/sinan-clone leaves tests/clone.sh green. Verify behavioral parity across
# every arm of both implementations (design decision 12). land.sh exercises
# the actual decision to refuse a merge on unreadable status.
clone_unreadable_fn="$(sed -n '/^unreadable_line() {/,/^}$/p' "$SRC/bin/sinan-clone")"
if [[ -z "$clone_unreadable_fn" ]]; then
  bad "unreadable_line not found in bin/sinan-clone — the parity check read nothing"
else
  parity_rc=0
  parity_drift="$(python3 - "$SRC/bin" "$clone_unreadable_fn" 2>&1 <<'PARITY'
import subprocess, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import sinan_defs

clone_fn = sys.argv[2]
samples = [
    "warning: could not open directory 'junk/': Permission denied",
    "warning: unable to access '/tmp/exclude': Permission denied",
    "fatal: cannot exec '/tmp/hookloop': Too many levels of symbolic links",
    "error: watchman: unable to open '/run/watchman/sock': Permission denied",
    "sub/f.txt: Permission denied",
    "sub/f.txt: Too many levels of symbolic links",
    "open2: exec of watchman -j --no-pretty failed at hook line 39.",
    "sub/f.txt: No such file or directory",
]
bash_script = clone_fn + '\nfor arg in "$@"; do if unreadable_line "$arg"; then echo 1; else echo 0; fi; done\n'
proc = subprocess.run(
    ["bash", "-c", bash_script, "_", *samples],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
    check=False,
)
if proc.returncode != 0:
    print(f"bash exited {proc.returncode}: {proc.stderr.strip()}")
    raise SystemExit(1)
clone_results = proc.stdout.splitlines()
if len(clone_results) != len(samples):
    print(f"expected {len(samples)} results, got {len(clone_results)}")
    raise SystemExit(1)
for sample, clone_bit in zip(samples, clone_results):
    py_bit = "1" if sinan_defs.is_unreadable_status_line(sample) else "0"
    if clone_bit != py_bit:
        print(f"sample={sample!r} clone={clone_bit} py={py_bit}")
        raise SystemExit(1)
PARITY
)" || parity_rc=$?
  if (( parity_rc == 0 )) && [[ -z "$parity_drift" ]]; then
    ok "bin/sinan-clone's unreadable_line matches bin/sinan_defs.py's is_unreadable_status_line"
  else
    bad "bin/sinan-clone's unreadable_line drifted from sinan_defs.is_unreadable_status_line (rc=$parity_rc $parity_drift) — change both in one commit"
  fi
fi

# bin/sinan-uninstall carries the offline manifest of shipped paths installed
# into host repositories. Enforce exact parity with skills/, agents/, bin/,
# and install.sh's SCRIPTS array so adding or renaming a shipped file never
# silently leaves orphans behind on uninstall.
uninstall_parity_rc=0
uninstall_parity="$(python3 -B - "$SRC" 2>&1 <<'UNINSTALL_PARITY'
import importlib.machinery
import importlib.util
import re
import sys
from pathlib import Path

src = Path(sys.argv[1])
loader = importlib.machinery.SourceFileLoader("sinan_uninstall", str(src / "bin/sinan-uninstall"))
spec = importlib.util.spec_from_loader("sinan_uninstall", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

expected: set[str] = set()
for skill_file in sorted((src / "skills").rglob("*")):
    if skill_file.is_file():
        rel = skill_file.relative_to(src / "skills").as_posix()
        expected.add(f".claude/skills/{rel}")
        expected.add(f".agents/skills/{rel}")
for claude_agent in sorted((src / "agents/claude").glob("*.md")):
    expected.add(f".claude/agents/{claude_agent.name}")
for codex_agent in sorted((src / "agents/codex").glob("*.toml")):
    expected.add(f".codex/agents/{codex_agent.name}")
for agy_agent in sorted((src / "agents/agy").glob("*/agent.md")):
    expected.add(f".agents/agents/{agy_agent.parent.name}/agent.md")
for script in sorted((src / "bin").iterdir()):
    if script.is_file():
        expected.add(f".sinan/bin/{script.name}")
expected.add(".sinan/version")

actual = set(mod.shipped_paths())
missing = sorted(expected - actual)
extra = sorted(actual - expected)
if missing or extra:
    if missing:
        print("missing from sinan-uninstall:", ", ".join(missing))
    if extra:
        print("extra in sinan-uninstall:", ", ".join(extra))
    raise SystemExit(1)

install_text = (src / "install.sh").read_text(encoding="utf-8")
m = re.search(r"^SCRIPTS=\(([^)]+)\)$", install_text, re.MULTILINE)
if not m:
    print("SCRIPTS=(...) not found in install.sh")
    raise SystemExit(1)
install_scripts = tuple(m.group(1).split())
if tuple(mod.SHIPPED_SCRIPTS) != install_scripts:
    print(f"SHIPPED_SCRIPTS={mod.SHIPPED_SCRIPTS!r} != install.sh SCRIPTS={install_scripts!r}")
    raise SystemExit(1)
UNINSTALL_PARITY
)" || uninstall_parity_rc=$?
if (( uninstall_parity_rc == 0 )) && [[ -z "$uninstall_parity" ]]; then
  ok "bin/sinan-uninstall manifest matches skills/, agents/, bin/, and install.sh SCRIPTS"
else
  bad "bin/sinan-uninstall manifest drifted from install.sh ($uninstall_parity)"
fi

# provenance leaks: these must never appear in anything that ships. The scan
# covers every tracked file, so a future surface (commands/, templates/, a
# manifest) is scanned by default rather than silently exempt. The explicit
# exemptions: README.md legitimately discusses the origin, and this script
# defines the tokens.
# (`.venv` was a token here originally; it is a language convention, not an
# origin identity, and the origin's command shapes are caught by the name
# tokens — it false-positived on the first legitimate venv discussion.)
LEAK='2brain|twobrain|books/(raw|curated)|docs/learnings|MISTAKES\.md|journal/memory|machinery-evidence-annex|worker_(profiles|sets)|conformance_corpora|ENGINE=|CORPUS='
LEAK_EXEMPT='README.md tests/portability.sh'
leaked=0
if ! git -C "$SRC" ls-files >/dev/null 2>&1; then
  bad "not a git checkout — the leak scan needs git ls-files"
fi
while IFS= read -r file; do
  case " $LEAK_EXEMPT " in *" $file "*) continue ;; esac
  while IFS= read -r hit; do
    bad "leaked provenance: $file:$hit"
    leaked=1
  done < <(grep -InE "$LEAK" "$SRC/$file" 2>/dev/null | cut -c1-140)
done < <(git -C "$SRC" ls-files)
(( leaked == 0 )) && ok "no leaked provenance in tracked files (exempt: $LEAK_EXEMPT)"

# softer signals — legitimate words that often ride along with coupled prose
SOFT='\bcorpus\b|\bthe library\b|\bdigest\b|\bsweep\b'
while IFS= read -r hit; do
  note "suspicious term: $hit"
done < <(grep -rInE "$SOFT" "$SRC/skills" "$SRC/agents" 2>/dev/null | cut -c1-140)

# Claude agent definitions must pin a model and effort. Within that maintained
# family ordering, the reviewer must not be weaker in either dimension. Codex
# definitions deliberately omit execution settings so native launches can
# select them explicitly. (bash-3.2-safe: no associative arrays.)
effort_rank() { case "$1" in low) echo 1;; medium) echo 2;; high) echo 3;; xhigh) echo 4;; max) echo 5;; *) echo 0;; esac; }
model_rank()  { case "$1" in *haiku*) echo 1;; *sonnet*) echo 2;; *opus*) echo 3;; *fable*|*mythos*) echo 4;; *) echo 0;; esac; }
for f in "$SRC"/agents/claude/*.md; do
  n="$(basename "$f" .md)"
  grep -q '^model:' "$f" && ok "$n: model pinned" || bad "$n: no model pinned"
  grep -q '^effort:' "$f" && ok "$n: effort pinned" || bad "$n: no effort pinned"
done
b_eff="$(sed -n 's/^effort:[[:space:]]*//p' "$SRC/agents/claude/sinan-agent-builder.md" 2>/dev/null | head -1)"
r_eff="$(sed -n 's/^effort:[[:space:]]*//p' "$SRC/agents/claude/sinan-agent-reviewer.md" 2>/dev/null | head -1)"
b_mod="$(sed -n 's/^model:[[:space:]]*//p'  "$SRC/agents/claude/sinan-agent-builder.md" 2>/dev/null | head -1)"
r_mod="$(sed -n 's/^model:[[:space:]]*//p'  "$SRC/agents/claude/sinan-agent-reviewer.md" 2>/dev/null | head -1)"
if (( $(effort_rank "$b_eff") == 0 || $(effort_rank "$r_eff") == 0 )); then
  bad "unrecognized effort tier (builder '$b_eff', reviewer '$r_eff') — extend effort_rank or fix the frontmatter"
elif (( $(effort_rank "$r_eff") >= $(effort_rank "$b_eff") )); then
  ok "reviewer effort ($r_eff) >= builder effort ($b_eff)"
else
  bad "reviewer effort ($r_eff) is weaker than builder ($b_eff) — see docs/design/architecture.md \"Roles are a binding\""
fi

for f in "$SRC"/agents/codex/*.toml; do
  n="$(basename "$f" .toml)"
  if [[ "$n" =~ ^[a-z0-9_]+$ ]]; then
    ok "$n.toml: native identifier is valid"
  else
    bad "$n.toml: native identifier must use lowercase letters, digits, and underscores"
  fi
  grep -qE '^name[[:space:]]*=' "$f" && ok "$n.toml: has name" || bad "$n.toml: missing name"
  grep -qE '^description[[:space:]]*=' "$f" && ok "$n.toml: has description" || bad "$n.toml: missing description"
  grep -qE '^developer_instructions[[:space:]]*=' "$f" \
    && ok "$n.toml: has developer_instructions" \
    || bad "$n.toml: missing developer_instructions"
  if grep -qE '^(model|model_reasoning_effort|sandbox_mode)[[:space:]]*=' "$f"; then
    bad "$n.toml: pins launch-time execution settings"
  else
    ok "$n.toml: launch-time execution settings omitted"
  fi
  grep -qE "^name[[:space:]]*=[[:space:]]*['\"]$n['\"]" "$f" \
    && ok "$n.toml: name matches filename" \
    || bad "$n.toml: name does not match filename"
done

for f in "$SRC"/agents/agy/*/agent.md; do
  n="$(basename "$(dirname "$f")")"
  grep -qE "^name:[[:space:]]*$n\$" "$f" \
    && ok "agy/$n: name matches directory" \
    || bad "agy/$n: name missing or does not match directory"
  grep -q '^description:' "$f" \
    && ok "agy/$n: has description" \
    || bad "agy/$n: missing description"
  if sed -n '1,/^---$/p' "$f" | grep -qE '^(model|effort|commandExecutionPolicy):'; then
    bad "agy/$n: pins launch-time execution settings"
  else
    ok "agy/$n: launch-time execution settings omitted"
  fi
  for req_tool in read_file edit_file write_file run_command; do
    if sed -n '1,/^---$/p' "$f" | grep -qE "^[[:space:]]*-[[:space:]]*$req_tool\$"; then
      ok "agy/$n: declares required tool $req_tool"
    else
      bad "agy/$n: missing required tool $req_tool in frontmatter"
    fi
  done
done

if python3 - "$SRC" <<'PY'
from pathlib import Path
import sys
import tomllib

root = Path(sys.argv[1])
for role in ("builder", "reviewer"):
    markdown = (root / "agents" / "claude" / f"sinan-agent-{role}.md").read_text()
    _, separator, body = markdown.partition("\n---\n")
    if not separator:
        raise SystemExit(f"unterminated Claude frontmatter for {role}")
    with (root / "agents" / "codex" / f"sinan_agent_{role}.toml").open("rb") as handle:
        codex_body = tomllib.load(handle)["developer_instructions"]
    agy_markdown = (root / "agents" / "agy" / f"sinan-agent-{role}" / "agent.md").read_text()
    _, agy_sep, agy_body = agy_markdown.partition("\n---\n")
    if not agy_sep:
        raise SystemExit(f"unterminated Antigravity frontmatter for {role}")
    if body.strip() != codex_body.strip() or body.strip() != agy_body.strip():
        raise SystemExit(f"role contract drift for {role}")
PY
then
  ok "Claude, Codex, and Antigravity role contracts agree"
else
  bad "Claude, Codex, and Antigravity role contracts drifted"
fi
if (( $(model_rank "$b_mod") == 0 || $(model_rank "$r_mod") == 0 )); then
  bad "unrecognized model tier (builder '$b_mod', reviewer '$r_mod') — extend model_rank or fix the frontmatter"
elif (( $(model_rank "$r_mod") >= $(model_rank "$b_mod") )); then
  ok "reviewer model ($r_mod) >= builder model ($b_mod)"
else
  bad "reviewer model ($r_mod) is weaker than builder ($b_mod) — see docs/design/architecture.md \"Roles are a binding\""
fi

# D9 requires consistent gate discovery across skills and the builder role.
CANON_GATE='Find it in `CLAUDE.md` or `AGENTS.md`; failing that, in package scripts, a `Makefile`, or CI config — when several exist, prefer the one CI runs'
for f in skills/sinan-run/SKILL.md skills/sinan-branch-review/SKILL.md \
         skills/sinan-setup/SKILL.md agents/claude/sinan-agent-builder.md; do
  if has_phrases "$SRC/$f" "$CANON_GATE"; then
    ok "gate-discovery sentence canonical in $f"
  else
    bad "gate-discovery sentence drifted in $f"
  fi
done

# intentionally duplicated prose must agree: the lessons sink-discovery order
# has two sanctioned copies — capture (sinan-lessons) and recall
# (sinan-lessons-recall) (no shared core — D9). Steps 1–3 carry the identical
# wording and order; step 4 falls through to `docs/lessons/` in both.
CANON_LESSONS_SINK='Ask, in order, and stop at the first answer: 1. **Does `.sinan/bindings.md` name a `Lessons` sink?** Use it. 2. **Does `CLAUDE.md` or `AGENTS.md` name a location** for learnings, a mistakes ledger, or durable memory? Use it. 3. **Does the repository already keep notes of this kind?** Look for a directory or file that is visibly used for durable engineering notes or for a ledger of recurring agent errors.'
for f in skills/sinan-lessons/SKILL.md skills/sinan-lessons-recall/SKILL.md; do
  norm="$(tr -s '[:space:]' ' ' < "$SRC/$f")"
  if grep -qF "$CANON_LESSONS_SINK" <<<"$norm" \
     && grep -qE '4\. \*\*Otherwise\*\* (write|read) `docs/lessons/' <<<"$norm"; then
    ok "lessons sink-discovery order canonical in $f"
  else
    bad "lessons sink-discovery order drifted in $f — capture and recall must agree on all four steps"
  fi
done

# bindings live in one sinan-owned file (the D3 amendment, 2026-08-21):
# sinan-setup writes .sinan/bindings.md and never the host's instruction
# files, and every skill reads that file before discovering. Positive guards
# only — the harness asserts what must be present, not which words are gone.
BINDINGS='\.sinan/bindings\.md'
NEVER_WRITES='sinan-setup never writes to CLAUDE.md or AGENTS.md.'
for dir in "${SKILLS[@]}"; do
  name="$(basename "$dir")"
  grep -qE "$BINDINGS" "$dir/SKILL.md" \
    && ok "$name reads .sinan/bindings.md" \
    || bad "$name does not name .sinan/bindings.md — every skill reads the bindings file before discovering"
done
grep -qF "$NEVER_WRITES" "$SRC/skills/sinan-setup/SKILL.md" \
  && ok "sinan-setup never writes to host instruction files" \
  || bad "sinan-setup lost its never-writes-to-CLAUDE.md/AGENTS.md rule"
# Check this repository's actual tracker as well as todo.sh's fixtures.
# Mutation copies omit the self-host tree.
if [[ -d "$SRC/.sinan/todo" ]]; then
  "$SRC/bin/sinan-todo" --repo "$SRC" check \
    && ok "each tracker ID has one state" \
    || bad "sinan-todo check failed on the repository tracker"
fi

# The tracker's home is product contract (design decision 10): one file per
# item under .sinan/todo/, closed items under done/. The skills that
# document the layout must name that path.
for name in sinan-todo-add sinan-todo-plan sinan-todo-close; do
  grep -qF '.sinan/todo/' "$SRC/skills/$name/SKILL.md" \
    && ok "$name names the tracker at .sinan/todo/" \
    || bad "$name does not name .sinan/todo/ — the tracker's home is design decision 10"
done
# Its mechanics are the script (design decision 11). Every skill that touches
# the tracker goes through it rather than restating its rules in prose: when
# sinan-run and sinan-todo-plan each stated the resolve rule, they disagreed,
# and sinan-run — the driver — was the one that was wrong.
for name in sinan-todo-add sinan-todo-plan sinan-todo-close; do
  grep -qF '.sinan/bin/sinan-todo' "$SRC/skills/$name/SKILL.md" \
    && ok "$name goes through .sinan/bin/sinan-todo" \
    || bad "$name does not name .sinan/bin/sinan-todo — the tracker's mechanics are design decision 11"
done
# Pin each new load-bearing assertion once; these prove presence, not semantics.
grep -qF '**Under `sinan-run-batch`**' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run carries the batch handoff rule" \
  || bad "sinan-run lost the batch handoff rule"
grep -qF 'It does take a per-call `effort`' "$SRC/skills/sinan-run/runtime-boundaries.md" \
  && ok "native Claude accepts per-call effort" \
  || bad "native Claude lost its per-call effort sentence"
grep -qF 'sinan-lessons-recall' "$SRC/skills/sinan-run/SKILL.md" \
  && grep -qF 'sinan-preflight --check-lessons' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run uses the preflight shortcut for empty lessons before recall" \
  || bad "sinan-run no longer calls sinan-lessons-recall before iteration 1"
has_phrases "$SRC/skills/sinan-run/SKILL.md" \
  'never resume an earlier reviewer' \
  'each receiving ONLY the task statement / acceptance criteria and the review diff' \
  '`git diff <merge-base>..<branch> -- . '\'':!<run-report-path>'\''`' \
  "excluding the committed run report" \
  && ok "sinan-run requires fresh reviewers and excludes the report from their diff" \
  || bad "sinan-run lost reviewer freshness or isolation"
has_phrases "$SRC/skills/sinan-run/run-report.md" '`heeded`, `irrelevant`, or `contradicted`' \
  && ok "run-report.md records per-lesson fate (heeded / irrelevant / contradicted)" \
  || bad "run-report.md lost the per-lesson fate telemetry line"
# the driver's and batch supervisor's entry discriminator specifically:
# sinan-run also names sinan-todo check and sinan-run-batch also names
# sinan-todo list, so a bare sinan-todo mention is not proof either still
# resolves through sinan-todo resolve
for name in sinan-run sinan-run-batch; do
  grep -qF '.sinan/bin/sinan-todo resolve' "$SRC/skills/$name/SKILL.md" \
    && ok "$name resolves arguments through sinan-todo resolve" \
    || bad "$name no longer resolves through .sinan/bin/sinan-todo resolve — the discriminator is the script's"
done
# one file per item removes union-merge interleaving, not the same ID filed on
# two branches; the check that catches it is sinan-todo check. sinan-todo-close
# documents the hazard, and sinan-run merges — the moment the state is created.
for name in sinan-todo-close sinan-run; do
  grep -qF 'sinan-todo check' "$SRC/skills/$name/SKILL.md" \
    && ok "$name keeps its post-merge duplicate-ID check" \
    || bad "$name has no check that an ID is not in more than one tracker state at once"
done
# Same-path conflicts never reach the cross-directory duplicate-ID check.
# Keep the resolution rules in the cited section and the caller's referral.
hazard="$(sed -n '/^## Merge hazard$/,/^## /p' "$SRC/skills/sinan-todo-close/SKILL.md")"
has_phrases /dev/stdin 'add/add conflict' 'Resolve it, never prevent it' \
  'never pick a winner' 'forbidden is suffixing the ID' <<<"$hazard" \
  && ok "Merge hazard explains how to preserve both sightings of one item" \
  || bad "sinan-todo-close lost its Merge hazard section or conflict rules"
has_phrases "$SRC/skills/sinan-todo-add/SKILL.md" \
  'never refile under a narrower slug' '`sinan-todo-close`'\''s **Merge hazard**' \
  && ok "sinan-todo-add directs same-item sightings to Merge hazard" \
  || bad "sinan-todo-add lost the same-item rule or its reference"
# The default `tags:` vocabulary lives in bin/sinan_defs.py's DEFAULT_TAGS —
# what bin/sinan-todo refuses against on a host that declares no set of its own
# (design decision 17, amended) — and skills/sinan-todo-add names that same
# default, so an agent composing an entry does not have to run the script to
# learn it. A host's own set is not something the shipped skill could name, so
# the default is what is held equal here and all that is. Two lists is two
# chances to drift, so hold the skill's copy to the module's rather than
# pinning either one's wording: the assertion is the tuple, rendered as the
# comma-separated line the skill shows.
SINAN_TODO_TAGS="$(python3 -c 'import sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1]); import sinan_defs; print(", ".join(sinan_defs.DEFAULT_TAGS))' "$SRC/bin" 2>/dev/null || true)"
[[ -n "$SINAN_TODO_TAGS" ]] \
  && ok "bin/sinan_defs.py declares the default tag vocabulary in one place" \
  || bad "bin/sinan_defs.py has no DEFAULT_TAGS tuple — the set sinan-todo refuses against on a host that declares none is gone"
grep -qF "\`$SINAN_TODO_TAGS\`" "$SRC/skills/sinan-todo-add/SKILL.md" \
  && ok "sinan-todo-add names exactly bin/sinan_defs.py's default tag vocabulary" \
  || bad "sinan-todo-add's tag set is not bin/sinan_defs.py's DEFAULT_TAGS ($SINAN_TODO_TAGS) — an agent would file against a set the script refuses"
# Each Done-when criterion carries its kind (20260824-typed-done-when-criteria):
# `command:` is verified by its exit code, `prose:` by a named sign-off. Pin
# the marking rule in sinan-todo-add and the sign-off arm in sinan-todo-close —
# the two load-bearing sentences, once each. Mutants 144-145 prove they fire.
grep -qF 'is marked `command:` or `prose:`' "$SRC/skills/sinan-todo-add/SKILL.md" \
  && ok "sinan-todo-add requires each Done-when criterion to be marked command: or prose:" \
  || bad "sinan-todo-add no longer requires each Done-when criterion to carry its kind — an unmarked criterion is back to 'a machine or a careful reader', the seam where verification degrades into assertion"
grep -qF 'record a sign-off naming who verified it' "$SRC/skills/sinan-todo-close/SKILL.md" \
  && ok "sinan-todo-close requires a named sign-off for a prose criterion" \
  || bad "sinan-todo-close no longer requires a named sign-off for a prose criterion — a bare 'met' closes the entry again"
# The Layer 3 fixture is scanned too: reverting it to TODO.md + merge=union
# left this harness at 230 passed / 0 failed, which is the same reproduction
# this scan exists to catch for the skills.
retired="$(grep -rlE 'TODO_complete\.md|merge=union|## TODO-' \
  "$SRC/skills" "$SRC/agents" "$SRC/bin" "$SRC/install.sh" "$SRC/README.md" \
  "$SRC/tests/scenario.sh" 2>/dev/null)"
[[ -z "$retired" ]] \
  && ok "no product file names the retired tracker (TODO_complete.md, merge=union)" \
  || bad "retired tracker still named in: $(printf '%s ' $retired)"
# the runner is installed at .sinan/bin/sinan-agent-run; the skill that
# launches it must name that path, or a cross-runtime launch looks in bin/
grep -qF '.sinan/bin/sinan-agent-run' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run names the runner at .sinan/bin/sinan-agent-run" \
  || bad "sinan-run does not name .sinan/bin/sinan-agent-run — that is where install.sh puts the runner"
# the mechanical preflight and the reviewer clone are scripts, not prose
# (issue #13): sinan-run runs sinan-preflight and pastes its output, names
# sinan-clone for mutation copies, and sinan-setup projects bindings with
# sinan-preflight --stamp. The reviewer contract also names sinan-clone.
grep -qF '.sinan/bin/sinan-preflight' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run runs .sinan/bin/sinan-preflight" \
  || bad "sinan-run does not name .sinan/bin/sinan-preflight — the mechanical preflight is a script"
grep -qF '.sinan/bin/sinan-clone' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run names .sinan/bin/sinan-clone for mutable copies" \
  || bad "sinan-run does not name .sinan/bin/sinan-clone"
grep -qF '.sinan/bin/sinan-land' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run lands through .sinan/bin/sinan-land" \
  || bad "sinan-run does not name .sinan/bin/sinan-land — the landing sequence is a script"
grep -qF -- '--report <report-path>' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run passes --report to sinan-land for pre-land checks" \
  || bad "sinan-run does not pass --report to sinan-land — pre-land checks are bypassed"
grep -qF 'At the end of each adjudicated round' "$SRC/skills/sinan-run/run-report.md" \
  && grep -qF 'Resuming a checkpointed branch' "$SRC/skills/sinan-run/run-report.md" \
  && ok "run-report.md documents per-round checkpointing and resume" \
  || bad "run-report.md lost per-round checkpointing or resume instructions"
grep -qF 'sinan-preflight --stamp' "$SRC/skills/sinan-setup/SKILL.md" \
  && ok "sinan-setup projects bindings with sinan-preflight --stamp" \
  || bad "sinan-setup does not name sinan-preflight --stamp — frontmatter would be hand-edited again"
grep -qF '.sinan/bin/sinan-clone' "$SRC/agents/claude/sinan-agent-reviewer.md" \
  && ok "the reviewer contract sends reviewers to sinan-clone" \
  || bad "the reviewer contract lost .sinan/bin/sinan-clone for mutable copies"
grep -qF 'sinan-preflight' "$SRC/skills/sinan-run/runtime-boundaries.md" \
  && ok "runtime-boundaries.md attributes the preflight checks to sinan-preflight" \
  || bad "runtime-boundaries.md does not name sinan-preflight"
# run reports are about the loop, not the host: the default home is
# .sinan/runs/, stated by the skill that writes them and the one that binds it
for name in sinan-run sinan-setup; do
  grep -qF '.sinan/runs/' "$SRC/skills/$name/SKILL.md" \
    && ok "$name defaults run reports to .sinan/runs/" \
    || bad "$name does not default run reports to .sinan/runs/"
done
grep -qF '`.sinan/bin/sinan-preflight` (`report_directory`)' "$SRC/skills/sinan-setup/SKILL.md" \
  && grep -qE '^def report_directory\(' "$SRC/bin/sinan-preflight" \
  && ok "sinan-setup points Run reports validation at .sinan/bin/sinan-preflight (report_directory)" \
  || bad "sinan-setup does not point at .sinan/bin/sinan-preflight (report_directory), or the symbol moved"
grep -qF 'drop the line to take the `.sinan/runs/` default' "$SRC/skills/sinan-setup/SKILL.md" \
  && ok "sinan-setup documents dropping Run reports to take the .sinan/runs/ default" \
  || bad "sinan-setup lost its drop-the-line default instruction for Run reports"
# Keep the binding, source and fallback together in the upgrade instructions.
updating="$(sed -n '/^## Updating$/,/^## /p' "$SRC/README.md")"
has_phrases /dev/stdin '`Run reports`' '.sinan/bindings.md' '.sinan/runs/' <<<"$updating" \
  && ok "README.md documents the Run reports migration" \
  || bad "README.md lost the Run reports migration in Updating"
# the report is named from the branch by sinan-preflight, never by the
# orchestrator (issue #16): a bare timestamp collided at minute granularity and
# one of two parallel loops lost its report silently. git refuses to create an
# existing branch, so the branch is the uniqueness key the loop already has.
grep -qF 'Run report:' "$SRC/skills/sinan-run/SKILL.md" \
  && grep -qF 'Never name the file yourself' "$SRC/skills/sinan-run/SKILL.md" \
  && ok "sinan-run takes the report's path from sinan-preflight" \
  || bad "sinan-run names the run report itself — parallel loops collide on the timestamp"
# Section guards capture the section first and grep the variable: piping a
# multi-block awk/sed output into `grep -q` under pipefail is a race — grep
# exits on the first match, the producer's next write dies with SIGPIPE, and
# the pipeline reports 141. gawk (ubuntu CI) hit it once the section outgrew
# one stdio block; mawk and BSD awk happened to flush in a single write.
hybrid_preflight="$(awk '/^### Hybrid preflight/{p=1} /^## 2\./{p=0} p' "$SRC/skills/sinan-run/SKILL.md")"
grep -qE "$BINDINGS" <<<"$hybrid_preflight" \
  && ok "sinan-run preflight resolves roles from .sinan/bindings.md" \
  || bad "sinan-run preflight does not name .sinan/bindings.md"
grep -qF 'sinan-preflight' <<<"$hybrid_preflight" \
  && ok "sinan-run's hybrid preflight runs sinan-preflight" \
  || bad "sinan-run's hybrid preflight section does not run sinan-preflight"

# publication is a layer on the loop, not a mode of it
# (docs/design/architecture.md "Scope: git yes, forge no", 2026-08-21). Positive text guards, same pattern as the provenance guards:
# sinan-run states the additive principle, refuses to run unpublished when
# publishing was requested, verifies gh and push permission before any
# mutation, and names its publish-step resource by bare filename — which must
# resolve. sinan-setup's template carries the binding, default none. The
# install check above compares every file under skills/, so the resource's
# installation to both destinations is already asserted there.
SINAN_RUN="$SRC/skills/sinan-run/SKILL.md"
grep -qF 'publishing is an extra step that never alters what the loop does' "$SINAN_RUN" \
  && ok "sinan-run states publication is additive" \
  || bad "sinan-run lost its additive-publication sentence"
grep -qF 'Never run the loop unpublished and report it as done' "$SINAN_RUN" \
  && ok "sinan-run forbids silent publication omission" \
  || bad "sinan-run may run unpublished and report done — no-silent-omission sentence missing"
publication_preflight="$(awk '/^### Publication preflight/{p=1} /^## 2\./{p=0} p' "$SINAN_RUN")"
grep -qF 'sinan-preflight' <<<"$publication_preflight" \
  && ok "sinan-run's publication preflight runs sinan-preflight" \
  || bad "sinan-run's publication preflight section does not run sinan-preflight"
grep -qF 'publication-pr.md' "$SINAN_RUN" && [[ -f "$SRC/skills/sinan-run/publication-pr.md" ]] \
  && ok "sinan-run names publication-pr.md and the file exists" \
  || bad "sinan-run's publication-pr.md reference dangles or is missing"

# The compaction split sinan-run's conditional methodology into resources beside
# SKILL.md, each read only when its condition holds. The generic resource scan
# above proves every file in the directory is named by SKILL.md; these prove the
# other direction for the ones SKILL.md leans on by name, so a deleted file
# fails here instead of leaving a dangling pointer in the always-loaded body.
# Same class as sinan-setup's models.md, not a prose anchor.
for res in run-report.md review-angles.md differential-harness.md landing-squash.md; do
  grep -qF "$res" "$SINAN_RUN" && [[ -f "$SRC/skills/sinan-run/$res" ]] \
    && ok "sinan-run names $res and the file exists" \
    || bad "sinan-run's $res reference dangles or the file is missing"
done

# The report helper is a script, not prose (design decision 9): sinan-run and
# run-report.md name it where install.sh puts it, and its three operations are
# the deterministic half of the report. The judgement half stays in the skill,
# so pin that boundary sentence once, in the resource that owns it.
grep -qF '.sinan/bin/sinan-report' "$SINAN_RUN" \
  && ok "sinan-run names .sinan/bin/sinan-report" \
  || bad "sinan-run does not name .sinan/bin/sinan-report — the report's git facts are a script"
grep -qF 'sinan-report provenance --trailers-only' "$SRC/skills/sinan-run/landing-squash.md" \
  && ok "landing-squash.md renders squash commit trailers via sinan-report provenance --trailers-only" \
  || bad "landing-squash.md lost sinan-report provenance --trailers-only"
for op in round provenance check; do
  grep -qF ".sinan/bin/sinan-report $op" "$SRC/skills/sinan-run/run-report.md" \
    && ok "run-report.md runs sinan-report $op" \
    || bad "run-report.md does not run sinan-report $op — that fact goes back to being re-derived by hand"
done
has_phrases "$SRC/skills/sinan-run/run-report.md" "calls for judgement is the orchestrator's" \
  && ok "run-report.md reserves judgement for the orchestrator" \
  || bad "run-report.md lost the boundary between report facts and judgement"
grep -qF '.sinan/bin/sinan-verify workspace' "$SINAN_RUN" \
  && ok "sinan-run names .sinan/bin/sinan-verify workspace" \
  || bad "sinan-run does not name .sinan/bin/sinan-verify workspace — the workspace checks are a script"
grep -qF 'gh pr checks' "$SRC/skills/sinan-run/publication-pr.md" \
  && grep -qF 'not a failure' "$SRC/skills/sinan-run/publication-pr.md" \
  && ok "publication-pr.md reads PR checks before landing and treats no checks as non-failing" \
  || bad "publication-pr.md lost its pre-landing gh pr checks rule"
has_phrases "$SRC/skills/sinan-run/publication-pr.md" \
  'approval that names the failure' \
  'PR body explaining the failure' \
  && ok "publication-pr.md gates failing PR checks on named approval and PR body explanation" \
  || bad "publication-pr.md lost its failing-check approval + PR-body explanation gate"
grep -qF '.sinan/bin/sinan-land-squash' "$SRC/skills/sinan-run/landing-squash.md" \
  && ok "landing-squash.md uses .sinan/bin/sinan-land-squash" \
  || bad "landing-squash.md does not name .sinan/bin/sinan-land-squash"

# Distance from the acceptance contract. The tag is a judgement the reviewer
# already holds, so the load-bearing half is the *default routing*: a tag
# nothing sorts on decays like any unread field. Vocabulary in review-angles.md,
# which owns what every brief carries; disposition in SKILL.md §3.5. Both
# normalized — each sentence wraps.
has_phrases "$SRC/skills/sinan-run/review-angles.md" 'reach: contract-case | adjacent | peripheral' \
  && has_phrases "$SINAN_RUN" 'a `reach: peripheral` finding defaults to `route: tracker-candidate`' \
  && ok "sinan-run tags findings by reach and defaults a peripheral one to the tracker" \
  || bad "sinan-run lost the reach tag or its peripheral default — a real finding on a path the entry never named is fixed instead of filed"
# The vocabulary without its criteria sorts nothing. `adjacent` carries the
# test that decides whether a finding off the contract is fixed or filed, so it
# is the criterion pinned.
has_phrases "$SRC/skills/sinan-run/review-angles.md" 'the failing path is one the task statement names' \
  && ok "review-angles states the criterion separating adjacent from peripheral" \
  || bad "review-angles lost the reach criteria — the brief names three values with no stated test for choosing one"
has_phrases "$SRC/skills/sinan-run/review-angles.md" \
  'try the nearest in-scope variant' 'a plausible substitute a weak assertion would accept' \
  && ok "review briefs probe adjacent contract cases and weak assertions" \
  || bad "review briefs lost the boundary or exact-result probe"
# The counterweight to that default: the one promotion the measured run made had
# none, and the loop drifted with every instrument reading as converging.
has_phrases "$SINAN_RUN" 'names the contract case the finding blocks' \
  && ok "sinan-run names a contract case before promoting a tracker-candidate" \
  || bad "sinan-run promotes a tracker-candidate with no contract case named — the loop picks its own next subject"
# Rule 1 is the reason a loop cannot ship a regression it caused: filing one
# because the budget ran out is the outcome the 2026-08-28 amendment forbids,
# and the gate certified exactly that rewrite before this pin existed.
has_phrases "$SINAN_RUN" 'at every reach in every round and stays open at' \
  && ok "sinan-run keeps a branch-introduced regression fix-here at every reach" \
  || bad "sinan-run's regression rule consults reach again — an off-contract regression the loop caused can be filed away on budget"
# Rule 1's obligation to settle `unchecked` needs an exit: a parent state
# that genuinely cannot be established otherwise stalls the sort, and either
# forced reading is gameable — un-fileable as a presumed regression, or filed
# away by reach as a presumed clean parent.
has_phrases "$SINAN_RUN" 'goes to the user as a decision; no rule below ever sorts it' \
  && ok "sinan-run puts an unsettleable parent state to the user" \
  || bad "sinan-run lost the unresolvable-unchecked escalation — a finding nobody can date stalls the sort or is presumed either way"
# Rule 3 is what stops the closing round widening: without it an adjacent
# finding there has no default and the round grows into a build round.
has_phrases "$SINAN_RUN" 'finding in the closing round is filed' \
  && ok "sinan-run files an adjacent finding found in the closing round" \
  || bad "sinan-run's closing round lost its adjacent default — a finding off the contract gets fixed there instead of filed"
# Rule 4 is the catch-all that makes the sort total without inventing a
# default: give "everything else" one and the merits stop being read.
has_phrases "$SINAN_RUN" 'Everything else carries no default' \
  && ok "sinan-run's rule 4 leaves the remainder to the merits" \
  || bad "sinan-run's rule 4 grew a default — a finding no earlier rule names is disposed of without its merits read"
# Newly added defense-of-deliverable harnesses did not exist on parent; letting
# Rule 1 treat their edge cases as regressions vetoed Rules 2-3 (20261209 batch).
has_phrases "$SINAN_RUN" 'falls through to Rules 2–4' \
  && has_phrases "$SRC/skills/sinan-run/review-angles.md" '`new-defense`' \
  && ok "sinan-run exempts newly added defense-of-deliverable harnesses from Rule 1" \
  || bad "sinan-run lost the new-defense Rule 1 exemption — new test guards override Rules 2-3 as parent regressions"
has_phrases "$SRC/skills/sinan-run/review-angles.md" 'never demand a general-purpose parser or static analyzer inside a test script' \
  && ok "review-angles states the host threat-model and test-guard proportion bound" \
  || bad "review-angles lost the threat-model and proportion bound"
has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
  'validate the `Run reports` binding against' \
  'was a user-granted continuation round' \
  'never auto-grant another round' \
  'independently of `MERGEABLE` status or open `target: deliverable` findings' \
  'single automatic defense-only test-fix pass and any `target: defense-of-deliverable` finding still persists' \
  'escalate directly to the user with the branch intact rather than evaluating convergence or granting further rounds' \
  '`MERGEABLE` with zero open `target: deliverable` findings and only `target: defense-of-deliverable` findings remain' \
  'grant **at most one** focused test-fix pass per branch when below the resolved hard cap' \
  'those surviving `defense-of-deliverable` findings, verification gate, and 1 delta-focused closing reviewer' \
  'second defense-only stop occurs' \
  'escalate directly to the user with the branch intact rather than granting further rounds to extend test harnesses' \
  && has_phrases "$SINAN_RUN" \
    'neither default applies to an unresolved `target: defense-of-deliverable` finding already carried into §3.6'\''s single automatic defense-only test-fix pass — keep it open' \
    'after any user-granted continuation round' \
    'never auto-chain another round' \
    'evaluated regardless of `MERGEABLE` status or open `target: deliverable` findings' \
    'single automatic defense-only test-fix pass and any `target: defense-of-deliverable` finding still persists' \
    'stop and escalate immediately to the user with the branch intact without falling through to items 3–4' \
    '`MERGEABLE` with zero open `target: deliverable` findings and only `target: defense-of-deliverable` findings remain' \
    'below the resolved hard cap, outside a user-granted continuation round' \
    'allow **at most one** automatic focused test-fix pass per branch' \
    '1 single delta-focused closing reviewer' \
    'Clean pass without a separate closing verification round' \
    'second defense-only stop occurs' \
    'stop and escalate immediately to the user with the branch intact rather than spending further rounds' \
  && has_phrases "$SRC/skills/sinan-run/review-angles.md" \
    'single automatic defense-only test-fix pass' \
  && has_phrases "$SRC/skills/sinan-run/run-report.md" \
    'single automatic defense-only test-fix pass has been used' \
    'without auto-chaining another round' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'whether the single automatic defense-only test-fix pass has already been used' \
  && ok "sinan-run and sinan-run-batch bound defense-only MERGEABLE auto-fix to one delta-reviewed pass under the hard cap before escalating (and batch validates Run reports)" \
  || bad "sinan-run, sinan-run-batch, review-angles, run-report, or handoff lost the bounded one-pass defense-only escalation invariant or Run reports validation"
has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" 'without merge authority every terminal verdict' \
  && ok "sinan-run-batch scopes the without-merge-authority handoff to terminal verdicts" \
  || bad "sinan-run-batch lost its terminal-verdict scope without merge authority — --no-land conflicts with §5 autonomous round 4–6 grants"
# Design decision 26: soft cap 3 / hard cap 6, findings-based convergence (no
# raw line-delta veto), local-only clean-pass landing default, consolidated
# preflight prompt, and derived Antigravity effort suffix. Pin each operative
# rule once.
has_phrases "$SINAN_RUN" \
  '**Round budget: soft cap 3, hard cap 6**' \
  'accepted `target: deliverable` findings strictly decreased' \
  'never a hard line-count veto' \
  'locally land the clean pass onto the default branch' \
  'collect and ask every missing item in one upfront message' \
  && ok "sinan-run carries design decision 26 (soft cap 3 / hard cap 6, findings-based convergence, local-only landing default, consolidated prompt)" \
  || bad "sinan-run lost one of design decision 26's load-bearing rules"
has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
  'soft cap `3`' \
  'hard cap `6`' \
  'accepted `target: deliverable` findings strictly decreased' \
  '**never** as a hard line-count veto' \
  'local-only landing (`sinan-land`) and todo closure (`sinan-todo-close`) for clean passes are **granted by default**' \
  && ok "sinan-run-batch carries design decision 26 (soft cap 3 / hard cap 6, findings-based convergence, default local landing)" \
  || bad "sinan-run-batch lost one of design decision 26's load-bearing rules"
has_phrases "$SRC/skills/sinan-run/runtime-boundaries.md" 'that suffix resolves the effort directly' \
  && ok "runtime-boundaries resolves Antigravity orchestrator effort from an effort-suffixed model id" \
  || bad "runtime-boundaries lost Antigravity effort-suffix resolution"
# Design decision 27: round 2+ new-defense deferral, single delta-focused
# localized/late/closing reviewer, <merge-base> disposition baseline, todo
# scope-sizing check, centralized continuation in run-report.md, and
# branch-side surgical closeout instead of patching the default branch. Pin
# each operative rule once.
has_phrases "$SINAN_RUN" \
  '**From round 2 on**, a `reach: peripheral` finding defaults to `route: tracker-candidate`, and a `target: defense-of-deliverable` finding tagged `new-defense`' \
  'does not directly verify a deliverable fix' \
  'does not block a failing `Done when` command' 'likewise defaults to `route: tracker-candidate`' \
  'Never recommend landing a cap-exhausted branch and patching surviving fixes directly on the default branch' \
  'follow `run-report.md`'\''s **Continuation on an existing branch** procedure' \
  'proceed to **Clean pass**' 'and `--no-land`) only on a clean pass' \
  && ok "sinan-run carries design decision 27 (round 2+ new-defense deferral and branch-side surgical closeout)" \
  || bad "sinan-run lost one of design decision 27's load-bearing rules"
has_phrases "$SRC/skills/sinan-run/run-report.md" \
  '**Continuation on an existing branch (user-granted cap raise or surgical closeout).**' \
  'Validate actors against `## Provenance`' 'actor block before dispatching' \
  'changing `**Status:**` back to `in progress — round <N+1>/<N+1> continuation`' \
  && ok "run-report.md owns the centralized continuation procedure (actor validation and reopening to in progress)" \
  || bad "run-report.md lost its centralized continuation procedure"
has_phrases "$SRC/skills/sinan-run/review-angles.md" \
  'closing verification round or a user-granted **branch-side surgical closeout**' \
  'taper to **1 single reviewer** focused primarily on the **last build iteration'\''s delta**' \
  '`git diff <last-build-parent>..<last-build-tip> -- . '\'':!<run-report-path>'\''`' \
  'On **round 2+ when the latest build is a localized fix**' \
  'on **round 5+ following a zero-regression round**' \
  'parent commit (`<merge-base>`, never `<last-build-parent>`' \
  && ok "review-angles tapers closing/surgical/localized/late low-churn rounds and pins <merge-base> disposition baseline" \
  || bad "review-angles lost design decision 27's closing/localized/late reviewer taper or <merge-base> baseline"
has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
  'Only an untouched task — or an existing branch carrying §6'\''s explicit user-granted continuation — reaches dispatch.' \
  'never recommend landing the cap-exhausted branch and patching surviving fixes directly on the default branch' \
  'execute `run-report.md`'\''s **Continuation on an existing branch** procedure' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" 'Continuation (only when resuming an existing branch on explicit user grant, else none):' \
  && ok "sinan-run-batch and handoff.md enforce branch-side surgical closeout, continuation dispatch, and forbid patching default" \
  || bad "sinan-run-batch or handoff.md lost design decision 27's surgical closeout or continuation rule"
has_phrases "$SRC/skills/sinan-todo-plan/SKILL.md" '3 or more independent modules or state machines' '1,500–2,000 lines' \
  'flag it as **oversized for a single loop** and propose splitting' \
  && has_phrases "$SRC/skills/sinan-todo-add/SKILL.md" '3 or more independent modules or state machines' '1,500–2,000+ lines' \
  'flag it as oversized and propose splitting' \
  && ok "sinan-todo-plan and sinan-todo-add carry design decision 27's loop-sizing flag-and-propose check" \
  || bad "sinan-todo-plan or sinan-todo-add lost design decision 27's loop-sizing check"
# Design decision 27 (2026-12-17 amendment): cited headings, tracker-worthiness
# bar in §3.5 separating concrete deferred tracker entries from declined
# accepted bounds in Findings history (with Rule 1, active task-statement,
# already-covered invariant, and deferred no-write boundaries), aligned
# Proposals leave the report handoff in run-report.md, and sinan-todo-add §1
# dedup/extend + same-run grouping in sinan-run-batch §5.
grep -qxF '### 3.5 Adjudicate' "$SINAN_RUN" \
  && grep -qxF '## Proposals leave the report' "$SRC/skills/sinan-run/run-report.md" \
  && grep -qxF '## 5. The child'\''s verdict' "$SRC/skills/sinan-run-batch/SKILL.md" \
  && grep -qxF '## 1. Check it is not already there' "$SRC/skills/sinan-todo-add/SKILL.md" \
  && has_phrases "$SINAN_RUN" \
    '**Tracker-worthiness bar (design decision 27, amended):**' \
    'Rule 1 regressions stay unconditionally `fix-here` and are never filed or declined' \
    'content falls inside the active task statement' \
    'whether `reach: contract-case` or `reach: adjacent` — are never declined as accepted bounds' \
    'concrete pre-existing bugs, behavioral or contract defects, or meaningful missing guards' \
    'without mutating `.sinan/todo/` or running `sinan-todo-add`' \
    '**Decline as an accepted bound** (not filed, not carried as a deferred tracker entry, and not open at §3.6)' \
    'trivial out-of-scope prose, comment, or documentation nits' \
    'unrequested marginal late `new-defense` test-pin refinements once the deliverable invariant is already covered' \
    'Record every declined finding with its concrete reason in the committed run report'\''s `## Findings history`' \
  && has_phrases "$SRC/skills/sinan-run/run-report.md" \
    'clear `sinan-run` §3.5'\''s tracker-worthiness bar belong in the tracker' \
    'Findings declined as accepted bounds under §3.5 stay solely in `## Findings history` with their reason — never carried as deferred tracker entries or filed' \
    'explicitly marked as deferred tracker entries' \
    'Whenever accepted proposals or deferred tracker entries are filed into the tracker, follow `sinan-todo-add` and `sinan-run-batch` §5'\''s deferred-entry deduplication/extension and same-run grouping rule.' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    'process only the accepted deferred tracker entries its run report carries (never findings declined as accepted bounds' \
    'following `sinan-todo-add` §1 first' \
    '.sinan/bin/sinan-todo search' \
    'extend an existing open entry covering the same failure class rather than filing a duplicate' \
    'grouping closely related findings from the same run into one loop-sized entry before calling `sinan-todo add`' \
  && ok "sinan-run §3.5, run-report.md, sinan-run-batch §5, and sinan-todo-add §1 pin cited headings and carry design decision 27's tracker-worthiness bar, accepted-bound separation, and dedup/grouping rule" \
  || bad "sinan-run §3.5, run-report.md, sinan-run-batch §5, or sinan-todo-add §1 lost a cited heading or design decision 27's tracker-worthiness bar, accepted-bound separation, or dedup/grouping rule"
# Design decision 29: mechanism/trust-boundary stop-loss checked on any round,
# --base <merge-base> cumulative per-file deltas, batch precondition + Round 1-3
# blocked handling, and abandon/withdraw escalation. Pin each operative rule once
# in its owning file.
has_phrases "$SINAN_RUN" \
  'task statement (`What`/`Plan`/`cost:`, plus any user-approved continuation scope or mechanism recorded in the run report)' \
  '**Mechanism/trust-boundary stop-loss (design decision 29):**' \
  'on **any** round (including rounds within the resolved soft cap, default 1–3)' \
  'if implementing the task or resolving an accepted finding pivots' \
  'not contemplated by the task'\''s `What`/`Plan`/`cost:` plus any user-approved scope or mechanism recorded in the run report on continuation' \
  'native/FFI/unsafe boundary' \
  'new runtime or third-party dependency' \
  'new failure class on an unrelated or happy path' \
  'disproportionate deliverable machinery' \
  '**stop and escalate to the user**' \
  'return `blocked` with the stop-loss reason and pivot summary' \
  'stop immediately and take §4'\''s stop-loss escalation instead of continuing or landing' \
  '§3.5'\''s mechanism/trust-boundary stop-loss has not triggered' \
  'also summarize cumulative deliverable growth' \
  'newly introduced failure class in plain English when relevant' \
  '**Abandon the branch and withdraw the todo**' \
  '**Narrow scope or revert to a simpler mechanism**' \
  '**Approve the heavier mechanism**' \
  && ok "sinan-run carries design decision 29 (task statement + continuation auth in §3.1, mechanism/trust-boundary stop-loss on any round, §3.6 precedence and precondition, escalation diagnostics, and stop-loss resolution choices)" \
  || bad "sinan-run lost one of design decision 29's load-bearing §3.1, stop-loss, diagnostic, or escalation-choice rules"
sed -n '/^\.sinan\/bin\/sinan-report round/,/^```$/p' "$SRC/skills/sinan-run/run-report.md" \
  | grep -qF -- '--base <merge-base>' \
  && has_phrases "$SRC/skills/sinan-run/run-report.md" \
    'launch fork point' \
    '--report "<Run report path from the skeleton>"' \
    'true net `cumulative delta` and its per-file breakdown' \
    'When narrowing scope on a tracker entry' \
    'on a normal `sinan-land` landing (local-only `Publication: none`, or normal `Publication: pr` local merge + push per `publication-pr.md`)' \
    'update the tracker entry'\''s `Done when` (and file any deferred portion via `sinan-todo-add`) on `<default-branch>` from the primary checkout before closing with `sinan-todo-close`' \
    'on a forge-squash landing (`landing-squash.md`), never commit the tracker amendment onto local `<default-branch>` before the forge squash' \
    'only after `sinan-land-squash` fast-forwards local `<default-branch>` to `origin/<default-branch>`' \
  && ok "run-report.md passes --base <merge-base> for cumulative per-file deltas and reconciles narrowed tracker Done when by landing mode" \
  || bad "run-report.md lost --base <merge-base>, cumulative delta explanation, or landing-mode tracker Done when reconciliation"
has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
  '*Mechanism/trust-boundary stop-loss (`sinan-run` §3.5):*' \
  'hard precondition before granting any automatic pass or evaluating deliverable convergence for any round past the resolved soft cap up to the resolved hard cap (default rounds 4–6)' \
  'returning `blocked` for a within-soft-cap `sinan-run` §3.5 stop-loss escalation, default rounds 1–3' \
  'also summarize cumulative deliverable growth from `sinan-report round --base`' \
  'newly introduced failure class when relevant' \
  '**Abandon the branch and withdraw the todo**' \
  '**Narrow scope or revert to a simpler mechanism**' \
  '**Approve the heavier mechanism**' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'returns blocked with the stop-loss reason and pivot summary' \
    'sinan-report round --base <merge-base>' \
  && ok "sinan-run-batch and handoff.md enforce §3.5 stop-loss before post-soft-cap rounds, handle within-soft-cap blocked stop-loss, surface escalation diagnostics, offer all three stop-loss choices, and carry --base cumulative output" \
  || bad "sinan-run-batch or handoff.md lost design decision 29's stop-loss precondition, blocked handling, escalation diagnostics, stop-loss choices, or --base handoff contract"
has_phrases "$SRC/skills/sinan-run/publication-pr.md" \
  'paused on §3.5'\''s mechanism/trust-boundary stop-loss (including when zero actionable findings remain) — `--draft`' \
  'paused on mechanism/trust-boundary stop-loss' \
  && ok "publication-pr.md publishes zero-finding §3.5 stop-loss pauses as draft PRs with the stop-loss Outcome" \
  || bad "publication-pr.md lost its zero-finding §3.5 stop-loss draft-PR rule or Outcome"
# Disposition stated in §3.5, §3.6 and review-angles.md at once is what the
# 2026-08-28 run could not converge on: every edit needed three, and each round
# updated some and missed one (docs/lessons/2026-08-28-rule-set-convergence.md).
# §3.6 deferring is what leaves one statement to edit.
has_phrases "$SINAN_RUN" 'the round bounds which findings it is about, not how they are sorted' \
  && ok "sinan-run's closing round defers disposition to §3.5" \
  || bad "sinan-run's closing round decides disposition itself again — §3.5 and §3.6 can now disagree"
# A .sinan/bin/ script is executed fresh on every call, so an edit lands on
# the next call in the same run, where a definition edit lands on the next run.
# sinan self-hosts, so a loop editing its own machinery mid-flight is the
# normal case here, and the definitions Gotcha beside it reads as general.
has_phrases "$SINAN_RUN" 'scripts apply to the next call in the same run' \
  && ok "sinan-run states that .sinan/bin/ edits apply within the same run" \
  || bad "sinan-run lost the script-timing Gotcha — a run editing its own scripts reads the definitions Gotcha as covering them"
# A reviewer the runtime killed — quota, session limit, API error — presents
# as no output, exactly like a parked one, and the wrong response is to read
# the partial output as a verdict; the observable that separates them is the
# runtime's own error, never the empty result
# (.sinan/todo/done/20260824-reviewer-death-relaunch-fresh.md).
has_phrases "$SINAN_RUN" 'relaunched fresh with its partial output discarded unread' \
  && ok "sinan-run's §3.3 relaunches a killed reviewer fresh, partial output unread" \
  || bad "sinan-run's §3.3 no longer separates a killed reviewer from a silent one — a quota kill reads as a verdict again"
has_phrases "$SRC/agents/claude/sinan-agent-builder.md" \
  'narrow the claim to the contract rather than extending code' \
  'unless the contract requires the behaviour the claim asserts' \
  && ok "builder narrows a falsified claim to the contract, with the exception" \
  || bad "builder lost the claim-narrowing preference or its exception"
has_phrases "$SRC/agents/claude/sinan-agent-builder.md" \
  'If implementing the task or resolving a finding requires crossing a mechanism or trust boundary not contemplated by the contract' \
  'FFI/native/unsafe shim' \
  'new runtime or third-party dependency' \
  'happy-path crash/signal/data-loss hazard' \
  'materially heavier machinery' \
  'stop and report the trade-off to the orchestrator instead of silently building it.' \
  'Leave the working tree clean when stopping on such a pivot:' \
  'or discard partial uncommitted edits before returning.' \
  && ok "builder surfaces mechanism/trust-boundary pivots with clean-tree stop instead of silently building heavier machinery" \
  || bad "builder lost design decision 29's mechanism/trust-boundary triggers, stop-and-report rule, or clean-tree stop instruction"
grep -qE '^- \*\*Publication:\*\* <none \| pr>' "$SRC/skills/sinan-setup/SKILL.md" \
  && ok "sinan-setup template carries the Publication binding (none | pr)" \
  || bad "sinan-setup template lacks the Publication line"
grep -qE '^- \*\*Auto-land:\*\* <on \| off>$' "$SRC/skills/sinan-setup/SKILL.md" \
  && has_phrases "$SRC/skills/sinan-setup/SKILL.md" \
    'carry it over verbatim (like `Tags`)' \
  && ok "sinan-setup template carries the Auto-land binding (on | off) and verbatim re-run carry-over rule" \
  || bad "sinan-setup template lacks the Auto-land line or verbatim carry-over rule"
has_phrases "$SRC/skills/sinan-config/SKILL.md" \
  'sinan-config get auto-land' \
  'sinan-config set auto-land off' \
  'sinan-config unset auto-land' \
  && ok "sinan-config documents getting, setting, and unsetting auto-land" \
  || bad "sinan-config lost auto-land get/set/unset documentation"
has_phrases "$SINAN_RUN" \
  '[--land | --no-land]' \
  'Always pass `--no-pr --land`' \
  'or `--no-pr --no-land` (when opted out) to `sinan-preflight`' \
  'check and refuse contradictory publication and landing requests' \
  '(`--pr --land`, or `--land` with bound `Publication: pr` when `--no-pr` was not passed) before running `.sinan/bin/sinan-config set`' \
  'Pass `--pr`/`--no-pr` and any `--land`/`--no-land` flag to `sinan-preflight`' \
  'normalize an explicit plain-English request to leave work unmerged on the branch to `--no-land`' \
  'on local-only runs persists `**Landing authority:** opted out (--no-land)`' \
  '`--land` / `--no-land` > `Auto-land` (`on` | `off`) in `.sinan/bindings.md` > `on`' \
  'PR merges stay user-approved regardless of `Auto-land`' \
  '`--pr --land` is refused by `sinan-preflight`' \
  'when opted out (`opted out (...)`), leave the ready branch intact without merging' \
  && has_phrases "$SRC/skills/sinan-run/run-report.md" \
    'header already carries the resolved `**Landing authority:**` line' \
    '`Auto-land: off` and `--land`/`--no-land` survive resume' \
    'honoring any current `--no-land` or explicit plain-English opt-out, or explicit `--land` override on local-only runs' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    '[--land | --no-land]' \
    'following `.sinan/bindings.md`'\''s `Auto-land` binding read via `.sinan/bin/sinan-config get auto-land`' \
    '(`on (default)` or `on` grants it; `off` opts out; exit 1 refuses before dispatch) with `--land` / `--no-land` taking precedence' \
    'legacy saved grant `default local-only (sinan-run-batch)` as equivalent to `local-only (default)`' \
    'current `--no-land` opt-out always takes precedence over a saved merge grant' \
    'current `--land` override supersedes any saved local-only opt-out' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'default local-only (sinan-run-batch)' \
    'map this grant to `sinan-preflight` flags per `sinan-run`'\''s "Under `sinan-run-batch`" note' \
  && ok "sinan-run, run-report.md, sinan-run-batch, and handoff.md carry design decision 30's Auto-land and --land / --no-land precedence" \
  || bad "sinan-run, run-report.md, sinan-run-batch, or handoff.md lost design decision 30's Auto-land or --land / --no-land rules"
grep -qE '^- \*\*Timeout:\*\* `<seconds>`$' "$SRC/skills/sinan-setup/SKILL.md" \
  && grep -qE '^- \*\*Rounds:\*\* `<soft>/<hard>`$' "$SRC/skills/sinan-setup/SKILL.md" \
  && has_phrases "$SRC/skills/sinan-setup/SKILL.md" \
    'Do not add mandatory setup prompts for either' \
    'already has `Timeout` or `Rounds` lines, carry them over verbatim' \
  && ok "sinan-setup template carries Timeout and Rounds bindings and verbatim re-run carry-over rule" \
  || bad "sinan-setup template lacks Timeout or Rounds lines or verbatim carry-over rule"
has_phrases "$SRC/skills/sinan-config/SKILL.md" \
  'sinan-config get timeout' \
  'sinan-config get rounds' \
  'sinan-config set timeout 3600' \
  'sinan-config set rounds 2/4' \
  'sinan-config unset timeout' \
  'sinan-config unset rounds' \
  && ok "sinan-config documents getting, setting, and unsetting timeout and rounds" \
  || bad "sinan-config lost timeout or rounds get/set/unset documentation"
has_phrases "$SINAN_RUN" \
  'binds `Rounds: <soft>/<hard>` (`1 <= soft <= hard`, validated and surfaced by `sinan-preflight`)' \
  'use the bound `<soft>` and `<hard>` instead of `3` and `6`' \
  'An explicit `N` argument still overrides the resolved soft cap (and raises the resolved hard cap to `N` when `N > hard`).' \
  'handoff'\''s resolved soft cap (default `3`, or bound `Rounds` `<soft>`;' \
  'resolved soft cap up to the resolved hard cap (default `6`, or bound `Rounds`' \
  && has_phrases "$SRC/skills/sinan-run/run-report.md" \
    'for any autonomous post-soft-cap grant' \
  && has_phrases "$SRC/skills/sinan-run/runtime-boundaries.md" \
    'confirm the shell tool'\''s per-command cap exceeds the resolved timeout before dispatch' \
    'rather than silently shortening a bound `Timeout`' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    'read `.sinan/bindings.md`'\''s `Rounds` binding via `.sinan/bin/sinan-config get rounds`' \
    '(`3/6 (default)` when omitted, or bound `<soft>/<hard>`; exit 1 refuses before dispatch)' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'Rounds: soft cap <soft> (default 3; from Rounds binding if set)' \
    'Rounds past <soft> up to hard cap <hard> (default 6):' \
    'Past <hard>: the user'\''s alone.' \
  && ok "sinan-run, run-report.md, runtime-boundaries.md, sinan-run-batch, and handoff.md honor bound Timeout/Rounds defaults, explicit N override, and hard-cap boundaries" \
  || bad "sinan-run, run-report.md, runtime-boundaries.md, sinan-run-batch, or handoff.md lost bound Timeout/Rounds defaults, explicit N override, or hard-cap boundaries"
# The Tags line is the only thing that preserves a host's own tracker
# vocabulary across a sinan-setup re-run — the skill's own "Re-running replaces
# the file" — so the template must carry it, and this pin says in what shape:
# a bare one-line placeholder. That is not what the whole block does — some
# sibling lines are bare placeholders, `Run reports` carries its literal
# default so it cannot round-trip into a refused value, `Lessons` carries
# meta-prose inside the line, `Landing`, `Publication`, and `Auto-land` are
# alternations, and `Builder` and `Reviewer` are three spans each — it is what
# this line is worth. A bare
# placeholder is one regex to hold, and it makes the copy-verbatim failure die
# loudly: every value the regex admits starts with `<`, which is not
# `^[a-z0-9][a-z0-9-]*$`, so a template line pasted into a host's bindings.md
# is refused by name by sinan-todo's own shape check rather than read as a
# vocabulary. Verbatim leaks are the class this repository has watched
# (bin/sinan-preflight's gate_command docstring records the incident and its
# PLACEHOLDER guard exists for it) — there, a *bound* value that grew a
# trailing note. The instruction to carry an existing line over lives in the
# prose below the block, where a copy cannot pick it up.
grep -qE '^- \*\*Tags:\*\* `<[^`>]+>`$' "$SRC/skills/sinan-setup/SKILL.md" \
  && ok "sinan-setup template carries the Tags binding as a bare one-line placeholder" \
  || bad "sinan-setup's Tags template line is gone or no longer a bare placeholder — a re-run drops the host's own tag vocabulary, or the line leaks into bindings.md verbatim"

# sinan-setup must choose models from a catalogue, not from memory: the file it
# names has to resolve, or the ask falls back to invented ids.
grep -qF 'models.md' "$SRC/skills/sinan-setup/SKILL.md" \
  && [[ -f "$SRC/skills/sinan-setup/models.md" ]] \
  && ok "sinan-setup names models.md and the file exists" \
  || bad "sinan-setup's models.md reference dangles or the file is missing"
grep -qF 'sinan-config refresh-models' "$SRC/skills/sinan-config/SKILL.md" \
  && grep -qF '<!-- sinan-models:codex:begin -->' "$SRC/skills/sinan-setup/models.md" \
  && grep -qF '<!-- sinan-models:agy:begin -->' "$SRC/skills/sinan-setup/models.md" \
  && grep -qF '<!-- sinan-models:claude:begin -->' "$SRC/skills/sinan-setup/models.md" \
  && ok "sinan-config documents refresh-models and models.md carries all three provider markers" \
  || bad "sinan-config lost refresh-models or models.md lost provider refresh markers"

# Plain-English chat prompts, bare /sinan-run-batch numbered picker, and
# numbered model presets without redundant confirmation or raw diff walls.
has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
  '.sinan/bin/sinan-todo list' \
  "git branch --list '*/todo-*'" \
  'numbered picker' \
  'marking any existing `*/todo-<id>` branch as a paused branch' \
  'nothing was dispatched' \
  'map them to the listed IDs in that order (preserving `--land` or `--no-land` if given) and run `resolve` above before dispatching' \
  && ok "sinan-run-batch lists open todos as a numbered picker (flagging paused branches, mapping numbers to IDs while preserving --land/--no-land before resolve) without dispatching" \
  || bad "sinan-run-batch lost its bare-invocation numbered picker, paused-branch note, number-to-ID/flag-preservation resolve mapping, or no-dispatch rule"
has_phrases "$SINAN_RUN" \
  'Keep internal protocol terms' \
  'Record any surviving findings verbatim inside a fenced block in the committed run report' \
  'free of unprefixed inner fence lines' \
  'concisely in plain English' \
  'point to the committed run report' \
  'two plain-English choices' \
  'Fix the remaining gaps on the branch' \
  'Merge as-is and file follow-ups, or leave paused' \
  'has no open regressions' \
  'never filing regressions' \
  'Run one final verification pass on the last round'\''s fixes' \
  'Leave the branch (or draft PR) paused without merging' \
  'full extra round or plan change stays available on user request' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    'Chat stays in plain English' \
    'two plain-English choices' \
    'Fix the remaining gaps on the branch' \
    'Merge as-is and file follow-ups, or leave paused' \
    'has no open regressions' \
    'never filing regressions' \
    'Run one final verification pass on the last round'\''s fixes' \
    'Leave the branch paused without merging' \
    'full extra round or plan change stays available on user request' \
  && ok "sinan-run and sinan-run-batch keep protocol jargon out of chat, fence verbatim findings in the report, and offer two plain-English escalation choices" \
  || bad "sinan-run or sinan-run-batch lost its plain-English chat rule, fenced verbatim-in-report split, or two-choice escalation actions"
has_phrases "$SRC/skills/sinan-run/run-report.md" \
  'full extra round | closing verification round' \
  'none — verification only' \
  && has_phrases "$SRC/skills/sinan-run/publication-pr.md" \
    'N exhausted — final fixes awaiting verification' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'full extra round | closing verification round' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    'approved a branch-side surgical closeout, closing verification round, or full extra round on that existing branch' \
  && ok "supporting templates and batch §6 carry verification-only continuation and outcome states" \
  || bad "run-report.md, publication-pr.md, handoff.md, or sinan-run-batch §6 lost its verification-only continuation or outcome phrase"
grep -qxF '## 1. Validate the whole selection before any dispatch' "$SRC/skills/sinan-run-batch/SKILL.md" \
  && grep -qxF '## 3. The batch record' "$SRC/skills/sinan-run-batch/SKILL.md" \
  && grep -qxF '## 6. Resume' "$SRC/skills/sinan-run-batch/SKILL.md" \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    '`state=closed` — already complete: report it and skip it' \
    '`state=withdrawn` — allowed **only** when resuming a saved batch record' \
    'committed in the default branch'\''s validated `Run reports` directory' \
    'matches the resolved IDs' \
    'with no other argument refused' \
    'Anything else refuses the **whole** set: `state=free-text`, every other exit 1' \
    'mistyped or missing IDs' \
    '`state=withdrawn` without a matching saved batch record' \
    'an argument whose `path=` another argument already named' \
    'skipped as `state=withdrawn` did not land — any task needing it is **blocked**' \
    '`resolve` answers `state=withdrawn` (on a saved batch record matched in §1)' \
    'report it as withdrawn (citing what `resolve` said) and skip it (never land or dispatch it)' \
    'preserving that batch record'\''s grants' \
  && ok "sinan-run-batch §1/§2/§6 pin cited headings, skip closed entries, allow withdrawn entries only on committed ID-matched saved batch resumes, refuse unmatched withdrawals, duplicate paths, and other exit-1/free-text errors, and block dependent tasks" \
  || bad "sinan-run-batch lost a cited heading (§1/§3/§6), its closed-entry skip rule, its committed ID-matched withdrawn resume rule, its whole-selection/duplicate-path refusal catch-all, its §6 skip/grant action, or its §2 withdrawn-prerequisite block"
has_phrases "$SRC/skills/sinan-setup/SKILL.md" \
  'numbered presets' \
  'installed CLIs' \
  '.sinan/models.md' \
  'valid on this host'\''s catalogue' \
  'explicit user selection of both roles' \
  'do not pause for a second confirmation turn' \
  'summarize the settings in plain English before writing' \
  'git diff -- .claude/agents/` only on request' \
  && has_phrases "$SRC/skills/sinan-config/SKILL.md" \
    'check installed CLIs' \
    '.sinan/models.md' \
    'bundled `models.md`' \
    'numbered presets' \
    'explicit user selection of both roles' \
    'no second confirmation turn' \
    'Summarize the resulting Builder and Reviewer settings in plain English before writing' \
    '`.claude/agents/` diffs only on request' \
  && ok "sinan-setup and sinan-config derive numbered presets from installed CLIs and models.md, accept explicit pair selection as cross-vendor approval, and summarize in plain English" \
  || bad "sinan-setup or sinan-config lost installed-CLI/catalogue numbered presets, single-turn cross-vendor approval, or plain-English summary rules"

# Report-only verdict reuse via sinan-verify tree-match --ignore-dir: pin each
# operative rule once in its owning file (sinan-run §3.2/§4, run-report.md,
# sinan-run-batch §5 + handoff.md, and sinan-todo-close steps 1-2).
has_phrases "$SINAN_RUN" \
  'Only an orchestrator-executed `sinan-branch-review` full-gate verdict (never a builder self-report) qualifies for reuse' \
  'when `<default-branch>` tracks a remote upstream, refresh that tracked remote (`git fetch <remote>` for `branch.<default-branch>.remote`) first' \
  'tree-match --repo <worktree-path> --expected-tree <branch_tree> --ignore-dir <run-reports-dir>' \
  'tree-match --repo <primary-checkout> --expected-tree <default_tree> --rev <landing-target> --ignore-dir <run-reports-dir>' \
  'change outside that directory requires a full `sinan-branch-review` re-run' \
  'Verify pre-landing verdict reuse under §3.2 (`tree-match --ignore-dir <run-reports-dir>`)' \
  && has_phrases "$SRC/skills/sinan-run/run-report.md" \
    'report-only movement `sinan-run` §3.2 exempts from verdict invalidation' \
    'outside `<run-reports-dir>` does not qualify for reuse' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    '`sinan-run` §3.2'\''s `tree-match --ignore-dir <run-reports-dir>` reuse and re-run rule' \
    'reusing the child orchestrator'\''s certified `sinan-branch-review` full-gate result under `sinan-todo-close` step 1' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'gate_commit, gate_tree, branch_tree and default_tree from merge-candidate' \
  && has_phrases "$SRC/skills/sinan-todo-close/SKILL.md" \
    'when that exact command already exited 0 inside an orchestrator-executed `sinan-branch-review` full-gate run (never a builder self-report)' \
    '`.sinan/bin/sinan-verify tree-match --repo <primary-checkout> --expected-tree <certified-tree-sha> --rev <landed-sha> --ignore-dir <run-reports-dir>` passes (where `<run-reports-dir>` is the bound `Run reports` directory, default `.sinan/runs`) **and**' \
    'whenever `refs/heads/<default-branch>` has moved past `<landed-sha>`' \
    '.sinan/bin/sinan-verify tree-match --repo <primary-checkout> --expected-tree <certified-tree-sha> --rev refs/heads/<default-branch> --ignore-dir <run-reports-dir>' \
    'any diff outside `<run-reports-dir>` on `<landed-sha>` or current `<default-branch>` fails `tree-match` and requires re-running the command' \
    'must record the exact command, exit 0, the certified commit/tree SHA as command-reuse provenance (distinct from the landed completion commit `<landed-sha>` cited in `by:`), and the `sinan-verify tree-match --ignore-dir <run-reports-dir>` check verifying equivalence on `<landed-sha>`' \
    'Any completion commit the closure cites (`<landed-sha>` / frontmatter `by:`) must be on the mainline' \
    'git merge-base --is-ancestor <landed-sha> refs/heads/<default-branch>' \
    'pre-squash certified commit/tree SHA recorded in `**Resolution.**` strictly as step 1 command-reuse provenance is not a completion commit and need not be a mainline ancestor' \
  && ok "sinan-run, run-report, sinan-run-batch, handoff, and sinan-todo-close allow report-only certified verdict reuse via tree-match --ignore-dir with fail-closed re-run and auditable closure evidence" \
  || bad "sinan-run, run-report, sinan-run-batch, handoff, or sinan-todo-close lost a report-only tree-match --ignore-dir verdict-reuse, fail-closed re-run, or auditable closure rule"

# Scoped builder round gate on intermediate rounds and restricted closeout
# passes (§3.6 item 2 defense-only test-fix pass and §4 branch-side surgical
# closeout): pin cited headings and operative rules once in sinan-run §3.1,
# builder contract, reviewer risk scaling, and setup effort defaults (parity
# across Claude, Codex, and Antigravity is enforced above).
grep -qxF '### 3.1 Implement' "$SINAN_RUN" \
  && grep -qxF '### 3.2 Objective gate' "$SINAN_RUN" \
  && grep -qxF '### 3.6 Exit check' "$SINAN_RUN" \
  && grep -qxF '## 4. End states — the loop never ends silently' "$SINAN_RUN" \
  && has_phrases "$SINAN_RUN" \
    'verification gate (or scoped round gate below)' \
    'explicitly supply a **scoped round gate** in the builder brief on intermediate `worker`/`fixer` rounds, §3.6 item 2'\''s single automatic defense-only test-fix pass, and §4'\''s user-granted branch-side surgical closeout' \
    'naming every test suite (and any touched mutant targets) covering the changed modules or restricted findings' \
    'when the full repository verification gate is slow and the diff stays within verified module boundaries; otherwise pass the repository'\''s full verification gate' \
    'A scoped round gate never substitutes for `sinan-branch-review`'\''s independent full gate before landing (§3.2)' \
  && ok "sinan-run §3.1 permits a brief-supplied scoped round gate on intermediate and closeout passes without substituting for sinan-branch-review" \
  || bad "sinan-run §3.1 lost cited headings, scoped-round-gate scope, or sinan-branch-review non-substitution rule"
has_phrases "$SRC/agents/claude/sinan-agent-builder.md" \
  'When the brief explicitly supplies a **scoped round gate**, run that scoped command instead' \
  'report the exact command run, and never claim the full repository verification gate passed' \
  'otherwise run the repository'\''s full verification gate' \
  && ok "builder honors a brief-supplied scoped round gate without claiming full-gate pass and otherwise runs the full verification gate" \
  || bad "builder lost its scoped-round-gate handling, exact-command reporting, no-false-full-gate-claim rule, or full-gate fallback"
has_phrases "$SRC/agents/claude/sinan-agent-reviewer.md" \
  'scaled to the task'\''s risk' \
  'On binding-class or high-risk logic changes' \
  'On routine, bounded changes, verify the acceptance criteria and targeted tests directly without rebuilding a parallel harness or running exhaustive mutation sweeps' \
  && has_phrases "$SRC/skills/sinan-setup/SKILL.md" 'Default presets to `high` effort for both builder and reviewer' \
  && ok "reviewer scales differential/mutation depth to task risk and sinan-setup defaults presets to high effort" \
  || bad "reviewer lost risk-scaled verification or sinan-setup lost default high effort preset rule"

has_phrases "$SINAN_RUN" \
  '--expected-default-tree <default_tree> \ --expected-merge-tree <gate_tree> \ --ignore-dir <run-reports-dir>' \
  && has_phrases "$SRC/skills/sinan-branch-review/SKILL.md" \
    'sinan-verify merge-candidate --repo . --default <default-ref> --branch <branch-ref>' \
    'git worktree add --detach <scratch>/sinan-branch-review-<slug> <gate_commit>' \
  && ok "branch review gates the prospective merge and sinan-run passes both tree guards" \
  || bad "lost prospective gate or landing tree guards"

# Repo-portable committed reports and batch records (no host-local paths or
# local session UUIDs): pin each operative rule once in its owning file.
has_phrases "$SRC/skills/sinan-run/run-report.md" \
  'Before committing any report or batch-record revision' \
  '.sinan/bin/sinan-report hygiene --repo <checkout> --file <report-path>' \
  'finalized state and host-path hygiene' \
  && has_phrases "$SINAN_RUN" \
    'redacting any host-local absolute paths and local session UUIDs per `run-report.md`' \
  && has_phrases "$SRC/skills/sinan-run-batch/SKILL.md" \
    'omit host-local absolute paths (`$HOME`, primary checkout, worktree, and scratch verdict file paths) and local session or conversation UUIDs' \
    '`.sinan/bin/sinan-report hygiene --repo <checkout> --file <batch-record-path>` before committing each revision' \
    'Commit the verdict outcome, branch, and run report path (never the worktree or verdict file path)' \
    'resolving any live worktree locally via `git worktree list --porcelain`' \
  && has_phrases "$SRC/skills/sinan-run-batch/handoff.md" \
    'ephemeral session inputs for local tool calls only — never copy them or local session UUIDs into committed run reports or batch records' \
  && ok "sinan-run, run-report.md, sinan-run-batch, and handoff.md enforce repo-portable committed records while keeping host paths ephemeral in handoffs" \
  || bad "sinan-run, run-report.md, sinan-run-batch, or handoff.md lost a repo-portable report/batch-record hygiene rule or ephemeral-handoff boundary"

# AGENTS.md's Verification gate names tests/gate.sh instead of restating the
# suite list, so the pointer must resolve and the script must be runnable —
# and the cost that pointer carries, that the gate certifies commits rather
# than dirty working trees, is the one sentence an agent has to read before
# gating anything. Every script that section names is checked (AGENTS.md,
# "Prose anchors in the harness"), the same class as sinan-setup's models.md
# above: the gate entries by the SUITES-versus-filesystem comparison below,
# scenario.sh by Layer 3 building it, and tests/gate.sh below by name.
[[ -x "$SRC/tests/gate.sh" ]] \
  && ok "tests/gate.sh exists and is executable" \
  || bad "tests/gate.sh is missing or not executable — AGENTS.md's gate command would not run"
grep -qF 'tests/gate.sh' "$SRC/AGENTS.md" \
  && ok "AGENTS.md's verification gate names tests/gate.sh" \
  || bad "AGENTS.md no longer names tests/gate.sh — the gate command dangles"
grep -qF 'it certifies commits, not dirty working trees' "$SRC/AGENTS.md" \
  && ok "AGENTS.md states the gate certifies commits, not dirty working trees" \
  || bad "AGENTS.md lost the rule that the gate certifies commits, not dirty working trees"
has_phrases "$SRC/AGENTS.md" \
  'require the full gate to pass' \
  'tests/gate.sh --quick <base> HEAD' \
  'tests/gate.sh --quick HEAD~1 HEAD' \
  '<verified-base>' \
  && ok "AGENTS.md distinguishes full verification, standalone HEAD~1 quick checks, and branch/PR verified-base quick checks" \
  || bad "AGENTS.md lost full verification, standalone HEAD~1 quick check, or branch/PR verified-base requirement"
grep -qF 'Never launch it beside a builder or reviewer' "$SRC/AGENTS.md" \
  && ok "AGENTS.md keeps the never-beside-a-builder rule the snapshot does not mechanise" \
  || bad "AGENTS.md lost the concurrency rule, whose own fix has not landed"

# The suite list lives in tests/gate.sh and nowhere else, so nothing else can
# be compared against it — but the filesystem can. A truncated SUITES list is
# a gate that stamps PASS having run an eighth of itself, and it survived the
# whole gate once (iteration 2 review, B2; tests/mutation.sh mutant 134).
# Every tests/*.sh is a gate entry but these two, each excluded for a reason
# stated where it lives: gate.sh is the driver, and AGENTS.md names
# scenario.sh, which needs a live agent. A third non-gate script added
# without this list learning of it does not slip through: it lands in
# GATE_EXPECTED, misses SUITES, and this check fails until one of the two is
# corrected.
GATE_SUITES="$(sed -n 's/^SUITES=(\(.*\))$/\1/p' "$SRC/tests/gate.sh" | tr ' ' '\n' | LC_ALL=C sort)"
GATE_EXPECTED="$(for f in "$SRC"/tests/*.sh; do
  n="$(basename "$f" .sh)"
  case "$n" in (gate|scenario) continue ;; esac
  printf '%s\n' "$n"
done | LC_ALL=C sort)"
[[ -n "$GATE_SUITES" && "$GATE_SUITES" == "$GATE_EXPECTED" ]] \
  && ok "tests/gate.sh runs every suite under tests/, and only those" \
  || bad "tests/gate.sh's SUITES list is not the suites under tests/: [$(printf '%s' "$GATE_SUITES" | tr '\n' ' ')] vs [$(printf '%s' "$GATE_EXPECTED" | tr '\n' ' ')]"

# The suites are the gate; a syntax error in one is a gate that cannot run.
# bash -n covered bin/ alone until the driver arrived under tests/.
for f in "$SRC"/tests/*.sh; do
  n="tests/$(basename "$f")"
  bash -n "$f" 2>/dev/null && ok "$n: bash syntax" || bad "$n: bash syntax error"
done

# Self-host deploy sync (issue #9): sinan is installed into itself, and the
# committed installed copies are the contract a loop on this repo runs —
# `./install.sh .` is the deploy step. Nothing else keeps source and installed
# copy identical, so a skill edit that skips the reinstall must fail red here
# instead of leaving the loop reading dead text: skills/, agents/codex/, and
# bin/ byte-identical to their installed trees; agents/claude/ identical
# modulo the model:/effort: lines sinan-preflight stamps from
# .sinan/bindings.md. A checkout without the installed trees skips the block
# (the mutation harness strips them from its copies so each mutant is killed
# by the check it targets, not by this one).
if [[ -d "$SRC/.claude/skills" ]]; then
  for pair in "skills|.claude/skills" "skills|.agents/skills" \
              "agents/codex|.codex/agents" "agents/agy|.agents/agents" \
              "bin|.sinan/bin"; do
    src_dir="${pair%|*}"; dst_dir="${pair#*|}"
    if diff -r "$SRC/$src_dir" "$SRC/$dst_dir" >/dev/null 2>&1; then
      ok "self-host: $dst_dir matches $src_dir/"
    else
      bad "self-host: $dst_dir differs from $src_dir/ — run ./install.sh . and commit"
    fi
  done
  diff <(ls "$SRC/agents/claude") <(ls "$SRC/.claude/agents") >/dev/null 2>&1 \
    && ok "self-host: .claude/agents/ holds exactly the shipped definitions" \
    || bad "self-host: .claude/agents/ and agents/claude/ list different files"
  for f in "$SRC"/agents/claude/*.md; do
    n="$(basename "$f")"
    if cmp -s <(sed '/^model:/d;/^effort:/d' "$f") \
              <(sed '/^model:/d;/^effort:/d' "$SRC/.claude/agents/$n" 2>/dev/null); then
      ok "self-host: .claude/agents/$n matches modulo stamped model:/effort:"
    else
      bad "self-host: .claude/agents/$n drifted beyond model:/effort: — run ./install.sh . and commit"
    fi
  done
else
  note "self-host installed trees absent — deploy-sync identity not checked"
fi

# --- Layer 2: install into a throwaway host ----------------------------------

# Layers are skipped wholesale, never check by check: a stopped run is then a
# prefix of the full one, so every check it reports is a check the full run
# reports too — which is what makes a mutant scoped to Layer 1 provably killed
# under a subset of the checks the whole suite would have run.
[[ -z "$STATIC_ONLY" ]] || { summary; exit $?; }

head_ "Layer 2 — install into a throwaway host repo"

# install.sh's write invariant (stated in its §4): every path it creates,
# modifies, or removes lives under .claude/, .agents/, .codex/, or .sinan/.
# Asserted over the whole tree rather than by filename: an existence check on
# a handful of names sees a file the installer creates and misses one it
# appends to, and appending is what a realistic host would suffer.
installer_touched_only_its_own() {   # $1: host repo, committed clean pre-install
  local host="$1" status line path stray=""
  status="$(git -C "$host" status --porcelain --ignored -uall)"
  # Positive control first. The loop below never runs on empty input, so a
  # host path that does not exist, a git failure, or a fixture whose build
  # step failed would all report this invariant as satisfied without the
  # installer having run at all. The stamp is the one path every successful
  # install writes.
  [[ -f "$host/.sinan/version" ]] && grep -q '\.sinan/version$' <<<"$status" || {
    printf 'nothing installed here — no .sinan/version in git status'
    return 1
  }
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue     # `printf '%s\n' ""` is one blank line
    path="${line:3}"
    case "$path" in
      .claude/*|.agents/*|.codex/*|.sinan/*) ;;
      *) stray+="${line} " ;;
    esac
  done < <(printf '%s\n' "$status")
  [[ -z "$stray" ]] || { printf '%s' "$stray"; return 1; }
}

# The assertion's own positive control, run before it is trusted anywhere: on
# a repository the installer never touched it must report a failure. Without
# this, every green namespace check below could be an empty `git status`.
rm -rf "$SCRATCH/never-installed"
mkdir -p "$SCRATCH/never-installed"
git -C "$SCRATCH/never-installed" init -q
installer_touched_only_its_own "$SCRATCH/never-installed" >/dev/null \
  && bad "the installer-namespace assertion passes on a repo nothing installed into" \
  || ok "the installer-namespace assertion fails on a repo nothing installed into"
rm -rf "$SCRATCH/never-installed"

# scope the wipe to Layer 2's own fixtures — tests/.scratch/scenario may hold
# a live manual Layer 3 run, which a one-second harness re-run must not destroy
rm -rf "$SCRATCH/host" "$SCRATCH/host-existing-attrs"
mkdir -p "$SCRATCH/host"
HOST="$SCRATCH/host"
(
  cd "$HOST"
  git init -q
  git symbolic-ref HEAD refs/heads/main   # make CLAUDE.md's claim true on any git
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  cat > CLAUDE.md <<'EOF'
# test-host

Run the test suite with `./run-tests.sh`.
The default branch is `main`.
EOF
  cat > run-tests.sh <<'EOF'
#!/usr/bin/env bash
echo "1 passed"
EOF
  chmod +x run-tests.sh
  printf '__pycache__/\nnode_modules/\n' > .gitignore   # a host's own, never appended to
  # a host-owned bin/sinan-agent-run — even one byte-identical to the shipped
  # runner — must never be deleted or modified by install.sh
  mkdir -p bin && cp "$SRC/bin/sinan-agent-run" bin/sinan-agent-run && chmod +x bin/sinan-agent-run
  git add -A && git commit -qm "host repo"
) || bad "could not create throwaway host repo"

# install.sh owns the complete conventional install for both runtimes.

claude_md_before="$(sha256sum < "$HOST/CLAUDE.md")"
if bash "$SRC/install.sh" "$HOST" >"$SCRATCH/install.log" 2>&1; then
  ok "install.sh succeeded"
else
  bad "install.sh failed — see $SCRATCH/install.log"
fi

while IFS= read -r source_file; do
  relative="${source_file#"$SRC/skills/"}"
  for runtime_root in .claude/skills .agents/skills; do
    cmp -s "$source_file" "$HOST/$runtime_root/$relative" \
      && ok "installed $runtime_root/$relative exactly" \
      || bad "installed copy differs: $runtime_root/$relative"
  done
done < <(find "$SRC/skills" -type f | sort)

for source_file in "$SRC"/agents/claude/*.md "$SRC"/agents/codex/*.toml "$SRC"/agents/agy/*/agent.md; do
  case "$source_file" in
    */claude/*) installed="$HOST/.claude/agents/$(basename "$source_file")" ;;
    */codex/*) installed="$HOST/.codex/agents/$(basename "$source_file")" ;;
    */agy/*) installed="$HOST/.agents/agents/$(basename "$(dirname "$source_file")")/agent.md" ;;
  esac
  cmp -s "$source_file" "$installed" \
    && ok "installed native agent ${installed#"$HOST/"} exactly" \
    || bad "installed native agent differs: ${installed#"$HOST/"}"
done
for script in "$SRC"/bin/*; do
  n="$(basename "$script")"
  cmp -s "$script" "$HOST/.sinan/bin/$n" \
    && ok "installed $n exactly" \
    || bad "installed $n differs or is missing"
  [[ -x "$HOST/.sinan/bin/$n" ]] \
    && ok "installed $n is executable" \
    || bad "installed $n is not executable"
done

# Byte comparisons cover presence too. The generated version stamp
# is the positive control in installer_touched_only_its_own.
# .sinan/bindings.md is seeded at install — headings only, nothing bound —
# so it always exists; sinan-setup fills it in, and the seed binds nothing
[[ -f "$HOST/.sinan/bindings.md" ]] \
  && grep -q '^## Repository facts' "$HOST/.sinan/bindings.md" \
  && grep -q '^## sinan settings' "$HOST/.sinan/bindings.md" \
  && ok "install.sh seeds .sinan/bindings.md with its two sections" \
  || bad "install.sh did not seed .sinan/bindings.md — it must always exist after install"
grep -qE '^- \*\*' "$HOST/.sinan/bindings.md" 2>/dev/null \
  && bad "seeded .sinan/bindings.md carries binding lines — the seed must bind nothing" \
  || ok "seeded .sinan/bindings.md binds nothing"
# the runner is sinan state and lives under .sinan/bin/, never touching a
# host's own bin/ files (even a byte-identical copy)
[[ -f "$HOST/bin/sinan-agent-run" ]] \
  && cmp -s "$SRC/bin/sinan-agent-run" "$HOST/bin/sinan-agent-run" \
  && ok "install.sh leaves host-owned bin/ files untouched" \
  || bad "install.sh modified or deleted the host's bin/sinan-agent-run"

strays="$(installer_touched_only_its_own "$HOST")" \
  && ok "install.sh touched no host path outside .claude/ .agents/ .codex/ .sinan/" \
  || bad "install.sh touched host paths outside its namespace: $strays"

# install.sh is idempotent: a second run changes neither the bindings the host
# owns nor an installed editable copy.
cp "$HOST/.agents/skills/sinan-run/SKILL.md" "$SCRATCH/skill.run1"
# a filled-in bindings file is sinan-setup's and the host's: re-install keeps it
printf -- '- **Reviewer:** `claude` · `claude-opus-5` · `high`\n' >> "$HOST/.sinan/bindings.md"
cp "$HOST/.sinan/bindings.md" "$SCRATCH/bindings.run1"
bash "$SRC/install.sh" "$HOST" >>"$SCRATCH/install.log" 2>&1
cmp -s "$HOST/.sinan/bindings.md" "$SCRATCH/bindings.run1" \
  && ok "a filled-in .sinan/bindings.md survives re-install" \
  || bad "install.sh overwrote .sinan/bindings.md on the second run"
cmp -s "$HOST/.agents/skills/sinan-run/SKILL.md" "$SCRATCH/skill.run1" \
  && ok "installed skill is stable on a second run" \
  || bad "installed skill changed on the second run"

# The installer's overwrite contract is git's own. Content git holds is
# overwritten freely; content it does not hold — modified, untracked, ignored
# — makes the installer refuse and write nothing. No .bak files, ever.
( cd "$HOST" && git add -A && git commit -qm "installed sinan" ) \
  || bad "could not commit the installed files in the throwaway host"
# a committed customization: tracked and clean, so git has it — overwritable
printf '\n<!-- host customization -->\n' >> "$HOST/.agents/skills/sinan-setup/SKILL.md"
( cd "$HOST" && git commit -qam "customize sinan-setup" ) || bad "could not commit the customization"
# an uncommitted edit and an untracked copy: content git does not hold
printf '\n<!-- uncommitted edit -->\n' >> "$HOST/.claude/skills/sinan-run/SKILL.md"
( cd "$HOST" && git rm -q --cached .codex/agents/sinan_agent_builder.toml \
    && git commit -qm "untrack codex agent" ) \
  || bad "could not untrack a codex agent in the throwaway host"
printf '\n# untracked edit\n' >> "$HOST/.codex/agents/sinan_agent_builder.toml"
# an ignored copy: a host that gitignores sinan's directory still has
# content git does not hold
( cd "$HOST" && git rm -q --cached .sinan/bin/sinan-agent-run \
    && printf '.sinan/bin/\n' > .gitignore && git add .gitignore \
    && git commit -qm "ignore the runner" ) \
  || bad "could not ignore the runner in the throwaway host"
printf '\n# ignored edit\n' >> "$HOST/.sinan/bin/sinan-agent-run"
if bash "$SRC/install.sh" "$HOST" >"$SCRATCH/install-refuse.log" 2>&1; then
  bad "install.sh overwrote content git does not hold"
else
  ok "install.sh refuses when a destination holds content git does not"
fi
grep -q 'would be overwritten by install' "$SCRATCH/install-refuse.log" \
  && ok "install.sh explains the refusal in git's terms" \
  || bad "install.sh refused without the would-be-overwritten message"
grep -qE '\.claude/skills/sinan-run/SKILL\.md +\(modified\)' "$SCRATCH/install-refuse.log" \
  && ok "install.sh names the modified file" \
  || bad "install.sh did not name the modified file"
grep -qE '\.codex/agents/sinan_agent_builder\.toml +\(untracked\)' "$SCRATCH/install-refuse.log" \
  && ok "install.sh names the untracked file" \
  || bad "install.sh did not name the untracked file"
grep -qE '\.sinan/bin/sinan-agent-run +\(ignored\)' "$SCRATCH/install-refuse.log" \
  && ok "install.sh names the ignored file" \
  || bad "install.sh did not name the ignored file as ignored"
grep -q 'host customization' "$HOST/.agents/skills/sinan-setup/SKILL.md" \
  && ok "a refused install writes nothing (committed customization intact)" \
  || bad "install.sh wrote files before refusing"
grep -q 'uncommitted edit' "$HOST/.claude/skills/sinan-run/SKILL.md" \
  && ok "a refused install leaves the modified file alone" \
  || bad "install.sh overwrote the modified file"
# make git hold everything again: the installer now proceeds and overwrites.
# The host's own .gitignore fixture is restored, not deleted, so every install
# after this one still runs against a host that has one to be appended to.
( cd "$HOST" && git checkout -q -- .claude/skills/sinan-run/SKILL.md \
    && git add .codex/agents/sinan_agent_builder.toml \
    && printf '__pycache__/\nnode_modules/\n' > .gitignore && git add .gitignore \
    && git add .sinan/bin/sinan-agent-run \
    && git commit -qm "edited codex agent; track the runner again" ) \
  || bad "could not reconcile the throwaway host"
bash "$SRC/install.sh" "$HOST" >"$SCRATCH/install-overwrite.log" 2>&1 \
  && ok "install.sh proceeds once git holds every destination" \
  || bad "install.sh still refused after commit — see $SCRATCH/install-overwrite.log"
cmp -s "$SRC/skills/sinan-setup/SKILL.md" "$HOST/.agents/skills/sinan-setup/SKILL.md" \
  && ok "a tracked, unmodified customization is overwritten (git keeps it)" \
  || bad "install.sh left a tracked, unmodified destination stale"
cmp -s "$SRC/agents/codex/sinan_agent_builder.toml" "$HOST/.codex/agents/sinan_agent_builder.toml" \
  && ok "the re-tracked codex agent is overwritten" \
  || bad "install.sh left the re-tracked codex agent stale"
cmp -s "$SRC/bin/sinan-agent-run" "$HOST/.sinan/bin/sinan-agent-run" \
  && ok "the re-tracked runner is overwritten" \
  || bad "install.sh left the re-tracked runner stale"
[[ -z "$(find "$HOST/.claude" "$HOST/.agents" "$HOST/.codex" "$HOST/.sinan" -name '*.bak' 2>/dev/null)" ]] \
  && ok "install.sh leaves no .bak files" \
  || bad "install.sh left .bak files in the host"
( cd "$HOST" && git show HEAD:.agents/skills/sinan-setup/SKILL.md | grep -q 'host customization' ) \
  && ok "the overwritten customization is still in git" \
  || bad "the customization is gone from git history (harness setup error)"

# sinan never writes to a host's instruction files — the installer included
[[ "$(sha256sum < "$HOST/CLAUDE.md")" == "$claude_md_before" ]] \
  && ok "install.sh left the host's CLAUDE.md byte-identical" \
  || bad "install.sh modified the host's CLAUDE.md"

# A local edit to a native agent is never silently lost: with the edit
# uncommitted the installer refuses and the edit stays; nothing is backed up,
# because git is the backup once the host commits.
printf '\nlocal host edit\n' >> "$HOST/.codex/agents/sinan_agent_builder.toml"
if GIT_LITERAL_PATHSPECS=1 bash "$SRC/install.sh" "$HOST" >>"$SCRATCH/install.log" 2>&1; then
  bad "installer overwrote an uncommitted native-agent edit under inherited literal-pathspec mode"
else
  ok "installer refuses an uncommitted native-agent edit under inherited literal-pathspec mode"
fi
grep -q 'local host edit' "$HOST/.codex/agents/sinan_agent_builder.toml" \
  && ok "the native-agent edit under inherited literal-pathspec mode is intact" \
  || bad "installer destroyed the native-agent edit under inherited literal-pathspec mode"
[[ ! -e "$HOST/.codex/agents/sinan_agent_builder.toml.bak" ]] \
  && ok "installer wrote no .bak for the native agent" \
  || bad "installer wrote a .bak for the native agent"
( cd "$HOST" && git checkout -q -- .codex/agents/sinan_agent_builder.toml ) \
  || bad "could not restore the native agent in the throwaway host"

# A host whose bindings select Claude gets those exact model/effort values in
# the installed Claude definitions' frontmatter (issue #12): the projection
# is sinan-preflight --stamp, run by the installer before planning, so an
# update never reverts a bound host and a re-install is byte-stable.
HOST3="$SCRATCH/host-bound"
rm -rf "$HOST3"; mkdir -p "$HOST3"
(
  cd "$HOST3"
  git init -q
  git symbolic-ref HEAD refs/heads/main
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  echo host > README.md
  git add -A && git commit -qm "bound host"
) || bad "could not create the bound host repo"
bash "$SRC/install.sh" "$HOST3" >>"$SCRATCH/install.log" 2>&1 \
  || bad "install.sh failed on the bound host's first install"
( cd "$HOST3" && git add -A && git commit -qm "install sinan" ) || bad "could not commit the bound host's install"
cat > "$HOST3/.sinan/bindings.md" <<'EOF'
# sinan bindings

## Repository facts

- **Default branch:** `main`

## sinan settings

- **Builder:** `claude` · `claude-fable-5` · `high`
- **Reviewer:** `claude` · `claude-fable-5` · `xhigh`
EOF
( cd "$HOST3" && git commit -qam "bind both roles to Claude" ) || bad "could not commit the bindings"
bash "$SRC/install.sh" "$HOST3" >"$SCRATCH/install-bound.log" 2>&1 \
  || bad "install.sh failed on the bound host — see $SCRATCH/install-bound.log"
grep -qx 'model: claude-fable-5' "$HOST3/.claude/agents/sinan-agent-builder.md" \
  && grep -qx 'effort: high' "$HOST3/.claude/agents/sinan-agent-builder.md" \
  && grep -qx 'model: claude-fable-5' "$HOST3/.claude/agents/sinan-agent-reviewer.md" \
  && grep -qx 'effort: xhigh' "$HOST3/.claude/agents/sinan-agent-reviewer.md" \
  && ok "install.sh projects the Claude bindings onto the installed frontmatter" \
  || bad "install.sh shipped default frontmatter into a bound host (issue #12)"
grep -q 'projected .claude/agents/sinan-agent-reviewer.md' "$SCRATCH/install-bound.log" \
  && ok "install.sh reports the projection" \
  || bad "install.sh projected silently"
[[ -z "$(diff "$SRC/agents/claude/sinan-agent-reviewer.md" "$HOST3/.claude/agents/sinan-agent-reviewer.md" | grep '^[<>]' | grep -vE '^[<>] (model|effort):')" ]] \
  && ok "the projection changes only the model and effort lines" \
  || bad "the projection changed more than the model and effort lines"
( cd "$HOST3" && git add -A && git commit -qm "projected frontmatter" ) || bad "could not commit the projection"
bash "$SRC/install.sh" "$HOST3" >"$SCRATCH/install-bound2.log" 2>&1 \
  || bad "install.sh failed re-installing into the bound host"
[[ -z "$(git -C "$HOST3" status --porcelain)" ]] && ! grep -q 'updated .claude/agents' "$SCRATCH/install-bound2.log" \
  && ok "a re-install into a bound host keeps the stamped frontmatter byte-for-byte" \
  || bad "a re-install into a bound host rewrote the stamped frontmatter"
# A host whose python3 cannot run the projection (absent, or older than 3.11:
# sinan-preflight exits 2) still installs, and its committed stamp survives —
# the installer leaves definitions it already holds alone and says so.
NOPY="$SCRATCH/nopy"; rm -rf "$NOPY"; mkdir -p "$NOPY"
printf '#!/usr/bin/env bash\necho "sinan-preflight: Python 3.11+ is required" >&2\nexit 2\n' > "$NOPY/python3"
chmod +x "$NOPY/python3"
if PATH="$NOPY:$PATH" bash "$SRC/install.sh" "$HOST3" >"$SCRATCH/install-nopy.log" 2>&1; then
  ok "install.sh installs on a host whose python3 cannot run the projection"
else
  bad "install.sh aborted on a host whose python3 is too old — see $SCRATCH/install-nopy.log"
fi
[[ -z "$(git -C "$HOST3" status --porcelain)" ]] \
  && grep -qx 'model: claude-fable-5' "$HOST3/.claude/agents/sinan-agent-builder.md" \
  && ok "without a projection, install.sh leaves the committed stamped frontmatter alone" \
  || bad "without a projection, install.sh overwrote the committed stamp with defaults (issue #12)"
grep -q 'Python 3.11+ is required' "$SCRATCH/install-nopy.log" \
  && grep -q 'left as they are' "$SCRATCH/install-nopy.log" \
  && ok "install.sh names the skipped projection and what it did instead" \
  || bad "install.sh skipped the projection silently"
sed -i.bak 's/`claude-fable-5` · `high`/`opus` · `high`/' "$HOST3/.sinan/bindings.md"
rm -f "$HOST3/.sinan/bindings.md.bak"
if bash "$SRC/install.sh" "$HOST3" >"$SCRATCH/install-alias.log" 2>&1; then
  bad "install.sh accepted a family-alias binding"
else
  ok "install.sh refuses a family-alias binding"
fi
grep -q 'family alias' "$SCRATCH/install-alias.log" \
  && ok "install.sh names the refused binding" \
  || bad "install.sh refused the alias binding without naming it"
[[ "$(git -C "$HOST3" status --porcelain)" == " M .sinan/bindings.md" ]] \
  && ok "a refused projection writes nothing" \
  || bad "install.sh wrote files before refusing the alias binding"

# A realistic host carrying a hand-written .gitattributes (no trailing newline)
# and an unrelated top-level .sinan-version file: install.sh must touch nothing
# outside .claude/, .agents/, .codex/, and .sinan/, leaving both intact.
HOST2="$SCRATCH/host-existing-attrs"
mkdir -p "$HOST2"
(
  cd "$HOST2"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  printf '* text=auto' > .gitattributes      # deliberately no trailing newline
  printf 'host-owned\n' > .sinan-version     # unrelated host file, must stay untouched
  git add -A && git commit -qm "host with hand-written .gitattributes"
) || bad "could not create existing-attrs host repo"
bash "$SRC/install.sh" "$HOST2" >>"$SCRATCH/install.log" 2>&1 \
  || bad "install.sh failed on a host with an existing .gitattributes"
strays="$(installer_touched_only_its_own "$HOST2")" \
  && ok "existing-attrs host: install.sh touched nothing outside its namespace" \
  || bad "existing-attrs host: install.sh touched $strays"
[[ -f "$HOST2/.sinan-version" && "$(cat "$HOST2/.sinan-version")" == "host-owned" && -f "$HOST2/.sinan/version" ]] \
  && ok "existing-attrs host: unrelated .sinan-version untouched and .sinan/version written" \
  || bad "existing-attrs host: install.sh modified/removed .sinan-version or missed .sinan/version"

# The source checkout is also a host (issue #9). Inside it, bin/sinan-agent-run
# is the product source and must stay untouched while .sinan/bin/sinan-agent-run
# is installed alongside it.
SELF="$SCRATCH/self-host"
rm -rf "$SELF"; mkdir -p "$SELF"
cp -R "$SRC/skills" "$SRC/agents" "$SRC/bin" "$SRC/install.sh" "$SELF/"
(
  cd "$SELF"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  # sinan's own .gitignore ignores the version stamp, and a fresh worktree
  # of it has none: the ignored-destination refusal must not fire on that
  printf '.sinan/version\n' > .gitignore
  git add -A && git commit -qm "source checkout"
) || bad "could not create the self-install fixture"
if bash "$SELF/install.sh" "$SELF" >"$SCRATCH/install-self.log" 2>&1; then
  ok "install.sh installs into its own checkout"
else
  bad "install.sh failed installing into its own checkout — see $SCRATCH/install-self.log"
fi
grep -q '^  \.sinan/version is ignored (\.gitignore:1:\.sinan/version)' "$SCRATCH/install-self.log" \
  && [[ "$(cat "$SELF/.sinan/version" 2>/dev/null)" == "$(git -C "$SELF" rev-parse --short HEAD)" ]] \
  && ok "self-install notes the ignored version stamp and writes it anyway" \
  || bad "self-install did not note its ignored .sinan/version stamp, or did not write it"
[[ -f "$SELF/bin/sinan-agent-run" ]] \
  && ok "self-install keeps the source bin/sinan-agent-run" \
  || bad "self-install retired the source bin/sinan-agent-run as a legacy copy"
cmp -s "$SELF/bin/sinan-agent-run" "$SELF/.sinan/bin/sinan-agent-run" \
  && ok "self-install still ships the runner to .sinan/bin/" \
  || bad "self-install did not ship the runner to .sinan/bin/"

# Piped remote bootstrap (`curl ...` / standalone install.sh): exercised 100%
# offline against a two-commit local repo ($REMOTE_SRC) so pinning SINAN_REF to
# a non-HEAD raw SHA, default-branch checkout (with SINAN_REF unset), relative
# SINAN_REPO_URL, flag-injection refusal, CDPATH resilience, and child-failure
# propagation + temp-dir cleanup are all proved without network access.
REMOTE_SRC="$SCRATCH/remote-src"
REMOTE_HOST="$SCRATCH/host-remote-piped"
REMOTE_PIN="$SCRATCH/host-remote-pinned"
REMOTE_FAIL="$SCRATCH/host-remote-fail"
REMOTE_CDPATH="$SCRATCH/host-remote-cdpath"
REMOTE_TMP_CHECK="$SCRATCH/remote-tmpdir"
rm -rf "$REMOTE_SRC" "$REMOTE_HOST" "$REMOTE_PIN" "$REMOTE_FAIL" "$REMOTE_CDPATH" "$REMOTE_TMP_CHECK"
mkdir -p "$REMOTE_SRC" "$REMOTE_HOST" "$REMOTE_PIN" "$REMOTE_FAIL" "$REMOTE_CDPATH" "$REMOTE_TMP_CHECK"
cp -R "$SRC/skills" "$SRC/agents" "$SRC/bin" "$SRC/install.sh" "$REMOTE_SRC/"
(
  cd "$REMOTE_SRC"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  git add -A && git commit -qm "v1 release"
  printf '# second commit\n' >> README.md
  git add README.md && git commit -qm "v2 release"
) || bad "could not create two-commit remote-src fixture"
for rh in "$REMOTE_HOST" "$REMOTE_PIN" "$REMOTE_FAIL" "$REMOTE_CDPATH"; do
  (
    cd "$rh"
    git init -q
    git config user.email sinan@example.invalid
    git config user.name  sinan-test
    printf 'hello\n' > README.md
    git add -A && git commit -qm "fresh host"
  ) || bad "could not create remote-bootstrap host $rh"
done
remote_first_sha="$(git -C "$REMOTE_SRC" rev-parse HEAD~1)"
remote_first_short="$(git -C "$REMOTE_SRC" rev-parse --short HEAD~1)"
remote_head_short="$(git -C "$REMOTE_SRC" rev-parse --short HEAD)"
if env -u SINAN_REF TMPDIR="$REMOTE_TMP_CHECK" SINAN_REPO_URL="file://$REMOTE_SRC" \
     bash -s -- "$REMOTE_HOST" < "$SRC/install.sh" >"$SCRATCH/install-remote.log" 2>&1; then
  strays="$(installer_touched_only_its_own "$REMOTE_HOST")" \
    && [[ "$(cat "$REMOTE_HOST/.sinan/version" 2>/dev/null)" == "$remote_head_short" ]] \
    && [[ -z "$(ls -A "$REMOTE_TMP_CHECK")" ]] \
    && ok "piped remote install.sh installs cleanly, stamps HEAD SHA, and cleans temp dir" \
    || bad "piped remote install.sh left strays ($strays), wrong stamp, or leftover temp dir"
else
  bad "piped remote install.sh failed — see $SCRATCH/install-remote.log"
fi
# Pinning a non-HEAD raw SHA via a relative SINAN_REPO_URL (`.`) must check out
# that exact commit (not HEAD) and resolve `.` in the caller's cwd.
if ( cd "$REMOTE_SRC" && TMPDIR="$REMOTE_TMP_CHECK" SINAN_REPO_URL="." SINAN_REF="$remote_first_sha" \
     bash -s -- "$REMOTE_PIN" < "$SRC/install.sh" ) >"$SCRATCH/install-remote-pin.log" 2>&1; then
  strays="$(installer_touched_only_its_own "$REMOTE_PIN")" \
    && [[ "$(cat "$REMOTE_PIN/.sinan/version" 2>/dev/null)" == "$remote_first_short" ]] \
    && [[ -z "$(ls -A "$REMOTE_TMP_CHECK")" ]] \
    && ok "piped remote install.sh pins non-HEAD raw SHA even with relative SINAN_REPO_URL" \
    || bad "piped pinned install.sh got stamp $(cat "$REMOTE_PIN/.sinan/version" 2>/dev/null) (want $remote_first_short), strays ($strays), or leftover temp dir"
else
  bad "piped pinned install.sh failed — see $SCRATCH/install-remote-pin.log"
fi
# Flag-like SINAN_REF (--verbose) must be refused (exit 2), never passed as a git fetch option.
status=0
TMPDIR="$REMOTE_TMP_CHECK" SINAN_REPO_URL="file://$REMOTE_SRC" SINAN_REF="--verbose" \
  bash -s -- "$REMOTE_FAIL" < "$SRC/install.sh" >"$SCRATCH/install-remote-flag.log" 2>&1 || status=$?
[[ "$status" == 2 && -z "$(ls -A "$REMOTE_TMP_CHECK")" ]] \
  && ok "piped remote install.sh refuses option-like SINAN_REF and cleans temp dir" \
  || bad "option-like SINAN_REF was not refused cleanly (status=$status)"
# Child install failure (e.g. untracked conflicting file in target) must
# propagate nonzero exit and still clean up the temporary clone directory.
mkdir -p "$REMOTE_FAIL/.claude/skills/sinan-run"
printf 'untracked conflict\n' > "$REMOTE_FAIL/.claude/skills/sinan-run/SKILL.md"
status=0
env -u SINAN_REF TMPDIR="$REMOTE_TMP_CHECK" SINAN_REPO_URL="file://$REMOTE_SRC" \
  bash -s -- "$REMOTE_FAIL" < "$SRC/install.sh" >"$SCRATCH/install-remote-childfail.log" 2>&1 || status=$?
[[ "$status" == 1 && -z "$(ls -A "$REMOTE_TMP_CHECK")" ]] \
  && ok "piped remote install.sh propagates child failure exit code and cleans temp dir" \
  || bad "child failure propagation or cleanup failed (status=$status, tmp=$(ls -A "$REMOTE_TMP_CHECK"))"
# CDPATH=. must not trick a local install.sh invocation into the remote bootstrap path.
if ( cd "$SCRATCH" && CDPATH=. SINAN_REPO_URL="file:///no/such/repo" \
     bash "remote-src/install.sh" "$REMOTE_CDPATH" ) >"$SCRATCH/install-remote-cdpath.log" 2>&1; then
  strays="$(installer_touched_only_its_own "$REMOTE_CDPATH")" \
    && ok "local install.sh stays offline even when CDPATH=. is set" \
    || bad "CDPATH=. local install left strays: $strays"
else
  bad "CDPATH=. broke local offline install.sh — see $SCRATCH/install-remote-cdpath.log"
fi
status=0
SINAN_REPO_URL="file:///no/such/repo" bash < "$SRC/install.sh" >"$SCRATCH/install-remote-usage.log" 2>&1 || status=$?
[[ "$status" == 2 ]] && grep -q '^usage: ./install.sh ' "$SCRATCH/install-remote-usage.log" \
  && ok "piped remote install.sh validates missing target (exit 2) before cloning" \
  || bad "piped remote install.sh did not exit 2 with usage on missing target (status=$status)"

# A file the installer would create where git ignores it is left out by a
# plain `git add`, so the commit that installs sinan would not carry it to
# other worktrees or clones (issue #29: a host whose .git/info/exclude carried
# /.sinan/bin/ got sinan-todo written where git never saw it). The overwrite
# guard above cannot see this — the destination does not exist yet — so the
# installer checks the paths it would create and refuses, naming each ignored
# one with its rule, before writing anything.
ignored_list() {   # $1: install log — only the refusal's list of ignored paths
  grep '(ignored by ' "$1"
}
host_snapshot() {   # $1: host — every path and file checksum outside .git, then git's view
  ( cd "$1" && find . -path ./.git -prune -o -type d -print -o -type f -exec cksum {} + ) \
    | LC_ALL=C sort
  git -C "$1" status --porcelain --ignored -uall
}
tree_snapshot() {   # $1: directory — every contained directory and file checksum
  ( cd "$1" && find . -type d -print -o -type f -exec cksum {} + ) | LC_ALL=C sort
}
# The overwrite guard judges a destination where an in-repository leading
# symlink resolves. Asking git about the displayed path stops at the symlink
# and misses the untracked file behind it.
ROOTLINK="$SCRATCH/host-overwrite-rootlink"
rm -rf "$ROOTLINK"; mkdir -p "$ROOTLINK"
(
  cd "$ROOTLINK"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p config/claude/agents
  ln -s config/claude .claude
  echo host > README.md
  git add -A && git commit -qm "host with a symlinked Claude root"
  cp "$SRC/agents/claude/sinan-agent-builder.md" config/claude/agents/
  printf '\n<!-- untracked edit -->\n' >> config/claude/agents/sinan-agent-builder.md
) || bad "could not create the symlinked-root overwrite host"
host_snapshot "$ROOTLINK" >"$SCRATCH/overwrite-rootlink.before"
status=0
bash "$SRC/install.sh" "$ROOTLINK" >"$SCRATCH/install-overwrite-rootlink.log" 2>&1 || status=$?
rootlink_line="$(printf '        %-48s (untracked)' .claude/agents/sinan-agent-builder.md)"
[[ "$status" == 1 ]] \
  && grep -qxF "$rootlink_line" "$SCRATCH/install-overwrite-rootlink.log" \
  && ok "install.sh refuses and names an untracked destination behind a symlinked root" \
  || bad "install.sh did not refuse the untracked destination behind .claude — see $SCRATCH/install-overwrite-rootlink.log"
host_snapshot "$ROOTLINK" | cmp -s - "$SCRATCH/overwrite-rootlink.before" \
  && ok "a refused symlinked-root overwrite writes nothing" \
  || bad "install.sh wrote into the symlinked-root host before refusing"

# The exact-filename queries choose literal matching for themselves. Inherited
# glob or case-insensitive pathspec modes must not prevent a clean update.
ROOTPATHMODE="$SCRATCH/host-overwrite-pathspec-mode"
rm -rf "$ROOTPATHMODE"; mkdir -p "$ROOTPATHMODE"
(
  cd "$ROOTPATHMODE"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
  bash "$SRC/install.sh" "$ROOTPATHMODE" >/dev/null
  git add -A && git commit -qm "install sinan"
  mkdir -p config
  mv .claude config/claude
  ln -s config/claude .claude
  printf '\n<!-- old installed version -->\n' >> config/claude/agents/sinan-agent-builder.md
  git add -A && git commit -qm "move an old Claude agent behind a symlinked root"
) || bad "could not create the inherited-pathspec-mode host"
for pathspec_mode in GIT_GLOB_PATHSPECS GIT_ICASE_PATHSPECS; do
  git -C "$ROOTPATHMODE" reset --hard -q HEAD \
    || bad "could not reset the inherited-pathspec-mode host"
  status=0
  env "$pathspec_mode=1" bash "$SRC/install.sh" "$ROOTPATHMODE" \
    >"$SCRATCH/install-overwrite-$pathspec_mode.log" 2>&1 || status=$?
  [[ "$status" == 0 ]] \
    && cmp -s "$SRC/agents/claude/sinan-agent-builder.md" "$ROOTPATHMODE/config/claude/agents/sinan-agent-builder.md" \
    && ok "a clean destination behind a symlinked root updates under $pathspec_mode" \
    || bad "install.sh did not update a clean symlinked-root destination under $pathspec_mode — see $SCRATCH/install-overwrite-$pathspec_mode.log"
done

# The resolved path is a literal name, not a pathspec. A clean destination
# under config/[claude] must not inherit the modified state of the unrelated
# path the bracket expression also matches.
ROOTBRACKET="$SCRATCH/host-overwrite-rootbracket"
rm -rf "$ROOTBRACKET"; mkdir -p "$ROOTBRACKET"
(
  cd "$ROOTBRACKET"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
  bash "$SRC/install.sh" "$ROOTBRACKET" >/dev/null
  git add -A && git commit -qm "install sinan"
  mkdir -p config/c
  mv .claude 'config/[claude]'
  ln -s 'config/[claude]' .claude
  cp -R 'config/[claude]/agents' config/c/
  printf '\n<!-- clean differing copy -->\n' >> 'config/[claude]/agents/sinan-agent-builder.md'
  printf '\n<!-- clean matching copy -->\n' >> config/c/agents/sinan-agent-builder.md
  git add -A && git commit -qm "move Claude agents behind a bracketed symlink"
  printf '\n<!-- unrelated modified copy -->\n' >> config/c/agents/sinan-agent-builder.md
) || bad "could not create the bracketed resolved-path host"
bracket_unrelated="$(cksum "$ROOTBRACKET/config/c/agents/sinan-agent-builder.md")"
status=0
bash "$SRC/install.sh" "$ROOTBRACKET" >"$SCRATCH/install-overwrite-rootbracket.log" 2>&1 || status=$?
[[ "$status" == 0 ]] \
  && cmp -s "$SRC/agents/claude/sinan-agent-builder.md" "$ROOTBRACKET/config/[claude]/agents/sinan-agent-builder.md" \
  && [[ "$(cksum "$ROOTBRACKET/config/c/agents/sinan-agent-builder.md")" == "$bracket_unrelated" ]] \
  && ok "a bracketed resolved path is judged literally, without an unrelated match causing refusal" \
  || bad "install.sh did not isolate the bracketed destination from an unrelated pathspec match — see $SCRATCH/install-overwrite-rootbracket.log"

# A resolved path that begins with pathspec-magic syntax is literal too. The
# modified destination behind this link must be refused and left untouched.
ROOTMAGIC="$SCRATCH/host-overwrite-rootmagic"
rm -rf "$ROOTMAGIC"; mkdir -p "$ROOTMAGIC"
(
  cd "$ROOTMAGIC"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
  bash "$SRC/install.sh" "$ROOTMAGIC" >/dev/null
  git add -A && git commit -qm "install sinan"
  mv .claude ':(literal)config'
  ln -s ':(literal)config' .claude
  git add -A && git commit -qm "move Claude root behind a magic-prefix symlink"
  printf '\n<!-- modified magic-prefix destination -->\n' >> ':(literal)config/agents/sinan-agent-builder.md'
) || bad "could not create the magic-prefix resolved-path host"
host_snapshot "$ROOTMAGIC" >"$SCRATCH/overwrite-rootmagic.before"
status=0
bash "$SRC/install.sh" "$ROOTMAGIC" >"$SCRATCH/install-overwrite-rootmagic.log" 2>&1 || status=$?
rootmagic_line="$(printf '        %-48s (modified)' .claude/agents/sinan-agent-builder.md)"
[[ "$status" == 1 ]] \
  && grep -qxF "$rootmagic_line" "$SCRATCH/install-overwrite-rootmagic.log" \
  && ok "a modified destination whose resolved name begins with pathspec magic is refused and named" \
  || bad "install.sh did not refuse the magic-prefix destination — see $SCRATCH/install-overwrite-rootmagic.log"
host_snapshot "$ROOTMAGIC" | cmp -s - "$SCRATCH/overwrite-rootmagic.before" \
  && ok "a refused magic-prefix overwrite writes nothing" \
  || bad "install.sh wrote into the magic-prefix host before refusing"

# git init creates no .git/info/ under a template directory without one (a
# hooks-only init.templateDir), so the exclude file is made, never assumed
exclude() {   # $1: host; each further argument, a rule appended to its .git/info/exclude
  mkdir -p "$1/.git/info" && printf '%s\n' "${@:2}" >> "$1/.git/info/exclude"
}
unexclude() {   # $1: host, $2: a rule to drop from its .git/info/exclude
  { grep -vxF "$2" "$1/.git/info/exclude" || true; } >"$SCRATCH/exclude.tmp"
  mv "$SCRATCH/exclude.tmp" "$1/.git/info/exclude"
}
rule_line() {   # $1: host, $2: rule — its line in .git/info/exclude, which git's template decides
  grep -nxF "$2" "$1/.git/info/exclude" | cut -d: -f1
}
advice_holds() {   # $1: host, $2: install log — for every line the refusal lists,
                   # git check-ignore -v, given the last path before the line's
                   # parenthesis, reports the rule the line names
  local line rule path got
  ignored_list "$2" >/dev/null || return 1
  while IFS= read -r line; do
    rule="${line##*(ignored by }"; rule="${rule%)}"
    path="${line% (ignored by *}"; path="${path%"${path##*[! ]}"}"; path="${path##* }"
    got="$(git -C "$1" check-ignore -v -- "$path" 2>&1)" || return 1
    [[ "$got" == "$rule"$'\t'"$path" ]] || return 1
  done < <(ignored_list "$2")
}

# Resolved names passed to check-ignore are literal pathnames. A leading colon
# must not start pathspec magic, and brackets must not let an indexed twin hide
# the ignored destination Git would leave out of a plain add.
IGN_LITERAL="$SCRATCH/host-ignored-literal-paths"
rm -rf "$IGN_LITERAL"; mkdir -p "$IGN_LITERAL"
(
  cd "$IGN_LITERAL"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p ':lk' 'cfg[1]/claude' cfg1/claude/agents
  touch ':lk/.keep' 'cfg[1]/claude/.keep' cfg1/claude/agents/sinan-agent-builder.md
  ln -s ':lk' .sinan
  ln -s 'cfg[1]/claude' .claude
  git add -A && git commit -qm "host with literal-looking symlink targets"
) || bad "could not create the literal-ignore-path host"
exclude "$IGN_LITERAL" '/:lk/bin/' '/cfg[[]1]/claude/agents/'
ign_literal_colon_line="$(rule_line "$IGN_LITERAL" '/:lk/bin/')"
ign_literal_bracket_line="$(rule_line "$IGN_LITERAL" '/cfg[[]1]/claude/agents/')"
host_snapshot "$IGN_LITERAL" >"$SCRATCH/ignored-literal-paths.before"
status=0
bash "$SRC/install.sh" "$IGN_LITERAL" >"$SCRATCH/install-ignored-literal-paths.log" 2>&1 || status=$?
colon_want="$(printf '        %-48s (ignored by .git/info/exclude:%s:/:lk/bin/)' \
  '.sinan/bin/sinan-todo -> :lk/bin/sinan-todo' "$ign_literal_colon_line")"
bracket_want="$(printf '        %-48s (ignored by .git/info/exclude:%s:/cfg[[]1]/claude/agents/)' \
  '.claude/agents/sinan-agent-builder.md -> cfg[1]/claude/agents/sinan-agent-builder.md' \
  "$ign_literal_bracket_line")"
[[ "$status" == 1 ]] \
  && grep -qxF "$colon_want" "$SCRATCH/install-ignored-literal-paths.log" \
  && grep -qxF "$bracket_want" "$SCRATCH/install-ignored-literal-paths.log" \
  && ok "ignored colon-prefixed and bracketed resolved paths are refused and named literally" \
  || bad "install.sh did not refuse and name both literal-looking ignored paths — see $SCRATCH/install-ignored-literal-paths.log"
host_snapshot "$IGN_LITERAL" | cmp -s - "$SCRATCH/ignored-literal-paths.before" \
  && ok "a refused literal-ignore-path install writes nothing" \
  || bad "install.sh wrote into the literal-ignore-path host before refusing"

IGN="$SCRATCH/host-ignored"
rm -rf "$IGN"; mkdir -p "$IGN"
(
  cd "$IGN"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
) || bad "could not create the ignored-destination host"
exclude "$IGN" /.sinan/bin/
ign_line="$(rule_line "$IGN" /.sinan/bin/)"
host_snapshot "$IGN" >"$SCRATCH/ignored.before"
if bash "$SRC/install.sh" "$IGN" >"$SCRATCH/install-ignored.log" 2>&1; then
  bad "install.sh wrote files git ignores into a fresh host"
else
  ok "install.sh refuses to create files git ignores"
fi
for script in "$SRC"/bin/*; do
  n="$(basename "$script")"
  grep -qE "^ +\.sinan/bin/$n +\(ignored by \.git/info/exclude:$ign_line:/\.sinan/bin/\)$" \
      "$SCRATCH/install-ignored.log" \
    && ok "the refusal names .sinan/bin/$n and the rule ignoring it" \
    || bad "the refusal does not name .sinan/bin/$n with its .git/info/exclude rule"
done
advice_holds "$IGN" "$SCRATCH/install-ignored.log" \
  && ok "git check-ignore -v, given each path the refusal lists, reports the rule it names" \
  || bad "git check-ignore -v does not report the listed rule for a path the refusal lists"
host_snapshot "$IGN" | cmp -s - "$SCRATCH/ignored.before" \
  && ok "a refused ignored-destination install writes nothing" \
  || bad "install.sh wrote into the host before refusing the ignored destinations"
# the snapshot's positive control, and the proof the rule was the only cause:
# without it the same host installs, and git sees the scripts
unexclude "$IGN" /.sinan/bin/
bash "$SRC/install.sh" "$IGN" >"$SCRATCH/install-unignored.log" 2>&1 \
  && ok "install.sh proceeds once the ignore rule is gone" \
  || bad "install.sh still refused without the ignore rule — see $SCRATCH/install-unignored.log"
host_snapshot "$IGN" | cmp -s - "$SCRATCH/ignored.before" \
  && bad "the host snapshot did not change across a successful install" \
  || ok "the host snapshot changes across a successful install"
git -C "$IGN" status --porcelain -uall | grep -qx '?? .sinan/bin/sinan-todo' \
  && ok "git sees the scripts an unrefused install writes" \
  || bad "git cannot see .sinan/bin/sinan-todo after installing without the rule"
# ignored and byte-identical to what would be written: nothing is lost, and
# the identical-content skip still lets the install through
exclude "$IGN" /.sinan/bin/
bash "$SRC/install.sh" "$IGN" >"$SCRATCH/install-ignored-identical.log" 2>&1 \
  && ok "an ignored destination already holding identical content still installs" \
  || bad "install.sh refused ignored destinations whose content is identical — see $SCRATCH/install-ignored-identical.log"
# an ignored bindings file that already exists is one the install keeps, not
# one it creates, so its rule is no reason to refuse
exclude "$IGN" /.sinan/bindings.md
if bash "$SRC/install.sh" "$IGN" >"$SCRATCH/install-ignored-bindings.log" 2>&1 \
    && grep -qx 'kept existing \.sinan/bindings\.md' "$SCRATCH/install-ignored-bindings.log"; then
  ok "an existing, ignored .sinan/bindings.md is kept, not refused"
else
  bad "install.sh refused, or rewrote, an existing ignored .sinan/bindings.md — see $SCRATCH/install-ignored-bindings.log"
fi
# exactly one path to create, and git ignores it: a lone ignored create is
# refused like many
rm -f "$IGN/.sinan/bin/sinan-todo"
ign_line="$(rule_line "$IGN" /.sinan/bin/)"
host_snapshot "$IGN" >"$SCRATCH/ignored-one.before"
status=0
bash "$SRC/install.sh" "$IGN" >"$SCRATCH/install-ignored-one.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && [[ "$(grep -c '(ignored by ' "$SCRATCH/install-ignored-one.log")" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (ignored by .git/info/exclude:%s:/.sinan/bin/)' .sinan/bin/sinan-todo "$ign_line")" \
      "$SCRATCH/install-ignored-one.log" \
  && ok "a single ignored file to create is refused, named with its rule" \
  || bad "install.sh did not refuse its one ignored file to create, named alone with its rule — see $SCRATCH/install-ignored-one.log"
host_snapshot "$IGN" | cmp -s - "$SCRATCH/ignored-one.before" \
  && ok "a refused single-file install writes nothing" \
  || bad "install.sh wrote into the host before refusing its one ignored file"

# Every ignore source git honours, and no false refusal: a nested .gitignore's
# directory-only rule on a directory that does not exist, a root .gitignore
# rule on a parent directory, core.excludesFile, a negation that re-includes,
# and a tracked path the install re-creates. Unrelated host files under bin/
# and .sinan-version are also present so the snapshot proves a refusal removes
# nothing.
IGN2="$SCRATCH/host-ignored-sources"
rm -rf "$IGN2" "$IGN2.excludes"; mkdir -p "$IGN2"
printf '/.sinan/bindings.md\n' >"$IGN2.excludes"
(
  cd "$IGN2"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  git config core.excludesFile "$IGN2.excludes"
  printf '/.claude/*\n!/.claude/skills/\n/.codex/agents/*.toml\n!/.codex/agents/sinan_agent_reviewer.toml\n' > .gitignore
  mkdir -p .agents .codex/agents
  printf 'skills/sinan-run/\n' > .agents/.gitignore
  cp "$SRC/agents/codex/sinan_agent_builder.toml" .codex/agents/
  mkdir -p bin && cp "$SRC/bin/sinan-agent-run" bin/sinan-agent-run
  printf 'e222968\n' > .sinan-version
  git add -A && git add -f .codex/agents/sinan_agent_builder.toml
  git commit -qm "host ignoring by every source"
  rm .codex/agents/sinan_agent_builder.toml   # tracked, absent: install re-creates it
) || bad "could not create the ignore-sources host"
host_snapshot "$IGN2" >"$SCRATCH/ignored-sources.before"
if bash "$SRC/install.sh" "$IGN2" >"$SCRATCH/install-ignored-sources.log" 2>&1; then
  bad "install.sh created files ignored by .gitignore or core.excludesFile"
else
  ok "install.sh refuses files ignored by .gitignore and core.excludesFile"
fi
for want in \
  '\.claude/agents/sinan-agent-builder\.md +\(ignored by \.gitignore:1:/\.claude/\*\)' \
  '\.agents/skills/sinan-run/SKILL\.md +\(ignored by \.agents/\.gitignore:1:skills/sinan-run/\)' \
  '\.sinan/bindings\.md +\(ignored by .*host-ignored-sources\.excludes:1:/\.sinan/bindings\.md\)'; do
  grep -qE "^ +$want$" "$SCRATCH/install-ignored-sources.log" \
    && ok "the refusal names $(printf '%s' "$want" | sed 's/ .*//; s/\\//g') with its rule" \
    || bad "the refusal does not match: $want"
done
ignored_list "$SCRATCH/install-ignored-sources.log" >"$SCRATCH/ignored-sources.list"
# git itself leaves these unmatched: the negation re-includes their directory
grep -q '\.claude/skills/' "$SCRATCH/ignored-sources.list" \
  && bad "the refusal lists .claude/skills/, a directory a negation re-includes" \
  || ok "paths under a directory a negation re-includes are not listed"
# the reviewer TOML's last match is a negated file pattern, which install.sh
# itself must skip; the builder TOML is tracked
grep -q '\.codex/' "$SCRATCH/ignored-sources.list" \
  && bad "the refusal lists a tracked or negation-matched .codex/ path" \
  || ok "a tracked path and a path a negated pattern matches last are not listed"
grep '\.agents/skills/' "$SCRATCH/ignored-sources.list" | grep -qv '\.agents/skills/sinan-run/' \
  && bad "the refusal lists .agents/skills/ paths no rule ignores" \
  || ok "only the .agents/skills/ paths a rule ignores are listed"
host_snapshot "$IGN2" | cmp -s - "$SCRATCH/ignored-sources.before" \
  && ok "a refused ignore-sources install writes and removes nothing" \
  || bad "install.sh wrote into, or removed from, the ignore-sources host before refusing"

# Every root the installer creates files under, and the bindings seed, is
# checked: one rule per root, each on a to-be-created path — a directory-only
# rule on a directory that does not exist yet among them. Then a modified
# destination beside them, which the one refusal must name with them all;
# then the same host again with git check-ignore failing, which must still
# name the modified destination.
IGN3="$SCRATCH/host-ignored-roots"
rm -rf "$IGN3"; mkdir -p "$IGN3"
(
  cd "$IGN3"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  printf '%s\n' /.claude/skills/sinan-todo-add/ /.agents/skills/sinan-todo-add/SKILL.md \
    /.claude/agents/sinan-agent-reviewer.md /.codex/agents/sinan_agent_reviewer.toml \
    /.sinan/bin/sinan-land /.sinan/bindings.md > .gitignore
  mkdir -p .codex/agents && cp "$SRC/agents/codex/sinan_agent_builder.toml" .codex/agents/
  git add -A && git commit -qm "host ignoring one path under every root"
) || bad "could not create the every-root host"
host_snapshot "$IGN3" >"$SCRATCH/ignored-roots.before"
bash "$SRC/install.sh" "$IGN3" >"$SCRATCH/install-ignored-roots.log" 2>&1 \
  && bad "install.sh created ignored files under the install roots" \
  || ok "install.sh refuses ignored files under every install root"
for want in .claude/skills/sinan-todo-add/SKILL.md:/.claude/skills/sinan-todo-add/ \
    .agents/skills/sinan-todo-add/SKILL.md:/.agents/skills/sinan-todo-add/SKILL.md \
    .claude/agents/sinan-agent-reviewer.md:/.claude/agents/sinan-agent-reviewer.md \
    .codex/agents/sinan_agent_reviewer.toml:/.codex/agents/sinan_agent_reviewer.toml \
    .sinan/bin/sinan-land:/.sinan/bin/sinan-land .sinan/bindings.md:/.sinan/bindings.md; do
  path="${want%%:*}"; pattern="${want#*:}"
  n="$(grep -nxF "$pattern" "$IGN3/.gitignore" | cut -d: -f1)"
  grep -qxF "$(printf '        %-48s (ignored by .gitignore:%s:%s)' "$path" "$n" "$pattern")" \
      "$SCRATCH/install-ignored-roots.log" \
    && ok "the refusal names $path with its rule" \
    || bad "the refusal does not name $path with .gitignore:$n:$pattern"
done
host_snapshot "$IGN3" | cmp -s - "$SCRATCH/ignored-roots.before" \
  && ok "a refused every-root install writes nothing" \
  || bad "install.sh wrote into the every-root host before refusing"
echo '# host edit' >> "$IGN3/.codex/agents/sinan_agent_builder.toml"
modified_line="$(printf '        %-48s (modified)' .codex/agents/sinan_agent_builder.toml)"
host_snapshot "$IGN3" >"$SCRATCH/ignored-roots-modified.before"
status=0
bash "$SRC/install.sh" "$IGN3" >"$SCRATCH/install-ignored-roots-modified.log" 2>&1 || status=$?
ignored_list "$SCRATCH/install-ignored-roots.log" >"$SCRATCH/ignored-roots.list"
[[ "$status" == 1 ]] \
  && grep -qxF "$modified_line" "$SCRATCH/install-ignored-roots-modified.log" \
  && ignored_list "$SCRATCH/install-ignored-roots-modified.log" | cmp -s - "$SCRATCH/ignored-roots.list" \
  && [[ "$(grep -c '(ignored by ' "$SCRATCH/ignored-roots.list")" == 6 ]] \
  && [[ "$(grep -c '^Nothing was written\.$' "$SCRATCH/install-ignored-roots-modified.log")" == 1 ]] \
  && host_snapshot "$IGN3" | cmp -s - "$SCRATCH/ignored-roots-modified.before" \
  && ok "one refusal names the modified destination beside all six ignored paths, and writes nothing" \
  || bad "the refusal did not name the modified destination and the six ignored paths together — see $SCRATCH/install-ignored-roots-modified.log"
# git check-ignore failing, injected: a git that fails that one command
FAILING_GIT="$SCRATCH/git-check-ignore-fails"
rm -rf "$FAILING_GIT"; mkdir -p "$FAILING_GIT"
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = check-ignore ] && { echo "fatal: injected failure" >&2; exit 128; }; done\nexec "%s" "$@"\n' \
  "$(command -v git)" >"$FAILING_GIT/git"
chmod +x "$FAILING_GIT/git"
status=0
PATH="$FAILING_GIT:$PATH" bash "$SRC/install.sh" "$IGN3" >"$SCRATCH/install-roots-failed-check.log" 2>&1 || status=$?
[[ "$status" == 2 ]] \
  && grep -q '^error: git check-ignore failed' "$SCRATCH/install-roots-failed-check.log" \
  && grep -qxF "$modified_line" "$SCRATCH/install-roots-failed-check.log" \
  && [[ "$(grep -c '^Nothing was written\.$' "$SCRATCH/install-roots-failed-check.log")" == 1 ]] \
  && host_snapshot "$IGN3" | cmp -s - "$SCRATCH/ignored-roots-modified.before" \
  && ok "a failed ignore check still names the modified destination, and writes nothing" \
  || bad "a failed ignore check did not refuse naming the modified destination — see $SCRATCH/install-roots-failed-check.log"

# git check-ignore dies on a path beyond a symbolic link or inside a
# submodule. Neither may fail the install by itself, or hide another path's
# rule: the fresh host above again, with .agents a committed symlink to
# .claude and .codex a submodule, each under a rule that would match the
# paths the install writes through it, must still be refused over
# .sinan/bin/ alone — .agents is tracked, so its own rule does not apply.
IGN4="$SCRATCH/host-ignored-links"
rm -rf "$IGN4"; mkdir -p "$IGN4"
(
  cd "$IGN4"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  echo host > README.md
  mkdir .claude .codex && touch .claude/.keep && ln -s .claude .agents
  git add -A && git commit -qm "fresh host"
  git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),.codex"
  git commit -qm "a submodule at .codex"
) || bad "could not create the symlink-and-submodule host"
exclude "$IGN4" /.sinan/bin/ /.agents '/.codex/*'
ign4_line="$(rule_line "$IGN4" /.sinan/bin/)"
host_snapshot "$IGN4" >"$SCRATCH/ignored-links.before"
status=0
bash "$SRC/install.sh" "$IGN4" >"$SCRATCH/install-ignored-links.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && ok "a symlinked .agents and a submodule .codex, under rules matching their paths, do not break the ignore check" \
  || bad "install.sh exited $status, not 1, on the symlink-and-submodule host — see $SCRATCH/install-ignored-links.log"
for script in "$SRC"/bin/*; do
  n="$(basename "$script")"
  grep -qxF "$(printf '        %-48s (ignored by .git/info/exclude:%s:/.sinan/bin/)' ".sinan/bin/$n" "$ign4_line")" \
      "$SCRATCH/install-ignored-links.log" \
    && ok "beside a symlink and a submodule, the refusal names .sinan/bin/$n and its rule" \
    || bad "beside a symlink and a submodule, the refusal does not name .sinan/bin/$n with its rule"
done
ignored_list "$SCRATCH/install-ignored-links.log" | grep -qvE '^ +\.sinan/bin/' \
  && bad "the refusal lists a path under the tracked symlink or the submodule" \
  || ok "a tracked symlink and a submodule, under rules matching their paths, add nothing to the refusal"
host_snapshot "$IGN4" | cmp -s - "$SCRATCH/ignored-links.before" \
  && ok "a refused symlink-and-submodule install writes nothing" \
  || bad "install.sh wrote into the symlink-and-submodule host before refusing"
unexclude "$IGN4" /.sinan/bin/
bash "$SRC/install.sh" "$IGN4" >"$SCRATCH/install-links.log" 2>&1 \
  && ok "without the .sinan/bin/ rule, the symlink-and-submodule host installs" \
  || bad "install.sh refused the symlink-and-submodule host without the .sinan/bin/ rule — see $SCRATCH/install-links.log"
# an update that adds a file under directories that now exist
rm -f "$IGN4/.claude/skills/sinan-run/SKILL.md" "$IGN4/.codex/agents/sinan_agent_builder.toml"
bash "$SRC/install.sh" "$IGN4" >"$SCRATCH/install-links-update.log" 2>&1 \
  && [[ -f "$IGN4/.claude/skills/sinan-run/SKILL.md" && -f "$IGN4/.codex/agents/sinan_agent_builder.toml" ]] \
  && ok "an update re-creates files under the symlink and the submodule" \
  || bad "install.sh failed to update the symlink-and-submodule host — see $SCRATCH/install-links-update.log"

# A symlink that resolves inside the install target is judged where it
# resolves; a path behind one that resolves outside it is not judged — here
# under a rule that would match the path it is named by.
IGN5="$SCRATCH/host-ignored-resolved"
rm -rf "$IGN5" "$IGN5.outside" "$IGN5.via"; mkdir -p "$IGN5" "$IGN5.outside"
(
  cd "$IGN5"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  mkdir -p tools/sinan && touch tools/sinan/.keep
  ln -s tools/sinan .sinan && ln -s "$IGN5.outside" .claude
  git add -A && git commit -qm "host linking .sinan into tools/ and .claude out of the repo"
) || bad "could not create the resolved-symlink host"
exclude "$IGN5" /tools/sinan/bin/ '/.claude/*'
ign5_line="$(rule_line "$IGN5" /tools/sinan/bin/)"
ign5_want="$(printf '        %-48s (ignored by .git/info/exclude:%s:/tools/sinan/bin/)' \
  ".sinan/bin/sinan-todo -> tools/sinan/bin/sinan-todo" "$ign5_line")"
host_snapshot "$IGN5" >"$SCRATCH/ignored-resolved.before"
status=0
bash "$SRC/install.sh" "$IGN5" >"$SCRATCH/install-ignored-resolved.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && ok "install.sh refuses a symlinked .sinan/bin/ that resolves where git ignores it" \
  || bad "install.sh exited $status, not 1, on the resolved-symlink host — see $SCRATCH/install-ignored-resolved.log"
grep -qxF "$ign5_want" "$SCRATCH/install-ignored-resolved.log" \
  && ok "the refusal names the symlinked path, where it resolves, and the rule" \
  || bad "the refusal does not name .sinan/bin/sinan-todo -> tools/sinan/bin/sinan-todo with its rule"
advice_holds "$IGN5" "$SCRATCH/install-ignored-resolved.log" \
  && ok "git check-ignore -v, given the path a listed symlinked path resolves to, reports the rule it names" \
  || bad "git check-ignore -v does not report the listed rule for the path after ->"
[[ "$status" == 1 ]] && ! ignored_list "$SCRATCH/install-ignored-resolved.log" | grep -q '\.claude/' \
  && ok "a path behind a tracked symlink that resolves outside the repository, under a rule matching the path, neither breaks the check nor is refused" \
  || bad "a path behind a tracked symlink that resolves outside the repository broke the check or was refused"
host_snapshot "$IGN5" | cmp -s - "$SCRATCH/ignored-resolved.before" \
  && [[ -z "$(ls -A "$IGN5.outside")" ]] \
  && ok "a refused resolved-symlink install writes nothing" \
  || bad "install.sh wrote before refusing the resolved-symlink host"
# the same host, named through a symlink: the target's own physical path is
# what a link resolving inside it is compared with
ln -s "$IGN5" "$IGN5.via"
status=0
bash "$SRC/install.sh" "$IGN5.via" >"$SCRATCH/install-ignored-via.log" 2>&1 || status=$?
[[ "$status" == 1 ]] && grep -qxF "$ign5_want" "$SCRATCH/install-ignored-via.log" \
  && host_snapshot "$IGN5" | cmp -s - "$SCRATCH/ignored-resolved.before" \
  && ok "a target named through a symlink is refused the same, and written nothing" \
  || bad "install.sh, given the target through a symlink, did not refuse it the same — see $SCRATCH/install-ignored-via.log"
# the version stamp's exemption belongs to the destination, wherever it lands:
# an ignored stamp behind the link is noted and written, and noted only by
# the install that creates it
unexclude "$IGN5" /tools/sinan/bin/
exclude "$IGN5" /tools/sinan/version
ign5_line="$(rule_line "$IGN5" /tools/sinan/version)"
bash "$SRC/install.sh" "$IGN5" >"$SCRATCH/install-resolved-stamp.log" 2>&1 \
  && grep -qxF "  .sinan/version is ignored (.git/info/exclude:$ign5_line:/tools/sinan/version); it is regenerable, so it is written anyway" \
      "$SCRATCH/install-resolved-stamp.log" \
  && [[ -s "$IGN5/tools/sinan/version" ]] \
  && ok "an ignored stamp behind a symlink is exempt by its destination: noted and written" \
  || bad "install.sh refused, or did not note and write, an ignored stamp behind a symlink — see $SCRATCH/install-resolved-stamp.log"
bash "$SRC/install.sh" "$IGN5" >"$SCRATCH/install-resolved-restamp.log" 2>&1 \
  && ! grep -q 'is ignored' "$SCRATCH/install-resolved-restamp.log" \
  && ok "a stamp already present is not noted again" \
  || bad "install.sh failed, or noted a stamp it did not create — see $SCRATCH/install-resolved-restamp.log"

# Gitlinks — a submodule's entry in the index — whether or not a directory
# holds them: .codex and .claude/skills recorded in the index alone, the
# second nested under a plain .claude whose agents a rule ignores, and
# vendor/cfg with its directory, which a committed .agents symlink resolves
# into. No path under any of them is judged, and none hides a path that is.
IGN6="$SCRATCH/host-ignored-gitlinks"
rm -rf "$IGN6"; mkdir -p "$IGN6"
(
  cd "$IGN6"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  echo host > README.md
  mkdir -p vendor/cfg/agents && ln -s vendor/cfg/agents .agents
  git add -A && git commit -qm "fresh host"
  for gitlink in .codex .claude/skills vendor/cfg; do
    git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),$gitlink"
  done
  git commit -qm "gitlinks at .codex, .claude/skills and vendor/cfg"
) || bad "could not create the gitlink host"
exclude "$IGN6" /.sinan/bin/ /.claude/agents/
host_snapshot "$IGN6" >"$SCRATCH/ignored-gitlinks.before"
status=0
bash "$SRC/install.sh" "$IGN6" >"$SCRATCH/install-ignored-gitlinks.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && ok "gitlinks with and without a directory do not break the ignore check" \
  || bad "install.sh exited $status, not 1, on the gitlink host — see $SCRATCH/install-ignored-gitlinks.log"
ign6_line="$(rule_line "$IGN6" /.sinan/bin/)"
for script in "$SRC"/bin/*; do
  n="$(basename "$script")"
  grep -qxF "$(printf '        %-48s (ignored by .git/info/exclude:%s:/.sinan/bin/)' ".sinan/bin/$n" "$ign6_line")" \
      "$SCRATCH/install-ignored-gitlinks.log" \
    && ok "beside gitlinks, the refusal names .sinan/bin/$n and its rule" \
    || bad "beside gitlinks, the refusal does not name .sinan/bin/$n with its rule"
done
ign6_line="$(rule_line "$IGN6" /.claude/agents/)"
for agent in "$SRC"/agents/claude/*.md; do
  n="$(basename "$agent")"
  grep -qxF "$(printf '        %-48s (ignored by .git/info/exclude:%s:/.claude/agents/)' ".claude/agents/$n" "$ign6_line")" \
      "$SCRATCH/install-ignored-gitlinks.log" \
    && ok "beside a gitlink nested in .claude/, the refusal names .claude/agents/$n and its rule" \
    || bad "beside a gitlink nested in .claude/, the refusal does not name .claude/agents/$n with its rule"
done
[[ "$(grep -c '(ignored by ' "$SCRATCH/install-ignored-gitlinks.log")" == \
    "$(( $(ls "$SRC"/bin | wc -l) + $(ls "$SRC"/agents/claude/*.md | wc -l) ))" ]] \
  && ok "the gitlink host's refusal lists nothing else" \
  || bad "the gitlink host's refusal lists a path beyond .sinan/bin/ and .claude/agents/"
host_snapshot "$IGN6" | cmp -s - "$SCRATCH/ignored-gitlinks.before" \
  && ok "a refused gitlink-host install writes nothing" \
  || bad "install.sh wrote into the gitlink host before refusing"
unexclude "$IGN6" /.sinan/bin/
unexclude "$IGN6" /.claude/agents/
status=0
bash "$SRC/install.sh" "$IGN6" >"$SCRATCH/install-gitlinks.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (gitlink directory is absent)' .codex)" \
       "$SCRATCH/install-gitlinks.log" \
  && grep -qxF "$(printf '        %-48s (gitlink directory is absent)' .claude/skills)" \
       "$SCRATCH/install-gitlinks.log" \
  && ! grep -q 'vendor/cfg.*gitlink directory is absent' "$SCRATCH/install-gitlinks.log" \
  && host_snapshot "$IGN6" | cmp -s - "$SCRATCH/ignored-gitlinks.before" \
  && ok "without ignore rules, absent gitlinks are named and refused while the present gitlink is accepted" \
  || bad "install.sh did not distinguish absent and present gitlinks — see $SCRATCH/install-gitlinks.log"

# A symlink to the install target itself, and one nested below a plain
# directory that dangles until the install creates what it points at: .claude
# links to the host's root, so its agents land where /agents/ ignores them,
# and .agents/skills links to .claude/skills, which does not exist yet.
IGN7="$SCRATCH/host-ignored-rootlink"
rm -rf "$IGN7"; mkdir -p "$IGN7"
(
  cd "$IGN7"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  echo host > README.md
  mkdir .agents && ln -s . .claude && ln -s ../.claude/skills .agents/skills
  git add -A && git commit -qm "host linking .claude to its root and .agents/skills to .claude/skills"
) || bad "could not create the root-link host"
exclude "$IGN7" /agents/
ign7_line="$(rule_line "$IGN7" /agents/)"
host_snapshot "$IGN7" >"$SCRATCH/ignored-rootlink.before"
status=0
bash "$SRC/install.sh" "$IGN7" >"$SCRATCH/install-ignored-rootlink.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && ok "a symlink to the host's root and a dangling nested symlink do not break the ignore check" \
  || bad "install.sh exited $status, not 1, on the root-link host — see $SCRATCH/install-ignored-rootlink.log"
for agent in "$SRC"/agents/claude/*.md; do
  n="$(basename "$agent")"
  grep -qxF "$(printf '        %-48s (ignored by .git/info/exclude:%s:/agents/)' ".claude/agents/$n -> agents/$n" "$ign7_line")" \
      "$SCRATCH/install-ignored-rootlink.log" \
    && ok "through a symlink to the root, the refusal names .claude/agents/$n where it lands" \
    || bad "through a symlink to the root, the refusal does not name .claude/agents/$n -> agents/$n with its rule"
done
[[ "$(grep -c '(ignored by ' "$SCRATCH/install-ignored-rootlink.log")" == "$(ls "$SRC"/agents/claude/*.md | wc -l | tr -d ' ')" ]] \
  && host_snapshot "$IGN7" | cmp -s - "$SCRATCH/ignored-rootlink.before" \
  && ok "the root-link host's refusal lists nothing else, and writes nothing" \
  || bad "the root-link host's refusal listed more than its agents, or wrote before refusing"
unexclude "$IGN7" /agents/
bash "$SRC/install.sh" "$IGN7" >"$SCRATCH/install-rootlink.log" 2>&1 \
  && [[ -f "$IGN7/.agents/skills/sinan-run/SKILL.md" && -f "$IGN7/skills/sinan-run/SKILL.md" ]] \
  && ok "without the rule, the root-link host installs through both links" \
  || bad "install.sh did not install through the root-link host's symlinks — see $SCRATCH/install-rootlink.log"

# A plain `git add` leaves out a symlink git ignores, so the commit that
# installs sinan would not carry the path the install wrote through it:
# .sinan, an untracked link into a tracked tools/sinan/, under /.sinan.
# /tools/sinan/bin/ ignores where the scripts land as well, so each is
# judged by two ignored paths, and is listed once, by the link's rule.
# Without the rules, the same untracked link changes nothing.
IGN8="$SCRATCH/host-ignored-link"
rm -rf "$IGN8"; mkdir -p "$IGN8"
(
  cd "$IGN8"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  mkdir -p tools/sinan && touch tools/sinan/.keep
  git add -A && git commit -qm "host keeping sinan under tools/"
  ln -s tools/sinan .sinan
) || bad "could not create the ignored-link host"
exclude "$IGN8" /.sinan /tools/sinan/bin/
ign8_line="$(rule_line "$IGN8" /.sinan)"
host_snapshot "$IGN8" >"$SCRATCH/ignored-link.before"
status=0
bash "$SRC/install.sh" "$IGN8" >"$SCRATCH/install-ignored-link.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && ok "install.sh refuses to create files through a symlink git ignores" \
  || bad "install.sh exited $status, not 1, writing through an ignored symlink — see $SCRATCH/install-ignored-link.log"
for want in "$SRC"/bin/* .sinan/bindings.md; do
  [[ "$want" == .sinan/* ]] || want=".sinan/bin/$(basename "$want")"
  grep -qxF "$(printf '        %-48s (ignored by .git/info/exclude:%s:/.sinan)' "$want via symlink .sinan" "$ign8_line")" \
      "$SCRATCH/install-ignored-link.log" \
    && ok "the refusal names $want, the ignored symlink it is written through, and the rule" \
    || bad "the refusal does not name $want via symlink .sinan with its rule"
done
[[ "$(grep -c '(ignored by ' "$SCRATCH/install-ignored-link.log")" == "$(( $(ls "$SRC"/bin | wc -l) + 1 ))" ]] \
  && ok "behind an ignored symlink, each path is listed once and the version stamp not at all" \
  || bad "the ignored-link refusal lists a path twice or the version stamp, or misses a path"
advice_holds "$IGN8" "$SCRATCH/install-ignored-link.log" \
  && ok "git check-ignore -v, given the symlink a listed path is written through, reports the rule it names" \
  || bad "git check-ignore -v does not report the listed rule for the symlink a path is written through"
host_snapshot "$IGN8" | cmp -s - "$SCRATCH/ignored-link.before" \
  && ok "a refused ignored-link install writes nothing" \
  || bad "install.sh wrote through the ignored symlink before refusing"
unexclude "$IGN8" /.sinan
unexclude "$IGN8" /tools/sinan/bin/
bash "$SRC/install.sh" "$IGN8" >"$SCRATCH/install-link.log" 2>&1 \
  && [[ -f "$IGN8/tools/sinan/bin/sinan-todo" ]] \
  && ok "an untracked symlink git does not ignore changes nothing: the install writes through it" \
  || bad "install.sh refused, or did not write through, an untracked symlink no rule ignores — see $SCRATCH/install-link.log"

# Ignored symlinks the walk cannot follow into the install target are judged
# all the same: .claude, an untracked link to a directory outside the
# repository, and .sinan, an untracked link to tools/nothing, which does not
# exist, each under a rule of its own. Every path the install would write
# through either but the version stamp, which the installer tolerates ignored,
# is listed by its link and rule, and nothing else is — .claude's paths come
# first in the plan, so a link judged for one path must not be carried over to
# the next.
IGN9="$SCRATCH/host-ignored-unfollowed"
rm -rf "$IGN9" "$IGN9.outside"; mkdir -p "$IGN9" "$IGN9.outside"
(
  cd "$IGN9"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
  ln -s "$IGN9.outside" .claude && ln -s tools/nothing .sinan
) || bad "could not create the unfollowed-link host"
exclude "$IGN9" /.claude /.sinan
ign9_claude="$(rule_line "$IGN9" /.claude)"
ign9_sinan="$(rule_line "$IGN9" /.sinan)"
{
  while IFS= read -r f; do
    printf '        %-48s (ignored by .git/info/exclude:%s:/.claude)\n' \
      ".claude/skills/${f#"$SRC/skills/"} via symlink .claude" "$ign9_claude"
  done < <(find "$SRC/skills" -type f)
  for f in "$SRC"/agents/claude/*.md; do
    printf '        %-48s (ignored by .git/info/exclude:%s:/.claude)\n' \
      ".claude/agents/$(basename "$f") via symlink .claude" "$ign9_claude"
  done
  for f in "$SRC"/bin/* bindings.md; do
    [[ "$f" == bindings.md ]] || f="bin/$(basename "$f")"
    printf '        %-48s (ignored by .git/info/exclude:%s:/.sinan)\n' \
      ".sinan/$f via symlink .sinan" "$ign9_sinan"
  done
} | LC_ALL=C sort >"$SCRATCH/ignored-unfollowed.want"
host_snapshot "$IGN9" >"$SCRATCH/ignored-unfollowed.before"
status=0
bash "$SRC/install.sh" "$IGN9" >"$SCRATCH/install-ignored-unfollowed.log" 2>&1 || status=$?
# exit 1 alone is not a refusal here: an installer that wrote through the
# links would die at mkdir on the dangling .sinan with the same status
[[ "$status" == 1 ]] \
  && [[ "$(grep -c '^Nothing was written\.$' "$SCRATCH/install-ignored-unfollowed.log")" == 1 ]] \
  && ok "install.sh refuses to write through an ignored symlink that resolves outside the repository or dangles" \
  || bad "install.sh did not refuse (exit $status) the unfollowed-link host — see $SCRATCH/install-ignored-unfollowed.log"
ignored_list "$SCRATCH/install-ignored-unfollowed.log" | LC_ALL=C sort \
    | cmp -s - "$SCRATCH/ignored-unfollowed.want" \
  && ok "the refusal lists each path behind the two unfollowed links but the version stamp once, by its link and rule, and nothing else" \
  || bad "the unfollowed-link refusal does not list exactly the paths behind .claude and .sinan by their links — see $SCRATCH/install-ignored-unfollowed.log"
host_snapshot "$IGN9" | cmp -s - "$SCRATCH/ignored-unfollowed.before" \
  && [[ -z "$(ls -A "$IGN9.outside")" ]] \
  && ok "a refused unfollowed-link install writes nothing, there or outside" \
  || bad "install.sh wrote before refusing the unfollowed-link host"

# A path through two symlinks judges both: .sinan, an untracked link to
# tools/lk, inside which bin, an untracked link too, leads on to binreal/.
# With only /.sinan ignored, the scripts and bindings.md are listed by the
# outer link; with only /tools/lk/bin ignored, the scripts alone, by the inner
# one; with both ignored, the scripts and bindings.md once each, by the
# outermost. Never the version stamp, and nothing else.
IGN10="$SCRATCH/host-ignored-twolinks"
rm -rf "$IGN10"; mkdir -p "$IGN10"
(
  cd "$IGN10"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name  sinan-test
  mkdir -p tools/lk binreal && touch tools/lk/.keep binreal/.keep
  git add -A && git commit -qm "host keeping sinan under tools/lk and its scripts in binreal/"
  ln -s tools/lk .sinan && ln -s ../../binreal tools/lk/bin
) || bad "could not create the two-link host"
for rules in /.sinan /tools/lk/bin "/.sinan /tools/lk/bin"; do
  exclude "$IGN10" $rules
  rule="${rules%% *}"   # the outermost ignored link lists the path
  n="$(rule_line "$IGN10" "$rule")"
  {
    for f in "$SRC"/bin/*; do
      printf '        %-48s (ignored by .git/info/exclude:%s:%s)\n' \
        ".sinan/bin/$(basename "$f") via symlink ${rule#/}" "$n" "$rule"
    done
    [[ "$rule" == /.sinan ]] \
      && printf '        %-48s (ignored by .git/info/exclude:%s:%s)\n' \
           ".sinan/bindings.md via symlink .sinan" "$n" "$rule"
  } | LC_ALL=C sort >"$SCRATCH/ignored-twolinks.want"
  host_snapshot "$IGN10" >"$SCRATCH/ignored-twolinks.before"
  status=0
  bash "$SRC/install.sh" "$IGN10" >"$SCRATCH/install-ignored-twolinks.log" 2>&1 || status=$?
  [[ "$status" == 1 ]] \
    && ignored_list "$SCRATCH/install-ignored-twolinks.log" | LC_ALL=C sort \
         | cmp -s - "$SCRATCH/ignored-twolinks.want" \
    && host_snapshot "$IGN10" | cmp -s - "$SCRATCH/ignored-twolinks.before" \
    && ok "through two symlinks, with $rules ignored, the refusal lists each path behind ${rule#/} but the version stamp once, by ${rule#/}, and writes nothing" \
    || bad "through two symlinks, with $rules ignored, the refusal did not list exactly the paths behind ${rule#/}, once each, by ${rule#/} — see $SCRATCH/install-ignored-twolinks.log"
  for rule in $rules; do unexclude "$IGN10" "$rule"; done
done

# A link reached only through another link's target is still judged. The
# tracked .sinan link lands through ignored, untracked x; a clone would keep
# .sinan but omit x.
HAZARD_CHAIN="$SCRATCH/host-hazard-chain"
rm -rf "$HAZARD_CHAIN"; mkdir -p "$HAZARD_CHAIN"
(
  cd "$HAZARD_CHAIN"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p tools/sinan && touch tools/sinan/.keep
  ln -s x/sinan .sinan
  git add -A && git commit -qm "host with an unresolved outer link"
  ln -s tools x
) || bad "could not create the hidden-link-target host"
exclude "$HAZARD_CHAIN" /x
hazard_chain_line="$(rule_line "$HAZARD_CHAIN" /x)"
host_snapshot "$HAZARD_CHAIN" >"$SCRATCH/hazard-chain.before"
status=0
bash "$SRC/install.sh" "$HAZARD_CHAIN" >"$SCRATCH/install-hazard-chain.log" 2>&1 || status=$?
hazard_chain_want="$(printf '        %-48s (ignored by .git/info/exclude:%s:/x)' \
  '.sinan/bin/sinan-todo via symlink x' "$hazard_chain_line")"
[[ "$status" == 1 ]] \
  && grep -qxF "$hazard_chain_want" "$SCRATCH/install-hazard-chain.log" \
  && host_snapshot "$HAZARD_CHAIN" | cmp -s - "$SCRATCH/hazard-chain.before" \
  && [[ ! -e "$HAZARD_CHAIN/tools/sinan/bin/sinan-todo" ]] \
  && ok "a symlink hidden inside another link target is judged and refused by name before writes" \
  || bad "install.sh missed or wrote through the hidden ignored link — see $SCRATCH/install-hazard-chain.log"

# The same link must be judged on an update, when every destination already
# exists. Once the ignored link itself is tracked, the clean files reached
# through it remain eligible for an ordinary update.
HAZARD_CHAIN_UPDATE="$SCRATCH/host-hazard-chain-update"
rm -rf "$HAZARD_CHAIN_UPDATE"; mkdir -p "$HAZARD_CHAIN_UPDATE"
(
  cd "$HAZARD_CHAIN_UPDATE"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
  bash "$SRC/install.sh" "$HAZARD_CHAIN_UPDATE" >/dev/null
  git add -A && git commit -qm "install sinan"
  mkdir -p tools
  mv .sinan tools/sinan
  ln -s x/sinan .sinan
  git add -A && git commit -qm "move sinan behind an unresolved link"
  ln -s tools x
  printf '\n# older runner\n' >> tools/sinan/bin/sinan-agent-run
  git add tools/sinan/bin/sinan-agent-run
  git commit -qm "keep an older runner"
) || bad "could not create the existing-destination hidden-link host"
exclude "$HAZARD_CHAIN_UPDATE" /x
hazard_chain_update_line="$(rule_line "$HAZARD_CHAIN_UPDATE" /x)"
host_snapshot "$HAZARD_CHAIN_UPDATE" >"$SCRATCH/hazard-chain-update.before"
status=0
bash "$SRC/install.sh" "$HAZARD_CHAIN_UPDATE" >"$SCRATCH/install-hazard-chain-update.log" 2>&1 || status=$?
hazard_chain_update_want="$(printf '        %-48s (ignored by .git/info/exclude:%s:/x)' \
  '.sinan/bin/sinan-agent-run via symlink x' "$hazard_chain_update_line")"
[[ "$status" == 1 ]] \
  && grep -qxF "$hazard_chain_update_want" "$SCRATCH/install-hazard-chain-update.log" \
  && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-chain-update.log" \
  && host_snapshot "$HAZARD_CHAIN_UPDATE" | cmp -s - "$SCRATCH/hazard-chain-update.before" \
  && grep -q '# older runner' "$HAZARD_CHAIN_UPDATE/tools/sinan/bin/sinan-agent-run" \
  && ok "an existing install behind an ignored intermediate link is named and refused before writes" \
  || bad "install.sh updated through the ignored intermediate link — see $SCRATCH/install-hazard-chain-update.log"
(
  cd "$HAZARD_CHAIN_UPDATE"
  git add -f x && git commit -qm "track the intermediate link"
) || bad "could not track the ignored intermediate link"
status=0
bash "$SRC/install.sh" "$HAZARD_CHAIN_UPDATE" >"$SCRATCH/install-hazard-chain-update-tracked.log" 2>&1 || status=$?
[[ "$status" == 0 ]] \
  && cmp -s "$SRC/bin/sinan-agent-run" "$HAZARD_CHAIN_UPDATE/tools/sinan/bin/sinan-agent-run" \
  && ok "a clean existing runner remains updatable through a tracked ignored link" \
  || bad "install.sh did not update through the tracked ignored link — see $SCRATCH/install-hazard-chain-update-tracked.log"

# A link can leave the repository lexically and still resolve back inside it.
# Refuse relative parent traversal, absolute parent traversal, and an external
# alias before their in-repository destination can bypass overwrite checks.
for variant in relative-parent absolute-parent external-alias; do
  HAZARD_REENTRY="$SCRATCH/host-hazard-reentry-$variant"
  HAZARD_REENTRY_ALIAS="$SCRATCH/outside-reentry-$variant"
  rm -rf "$HAZARD_REENTRY" "$HAZARD_REENTRY_ALIAS"
  mkdir -p "$HAZARD_REENTRY"
  (
    cd "$HAZARD_REENTRY"
    git init -q
    git config user.email sinan@example.invalid
    git config user.name sinan-test
    mkdir -p tools/lk/bin
    cp "$SRC/bin/sinan-agent-run" tools/lk/bin/
    host_name="$(basename "$HAZARD_REENTRY")"
    case "$variant" in
      relative-parent) ln -s "../$host_name/tools/lk" .sinan ;;
      absolute-parent) ln -s "$HAZARD_REENTRY/../$host_name/tools/lk" .sinan ;;
      external-alias)
        ln -s "$HAZARD_REENTRY/tools/lk" "$HAZARD_REENTRY_ALIAS"
        ln -s "$HAZARD_REENTRY_ALIAS" .sinan
        ;;
    esac
    git add -A && git commit -qm "host with $variant re-entry"
    printf '\n# host customization\n' >> tools/lk/bin/sinan-agent-run
  ) || bad "could not create the $variant re-entry host"
  reentry_sum="$(cksum "$HAZARD_REENTRY/tools/lk/bin/sinan-agent-run")"
  host_snapshot "$HAZARD_REENTRY" >"$SCRATCH/hazard-reentry-$variant.before"
  status=0
  bash "$SRC/install.sh" "$HAZARD_REENTRY" >"$SCRATCH/install-hazard-reentry-$variant.log" 2>&1 || status=$?
  [[ "$status" == 1 ]] \
    && grep -qxF "$(printf '        %-48s (symlink leaves and re-enters repository)' .sinan)" \
         "$SCRATCH/install-hazard-reentry-$variant.log" \
    && [[ "$(cksum "$HAZARD_REENTRY/tools/lk/bin/sinan-agent-run")" == "$reentry_sum" ]] \
    && host_snapshot "$HAZARD_REENTRY" | cmp -s - "$SCRATCH/hazard-reentry-$variant.before" \
    && [[ ! -e "$HAZARD_REENTRY/.claude" ]] \
    && ok "the $variant re-entry is named and refused without overwriting its customization" \
    || bad "install.sh wrote through the $variant re-entry — see $SCRATCH/install-hazard-reentry-$variant.log"
done

# Parent re-entry can also hide an untracked, ignored intermediate link. Refuse
# that layout before writing through the link.
HAZARD_REENTRY_LINK="$SCRATCH/host-hazard-reentry-intermediate-link"
rm -rf "$HAZARD_REENTRY_LINK"; mkdir -p "$HAZARD_REENTRY_LINK"
(
  cd "$HAZARD_REENTRY_LINK"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p tools/sinan && touch tools/sinan/.keep
  host_name="$(basename "$HAZARD_REENTRY_LINK")"
  ln -s "../$host_name/x/sinan" .sinan
  git add -A && git commit -qm "host with parent re-entry"
  ln -s tools x
) || bad "could not create the intermediate-link re-entry host"
exclude "$HAZARD_REENTRY_LINK" /x
host_snapshot "$HAZARD_REENTRY_LINK" >"$SCRATCH/hazard-reentry-link.before"
status=0
bash "$SRC/install.sh" "$HAZARD_REENTRY_LINK" >"$SCRATCH/install-hazard-reentry-link.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink leaves and re-enters repository)' .sinan)" \
       "$SCRATCH/install-hazard-reentry-link.log" \
  && host_snapshot "$HAZARD_REENTRY_LINK" | cmp -s - "$SCRATCH/hazard-reentry-link.before" \
  && [[ ! -e "$HAZARD_REENTRY_LINK/tools/sinan/bin/sinan-todo" ]] \
  && [[ ! -e "$HAZARD_REENTRY_LINK/.claude" ]] \
  && ok "parent re-entry hiding an ignored intermediate link is named and refused before writes" \
  || bad "install.sh missed or wrote through the intermediate-link re-entry — see $SCRATCH/install-hazard-reentry-link.log"

# If a link target reaches another link before `..`, lexical normalization and
# filesystem traversal disagree. Refuse the layout before either overwriting a
# host customization or creating files where the resolved destination is
# ignored.
HAZARD_PARENT_OVERWRITE="$SCRATCH/host-hazard-parent-overwrite"
rm -rf "$HAZARD_PARENT_OVERWRITE"; mkdir -p "$HAZARD_PARENT_OVERWRITE"
(
  cd "$HAZARD_PARENT_OVERWRITE"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p tools/deep tools/lk/bin
  cp "$SRC/bin/sinan-agent-run" tools/lk/bin/
  ln -s jump/../lk .sinan
  ln -s tools/deep jump
  git add -A && git commit -qm "host with parent traversal after a link"
  printf '\n# host customization\n' >> tools/lk/bin/sinan-agent-run
) || bad "could not create the parent-traversal overwrite host"
parent_overwrite_sum="$(cksum "$HAZARD_PARENT_OVERWRITE/tools/lk/bin/sinan-agent-run")"
host_snapshot "$HAZARD_PARENT_OVERWRITE" >"$SCRATCH/hazard-parent-overwrite.before"
status=0
bash "$SRC/install.sh" "$HAZARD_PARENT_OVERWRITE" >"$SCRATCH/install-hazard-parent-overwrite.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink target crosses another symlink before parent traversal)' .sinan)" \
       "$SCRATCH/install-hazard-parent-overwrite.log" \
  && [[ "$(cksum "$HAZARD_PARENT_OVERWRITE/tools/lk/bin/sinan-agent-run")" == "$parent_overwrite_sum" ]] \
  && host_snapshot "$HAZARD_PARENT_OVERWRITE" | cmp -s - "$SCRATCH/hazard-parent-overwrite.before" \
  && ok "parent traversal after a link is named and refused without overwriting the resolved customization" \
  || bad "install.sh mislocated or overwrote the parent-traversal customization — see $SCRATCH/install-hazard-parent-overwrite.log"

HAZARD_PARENT_IGNORE="$SCRATCH/host-hazard-parent-ignore"
rm -rf "$HAZARD_PARENT_IGNORE"; mkdir -p "$HAZARD_PARENT_IGNORE"
(
  cd "$HAZARD_PARENT_IGNORE"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p safe tools/sub tools/lk
  ln -s safe/x/../lk .sinan
  ln -s ../tools/sub safe/x
  git add -A && git commit -qm "host with nested parent traversal after a link"
) || bad "could not create the parent-traversal ignore host"
exclude "$HAZARD_PARENT_IGNORE" /tools/lk/bin/
host_snapshot "$HAZARD_PARENT_IGNORE" >"$SCRATCH/hazard-parent-ignore.before"
status=0
bash "$SRC/install.sh" "$HAZARD_PARENT_IGNORE" >"$SCRATCH/install-hazard-parent-ignore.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink target crosses another symlink before parent traversal)' .sinan)" \
       "$SCRATCH/install-hazard-parent-ignore.log" \
  && host_snapshot "$HAZARD_PARENT_IGNORE" | cmp -s - "$SCRATCH/hazard-parent-ignore.before" \
  && [[ ! -e "$HAZARD_PARENT_IGNORE/tools/lk/bin/sinan-todo" ]] \
  && ok "nested parent traversal after a link is named and refused before ignored creates" \
  || bad "install.sh wrote through the nested parent-traversal layout — see $SCRATCH/install-hazard-parent-ignore.log"

# Dangling final components are destinations in their own right. Refuse the
# bindings seed, version stamp, and a planned script before writing through
# any of them.
HAZARD_FINAL="$SCRATCH/host-hazard-final-links"
rm -rf "$HAZARD_FINAL"; mkdir -p "$HAZARD_FINAL"
(
  cd "$HAZARD_FINAL"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p .sinan/bin
  ln -s ../ign/bindings.md .sinan/bindings.md
  ln -s ../ign/version .sinan/version
  ln -s ../../ign/sinan-todo .sinan/bin/sinan-todo
  git add -A && git commit -qm "host with dangling final destinations"
) || bad "could not create the dangling-final-destination host"
host_snapshot "$HAZARD_FINAL" >"$SCRATCH/hazard-final.before"
status=0
bash "$SRC/install.sh" "$HAZARD_FINAL" >"$SCRATCH/install-hazard-final.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (destination is a dangling symlink)' .sinan/bindings.md)" "$SCRATCH/install-hazard-final.log" \
  && grep -qxF "$(printf '        %-48s (destination is a dangling symlink)' .sinan/version)" "$SCRATCH/install-hazard-final.log" \
  && grep -qxF "$(printf '        %-48s (destination is a dangling symlink)' .sinan/bin/sinan-todo)" "$SCRATCH/install-hazard-final.log" \
  && host_snapshot "$HAZARD_FINAL" | cmp -s - "$SCRATCH/hazard-final.before" \
  && [[ ! -e "$HAZARD_FINAL/ign" ]] \
  && ok "dangling final destinations are named and refused before writes" \
  || bad "install.sh did not refuse every dangling final destination before writes — see $SCRATCH/install-hazard-final.log"

# A .sinan link whose target directory is absent cannot be made usable by
# mkdir -p through the link.
HAZARD_MISSING="$SCRATCH/host-hazard-missing-root"
rm -rf "$HAZARD_MISSING"; mkdir -p "$HAZARD_MISSING"
(
  cd "$HAZARD_MISSING"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  ln -s build/sinan .sinan
  git add -A && git commit -qm "host with a missing sinan target"
) || bad "could not create the missing-sinan-target host"
host_snapshot "$HAZARD_MISSING" >"$SCRATCH/hazard-missing.before"
status=0
bash "$SRC/install.sh" "$HAZARD_MISSING" >"$SCRATCH/install-hazard-missing.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink target is missing)' .sinan)" "$SCRATCH/install-hazard-missing.log" \
  && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-missing.log" \
  && host_snapshot "$HAZARD_MISSING" | cmp -s - "$SCRATCH/hazard-missing.before" \
  && [[ ! -e "$HAZARD_MISSING/.claude" ]] \
  && ok "a missing .sinan symlink target is named and refused before writes" \
  || bad "install.sh partially wrote through a missing .sinan target — see $SCRATCH/install-hazard-missing.log"

# The other top-level install roots cannot be created through a dangling
# symlink either. In particular, .agents and .codex are reached only after
# earlier roots have been written, so deferring their failure makes a partial
# install. Refuse every missing root target during the shared layout pass.
for install_root in .claude .agents .codex; do
  root_name="${install_root#.}"
  HAZARD_MISSING_ROOT="$SCRATCH/host-hazard-missing-$root_name-root"
  rm -rf "$HAZARD_MISSING_ROOT"; mkdir -p "$HAZARD_MISSING_ROOT"
  (
    cd "$HAZARD_MISSING_ROOT"
    git init -q
    git config user.email sinan@example.invalid
    git config user.name sinan-test
    echo host > README.md
    ln -s "build/$root_name" "$install_root"
    git add -A && git commit -qm "host with a missing $root_name target"
  ) || bad "could not create the missing-$root_name-target host"
  host_snapshot "$HAZARD_MISSING_ROOT" >"$SCRATCH/hazard-missing-$root_name.before"
  status=0
  bash "$SRC/install.sh" "$HAZARD_MISSING_ROOT" >"$SCRATCH/install-hazard-missing-$root_name.log" 2>&1 || status=$?
  [[ "$status" == 1 ]] \
    && grep -qxF "$(printf '        %-48s (symlink target is missing)' "$install_root")" \
         "$SCRATCH/install-hazard-missing-$root_name.log" \
    && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-missing-$root_name.log" \
    && host_snapshot "$HAZARD_MISSING_ROOT" | cmp -s - "$SCRATCH/hazard-missing-$root_name.before" \
    && ok "a missing $install_root symlink target is named and refused before writes" \
    || bad "install.sh did not preflight-refuse a missing $install_root target — see $SCRATCH/install-hazard-missing-$root_name.log"
done

# Existing targets remain supported for the same roots. Commit the install and
# prove the links still reach representative shipped surfaces in a fresh
# sinan-clone copy.
HAZARD_EXISTING_ROOTS="$SCRATCH/host-hazard-existing-root-targets"
HAZARD_EXISTING_ROOTS_CLONE="$SCRATCH/host-hazard-existing-root-targets-clone"
rm -rf "$HAZARD_EXISTING_ROOTS" "$HAZARD_EXISTING_ROOTS_CLONE"
mkdir -p "$HAZARD_EXISTING_ROOTS"
(
  cd "$HAZARD_EXISTING_ROOTS"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  mkdir -p build/claude build/agents build/codex
  touch build/claude/.keep build/agents/.keep build/codex/.keep
  ln -s build/claude .claude
  ln -s build/agents .agents
  ln -s build/codex .codex
  git add -A && git commit -qm "host with existing install-root targets"
  bash "$SRC/install.sh" "$HAZARD_EXISTING_ROOTS" >/dev/null
  git add -A && git commit -qm "install through existing root targets"
) || bad "could not install through existing root targets"
status=0
"$HAZARD_EXISTING_ROOTS/.sinan/bin/sinan-clone" \
  "$HAZARD_EXISTING_ROOTS" "$HAZARD_EXISTING_ROOTS_CLONE" >/dev/null 2>&1 || status=$?
[[ "$status" == 0 ]] \
  && cmp -s "$SRC/skills/sinan-run/SKILL.md" "$HAZARD_EXISTING_ROOTS_CLONE/.claude/skills/sinan-run/SKILL.md" \
  && cmp -s "$SRC/skills/sinan-run/SKILL.md" "$HAZARD_EXISTING_ROOTS_CLONE/.agents/skills/sinan-run/SKILL.md" \
  && cmp -s "$SRC/agents/claude/sinan-agent-builder.md" "$HAZARD_EXISTING_ROOTS_CLONE/.claude/agents/sinan-agent-builder.md" \
  && cmp -s "$SRC/agents/codex/sinan_agent_builder.toml" "$HAZARD_EXISTING_ROOTS_CLONE/.codex/agents/sinan_agent_builder.toml" \
  && ok "existing top-level symlink targets install and survive a fresh loop clone" \
  || bad "install.sh did not preserve supported existing root targets in a fresh clone"

# Missing targets below existing roots fail just as late as missing roots do:
# each is reached only after earlier plan entries have already been copied.
# The ordered layout pass must find and name the actual nested link first.
for variant in sinan-bin agents-skills codex-agents; do
  HAZARD_MISSING_NESTED="$SCRATCH/host-hazard-missing-$variant"
  rm -rf "$HAZARD_MISSING_NESTED"; mkdir -p "$HAZARD_MISSING_NESTED"
  (
    cd "$HAZARD_MISSING_NESTED"
    git init -q
    git config user.email sinan@example.invalid
    git config user.name sinan-test
    echo host > README.md
    case "$variant" in
      sinan-bin)
        mkdir -p tools/lk
        ln -s tools/lk .sinan
        ln -s ../../missing/bin tools/lk/bin
        ;;
      agents-skills)
        mkdir .agents
        ln -s ../build/agents .agents/skills
        ;;
      codex-agents)
        mkdir .codex
        ln -s ../build/codex .codex/agents
        ;;
    esac
    git add -A && git commit -qm "host with a missing nested $variant target"
  ) || bad "could not create the missing-nested-$variant host"
  case "$variant" in
    sinan-bin) nested_link=tools/lk/bin ;;
    agents-skills) nested_link=.agents/skills ;;
    codex-agents) nested_link=.codex/agents ;;
  esac
  host_snapshot "$HAZARD_MISSING_NESTED" >"$SCRATCH/hazard-missing-$variant.before"
  status=0
  bash "$SRC/install.sh" "$HAZARD_MISSING_NESTED" \
    >"$SCRATCH/install-hazard-missing-$variant.log" 2>&1 || status=$?
  [[ "$status" == 1 ]] \
    && grep -qxF "$(printf '        %-48s (symlink target is missing)' "$nested_link")" \
         "$SCRATCH/install-hazard-missing-$variant.log" \
    && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-missing-$variant.log" \
    && host_snapshot "$HAZARD_MISSING_NESTED" \
         | cmp -s - "$SCRATCH/hazard-missing-$variant.before" \
    && ok "a missing nested $variant target is named and refused before writes" \
    || bad "install.sh did not preflight-refuse the missing nested $variant target — see $SCRATCH/install-hazard-missing-$variant.log"
done

# Lexically cancelling a missing directory does not make a link traversable:
# the filesystem must enter that directory before it can process `..`.
HAZARD_MISSING_PARENT="$SCRATCH/host-hazard-missing-before-parent"
rm -rf "$HAZARD_MISSING_PARENT"; mkdir -p "$HAZARD_MISSING_PARENT"
(
  cd "$HAZARD_MISSING_PARENT"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  mkdir .agents
  ln -s ../absent/../.claude/skills .agents/skills
  git add -A && git commit -qm "host with a missing directory before parent traversal"
) || bad "could not create the missing-before-parent host"
host_snapshot "$HAZARD_MISSING_PARENT" >"$SCRATCH/hazard-missing-parent.before"
status=0
bash "$SRC/install.sh" "$HAZARD_MISSING_PARENT" \
  >"$SCRATCH/install-hazard-missing-parent.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink target crosses a missing directory before parent traversal)' .agents/skills)" \
       "$SCRATCH/install-hazard-missing-parent.log" \
  && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-missing-parent.log" \
  && host_snapshot "$HAZARD_MISSING_PARENT" | cmp -s - "$SCRATCH/hazard-missing-parent.before" \
  && ok "a missing directory before parent traversal is named and refused before writes" \
  || bad "install.sh normalized through a missing directory before parent traversal — see $SCRATCH/install-hazard-missing-parent.log"

# A chain of dangling links is supported when an earlier plan entry creates
# its final target. Commit that install and compare every skill after cloning.
HAZARD_PLANNED_CHAIN="$SCRATCH/host-hazard-planned-link-chain"
HAZARD_PLANNED_CHAIN_CLONE="$SCRATCH/host-hazard-planned-link-chain-clone"
rm -rf "$HAZARD_PLANNED_CHAIN" "$HAZARD_PLANNED_CHAIN_CLONE"
mkdir -p "$HAZARD_PLANNED_CHAIN"
(
  cd "$HAZARD_PLANNED_CHAIN"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  mkdir .agents
  ln -s .claude/skills early-skills
  ln -s ../early-skills .agents/skills
  git add -A && git commit -qm "host with a planned dangling-link chain"
  bash "$SRC/install.sh" "$HAZARD_PLANNED_CHAIN" >/dev/null
  git add -A && git commit -qm "install through the planned link chain"
) || bad "could not install through the planned dangling-link chain"
status=0
"$HAZARD_PLANNED_CHAIN/.sinan/bin/sinan-clone" \
  "$HAZARD_PLANNED_CHAIN" "$HAZARD_PLANNED_CHAIN_CLONE" >/dev/null 2>&1 || status=$?
planned_chain_ok=1
while IFS= read -r source_file; do
  relative="${source_file#"$SRC/skills/"}"
  cmp -s "$source_file" "$HAZARD_PLANNED_CHAIN_CLONE/.agents/skills/$relative" \
    || planned_chain_ok=0
done < <(find "$SRC/skills" -type f | sort)
[[ "$status" == 0 && "$planned_chain_ok" == 1 ]] \
  && ok "a dangling-link chain satisfied by earlier plan entries survives a fresh clone" \
  || bad "install.sh rejected or lost the planned dangling-link chain"

# Earlier writes must never make a missing .sinan link into Git metadata
# eligible: scripts, the stamp, and bindings stored there disappear in clones.
HAZARD_PLANNED_METADATA="$SCRATCH/host-hazard-planned-metadata-root"
rm -rf "$HAZARD_PLANNED_METADATA"; mkdir -p "$HAZARD_PLANNED_METADATA"
(
  cd "$HAZARD_PLANNED_METADATA"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  mkdir -p .git/lk
  ln -s .git/lk .claude
  ln -s .git/lk/skills .sinan
  git add -A && git commit -qm "host whose earlier writes create a metadata target"
) || bad "could not create the planned-metadata-root host"
host_snapshot "$HAZARD_PLANNED_METADATA" >"$SCRATCH/hazard-planned-metadata.before"
tree_snapshot "$HAZARD_PLANNED_METADATA/.git/lk" \
  >"$SCRATCH/hazard-planned-metadata-git.before"
status=0
bash "$SRC/install.sh" "$HAZARD_PLANNED_METADATA" \
  >"$SCRATCH/install-hazard-planned-metadata.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink target is missing)' .sinan)" \
       "$SCRATCH/install-hazard-planned-metadata.log" \
  && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-planned-metadata.log" \
  && host_snapshot "$HAZARD_PLANNED_METADATA" \
       | cmp -s - "$SCRATCH/hazard-planned-metadata.before" \
  && tree_snapshot "$HAZARD_PLANNED_METADATA/.git/lk" \
       | cmp -s - "$SCRATCH/hazard-planned-metadata-git.before" \
  && ok "an earlier plan entry cannot make a missing .sinan metadata target eligible" \
  || bad "install.sh wrote through the planned metadata target — see $SCRATCH/install-hazard-planned-metadata.log"

# An expanding link cycle never repeats the whole remaining path, so the path
# repetition guard alone cannot bound it. The traversal limit must refuse it
# before recursion exhaustion.
HAZARD_EXPANDING_CYCLE="$SCRATCH/host-hazard-expanding-cycle"
rm -rf "$HAZARD_EXPANDING_CYCLE"; mkdir -p "$HAZARD_EXPANDING_CYCLE"
(
  cd "$HAZARD_EXPANDING_CYCLE"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  ln -s cycle .sinan
  ln -s cycle/child cycle
  git add -A && git commit -qm "host with an expanding link cycle"
) || bad "could not create the expanding-cycle host"
host_snapshot "$HAZARD_EXPANDING_CYCLE" >"$SCRATCH/hazard-expanding-cycle.before"
status=0
FUNCNEST=100 bash "$SRC/install.sh" "$HAZARD_EXPANDING_CYCLE" \
  >"$SCRATCH/install-hazard-expanding-cycle.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (exceeds symlink traversal limit)' cycle)" \
       "$SCRATCH/install-hazard-expanding-cycle.log" \
  && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-expanding-cycle.log" \
  && host_snapshot "$HAZARD_EXPANDING_CYCLE" \
       | cmp -s - "$SCRATCH/hazard-expanding-cycle.before" \
  && ok "an expanding link cycle is named and refused before writes" \
  || bad "install.sh did not bound the expanding link cycle — see $SCRATCH/install-hazard-expanding-cycle.log"

# A repeated link remains finite when each visit consumes path components.
# Preserve that layout and verify its installed skill through a fresh clone.
HAZARD_FINITE_REPEAT="$SCRATCH/host-hazard-finite-link-repeat"
HAZARD_FINITE_REPEAT_CLONE="$SCRATCH/host-hazard-finite-link-repeat-clone"
rm -rf "$HAZARD_FINITE_REPEAT" "$HAZARD_FINITE_REPEAT_CLONE"
mkdir -p "$HAZARD_FINITE_REPEAT"
(
  cd "$HAZARD_FINITE_REPEAT"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  ln -s . .claude
  ln -s .claude skills
  git add -A && git commit -qm "host with a finite repeated link"
  bash "$SRC/install.sh" "$HAZARD_FINITE_REPEAT" >/dev/null
  git add -A && git commit -qm "install through the finite repeated link"
) || bad "could not install through the finite repeated link"
status=0
"$HAZARD_FINITE_REPEAT/.sinan/bin/sinan-clone" \
  "$HAZARD_FINITE_REPEAT" "$HAZARD_FINITE_REPEAT_CLONE" >/dev/null 2>&1 || status=$?
[[ "$status" == 0 ]] \
  && cmp -s "$SRC/skills/sinan-run/SKILL.md" \
       "$HAZARD_FINITE_REPEAT_CLONE/.claude/skills/sinan-run/SKILL.md" \
  && ok "a finite repeated link remains supported in a fresh clone" \
  || bad "install.sh rejected or lost the finite repeated-link install"

# A repeat can also reach a different directory with at least as much of the
# destination left to walk. It remains finite and supported.
HAZARD_FINITE_BRANCH_REPEAT="$SCRATCH/host-hazard-finite-branch-repeat"
HAZARD_FINITE_BRANCH_REPEAT_CLONE="$SCRATCH/host-hazard-finite-branch-repeat-clone"
rm -rf "$HAZARD_FINITE_BRANCH_REPEAT" "$HAZARD_FINITE_BRANCH_REPEAT_CLONE"
mkdir -p "$HAZARD_FINITE_BRANCH_REPEAT/tools/catalog/skills"
(
  cd "$HAZARD_FINITE_BRANCH_REPEAT"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  ln -s tools .claude
  ln -s ../.claude/catalog/skills tools/skills
  git add -A && git commit -qm "host with a finite branching link repeat"
  bash "$SRC/install.sh" "$HAZARD_FINITE_BRANCH_REPEAT" >/dev/null
  git add -A && git commit -qm "install through the finite branching link repeat"
) || bad "could not install through the finite branching link repeat"
status=0
"$HAZARD_FINITE_BRANCH_REPEAT/.sinan/bin/sinan-clone" \
  "$HAZARD_FINITE_BRANCH_REPEAT" "$HAZARD_FINITE_BRANCH_REPEAT_CLONE" \
  >/dev/null 2>&1 || status=$?
[[ "$status" == 0 ]] \
  && cmp -s "$SRC/skills/sinan-run/SKILL.md" \
       "$HAZARD_FINITE_BRANCH_REPEAT_CLONE/.claude/skills/sinan-run/SKILL.md" \
  && ok "a finite branching link repeat remains supported in a fresh clone" \
  || bad "install.sh rejected or lost the finite branching-link install"

# The same pre-write refusal applies when the missing target is absolute and
# outside the host; its absent parent must not defer the failure until copying.
HAZARD_MISSING_EXTERNAL="$SCRATCH/host-hazard-missing-external-root"
HAZARD_MISSING_EXTERNAL_TARGET="$SCRATCH/outside-missing-sinan/parent/lk"
rm -rf "$HAZARD_MISSING_EXTERNAL" "$SCRATCH/outside-missing-sinan"
mkdir -p "$HAZARD_MISSING_EXTERNAL"
(
  cd "$HAZARD_MISSING_EXTERNAL"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  ln -s "$HAZARD_MISSING_EXTERNAL_TARGET" .sinan
  git add -A && git commit -qm "host with an external missing sinan target"
) || bad "could not create the external-missing-sinan-target host"
host_snapshot "$HAZARD_MISSING_EXTERNAL" >"$SCRATCH/hazard-missing-external.before"
status=0
bash "$SRC/install.sh" "$HAZARD_MISSING_EXTERNAL" >"$SCRATCH/install-hazard-missing-external.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (symlink target is missing)' .sinan)" "$SCRATCH/install-hazard-missing-external.log" \
  && grep -qxF 'Nothing was written.' "$SCRATCH/install-hazard-missing-external.log" \
  && host_snapshot "$HAZARD_MISSING_EXTERNAL" | cmp -s - "$SCRATCH/hazard-missing-external.before" \
  && [[ ! -e "$SCRATCH/outside-missing-sinan" ]] \
  && ok "an external missing .sinan target is named and refused before writes" \
  || bad "install.sh partially wrote before refusing the external missing target — see $SCRATCH/install-hazard-missing-external.log"

# Git does not carry files written below its own metadata directory.
HAZARD_GIT="$SCRATCH/host-hazard-git-root"
rm -rf "$HAZARD_GIT"; mkdir -p "$HAZARD_GIT"
(
  cd "$HAZARD_GIT"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir -p .git/lk
  echo host > README.md
  ln -s .git/lk .sinan
  git add -A && git commit -qm "host linking sinan into git metadata"
) || bad "could not create the git-metadata-root host"
host_snapshot "$HAZARD_GIT" >"$SCRATCH/hazard-git.before"
tree_snapshot "$HAZARD_GIT/.git/lk" >"$SCRATCH/hazard-git-metadata.before"
status=0
bash "$SRC/install.sh" "$HAZARD_GIT" >"$SCRATCH/install-hazard-git.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (resolves inside .git/)' .sinan)" "$SCRATCH/install-hazard-git.log" \
  && host_snapshot "$HAZARD_GIT" | cmp -s - "$SCRATCH/hazard-git.before" \
  && tree_snapshot "$HAZARD_GIT/.git/lk" | cmp -s - "$SCRATCH/hazard-git-metadata.before" \
  && ok "a .sinan root inside .git is named and refused before writes" \
  || bad "install.sh wrote below .git through .sinan — see $SCRATCH/install-hazard-git.log"

# Root and metadata aliases remain unsafe when another link hides the final
# destination. Exercise both metadata shapes and the repository-root shape.
for variant in metadata-chain metadata-prefix root-chain; do
  HAZARD_TRANSITIVE="$SCRATCH/host-hazard-$variant"
  rm -rf "$HAZARD_TRANSITIVE"; mkdir -p "$HAZARD_TRANSITIVE"
  (
    cd "$HAZARD_TRANSITIVE"
    git init -q
    git config user.email sinan@example.invalid
    git config user.name sinan-test
    echo host > README.md
    case "$variant" in
      metadata-chain) mkdir -p .git/lk; ln -s .git/lk alias; ln -s alias .sinan ;;
      metadata-prefix) mkdir -p .git/lk; ln -s .git alias; ln -s alias/lk .sinan ;;
      root-chain) ln -s . alias; ln -s alias .sinan ;;
    esac
    git add -A && git commit -qm "host with transitive $variant alias"
  ) || bad "could not create the transitive-$variant host"
  host_snapshot "$HAZARD_TRANSITIVE" >"$SCRATCH/hazard-$variant.before"
  if [[ "$variant" != root-chain ]]; then
    tree_snapshot "$HAZARD_TRANSITIVE/.git/lk" >"$SCRATCH/hazard-$variant-metadata.before"
  fi
  status=0
  bash "$SRC/install.sh" "$HAZARD_TRANSITIVE" >"$SCRATCH/install-hazard-$variant.log" 2>&1 || status=$?
  if [[ "$variant" == root-chain ]]; then
    transitive_reason="resolves to the repository root"
  else
    transitive_reason="resolves inside .git/"
  fi
  [[ "$status" == 1 ]] \
    && grep -qxF "$(printf '        %-48s (%s)' .sinan "$transitive_reason")" "$SCRATCH/install-hazard-$variant.log" \
    && host_snapshot "$HAZARD_TRANSITIVE" | cmp -s - "$SCRATCH/hazard-$variant.before" \
    && { [[ "$variant" == root-chain ]] \
         || tree_snapshot "$HAZARD_TRANSITIVE/.git/lk" | cmp -s - "$SCRATCH/hazard-$variant-metadata.before"; } \
    && [[ ! -e "$HAZARD_TRANSITIVE/bin/sinan-agent-run" ]] \
    && ok "the transitive $variant layout is named and refused before writes" \
    || bad "install.sh wrote through the transitive $variant layout — see $SCRATCH/install-hazard-$variant.log"
done

# An index-only gitlink has no worktree in which the installer can place a
# repository file.
HAZARD_GITLINK="$SCRATCH/host-hazard-absent-gitlink"
rm -rf "$HAZARD_GITLINK"; mkdir -p "$HAZARD_GITLINK"
(
  cd "$HAZARD_GITLINK"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  git add -A && git commit -qm "fresh host"
  git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),.codex"
  git commit -qm "index-only codex gitlink"
) || bad "could not create the absent-gitlink host"
host_snapshot "$HAZARD_GITLINK" >"$SCRATCH/hazard-gitlink.before"
status=0
bash "$SRC/install.sh" "$HAZARD_GITLINK" >"$SCRATCH/install-hazard-gitlink.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (gitlink directory is absent)' .codex)" "$SCRATCH/install-hazard-gitlink.log" \
  && host_snapshot "$HAZARD_GITLINK" | cmp -s - "$SCRATCH/hazard-gitlink.before" \
  && [[ ! -e "$HAZARD_GITLINK/.claude" ]] \
  && ok "an absent gitlink is named and refused before writes" \
  || bad "install.sh wrote around or below an absent gitlink — see $SCRATCH/install-hazard-gitlink.log"

# An ignored link replacing an indexed directory is judged as the link even
# though index entries remain below its name.
HAZARD_REPLACED="$SCRATCH/host-hazard-replaced-directory"
rm -rf "$HAZARD_REPLACED"; mkdir -p "$HAZARD_REPLACED"
(
  cd "$HAZARD_REPLACED"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  mkdir .sinan && touch .sinan/.keep
  git add -A && git commit -qm "host with an indexed sinan directory"
  mkdir -p tools
  mv .sinan tools/lk
  ln -s tools/lk .sinan
) || bad "could not create the replaced-indexed-directory host"
exclude "$HAZARD_REPLACED" /.sinan
hazard_replaced_line="$(rule_line "$HAZARD_REPLACED" /.sinan)"
host_snapshot "$HAZARD_REPLACED" >"$SCRATCH/hazard-replaced.before"
status=0
bash "$SRC/install.sh" "$HAZARD_REPLACED" >"$SCRATCH/install-hazard-replaced.log" 2>&1 || status=$?
hazard_replaced_want="$(printf '        %-48s (ignored by .git/info/exclude:%s:/.sinan)' \
  '.sinan/bin/sinan-todo via symlink .sinan' "$hazard_replaced_line")"
[[ "$status" == 1 ]] \
  && grep -qxF "$hazard_replaced_want" "$SCRATCH/install-hazard-replaced.log" \
  && host_snapshot "$HAZARD_REPLACED" | cmp -s - "$SCRATCH/hazard-replaced.before" \
  && [[ ! -e "$HAZARD_REPLACED/tools/lk/bin/sinan-todo" ]] \
  && ok "an ignored link replacing an indexed directory is named and refused before writes" \
  || bad "install.sh missed the ignored link over indexed descendants — see $SCRATCH/install-hazard-replaced.log"

# A .sinan link to the repository root would write installed scripts into the
# host's own bin/ directory.
HAZARD_ROOT="$SCRATCH/host-hazard-sinan-root"
rm -rf "$HAZARD_ROOT"; mkdir -p "$HAZARD_ROOT"
(
  cd "$HAZARD_ROOT"
  git init -q
  git config user.email sinan@example.invalid
  git config user.name sinan-test
  echo host > README.md
  ln -s . .sinan
  git add -A && git commit -qm "host linking sinan to its root"
) || bad "could not create the sinan-root host"
host_snapshot "$HAZARD_ROOT" >"$SCRATCH/hazard-root.before"
status=0
bash "$SRC/install.sh" "$HAZARD_ROOT" >"$SCRATCH/install-hazard-root.log" 2>&1 || status=$?
[[ "$status" == 1 ]] \
  && grep -qxF "$(printf '        %-48s (resolves to the repository root)' .sinan)" "$SCRATCH/install-hazard-root.log" \
  && host_snapshot "$HAZARD_ROOT" | cmp -s - "$SCRATCH/hazard-root.before" \
  && [[ ! -e "$HAZARD_ROOT/bin/sinan-agent-run" ]] \
  && ok "a .sinan root alias is named and refused before writes" \
  || bad "install.sh wrote through a .sinan root alias — see $SCRATCH/install-hazard-root.log"

# A failed ignore check refuses and writes nothing: a bare repository, which
# has no worktree for git check-ignore to judge, is one.
BARE="$SCRATCH/host-bare"
rm -rf "$BARE"; git init -q --bare "$BARE" || bad "could not create the bare host"
bare_snapshot() { ( cd "$BARE" && find . -type d -print -o -type f -exec cksum {} + ) | LC_ALL=C sort; }
bare_snapshot >"$SCRATCH/bare.before"
status=0
bash "$SRC/install.sh" "$BARE" >"$SCRATCH/install-bare.log" 2>&1 || status=$?
[[ "$status" == 2 ]] && grep -q '^error: git check-ignore failed' "$SCRATCH/install-bare.log" \
  && ok "a failed ignore check refuses with exit 2" \
  || bad "install.sh exited $status on a failed ignore check, not a refusal — see $SCRATCH/install-bare.log"
bare_snapshot | cmp -s - "$SCRATCH/bare.before" \
  && ok "a failed ignore check writes nothing" \
  || bad "install.sh wrote into the bare host despite a failed ignore check"

# --- Layer 3: live run (scaffold) --------------------------------------------

head_ "Layer 3 — live end-to-end (needs an agent)"
# a fixture with extra branches or a dirty tree is a live manual run in
# progress — leave it alone rather than deleting its evidence
SCEN="$SCRATCH/scenario"
scen_busy=""; scen_out=""
if [[ -e "$SCEN/.git" ]]; then
  if [[ -n "$(git -C "$SCEN" status --porcelain 2>/dev/null)" ]] \
     || (( $(git -C "$SCEN" branch --list 2>/dev/null | wc -l) > 1 )); then
    scen_busy=yes
  fi
fi
if [[ -n "$scen_busy" ]]; then
  note "scenario fixture looks mid-run (dirty tree or extra branches) — left untouched"
  # the operator resuming that run is exactly who needs the sequence printed
  scen_out="$(bash "$SRC/tests/scenario.sh" --sequence "$SCEN" 2>/dev/null)"
elif scen_out="$(bash "$SRC/tests/scenario.sh" "$SCEN" 2>&1)"; then
  ok "scenario fixture builds"
  if (cd "$SCEN" && ./run-tests.sh >/dev/null 2>&1); then
    ok "scenario suite passes (the seeded defect is uncovered, by design)"
  else
    bad "scenario suite does not pass on a fresh fixture"
  fi
  n_merges="$(git -C "$SCEN" log --merges --oneline | wc -l)"
  (( n_merges >= 2 )) && ok "scenario has merge history for landing inference" \
    || bad "scenario lacks merge commits: sinan-setup has nothing to infer from"
else
  bad "scenario fixture failed to build"
  printf '%s\n' "$scen_out" | sed 's/^/    /'
  scen_out=""
fi
# The sequence and the fixture's entry ID are scenario.sh's own closing block,
# printed rather than restated — one file to edit when the fixture changes.
[[ -n "$scen_out" ]] && printf '\n%s\n' "$scen_out"
note "Layer 3 sequence is manual — it needs a live agent, not a shell"

# --- summary -----------------------------------------------------------------

summary; exit $?
