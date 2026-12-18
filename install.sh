#!/usr/bin/env bash
# Install Sinan's skills, native agent definitions, runner, and repository
# integration. One command installs Claude Code, Codex, and Antigravity surfaces.
#
#   1. skills for Claude Code, Codex, and Antigravity (.claude/skills, .agents/skills)
#   2. native subagent definitions for Claude Code, Codex, and Antigravity
#   3. the scripts — cross-runtime runner, preflight, clone, tracker, land —
#      under .sinan/bin/
#   4. a version stamp
#
# Idempotent. Re-run to update. Tracked, unmodified destinations are
# overwritten (git keeps their previous content); a destination git does not
# hold — modified, untracked, ignored — makes the installer refuse and write
# nothing, and so — within the bounds the ignore check below states — does
# any file but the version stamp that it would create where this repository's
# ignore rules exclude it, any untracked ignored symlink needed to reach a
# planned destination, or an ignore check git cannot complete. There are no
# .bak files.

set -euo pipefail

TARGET="${1:-}"

if [[ -z "$TARGET" ]]; then
  echo "usage: ./install.sh /path/to/your/repo" >&2
  echo "       install_sh=\"\$(curl -fsSL https://raw.githubusercontent.com/cyrusmaz/sinan/master/install.sh)\" && bash -s -- /path/to/your/repo <<< \"\$install_sh\"" >&2
  exit 2
fi
if [[ ! -d "$TARGET" ]]; then
  echo "error: target is not a directory: $TARGET" >&2
  exit 2
fi
if ! git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then
  echo "error: target is not a git repository: $TARGET" >&2
  echo "       sinan works on branches and worktrees; git is required." >&2
  exit 2
fi
TARGET="$(CDPATH= cd -- "$TARGET" && pwd)"

# Resolve the source checkout: if skills/, agents/, and bin/ sit beside this
# script, run completely locally and offline. Otherwise (e.g. piped via
# `curl ...`), shallow-clone sinan into a temporary directory, invoke that
# checkout's install.sh, and remove the temp dir on exit.
SRC=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  candidate="$(CDPATH= cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ -d "$candidate/skills" && -d "$candidate/agents" && -d "$candidate/bin" ]]; then
    SRC="$candidate"
  fi
fi
if [[ -z "$SRC" ]]; then
  REMOTE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sinan-remote.XXXXXX")"
  trap 'rm -rf "$REMOTE_TMP"' EXIT
  REPO_URL="${SINAN_REPO_URL:-https://github.com/cyrusmaz/sinan.git}"
  REPO_REF="${SINAN_REF:-}"
  if [[ -n "$REPO_REF" && "$REPO_REF" == -* ]]; then
    echo "error: invalid SINAN_REF '$REPO_REF' (must not start with '-')" >&2
    exit 2
  fi
  if [[ -d "$REPO_URL" ]]; then
    REPO_URL="$(CDPATH= cd -- "$REPO_URL" && pwd)"
  fi
  if [[ -z "$REPO_REF" ]]; then
    if ! git clone --quiet --depth 1 -- "$REPO_URL" "$REMOTE_TMP/sinan" 2>"$REMOTE_TMP/clone.err"; then
      echo "error: failed to clone sinan from $REPO_URL:" >&2
      sed 's/^/       /' "$REMOTE_TMP/clone.err" >&2
      exit 1
    fi
  elif ! git clone --quiet --depth 1 --branch "$REPO_REF" -- "$REPO_URL" "$REMOTE_TMP/sinan" 2>"$REMOTE_TMP/clone.err"; then
    # Fall back to fetch-by-ref/SHA when SINAN_REF names a raw commit OID.
    rm -rf "$REMOTE_TMP/sinan"
    mkdir -p "$REMOTE_TMP/sinan"
    if ! { git -C "$REMOTE_TMP/sinan" init --quiet \
           && git -C "$REMOTE_TMP/sinan" fetch --quiet --depth 1 -- "$REPO_URL" "$REPO_REF" \
           && git -C "$REMOTE_TMP/sinan" checkout --quiet FETCH_HEAD; } 2>"$REMOTE_TMP/fetch.err"; then
      echo "error: failed to fetch sinan ref '$REPO_REF' from $REPO_URL:" >&2
      sed 's/^/       /' "$REMOTE_TMP/fetch.err" >&2
      exit 1
    fi
  fi
  if [[ ! -f "$REMOTE_TMP/sinan/install.sh" || ! -d "$REMOTE_TMP/sinan/skills" \
     || ! -d "$REMOTE_TMP/sinan/agents" || ! -d "$REMOTE_TMP/sinan/bin" ]]; then
    echo "error: fetched repository at $REPO_URL is not a valid sinan checkout" >&2
    exit 1
  fi
  status=0
  bash "$REMOTE_TMP/sinan/install.sh" "$TARGET" || status=$?
  exit "$status"
fi

# Every file the installer writes is planned first and checked against git
# before anything is touched. The contract is git's own: a destination that
# is tracked and unmodified is overwritten freely — git keeps its previous
# content, `git diff` shows the change, `git checkout -- <file>` restores it.
# A destination whose content lives nowhere but the working tree (modified,
# untracked, or ignored) would be lost, so the installer refuses, names every
# such file, and writes nothing. There are no .bak files: git is the backup.
# A file the installer would create where one of this repository's
# .gitignore, .git/info/exclude or core.excludesFile rules ignores it is one a
# plain `git add` leaves out — silently, given `.` or -A — so the commit that
# installs sinan would not carry it to other worktrees or clones: the
# installer refuses that too, naming each path with the rule
# `git check-ignore -v` reports; when that check fails it refuses all the same,
# still naming every destination whose content git does not hold, and writes
# nothing. The same check covers an untracked symlink needed to reach any
# planned destination, including an update: losing that link loses the
# installed path in another checkout. Of the files the install would create,
# the version stamp alone is tolerated ignored — it is regenerable and nothing
# sinan ships reads it, so an ignored stamp is written, and noted when the
# install creates it (sinan's own .gitignore ignores it); that tolerance is
# the installer's, not a reason for a host to leave the stamp uncommitted.
plan=()
plan_file() { # $1 source, $2 destination, $3 displayed relative path
  plan+=("$1"$'\t'"$2"$'\t'"$3")
}

# 1. Skills ------------------------------------------------------------------
n_skills=0
for skill_dir in "$SRC"/skills/*; do
  [[ -d "$skill_dir" ]] || continue
  skill_name="$(basename "$skill_dir")"
  for runtime_root in .claude/skills .agents/skills; do
    while IFS= read -r source_file; do
      relative="${source_file#"$skill_dir"/}"
      plan_file "$source_file" \
        "$TARGET/$runtime_root/$skill_name/$relative" \
        "$runtime_root/$skill_name/$relative"
    done < <(find "$skill_dir" -type f | sort)
  done
  n_skills=$((n_skills + 1))
done

# 2. Native subagent definitions --------------------------------------------
# A Claude definition's model:/effort: frontmatter is a projection of the
# host's .sinan/bindings.md: the shipped defaults are stamped from any Claude
# binding before they are planned, so a bound host's definitions survive an
# update byte-for-byte and an unbound host gets the shipped values.
# sinan-preflight owns the projection; the installer only asks for it. A
# binding the projection refuses (an alias, not an exact model id — exit 1)
# stops the install before anything is written. A host that cannot run the
# projection at all (no python3, or one older than 3.11 — exit 2) gets a
# note: definitions it does not have yet are written with the shipped
# defaults, and definitions it already has are left exactly as they are, so
# a committed stamp is never reverted (issue #12); sinan-preflight re-applies
# the projection before the next loop.
PROJECTED="$(mktemp -d "${TMPDIR:-/tmp}/sinan-install.XXXXXX")"
trap 'rm -rf "$PROJECTED"' EXIT
claude_agents_src="$SRC/agents/claude"
projected=0
if command -v python3 >/dev/null 2>&1; then
  # --stamp prints the name of each definition it changed on stdout
  status=0
  python3 "$SRC/bin/sinan-preflight" --stamp --repo "$TARGET" \
    --from "$SRC/agents/claude" --to "$PROJECTED" >"$PROJECTED/.stamped" 2>"$PROJECTED/.log" \
    || status=$?
  case "$status" in
    0) claude_agents_src="$PROJECTED"; projected=1
       while IFS= read -r name; do echo "  projected .claude/agents/$name"; done < "$PROJECTED/.stamped" ;;
    1) echo "error: could not project .sinan/bindings.md onto the Claude agent definitions:" >&2
       sed 's/^/        /' "$PROJECTED/.log" >&2
       exit 1 ;;
    *) echo "  python3 cannot run sinan-preflight ($(sed -n '$p' "$PROJECTED/.log")):" ;;
  esac
else
  echo "  python3 not found:"
fi
if (( ! projected )); then
  echo "  existing Claude agent definitions are left as they are, new ones ship with their"
  echo "  defaults; sinan-preflight stamps them from .sinan/bindings.md before the next loop"
fi
n_claude_agents=0
for source_file in "$claude_agents_src"/*.md; do
  [[ -f "$source_file" ]] || continue
  name="$(basename "$source_file")"
  if (( ! projected )) && [[ -f "$TARGET/.claude/agents/$name" ]]; then
    n_claude_agents=$((n_claude_agents + 1))
    continue   # unprojected: never overwrite a definition the host already holds
  fi
  plan_file "$source_file" "$TARGET/.claude/agents/$name" ".claude/agents/$name"
  n_claude_agents=$((n_claude_agents + 1))
done

n_codex_agents=0
for source_file in "$SRC"/agents/codex/*.toml; do
  [[ -f "$source_file" ]] || continue
  name="$(basename "$source_file")"
  plan_file "$source_file" "$TARGET/.codex/agents/$name" ".codex/agents/$name"
  n_codex_agents=$((n_codex_agents + 1))
done

n_agy_agents=0
for source_file in "$SRC"/agents/agy/*/agent.md; do
  [[ -f "$source_file" ]] || continue
  name="$(basename "$(dirname "$source_file")")"
  plan_file "$source_file" "$TARGET/.agents/agents/$name/agent.md" ".agents/agents/$name/agent.md"
  n_agy_agents=$((n_agy_agents + 1))
done

# 3. Scripts: the cross-runtime runner, preflight, clone, the tracker, land,
# the report helper, and their shared definitions module -----------------------
# They live under .sinan/ with the rest of sinan's state in the host, not
# in the host's own bin/: everything sinan owns in a repository stays in its
# own namespace. Only the runtime-mandated skill and agent directories sit
# outside it. The Python scripts in bin/ that share definitions and landing
# helpers import sinan_defs.py from their own directory, so it ships beside
# them or they refuse to run.
SCRIPTS=(sinan-agent-run sinan-preflight sinan-clone sinan-todo sinan-land sinan-land-squash sinan-report sinan-config sinan-verify sinan-uninstall sinan_defs.py)
for script in "${SCRIPTS[@]}"; do
  plan_file "$SRC/bin/$script" "$TARGET/.sinan/bin/$script" ".sinan/bin/$script"
done

# Refuse before writing if any destination holds content git does not, or
# would be created where git ignores it. `git status` sees no destination
# beyond a symbolic link, while `git check-ignore` rejects one; neither query
# can judge a destination under a gitlink — a submodule's entry in the index,
# whether or not its directory exists — as this repository's file. Each path
# is first located the way git would see it, from the filesystem and the index,
# never from git's error text.
# The walk goes down a path's leading directories and judges each symlink it
# meets there as a path of its own, wherever the link points: a plain
# `git add` leaves out a link git ignores, so the commit that installs sinan
# would not carry the path the install wrote through it. Each link target is
# walked one hop at a time, so another link reached through that target is
# judged too. A fixed hop limit bounds link chains whose remaining path keeps
# growing instead of repeating. Parent traversal remains supported while its
# preceding target components are plain directories; a link before `..` makes
# lexical location unsafe and is refused. The walk stops, judging nothing
# further, at a link
# whose filesystem destination remains outside the target; a link classified
# outside lexically but resolving back inside is refused because skipping it
# would also skip this repository's overwrite and ignore checks. A present
# gitlink also stops the walk. An absent gitlink, a missing .sinan target, a
# leading link whose target neither exists nor is made by an earlier planned
# write, and a .sinan link that cannot safely hold repository files are
# layout conflicts. Plan order is significant for other links: a later path
# may use a directory an earlier path creates. A path's last component is not
# part of the leading-directory walk; a dangling symlink there is a layout
# conflict in its own right.
target_phys="$(cd -P "$TARGET" && pwd -P)"
plain_dirs=$'\n'   # prefixes already found to be neither symlink nor gitlink
planned_dirs=$'\n' # directories mkdir -p will make usable before the current plan entry
directory_planned() { # $1: normalized path relative to TARGET
  [[ "$planned_dirs" == *$'\n'"$1"$'\n'* ]]
}
# Inherited global glob or case-folding modes conflict with Git's literal mode;
# these exact-filename queries choose their pathspec mode locally.
git_literal() (
  unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
  git --literal-pathspecs "$@"
)
is_gitlink() { # $1: a path relative to TARGET, present on disk or not
  local record=""
  IFS= read -r -d '' record \
    < <(git_literal -C "$TARGET" ls-files -s -z -- "$1" 2>/dev/null) || true
  [[ "$record" == "160000 "*$'\t'"$1" ]]
}
is_index_entry() { # $1: an exact path relative to TARGET
  local record=""
  IFS= read -r -d '' record \
    < <(git_literal -C "$TARGET" ls-files -s -z -- "$1" 2>/dev/null) || true
  [[ "$record" == *$'\t'"$1" ]]
}
normalize_inside() { # $1: path; sets normalized and outside
  local input="$1" part result=""
  outside=0
  if [[ "$input" == /* ]]; then
    if [[ "$input" == "$target_phys" ]]; then
      normalized=""
      return 0
    fi
    [[ "$input" == "$target_phys"/* ]] || { normalized=""; outside=1; return 0; }
    input="${input#"$target_phys"/}"
  fi
  while [[ -n "$input" ]]; do
    if [[ "$input" == */* ]]; then part="${input%%/*}"; input="${input#*/}"
    else part="$input"; input=""
    fi
    case "$part" in
      ''|.) ;;
      ..)
        [[ -n "$result" ]] || { normalized=""; outside=1; return 0; }
        if [[ "$result" == */* ]]; then result="${result%/*}"; else result=""; fi
        ;;
      *) result="${result:+$result/}$part" ;;
    esac
  done
  normalized="$result"
}
target_crosses_unsafe_before_parent() { # $1: link's parent, $2: raw link target
  local scan="$1" input="$2" part problem=""
  parent_problem_reason=""
  if [[ "$input" == /* ]]; then
    [[ "$input" == "$target_phys"/* ]] || return 1
    input="${input#"$target_phys"/}"
    scan=""
  fi
  while [[ -n "$input" ]]; do
    if [[ "$input" == */* ]]; then part="${input%%/*}"; input="${input#*/}"
    else part="$input"; input=""
    fi
    case "$part" in
      ''|.) ;;
      ..)
        if [[ -n "$problem" ]]; then
          parent_problem_reason="$problem"
          return 0
        fi
        if [[ "$scan" == */* ]]; then scan="${scan%/*}"; else scan=""; fi
        ;;
      *)
        scan="${scan:+$scan/}$part"
        if [[ -L "$TARGET/$scan" ]]; then
          problem="symlink target crosses another symlink before parent traversal"
        elif [[ ! -d "$TARGET/$scan" ]] && ! directory_planned "$scan" \
            && [[ -z "$problem" ]]; then
          if [[ -e "$TARGET/$scan" ]]; then
            problem="symlink target crosses a non-directory before parent traversal"
          else
            problem="symlink target crosses a missing directory before parent traversal"
          fi
        fi
        ;;
    esac
  done
  return 1
}
locate() { # $1: path relative to TARGET; sets located, left empty when unjudged,
           # and appends each symlink it walks through to links
  local walked="" rest="$1" target base target_path next physical link_missing=0
  local link_hops="${3:-0}"
  if [[ "${2:-0}" == 0 ]]; then
    locate_seen=$'\n'
    locate_problem_path=""
    locate_problem_reason=""
    missing_links=()
  fi
  located=""
  if [[ "$locate_seen" == *$'\n'"$1"$'\n'* ]]; then
    locate_problem_path="$1"
    locate_problem_reason="contains a symlink cycle"
    return 0
  fi
  locate_seen+="$1"$'\n'
  while [[ "$rest" == */* ]]; do
    walked="${walked:+$walked/}${rest%%/*}"
    rest="${rest#*/}"
    [[ "$plain_dirs" == *$'\n'"$walked"$'\n'* ]] && continue
    if [[ -L "$TARGET/$walked" ]]; then
      link_hops=$((link_hops + 1))
      if (( link_hops > 32 )); then
        locate_problem_path="$walked"
        locate_problem_reason="exceeds symlink traversal limit"
        return 0
      fi
      links+=("$walked")
      link_missing=0
      if [[ ! -d "$TARGET/$walked" ]]; then
        if [[ -e "$TARGET/$walked" ]]; then
          locate_problem_path="$walked"
          locate_problem_reason="symlink target is not a directory"
          return 0
        fi
        link_missing=1
      fi
      if [[ "$walked" == .sinan ]] && (( ! link_missing )); then
        physical="$(cd -P "$TARGET/$walked" && pwd -P)"
        if [[ "$physical" == "$target_phys" ]]; then
          locate_problem_path=.sinan
          locate_problem_reason="resolves to the repository root"
          return 0
        fi
        if [[ "$physical" == "$target_phys/.git" || "$physical" == "$target_phys/.git"/* ]]; then
          locate_problem_path=.sinan
          locate_problem_reason="resolves inside .git/"
          return 0
        fi
      fi
      target="$(readlink "$TARGET/$walked")" || return 0
      if [[ "$walked" == */* ]]; then base="${walked%/*}"; else base=""; fi
      if target_crosses_unsafe_before_parent "$base" "$target"; then
        locate_problem_path="$walked"
        locate_problem_reason="$parent_problem_reason"
        return 0
      fi
      if [[ "$target" == /* ]]; then target_path="$target"
      else target_path="${base:+$base/}$target"
      fi
      normalize_inside "$target_path"
      if (( outside )); then
        if (( link_missing )); then
          locate_problem_path="$walked"
          locate_problem_reason="symlink target is missing"
        elif physical="$(cd -P "$TARGET/$walked" 2>/dev/null && pwd -P)" \
            && [[ "$physical" == "$target_phys" || "$physical" == "$target_phys"/* ]]; then
          locate_problem_path="$walked"
          locate_problem_reason="symlink leaves and re-enters repository"
        fi
        return 0
      fi
      target_path="$normalized"
      (( link_missing )) && missing_links+=("$walked" "$target_path")
      normalize_inside "${target_path:+$target_path/}$rest"
      (( outside )) && return 0
      next="$normalized"
      locate "$next" 1 "$link_hops"
      return 0
    fi
    if is_gitlink "$walked"; then
      if [[ ! -d "$TARGET/$walked" ]]; then
        locate_problem_path="$walked"
        locate_problem_reason="gitlink directory is absent"
      fi
      return 0
    fi
    plain_dirs+="$walked"$'\n'
  done
  located="$1"
}

layout_conflicts=()
layout_seen=$'\n'
required_links=()   # displayed destination, then each symlink needed to reach it
add_layout_conflict() { # $1: named path, $2: reason
  [[ "$layout_seen" == *$'\n'"$1"$'\n'* ]] && return 0
  layout_seen+="$1"$'\n'
  layout_conflicts+=("$(printf '%-48s (%s)' "$1" "$2")")
}
resolve_planned_dir() { # $1: normalized path; sets resolved_planned
  local candidate="$1" matched from to suffix i steps=0
  while (( steps <= ${#ready_aliases[@]} / 2 )); do
    if directory_planned "$candidate"; then
      resolved_planned="$candidate"
      return 0
    fi
    matched=0
    for (( i = 0; i < ${#ready_aliases[@]}; i += 2 )); do
      from="${ready_aliases[i]}"
      to="${ready_aliases[i + 1]}"
      if [[ "$candidate" == "$from" ]]; then suffix=""
      elif [[ "$candidate" == "$from"/* ]]; then suffix="${candidate#"$from"/}"
      else continue
      fi
      normalize_inside "${to:+$to/}$suffix"
      (( outside )) && return 1
      candidate="$normalized"
      matched=1
      break
    done
    (( matched )) || return 1
    steps=$((steps + 1))
  done
  return 1
}
remember_parent_dirs() { # $1: path made usable by this plan entry
  local input="$1" part prefix=""
  [[ "$input" == */* ]] || return 0
  input="${input%/*}"
  while [[ -n "$input" ]]; do
    if [[ "$input" == */* ]]; then part="${input%%/*}"; input="${input#*/}"
    else part="$input"; input=""
    fi
    prefix="${prefix:+$prefix/}$part"
    [[ "$planned_dirs" == *$'\n'"$prefix"$'\n'* ]] || planned_dirs+="$prefix"$'\n'
  done
}
validate_layout() { # $1: displayed path written by the installer
  local display="$1" destination="$TARGET/$1" link target i
  layout_ok=1
  if [[ -L "$destination" && ! -e "$destination" ]]; then
    add_layout_conflict "$display" "destination is a dangling symlink"
    layout_ok=0
  fi
  links=()
  locate "$display"
  for link in ${links[@]+"${links[@]}"}; do
    required_links+=("$display" "$link")
  done
  if [[ -n "$locate_problem_path" ]]; then
    add_layout_conflict "$locate_problem_path" "$locate_problem_reason"
    layout_ok=0
  fi
  ready_aliases=()
  for (( i = ${#missing_links[@]} - 2; i >= 0; i -= 2 )); do
    link="${missing_links[i]}"
    target="${missing_links[i + 1]}"
    if [[ "$link" == .sinan ]]; then
      add_layout_conflict "$link" "symlink target is missing"
      layout_ok=0
    elif resolve_planned_dir "$target"; then
      ready_aliases+=("$link" "$resolved_planned")
    else
      add_layout_conflict "$link" "symlink target is missing"
      layout_ok=0
    fi
  done
}
for entry in "${plan[@]}"; do
  IFS=$'\t' read -r source_file destination display <<< "$entry"
  validate_layout "$display"
  if (( layout_ok )); then
    remember_parent_dirs "$display"
    [[ -z "$located" ]] || remember_parent_dirs "$located"
  fi
done
validate_layout .sinan/version
(( layout_ok )) && remember_parent_dirs .sinan/version
validate_layout .sinan/bindings.md

conflicts=()
creates=()   # every path the install would create, for one check-ignore batch
for entry in "${plan[@]}"; do
  IFS=$'\t' read -r source_file destination display <<< "$entry"
  [[ -e "$destination" ]] || { creates+=("$display"); continue; }
  [[ -f "$destination" ]] || continue
  cmp -s "$source_file" "$destination" && continue
  links=()
  locate "$display"
  [[ -n "$located" ]] || continue        # external/gitlink path, or a layout conflict recorded above
  state="$(git_literal -C "$TARGET" status --porcelain --ignored -uall -- "$located")"
  [[ -z "$state" ]] && continue          # tracked, unmodified: git has it
  case "${state:0:2}" in
    '??') why=untracked ;;
    '!!') why=ignored ;;
    *)    why=modified ;;
  esac
  conflicts+=("$(printf '%-48s (%s)' "$display" "$why")")
done
[[ -e "$TARGET/.sinan/version" ]] || creates+=(.sinan/version)
[[ -e "$TARGET/.sinan/bindings.md" ]] || creates+=(.sinan/bindings.md)

# check-ignore's index filtering treats bracket characters as pathspec globs,
# while a leading colon starts pathspec magic. Prefixing paths with ./ avoids
# magic, and --no-index removes the index filter; exact index entries are
# omitted explicitly so a tracked symlink remains eligible to carry files.
# This leaves check-ignore to judge each supplied pathname literally against
# every ignore source Git honours, including a rule on a parent directory
# that does not exist yet. -n prints one record per path, in order, so each
# maps back to the destination it was judged for; -v also prints a path whose
# last match is a negated (!) pattern — Git sees that path, so it is skipped.
# A destination is listed once, by the first ignored path it was judged by:
# its outermost ignored symlink, else where it lands.
ignored=()
stamp_rule=""
check_failed=0
checked=()   # destination, a path it is judged by, and whether that is a link
for (( i = 0; i < ${#required_links[@]}; i += 2 )); do
  display="${required_links[i]}"
  link="${required_links[i + 1]}"
  is_index_entry "$link" || checked+=("$display" "$link" link)
done
for display in ${creates[@]+"${creates[@]}"}; do
  links=()
  locate "$display"
  [[ -z "$located" ]] || is_index_entry "$located" \
    || checked+=("$display" "$located" path)
done
if (( ${#checked[@]} > 0 )); then
  ci_status=0
  for (( i = 1; i < ${#checked[@]}; i += 3 )); do printf './%s\0' "${checked[i]}"; done \
    | git -C "$TARGET" check-ignore -v -n -z --no-index --stdin \
        >"$PROJECTED/.ignored" 2>"$PROJECTED/.ignored.log" \
    || ci_status=$?
  (( ci_status > 1 )) && check_failed=1   # 1 is "nothing ignored"; above it, git failed
fi
if (( ${#checked[@]} > 0 && ! check_failed )); then
  i=0
  listed=$'\n'
  while IFS= read -r -d '' rule_source && IFS= read -r -d '' rule_line \
      && IFS= read -r -d '' rule_pattern && IFS= read -r -d '' reported_path; do
    display="${checked[i]}"
    path="${checked[i + 1]}"
    kind="${checked[i + 2]}"
    i=$((i + 3))
    [[ -z "$rule_pattern" || "$rule_pattern" == '!'* ]] && continue
    rule="$rule_source:$rule_line:$rule_pattern"
    if [[ "$display" == .sinan/version ]]; then stamp_rule="$rule"; continue; fi
    [[ "$listed" == *$'\n'"$display"$'\n'* ]] && continue
    listed+="$display"$'\n'
    if [[ "$kind" == link ]]; then shown="$display via symlink $path"
    elif [[ "$path" != "$display" ]]; then shown="$display -> $path"
    else shown="$display"
    fi
    ignored+=("$(printf '%-48s (ignored by %s)' "$shown" "$rule")")
  done < "$PROJECTED/.ignored"
fi
if (( ${#conflicts[@]} > 0 )); then
  echo "error: your local changes to the following files would be overwritten by install:" >&2
  printf '        %s\n' "${conflicts[@]}" >&2
  echo "Commit, stash, or remove them before installing. Tracked, unmodified files are" >&2
  echo "overwritten freely — git keeps their previous content." >&2
fi
if (( ${#ignored[@]} > 0 )); then
  echo "error: install would write through paths git ignores — a plain \`git add\` leaves" >&2
  echo "those paths out, so the commit would not carry the install to other worktrees:" >&2
  printf '        %s\n' "${ignored[@]}" >&2
  echo "Each listed path is meant to be committed: remove or narrow those rules, then" >&2
  echo "re-run. \`git check-ignore -v <path>\` names each rule, given the last path on" >&2
  echo "its line before the parenthesis." >&2
fi
if (( ${#layout_conflicts[@]} > 0 )); then
  echo "error: install cannot safely write through this repository layout:" >&2
  printf '        %s\n' "${layout_conflicts[@]}" >&2
fi
if (( check_failed )); then
  echo "error: git check-ignore failed, so ignored destinations cannot be ruled out:" >&2
  sed 's/^/        /' "$PROJECTED/.ignored.log" >&2
fi
if (( ${#conflicts[@]} + ${#ignored[@]} + ${#layout_conflicts[@]} + check_failed > 0 )); then
  echo "Nothing was written." >&2
  (( check_failed )) && exit 2
  exit 1
fi
[[ -z "$stamp_rule" ]] \
  || echo "  .sinan/version is ignored ($stamp_rule); it is regenerable, so it is written anyway"

# Write the plan.
for entry in "${plan[@]}"; do
  IFS=$'\t' read -r source_file destination display <<< "$entry"
  mkdir -p "$(dirname "$destination")"
  if [[ -f "$destination" ]] && ! cmp -s "$source_file" "$destination"; then
    echo "  updated $display"
  fi
  cp "$source_file" "$destination"
done
for script in "${SCRIPTS[@]}"; do
  chmod +x "$TARGET/.sinan/bin/$script"
done
echo "installed $n_skills skill(s) to .claude/skills/ and .agents/skills/"
echo "installed $n_claude_agents Claude agent(s), $n_codex_agents Codex agent(s), and $n_agy_agents Antigravity agent(s)"
echo "installed ${#SCRIPTS[@]} script(s) to .sinan/bin/ (${SCRIPTS[*]})"

# 4. Version stamp and bindings seed -----------------------------------------
# .sinan/ is sinan's own state inside the host repo: this stamp, and the
# bindings in .sinan/bindings.md. The installer seeds the bindings file when
# it is absent — headings only, no binding lines, so every skill still
# discovers or asks exactly as it would with no file — and never overwrites
# one that exists: its contents belong to sinan-setup and the host.
#
# The installer's write invariant, whole: every path it creates or modifies is
# under .claude/, .agents/, .codex/, or .sinan/, and it removes nothing
# outside those roots. A host's CLAUDE.md, AGENTS.md, .gitattributes,
# .gitignore, and bin/ are never touched. tests/portability.sh asserts it over
# the whole tree rather than by filename.
version="$(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)"
mkdir -p "$TARGET/.sinan"
printf '%s\n' "$version" > "$TARGET/.sinan/version"
echo "stamped .sinan/version = $version"
seed_bindings() {
  [[ -e "$TARGET/.sinan/bindings.md" ]] && { echo "kept existing .sinan/bindings.md"; return 0; }
  cat > "$TARGET/.sinan/bindings.md" <<'BINDINGS'
# sinan bindings

Seeded empty by install.sh. Run `/sinan-setup` to fill it in; hand edits are
welcome. A binding exists only as a line under the headings below — a missing
line means discover it (repository facts) or ask (sinan settings).

## Repository facts

## sinan settings
BINDINGS
  echo "seeded .sinan/bindings.md (empty — run /sinan-setup to fill it in)"
}
seed_bindings

echo
echo "Next: commit the installed files — they are invisible to worktrees until"
echo "      committed — then run /sinan-setup once in $TARGET to bind sinan to it"
echo "      (it fills in .sinan/bindings.md; your CLAUDE.md and AGENTS.md are never edited)."
