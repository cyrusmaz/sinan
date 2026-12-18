#!/usr/bin/env bash
# Offline contract tests for bin/sinan-todo: the tracker's mechanics, which used
# to be bash in skill prose and were a defect every time they were (see the
# script's own header). Each check below is one of those defects.

set -uo pipefail

# The fixtures and the script both run git: a developer's global config
# (commit.gpgsign, core.excludesFile naming .sinan/, core.hooksPath) would
# otherwise fail every commit or refuse every add for reasons unrelated to
# what any assertion names.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$TEMP_ROOT/sinan-todo.$$"
LT="$SRC/bin/sinan-todo"
pass=0; fail=0
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

ok()  { pass=$((pass+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${SINAN_FAIL_FAST:-}" ]] && exit 1; return 0; }

BODY='---
added: 2026-08-23
owner: tool
tags: bin, hygiene
---

**What.** Fix the thing.

**Done when.** `./run-tests.sh` exits 0.
'
CLOSED_BODY='---
added: 2026-08-23
owner: tool
tags: bin, hygiene
completed: 2026-08-23
by: abc1234
---

**What.** Fix the thing.

**Resolution.** Fixed it.
'
# A withdrawal is a closure that produced nothing, so it records `withdrawn:`
# and never `completed:` — the key is what keeps the two records distinct.
WITHDRAWN_BODY='---
added: 2026-08-23
owner: tool
tags: bin, hygiene
withdrawn: 2026-08-23
by: abc1234
---

**What.** Fix the thing.

**Resolution.** withdrawn — overtaken by an unrelated change.
'

# a fresh host repo, optionally carrying a .gitignore pattern
host() {
  local dir="$WORK/$1"; shift
  rm -rf "$dir"; mkdir -p "$dir"
  (
    cd "$dir"
    git init -q
    git config user.email sinan@example.invalid
    git config user.name  sinan-todo
    echo hi > README.txt
    [[ $# -gt 0 ]] && printf '%s\n' "$1" > .gitignore
    git add -A && git commit -qm init
  ) >/dev/null 2>&1
  printf '%s' "$dir"
}
# run sinan-todo inside a host; sets $out and $rc
lt() { local d="$1"; shift; out="$(cd "$d" && "$LT" "$@" 2>&1)"; rc=$?; }
# the date on an ID is add's to stamp, not the harness's to re-derive: a
# `date` captured at startup rolls over mid-run in a long mutation sweep and
# fails every assertion built on it. Read the ID back from add's own output.
add_id() { printf '%s\n' "$1" | sed -n 's/^id=//p'; }

mkdir -p "$WORK"

# --- add: the entry is written, tracked, and committed -----------------------
# The blocker: nothing in the prose ever added the file, so `git mv` had no
# source and worktrees (which branch from committed history) never saw it.
h="$(host add-basic)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 0 )) && ok "add succeeds on a clean host" || bad "add failed: $out"
id="$(add_id "$out")"; rel=".sinan/todo/$id.md"
[[ "$id" =~ ^[0-9]{8}-cache-key$ ]] \
  && ok "add stamps a dated ID onto the slug" || bad "add printed id '$id'"
[[ -f "$h/$rel" ]] && ok "add writes $rel" || bad "add wrote no entry file"
[[ "$out" == *"path=$rel"* ]] \
  && ok "add prints the id and the path" || bad "add printed: $out"
git -C "$h" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 \
  && ok "add tracks the entry" || bad "add left the entry untracked — git mv cannot move it"
[[ -z "$(git -C "$h" status --porcelain)" ]] \
  && ok "add commits the entry" || bad "add left the entry uncommitted — worktrees never see it"
[[ "$(printf '%s' "$BODY")" == "$(cat "$h/$rel")" ]] \
  && ok "add writes the body exactly as given" || bad "add altered the entry body"

# a commit scoped to the entry: unrelated staged work is not swept in
h="$(host add-scoped)"
echo other > "$h/other.txt"; git -C "$h" add other.txt
printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) >/dev/null 2>&1
[[ "$(git -C "$h" status --porcelain)" == "A  other.txt" ]] \
  && ok "add commits the entry alone, not whatever else was staged" \
  || bad "add swept unrelated staged work into its commit"

# --- add: refuses a tracker git will not hold --------------------------------
# The prose warned and filed anyway; and it probed the directory, so a pattern
# matching the entry file but not its directory never fired at all.
for pat in '.sinan/' '.sinan/todo/*.md' '*.md'; do
  h="$(host "ig-$(printf '%s' "$pat" | tr -c 'a-z' -)" "$pat")"
  out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
  (( rc == 1 )) && [[ "$out" == *"git ignores"* ]] \
    && ok "add refuses an ignored tracker ($pat)" \
    || bad "add filed into an ignored tracker ($pat): rc=$rc $out"
  [[ ! -e "$h/.sinan/todo" ]] \
    && ok "a refused add leaves nothing behind, not even the directory ($pat)" \
    || bad "add created .sinan/todo/ before refusing ($pat)"
done

# --- add: refuses to overwrite, in either direction --------------------------
h="$(host add-collide)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"already exists"* ]] \
  && ok "add refuses an open ID that already exists" \
  || bad "add overwrote an open entry: rc=$rc $out"
grep -q 'Fix the thing' "$h/.sinan/todo/$id.md" \
  && ok "the existing open entry is intact" || bad "add clobbered the existing entry"

h="$(host add-collide-closed)"
out="$(printf '%s' "$CLOSED_BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
(cd "$h" && "$LT" close "$id") >/dev/null 2>&1
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"already closed"* && "$out" == *"Pick a different slug"* ]] \
  && ok "add refuses an ID that is already closed, as a collision and not as a merge" \
  || bad "add manufactured an open-and-closed ID, or sent the caller to check: rc=$rc $out"

# an entry git holds whose worktree file is gone: `git add` would silently
# replace the indexed content, so add refuses rather than refiling over it
h="$(host add-tracked-deleted)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
rm "$h/.sinan/todo/$id.md"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"missing from the worktree"* ]] \
  && ok "add refuses an ID git still holds with no worktree file" \
  || bad "add refiled over an entry git holds: rc=$rc $out"

# --- add: the entry has to be usable later -----------------------------------
# Every fixture below carries a valid `tags:` line, and every assertion names
# the arm's own message. Both are load-bearing: `check_tags` runs immediately
# after `check_frontmatter` and refuses at the same rc 1, so a bare `rc == 1`
# on an untagged fixture is answered by whichever of the two still stands —
# including by `check_tags` alone, with the `check_frontmatter` call deleted
# from `cmd_add` outright. tests/mutation.sh pins each arm separately.
h="$(host add-shape)"
out="$(printf -- 'junk\ntags: bin, hygiene\n---\n\n**What.** X.\n' | (cd "$h" && "$LT" add a) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"must open with a --- frontmatter block"* ]] \
  && ok "add refuses an entry that does not open with frontmatter" \
  || bad "add accepted a body whose frontmatter does not open it: rc=$rc $out"
out="$(printf -- '---\ntags: bin, hygiene\n  nested: yes\n---\nx\n' | (cd "$h" && "$LT" add b) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"flat scalars only"* ]] \
  && ok "add refuses nested frontmatter — flat scalars keep it greppable" \
  || bad "add accepted nested frontmatter: rc=$rc $out"
out="$(printf -- '---\ntags: bin, hygiene\nowner: tool\n' | (cd "$h" && "$LT" add c) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"never closed by a --- line"* ]] \
  && ok "add refuses frontmatter that is never closed" \
  || bad "add accepted unterminated frontmatter: rc=$rc $out"
out="$(printf '' | (cd "$h" && "$LT" add d) 2>&1)"; rc=$?
(( rc == 2 )) && ok "add refuses an empty entry" || bad "add accepted an empty entry: rc=$rc"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add 20260101-thing) 2>&1)"; rc=$?
(( rc == 2 )) && ok "add refuses a slug carrying its own date" || bad "add accepted a date-prefixed slug"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add 'Bad Slug') 2>&1)"; rc=$?
(( rc == 2 )) && ok "add refuses a slug that is not a filename stem" || bad "add accepted 'Bad Slug'"

# --- add: the two index fields, which a field nothing writes never gains ------
# `tags:` is required, and from a closed set: a set that grows silently sorts
# nothing, which is the failure the field exists to fix. `priority:` is the
# user's call at the time they read the backlog, so an agent leaves it unset —
# every value is refused, not merely a raised one: an agent-written `3` is
# indistinguishable in the file from the user's own, and against an unranked
# backlog it sorts above every entry there (20260827-priority-and-tags-fields).
notags="$(printf '%s' "$BODY" | sed '/^tags:/d')"
out="$(printf '%s' "$notags" | (cd "$h" && "$LT" add e) 2>&1)"; rc=$?
# The set this refusal prints is one of two — the built-in default, or the
# host's own `Tags` binding — so it says which, as the other two refusals that
# print the set do. A reader sent to the wrong list edits a file that is not
# in force. This host declares none, so the default is the answer.
(( rc == 1 )) && [[ "$out" == *"no tags:"* && "$out" == *"built-in default"* ]] \
  && ok "add refuses an entry with no tags:, naming the set and where it came from" \
  || bad "add filed an untagged entry: rc=$rc $out"
badtag="$(printf '%s' "$BODY" | sed 's/^tags: .*/tags: bin, refactor/')"
out="$(printf '%s' "$badtag" | (cd "$h" && "$LT" add f) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"not a tracker tag"* && "$out" == *"hygiene"* ]] \
  && ok "add refuses a tag outside the set, and names the set" \
  || bad "add let the tag set grow silently: rc=$rc $out"
for p in 1 2 3; do
  raised="$(printf '%s' "$BODY" | sed "s/^tags: /priority: $p\ntags: /")"
  out="$(printf '%s' "$raised" | (cd "$h" && "$LT" add "g$p") 2>&1)"; rc=$?
  (( rc == 1 )) && [[ "$out" == *"an agent leaves priority: unset"* ]] \
    && ok "add refuses priority: $p — ranking is the user's call, not a run's" \
    || bad "an agent filed its own finding at priority $p: rc=$rc $out"
done
# and the entry an agent does file: the field simply absent
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add h) 2>&1)"; rc=$?
(( rc == 0 )) && ok "add accepts an entry that leaves priority: unset" \
  || bad "add refused an entry with no priority: rc=$rc $out"
# a refused add leaves nothing behind, here as everywhere else
[[ ! -e "$h/.sinan/todo/$(date +%Y%m%d)-e.md" ]] \
  && ok "an entry refused on its index fields is not written" \
  || bad "add wrote an entry it refused on its index fields"

# an ID is taken by any state, not only by open and closed
h="$(host add-collide-parked)"
mkdir -p "$h/.sinan/todo/parked"
printf '%s' "$BODY" > "$h/.sinan/todo/parked/$(date +%Y%m%d)-cache-key.md"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"already parked"* && "$out" == *"Pick a different slug"* ]] \
  && ok "add refuses an ID already parked, as a collision and not as a merge" \
  || bad "add manufactured an open-and-parked ID, or sent the caller to check: rc=$rc $out"

h="$(host add-collide-withdrawn)"
mkdir -p "$h/.sinan/todo/withdrawn"
printf '%s' "$WITHDRAWN_BODY" > "$h/.sinan/todo/withdrawn/$(date +%Y%m%d)-cache-key.md"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"already withdrawn"* && "$out" == *"Pick a different slug"* ]] \
  && ok "add refuses an ID already withdrawn, as a collision and not as a merge" \
  || bad "add manufactured an open-and-withdrawn ID, or sent the caller to check: rc=$rc $out"

# an ID already in two states is not a collision to pick another slug over: it
# is an unresolved merge, and filing a third copy over it is the defect the
# guard exists to prevent
h="$(host add-collide-multi)"
mkdir -p "$h/.sinan/todo/done" "$h/.sinan/todo/parked"
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/done/$(date +%Y%m%d)-cache-key.md"
printf '%s' "$BODY"        > "$h/.sinan/todo/parked/$(date +%Y%m%d)-cache-key.md"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"closed and parked at once"* && "$out" == *"sinan-todo check"* ]] \
  && ok "add refuses an ID already in two states, and names both" \
  || bad "add filed a third copy over an unresolved merge: rc=$rc $out"
[[ ! -e "$h/.sinan/todo/$(date +%Y%m%d)-cache-key.md" ]] \
  && ok "the add refused over an unresolved merge wrote nothing" \
  || bad "add wrote an open copy over an ID that was already in two states"

# --- resolve: the rule two skills used to state, and disagree about ----------
h="$(host resolve)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
lt "$h" resolve "$id"
(( rc == 0 )) && [[ "$out" == *"state=open"* ]] && ok "resolve reports an open entry" || bad "resolve on open: rc=$rc $out"
lt "$h" resolve "not an entry at all"
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] && ok "resolve reports free text" || bad "resolve on free text: rc=$rc $out"
# the script accepts its own output: add prints path=.sinan/todo/<id>.md,
# tab-completion produces the same, and none of these are a different name
for spelling in "$id.md" ".sinan/todo/$id.md" " $id " "TODO-$id"; do
  lt "$h" resolve "$spelling"
  (( rc == 0 )) && [[ "$out" == *"state=open"* ]] \
    && ok "resolve normalizes '$spelling' to the open entry" \
    || bad "'$spelling' resolved as: rc=$rc $out"
done
# an ID-shaped stem naming no entry is a typo, not a task — reclassifying it
# as free text is what started a run on a bare ID string
lt "$h" resolve "20260101-no-such-entry"
(( rc == 1 )) && [[ "$out" == *"names no entry"* ]] \
  && ok "resolve refuses an ID-shaped stem that names no entry" \
  || bad "a mistyped ID resolved as: rc=$rc $out"
# free text that merely contains a slash or digits stays free text
lt "$h" resolve "fix the a/b parsing in cache_key"
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "free text with a slash is still free text" || bad "free text with a slash: rc=$rc $out"
# a closed entry must not fall through to free text — that is what made
# sinan-run's gate 1 unreachable and started a run on the bare ID string.
# `state=` is printed above the case, and the multi-state arm exits 1 too, so
# each of these carries a conjunct only its own arm can print: without one,
# deleting the arm falls through to the multi-state arm and every assertion
# here still holds.
mkdir -p "$h/.sinan/todo/done"
mv "$h/.sinan/todo/$id.md" "$h/.sinan/todo/done/$id.md"
lt "$h" resolve "$id"
(( rc == 1 )) && [[ "$out" == *"state=closed"* && "$out" == *"a closed entry is not work"* ]] \
  && ok "resolve refuses a closed entry rather than calling it free text" \
  || bad "a closed entry resolved as: rc=$rc $out"
# a path reaching into done/ names the closed entry — refused as closed, and
# never adopted as open work (the pre-normalization hole reported free text)
for spelling in "done/$id" ".sinan/todo/done/$id.md"; do
  lt "$h" resolve "$spelling"
  (( rc == 1 )) && [[ "$out" == *"state=closed"* && "$out" == *"a closed entry is not work"* ]] \
    && ok "resolve refuses '$spelling' as the closed entry" \
    || bad "'$spelling' resolved as: rc=$rc $out"
done
# open and closed at once is an unresolved merge, not work. The state is the
# list of states the ID is in, so the answer names both rather than a token
# ("both") that could only ever describe one of the six pairs.
printf '%s' "$BODY" > "$h/.sinan/todo/$id.md"
lt "$h" resolve "$id"
(( rc == 1 )) && [[ "$out" == *"state=open closed"* ]] \
  && ok "resolve refuses an ID that is open and closed at once" || bad "resolve on both: rc=$rc $out"

# --- resolve: a name that is not an ID ---------------------------------------
# The ID-shaped guard above closes one spelling of the door. An entry's bare
# slug, and any hyphenated piece of one, are the others: they carry no date,
# so they fell through to free text and sinan-run ran a loop whose acceptance
# contract was that string rather than the entry's Done when
# (20260824-resolve-bare-slug-door).
h="$(host resolve-names)"
mkdir -p "$h/.sinan/todo/done" "$h/.sinan/todo/parked" "$h/.sinan/todo/withdrawn"
printf '%s' "$BODY"           > "$h/.sinan/todo/20260801-cache-key-parsing.md"
printf '%s' "$BODY"           > "$h/.sinan/todo/20260801-scheduler.md"
printf '%s' "$CLOSED_BODY"    > "$h/.sinan/todo/done/20260801-shipped-thing.md"
printf '%s' "$BODY"           > "$h/.sinan/todo/parked/20260801-parked-thing.md"
printf '%s' "$WITHDRAWN_BODY" > "$h/.sinan/todo/withdrawn/20260801-dropped-thing.md"
# one ID filed in two states at once: `check`'s defect, not two candidates
printf '%s' "$BODY"           > "$h/.sinan/todo/20260801-two-state-thing.md"
printf '%s' "$CLOSED_BODY"    > "$h/.sinan/todo/done/20260801-two-state-thing.md"
# a file in a state directory whose stem is not ID-shaped: not a candidate
printf '%s' "$BODY"           > "$h/.sinan/todo/TODO-legacy-entry.md"
# one candidate's ID a prefix of another's: the dedup keys on whole IDs
printf '%s' "$BODY"           > "$h/.sinan/todo/20260801-alpha-key-two.md"
printf '%s' "$CLOSED_BODY"    > "$h/.sinan/todo/done/20260801-alpha-key.md"
# an open entry whose ID a longer entry's slug carries inside it
printf '%s' "$BODY"           > "$h/.sinan/todo/20260801-foo.md"
printf '%s' "$BODY"           > "$h/.sinan/todo/20260901-20260801-foo-bar.md"
# hand-filed stems the other two bounds exclude: one carrying whitespace, and
# a directory whose name ends in `.md`
printf '%s' "$BODY"           > "$h/.sinan/todo/20260801-two words.md"
mkdir -p "$h/.sinan/todo/20260801-a-directory.md"
# Both arms exit 1 and both name the ID. So the one-match assertion checks the
# re-invocation only that arm prints: without that conjunct, deleting the arm
# leaves the several-match arm refusing as "part of 1 IDs" and the assertion
# holding (mutation 215). The several-match arm needs no such conjunct —
# deleting it drops the ambiguous token out of the guard to rc 0 (mutation
# 216) — but the second ID it lists is what its assertion is about.
lt "$h" resolve cache-key-parsing
(( rc == 1 )) && [[ "$out" == *"sinan-todo resolve 20260801-cache-key-parsing"* ]] \
  && ok "resolve refuses an entry's bare slug, naming the full ID" \
  || bad "a bare slug resolved as: rc=$rc $out"
# a hyphenated piece of one — the spelling the second sighting was invoked
# with, and which the orchestrator then adopted as the entry by hand
lt "$h" resolve ache-key-pars
(( rc == 1 )) && [[ "$out" == *"sinan-todo resolve 20260801-cache-key-parsing"* ]] \
  && ok "resolve refuses a hyphenated substring of one filed slug, naming the full ID" \
  || bad "a slug substring resolved as: rc=$rc $out"
# every state, not the open set alone: a closed, parked or withdrawn entry's
# bare slug names a filed entry just as an open one's does
for slug in shipped-thing parked-thing dropped-thing; do
  lt "$h" resolve "$slug"
  (( rc == 1 )) && [[ "$out" == *"sinan-todo resolve 20260801-$slug"* ]] \
    && ok "resolve refuses the bare slug of the $slug entry" \
    || bad "'$slug' resolved as: rc=$rc $out"
done
# a token several filed slugs carry is refused listing them, never resolved to
# whichever one the caller probably meant: adoption is the same silent door
lt "$h" resolve d-thing
(( rc == 1 )) && [[ "$out" == *"20260801-shipped-thing"* && "$out" == *"20260801-dropped-thing"* ]] \
  && ok "resolve refuses a token that names several entries, listing them" \
  || bad "an ambiguous slug token resolved as: rc=$rc $out"
# One ID filed in two states at once is one candidate: without the guard's
# dedup, it is listed twice as "part of 2 IDs" and the re-invocation the
# one-match arm owes is dropped (mutation 217).
lt "$h" resolve two-state-thing
(( rc == 1 )) && [[ "$out" == *"sinan-todo resolve 20260801-two-state-thing"* ]] \
  && ok "resolve counts an ID filed in two states at once as one candidate" \
  || bad "a double-filed slug resolved as: rc=$rc $out"
# A slug of one word names a filed entry too, so an exact match is refused
# whether or not it carries a hyphen; only the substring arm requires one.
lt "$h" resolve scheduler
(( rc == 1 )) && [[ "$out" == *"sinan-todo resolve 20260801-scheduler"* ]] \
  && ok "resolve refuses a one-word slug that names a filed entry" \
  || bad "a one-word slug resolved as: rc=$rc $out"
# The condition stays tight, because real free text is prose. A token with no
# hyphen is a word, and words are what free text is made of: one is matched as
# a whole slug and never inside one.
lt "$h" resolve cache
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "a hyphen-free word that appears in a slug is still free text" \
  || bad "'cache' resolved as: rc=$rc $out"
# and the match is against the slug, not the whole ID: a token spanning the
# date half names no entry
lt "$h" resolve 801-cache-key
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "a token spanning the ID's date half is still free text" \
  || bad "'801-cache-key' resolved as: rc=$rc $out"
lt "$h" resolve some-free-text
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "a hyphenated token no filed slug carries is still free text" \
  || bad "'some-free-text' resolved as: rc=$rc $out"
# and only an ID-shaped stem is a candidate here: naming any other file back
# at the caller is advice that reproduces the caller's own input
lt "$h" resolve TODO-legacy-entry
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "a non-ID-shaped file in a state directory is not a candidate" \
  || bad "'TODO-legacy-entry' resolved as: rc=$rc $out"
# The dedup frames each ID with newlines because it keys on whole IDs: one
# candidate whose ID is a prefix of another's is a second candidate, and both
# are listed. Compare the bare substring, and the longer ID absorbs the
# shorter — `alpha-key` is then named as the one entry it is part of.
lt "$h" resolve alpha-key
(( rc == 1 )) && [[ "$out" == *"2 IDs: 20260801-alpha-key-two 20260801-alpha-key"* ]] \
  && ok "resolve lists both when one candidate's ID is a prefix of another's" \
  || bad "a prefix-related pair resolved as: rc=$rc $out"
# The guard's own three bounds, each asserted where dropping it changes an
# answer. It runs on free text only: an ID that names an open entry resolves
# to that entry, not to the longer ID whose slug carries it.
lt "$h" resolve 20260801-foo
(( rc == 0 )) && [[ "$out" == *"state=open"* ]] \
  && ok "an ID naming an open entry is not refused as part of a longer ID" \
  || bad "'20260801-foo' resolved as: rc=$rc $out"
# on whitespace-free arguments only: prose stays prose, whatever a hand-filed
# stem happens to be called
lt "$h" resolve 'two words'
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "an argument carrying whitespace is still free text" \
  || bad "'two words' resolved as: rc=$rc $out"
# and on files only: a directory whose name ends in `.md` is not an entry
lt "$h" resolve a-directory
(( rc == 0 )) && [[ "$out" == *"state=free-text"* ]] \
  && ok "a directory named like an entry file is not a candidate" \
  || bad "'a-directory' resolved as: rc=$rc $out"

# parked/ and withdrawn/ are real states with entries filed in them: an ID that
# sits in one is filed and tracked, and calling it a mistyped ID is a false
# statement about it (20260824-tracker-parked-and-withdrawn-states).
h="$(host resolve-states)"
mkdir -p "$h/.sinan/todo/parked" "$h/.sinan/todo/withdrawn"
printf '%s' "$BODY" > "$h/.sinan/todo/parked/20260801-proposal.md"
printf '%s' "$WITHDRAWN_BODY" > "$h/.sinan/todo/withdrawn/20260801-dropped.md"
lt "$h" resolve 20260801-proposal
# the parked arm's recovery pointer is what it exists to hand back: an agent
# that resolves a parked ID has to be told how to promote it
(( rc == 1 )) && [[ "$out" == *"state=parked"* && "$out" == *"path=.sinan/todo/parked/20260801-proposal.md"* ]] \
  && [[ "$out" != *"mistyped ID"* ]] \
  && [[ "$out" == *"sinan-todo promote 20260801-proposal"* ]] \
  && ok "resolve names a parked entry's state, and points at promote" \
  || bad "resolve on a parked entry: rc=$rc $out"
lt "$h" resolve 20260801-dropped
(( rc == 1 )) && [[ "$out" == *"state=withdrawn"* && "$out" == *"path=.sinan/todo/withdrawn/20260801-dropped.md"* ]] \
  && [[ "$out" != *"mistyped ID"* ]] \
  && [[ "$out" == *"a closure that produced nothing"* ]] \
  && ok "resolve names a withdrawn entry's state rather than calling it a mistyped ID" \
  || bad "resolve on a withdrawn entry: rc=$rc $out"
# and it accepts its own printed path back, as it does for done/
for spelling in "parked/20260801-proposal" ".sinan/todo/parked/20260801-proposal.md"; do
  lt "$h" resolve "$spelling"
  (( rc == 1 )) && [[ "$out" == *"state=parked"* && "$out" == *"sinan-todo promote 20260801-proposal"* ]] \
    && ok "resolve normalizes '$spelling' to the parked entry" \
    || bad "'$spelling' resolved as: rc=$rc $out"
done
# withdrawn/ has the same two spellings, and its own strip in normalize. An
# unstripped `withdrawn/<id>` carries a `/`, which is free-text at exit 0 —
# what sinan-run's triage reads as "the user's statement is the task".
for spelling in "withdrawn/20260801-dropped" ".sinan/todo/withdrawn/20260801-dropped.md"; do
  lt "$h" resolve "$spelling"
  (( rc == 1 )) && [[ "$out" == *"state=withdrawn"* && "$out" == *"a closure that produced nothing"* ]] \
    && ok "resolve normalizes '$spelling' to the withdrawn entry" \
    || bad "'$spelling' resolved as: rc=$rc $out"
done
# an ID open and parked at once is the same double-state defect as open and
# closed, in another pair of directories
printf '%s' "$BODY" > "$h/.sinan/todo/20260801-proposal.md"
lt "$h" resolve 20260801-proposal
(( rc == 1 )) && [[ "$out" == *"state=open parked"* ]] \
  && ok "resolve refuses an ID that is open and parked at once" \
  || bad "resolve on open+parked: rc=$rc $out"

# --- close -------------------------------------------------------------------
h="$(host close-untracked)"
mkdir -p "$h/.sinan/todo"
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/20260801-x.md"
lt "$h" close "20260801-x"
(( rc == 1 )) && [[ "$out" == *"not tracked"* ]] \
  && ok "close refuses an untracked entry rather than aborting in git mv" \
  || bad "close on an untracked entry: rc=$rc $out"

h="$(host close-unrecorded)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
lt "$h" close "$id"
(( rc == 1 )) && [[ "$out" == *"completed:/by: frontmatter"* ]] \
  && ok "close refuses an entry with no closure fields recorded on it" \
  || bad "close moved an entry that recorded no completion: rc=$rc $out"
# and with both keys recorded, the **Resolution.** line is still required on
# its own. The fixture above lacks all three, so a bare `rc == 1` on it is
# answered by the completed:/by: guard whatever the Resolution guard does —
# the same asymmetry withdraw's side of this pair does not have.
printf '%s' "$CLOSED_BODY" | sed '/^\*\*Resolution\.\*\*/d' > "$h/.sinan/todo/$id.md"
lt "$h" close "$id"
(( rc == 1 )) && [[ "$out" == *"no **Resolution.** line"* ]] \
  && ok "close refuses a recorded completion with no Resolution line" \
  || bad "close moved an entry that never recorded what was done: rc=$rc $out"

# closure fields parked in the body are not a closure: the frontmatter block
# is the index `head -n 8` shows, and the whole-file grep used to accept this
h="$(host close-bodyfields)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
printf '\ncompleted: 2026-08-23\nby: deadbee\n\n**Resolution.** done\n' >> "$h/.sinan/todo/$id.md"
lt "$h" close "$id"
(( rc == 1 )) && [[ "$out" == *"completed:/by: frontmatter"* ]] \
  && ok "close refuses closure fields recorded in the body, not the frontmatter" \
  || bad "close accepted body-parked closure fields: rc=$rc $out"

# a staged version matching neither HEAD nor the worktree would be silently
# dropped by the pathspec commit — close must refuse rather than eat it
h="$(host close-staged)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"; rel=".sinan/todo/$id.md"
printf '%s' "$CLOSED_BODY" > "$h/$rel"
git -C "$h" add -- "$rel"
{ printf '%s' "$CLOSED_BODY"; printf '\nextra evidence the staged copy lacks\n'; } > "$h/$rel"
lt "$h" close "$id"
(( rc == 1 )) && [[ "$out" == *"staged"* ]] \
  && ok "close refuses a staged version that matches neither HEAD nor the worktree" \
  || bad "close would have dropped the staged copy: rc=$rc $out"

# the closed copy can sit in git's index with its worktree file missing (a bad
# hand-merge of the both-open-and-closed state): state_of reads that as merely
# open, and an unguarded close would commit the open stub over the closed
# copy's Resolution
h="$(host close-dst-tracked)"
out="$(printf '%s' "$CLOSED_BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
(cd "$h" && "$LT" close "$id") >/dev/null 2>&1
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/$id.md"       # the clean merge
git -C "$h" add -- ".sinan/todo/$id.md"
git -C "$h" commit -qm merge -- ".sinan/todo/$id.md"
rm "$h/.sinan/todo/done/$id.md"                            # the bad hand-merge
lt "$h" close "$id"
(( rc == 1 )) && [[ "$out" == *"already closed"* ]] \
  && ok "close refuses to overwrite a tracked closed copy missing from the worktree" \
  || bad "close overwrote the closed copy's Resolution: rc=$rc $out"

h="$(host close-ok)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/$id.md"
echo other > "$h/other.txt"; git -C "$h" add other.txt
# done/ is created by close itself: git does not track an empty directory, so a
# fresh clone never has one and nothing else creates it — which is what aborted
# the first close in every repository
[[ ! -d "$h/.sinan/todo/done" ]] \
  && ok "nothing creates done/ before the first close" \
  || bad "done/ existed already — the close below would prove nothing"
lt "$h" close "$id"
(( rc == 0 )) && ok "close succeeds on a tracked, recorded entry" || bad "close failed: $out"
[[ -f "$h/.sinan/todo/done/$id.md" && ! -e "$h/.sinan/todo/$id.md" ]] \
  && ok "close moves the entry into done/, creating it if needed" || bad "close did not move the entry"
[[ "$(git -C "$h" status --porcelain)" == "A  other.txt" ]] \
  && ok "close commits the move alone" || bad "close swept unrelated staged work in, or left the move uncommitted"
git -C "$h" log -1 --format=%s | grep -q "close $id" \
  && ok "close names the entry in its commit message" || bad "close commit message does not name the entry"
lt "$h" close "$id"
(( rc == 1 )) && ok "close refuses an already-closed entry" || bad "close ran twice on one entry"
# an ID in no state at all is `no entry <id>`, not the "$id is <state> at ...,
# not open" the arm below it prints for a real state: without the conjunct,
# deleting the free-text arm passes this assertion unchanged
lt "$h" close "20260801-nothing"
(( rc == 1 )) && [[ "$out" == *"no entry 20260801-nothing"* ]] \
  && ok "close refuses an ID that names no entry" \
  || bad "close accepted an unknown ID, or misnamed it: rc=$rc $out"

# --- withdraw: a closure that produced nothing ---------------------------------
# The skills and the tree used to disagree: sinan-todo-close documented a
# withdrawn entry moving into done/ with a Resolution line, while
# .sinan/todo/withdrawn/ held one. Settled as a state of its own — a closure
# that produced nothing is a different record from a completion, and one
# directory for both loses the distinction permanently (design decision 15).
h="$(host withdraw-ok)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
lt "$h" withdraw "$id"
(( rc == 1 )) && [[ "$out" == *"withdrawn:/by: frontmatter"* ]] \
  && ok "withdraw refuses an entry with no withdrawal recorded on it" \
  || bad "withdraw moved an entry that recorded no withdrawal: rc=$rc $out"
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/$id.md"
lt "$h" withdraw "$id"
(( rc == 1 )) && [[ "$out" == *"carries completed:"* ]] \
  && ok "withdraw refuses completed: by name — a withdrawal is not a completion" \
  || bad "withdraw accepted an entry recorded as completed: rc=$rc $out"
# and both keys at once is still the completion key deciding it
{ printf '%s' "$WITHDRAWN_BODY" | sed 's/^withdrawn: /completed: /'
} > "$h/.sinan/todo/$id.md"
sed -i.bak 's/^completed: \(.*\)$/completed: \1\nwithdrawn: \1/' "$h/.sinan/todo/$id.md"
rm -f "$h/.sinan/todo/$id.md.bak"
lt "$h" withdraw "$id"
(( rc == 1 )) && [[ "$out" == *"carries completed:"* ]] \
  && ok "withdraw refuses an entry carrying completed: even beside withdrawn:" \
  || bad "withdraw filed a completion as a withdrawal: rc=$rc $out"
printf '%s' "$WITHDRAWN_BODY" > "$h/.sinan/todo/$id.md"
sed -i.bak 's/^\*\*Resolution\.\*\* withdrawn — .*/**Resolution.** Fixed it./' "$h/.sinan/todo/$id.md"
rm -f "$h/.sinan/todo/$id.md.bak"
lt "$h" withdraw "$id"
(( rc == 1 )) && [[ "$out" == *"Resolution"* ]] \
  && ok "withdraw refuses a Resolution line that does not say what was withdrawn" \
  || bad "withdraw accepted a bare Resolution: rc=$rc $out"
printf '%s' "$WITHDRAWN_BODY" > "$h/.sinan/todo/$id.md"
echo other > "$h/other.txt"; git -C "$h" add other.txt
lt "$h" withdraw "$id"
(( rc == 0 )) && ok "withdraw succeeds on a tracked, recorded entry" || bad "withdraw failed: $out"
[[ -f "$h/.sinan/todo/withdrawn/$id.md" && ! -e "$h/.sinan/todo/$id.md" ]] \
  && ok "withdraw moves the entry into withdrawn/, creating it if needed" \
  || bad "withdraw did not move the entry"
[[ ! -e "$h/.sinan/todo/done/$id.md" ]] \
  && ok "a withdrawn entry is not recorded in done/ — it completed nothing" \
  || bad "withdraw filed the entry as a completion"
[[ "$(git -C "$h" status --porcelain)" == "A  other.txt" ]] \
  && ok "withdraw commits the move alone" || bad "withdraw swept unrelated staged work in, or left the move uncommitted"
lt "$h" withdraw "$id"
(( rc == 1 )) && ok "withdraw refuses an already-withdrawn entry" || bad "withdraw ran twice on one entry"
lt "$h" close "$id"
(( rc == 1 )) && [[ "$out" == *"withdrawn"* ]] \
  && ok "close names withdrawn as the entry's actual state rather than moving it" \
  || bad "close on a withdrawn entry: rc=$rc $out"

# --- promote: out of parked/, and what the destination requires ---------------
# A parked entry becomes open by moving up one level. The hand `git mv` is
# exactly what sinan-todo-close's "do not hand-move an entry, the checks are the
# point" warns against, so promotion carries move_entry's guards about git's
# view of the file. What it does not share with `close` is the destination
# check: `close` requires the closure fields, `promote` requires `tags:`, and
# neither requires the other's.
h="$(host promote-untracked)"
mkdir -p "$h/.sinan/todo/parked"
printf '%s' "$BODY" > "$h/.sinan/todo/parked/20260801-x.md"
lt "$h" promote "20260801-x"
(( rc == 1 )) && [[ "$out" == *"not tracked"* ]] \
  && ok "promote refuses an untracked entry rather than aborting in git mv" \
  || bad "promote on an untracked entry: rc=$rc $out"

h="$(host promote-ok)"
mkdir -p "$h/.sinan/todo/parked"
printf '%s' "$BODY" > "$h/.sinan/todo/parked/20260801-x.md"
( cd "$h" && git add -A && git commit -qm park ) >/dev/null 2>&1
lt "$h" promote "20260801-nothing"
(( rc == 1 )) && [[ "$out" == *"no entry 20260801-nothing"* ]] \
  && ok "promote refuses an ID that names no entry" \
  || bad "promote accepted an unknown ID, or misnamed it: rc=$rc $out"
lt "$h" list
[[ -z "$out" ]] && ok "a parked entry is not in the open backlog" || bad "list showed a parked entry: $out"
# a staged version matching neither HEAD nor the worktree is close's guard, and
# the same silent loss here
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/parked/20260801-x.md"
git -C "$h" add -- ".sinan/todo/parked/20260801-x.md"
{ printf '%s' "$CLOSED_BODY"; printf '\nextra evidence the staged copy lacks\n'; } > "$h/.sinan/todo/parked/20260801-x.md"
lt "$h" promote "20260801-x"
(( rc == 1 )) && [[ "$out" == *"staged"* ]] \
  && ok "promote refuses a staged version that matches neither HEAD nor the worktree" \
  || bad "promote would have dropped the staged copy: rc=$rc $out"
( cd "$h" && git checkout -q -- .sinan/todo && git reset -q ) >/dev/null 2>&1
# the open copy can sit in git's index with its worktree file missing: state_of
# reads that as merely parked, and an unguarded promote would commit the parked
# copy over whatever the open path already held
printf '%s' "$BODY" > "$h/.sinan/todo/20260801-x.md"
( cd "$h" && git add -A && git commit -qm "the clean merge" ) >/dev/null 2>&1
rm "$h/.sinan/todo/20260801-x.md"
lt "$h" promote "20260801-x"
(( rc == 1 )) && [[ "$out" == *"already open"* ]] \
  && ok "promote refuses to overwrite a tracked open copy missing from the worktree" \
  || bad "promote overwrote the open copy: rc=$rc $out"
( cd "$h" && git checkout -q -- .sinan/todo ) >/dev/null 2>&1
lt "$h" promote "20260801-x"
(( rc == 1 )) && [[ "$out" == *"open and parked"* ]] \
  && ok "promote refuses an ID that is open and parked at once" \
  || bad "promote on a double state: rc=$rc $out"
( cd "$h" && git rm -q -- .sinan/todo/20260801-x.md && git commit -qm "drop the open copy" ) >/dev/null 2>&1
# an entry arriving in the open set carries what the open set is indexed by:
# a promoted entry with no tags: breaks the invariant the moment it lands
sed -i.bak '/^tags:/d' "$h/.sinan/todo/parked/20260801-x.md"
rm -f "$h/.sinan/todo/parked/20260801-x.md.bak"
( cd "$h" && git commit -q -am "drop the tags" ) >/dev/null 2>&1
lt "$h" promote "20260801-x"
(( rc == 1 )) && [[ "$out" == *"no tags:"* ]] \
  && ok "promote refuses an entry with no tags: — the open set is indexed by them" \
  || bad "promote landed an untagged entry in the open set: rc=$rc $out"
( cd "$h" && git checkout -q HEAD~1 -- .sinan/todo/parked/20260801-x.md \
  && git commit -qm "restore the tags" ) >/dev/null 2>&1
lt "$h" promote "20260801-x"
(( rc == 0 )) && ok "promote succeeds on a tracked, tagged parked entry" || bad "promote failed: $out"
[[ -f "$h/.sinan/todo/20260801-x.md" && ! -e "$h/.sinan/todo/parked/20260801-x.md" ]] \
  && ok "promote moves the entry one level up, into the open set" || bad "promote did not move the entry"
[[ -z "$(git -C "$h" status --porcelain)" ]] \
  && ok "promote commits the move" || bad "promote left the move uncommitted"
lt "$h" list
[[ "$out" == "20260801-x	"* ]] && ok "a promoted entry is in the open backlog" \
  || bad "list after promote: $out"
lt "$h" promote "20260801-x"
(( rc == 1 )) && [[ "$out" == *"already open"* ]] \
  && ok "promote refuses an entry that is already open" || bad "promote ran twice: rc=$rc $out"

# The agent-priority guard is a guard on what an agent *files*, so it belongs
# to `add` and to no move: a parked proposal the user ranked `1` themselves is
# ranked by the person whose call it is, and refusing to promote it as an
# agent's mistake leaves them the hand-`git mv` promote exists to replace.
h="$(host promote-user-priority)"
mkdir -p "$h/.sinan/todo/parked"
printf -- '---\nowner: tool\npriority: 1\ntags: bin, hygiene\n---\n\n**What.** The user ranked this.\n' \
  > "$h/.sinan/todo/parked/20260801-ranked.md"
( cd "$h" && git add -A && git commit -qm park ) >/dev/null 2>&1
lt "$h" promote "20260801-ranked"
(( rc == 0 )) && [[ -f "$h/.sinan/todo/20260801-ranked.md" ]] \
  && ok "promote accepts a parked entry the user ranked themselves" \
  || bad "promote enforced the agent-priority guard against the user: rc=$rc $out"
# and the guard still holds where it belongs, on what an agent files
out="$(printf -- '---\nowner: tool\npriority: 1\ntags: bin, hygiene\n---\n\n**What.** X.\n' \
  | (cd "$h" && "$LT" add ranked-by-an-agent) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"an agent leaves priority: unset"* ]] \
  && ok "add still refuses a priority an agent set" \
  || bad "add accepted an agent-set priority: rc=$rc $out"

# --- check: the merge hazard one file per item does not remove ---------------
h="$(host check)"
lt "$h" check
(( rc == 0 )) && ok "check passes on a repo with no tracker at all" || bad "check failed with no tracker: $out"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
lt "$h" check
(( rc == 0 )) && ok "check passes when no ID is duplicated" || bad "check failed on a clean tracker: $out"
mkdir -p "$h/.sinan/todo/done"; cp "$h/.sinan/todo/$id.md" "$h/.sinan/todo/done/$id.md"
lt "$h" check
(( rc == 1 )) && [[ "$out" == *"$id"* ]] \
  && ok "check names an ID that is open and closed at once" || bad "check missed a duplicated ID: rc=$rc $out"
# and names the states in STATES order, which is what resolve prints and what
# the comment on that array promises. This pair is the one that tells the two
# orders apart: alphabetically `closed` precedes `open`.
[[ "$out" == *"$id open closed"* ]] \
  && ok "check names the states in STATES order, not alphabetically" \
  || bad "check reordered the states: $out"

# A revision asks about a commit instead of the working tree, which is the
# question a caller that has just landed a merge actually has: the branch it
# landed onto need not be the branch any checkout holds. The duplicate above
# is uncommitted, so the two answers differ right here.
lt "$h" check HEAD
(( rc == 0 )) \
  && ok "check <rev> ignores an uncommitted duplicate — a draft is nobody's unresolved merge" \
  || bad "check HEAD refused over an uncommitted copy: rc=$rc $out"
( cd "$h" && git add -A && git commit -qm "close it too" ) >/dev/null 2>&1
lt "$h" check HEAD
(( rc == 1 )) && [[ "$out" == *"$id"* ]] \
  && ok "check <rev> names an ID committed open and closed at once" \
  || bad "check HEAD missed a committed duplicate: rc=$rc $out"
# The commit before it carried the open copy alone: the revision is answered
# about, not merely accepted and then ignored in favour of the worktree — which
# still holds the pair.
lt "$h" check HEAD~1
(( rc == 0 )) \
  && ok "check <rev> answers about that revision, not the tree on disk" \
  || bad "check HEAD~1 read something other than HEAD~1: rc=$rc $out"
lt "$h" check HEAD~2
(( rc == 0 )) \
  && ok "check <rev> on a revision from before the tracker is an empty backlog" \
  || bad "check on a pre-tracker revision: rc=$rc $out"
# A ref that resolves to nothing must never read as a tracker holding nothing:
# that is one of the two ways this check could pass everything in silence.
lt "$h" check refs/heads/no-such-branch
(( rc == 2 )) && [[ "$out" == *"names no tree"* ]] \
  && ok "check refuses a revision that resolves to nothing" \
  || bad "check accepted an unresolvable revision: rc=$rc $out"
lt "$h" check HEAD extra
(( rc == 2 )) && ok "check takes at most one revision" || bad "check accepted two arguments: rc=$rc $out"

# The other way: a tracker directory git cannot read. The guard above peels
# $rev to the *root* tree and never touches .sinan/todo, so it passes this
# repository — `ls-tree`'s exit status is the only evidence left, and a
# process substitution discards it: an empty listing, an empty intersection,
# and a real pair goes by unseen. Repository corruption, a partial clone whose
# promisor is unreachable and a borrowed object store all produce it; deleting
# the tree object is the reproducible one.
h="$(host unreadable)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
mkdir -p "$h/.sinan/todo/done"; cp "$h/.sinan/todo/$id.md" "$h/.sinan/todo/done/$id.md"
( cd "$h" && git add -A && git commit -qm "the pair, committed" ) >/dev/null 2>&1
lt "$h" check HEAD
(( rc == 1 )) && [[ "$out" == *"$id"* ]] \
  && ok "the unreadable fixture starts from a pair check does see" \
  || bad "the fixture had no pair for the unreadable case to miss: rc=$rc $out"
# Two listings, two guards, and each has to be its own: done/ is a subtree, so
# deleting the *parent* tree fails both reads and either guard alone would
# satisfy the assertion below. Take done/ out first, while its parent is still
# readable — unguarded, that read is a silent pass, the stop printed and the
# exit saying 0, which sinan-land's step 7 captures with 2>&1 and swallows.
done_tree="$(cd "$h" && git rev-parse HEAD:.sinan/todo/done)"
rm -f "$h/.git/objects/${done_tree:0:2}/${done_tree:2}"
lt "$h" check HEAD
(( rc == 1 )) && [[ "$out" == *"could not list .sinan/todo/done in"* ]] \
  && ok "an unreadable done/ is a named stop of its own, not a pass" \
  || bad "check answered over a done/ listing it could not read: rc=$rc $out"
tree="$(cd "$h" && git rev-parse HEAD:.sinan/todo)"
rm -f "$h/.git/objects/${tree:0:2}/${tree:2}"
lt "$h" check HEAD
# and the stop is at the listing that failed: the open read's own guard ends
# this run, where an unguarded one would carry on into the closed listing and
# name that too. Both messages is that guard gone, at an exit that says 1
# either way.
(( rc == 1 )) && [[ "$out" == *"could not list .sinan/todo in"* ]] \
  && [[ "$out" != *".sinan/todo/done"* ]] \
  && ok "a tracker directory git cannot read is a named stop, not a pass" \
  || bad "check answered over a tracker directory it could not read: rc=$rc $out"

# --- check: every pair of states, not just open and closed --------------------
# `check` compared open against done/ alone, so an ID present in open *and*
# parked passed silently — the exact double-state defect check exists to catch,
# in a pair of directories it could not see
# (20260824-tracker-parked-and-withdrawn-states).
h="$(host check-states)"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
mkdir -p "$h/.sinan/todo/parked" "$h/.sinan/todo/withdrawn"
cp "$h/.sinan/todo/$id.md" "$h/.sinan/todo/parked/$id.md"
lt "$h" check
(( rc == 1 )) && [[ "$out" == *"$id"* && "$out" == *"open parked"* ]] \
  && ok "check names an ID that is open and parked at once, with both states" \
  || bad "check missed an open+parked pair: rc=$rc $out"
( cd "$h" && git add -A && git commit -qm "the pair, committed" ) >/dev/null 2>&1
lt "$h" check HEAD
(( rc == 1 )) && [[ "$out" == *"open parked"* ]] \
  && ok "check <rev> names an open+parked pair committed at that revision" \
  || bad "check HEAD missed a committed open+parked pair: rc=$rc $out"
( cd "$h" && git rm -q -- ".sinan/todo/parked/$id.md" \
  && git mv -- ".sinan/todo/$id.md" ".sinan/todo/withdrawn/$id.md" \
  && git commit -qm "withdrawn, alone" ) >/dev/null 2>&1
lt "$h" check
(( rc == 0 )) && ok "check passes on an ID that is only withdrawn" \
  || bad "check refused a lone withdrawn entry: rc=$rc $out"
cp "$h/.sinan/todo/withdrawn/$id.md" "$h/.sinan/todo/done/$id.md" 2>/dev/null \
  || { mkdir -p "$h/.sinan/todo/done"; cp "$h/.sinan/todo/withdrawn/$id.md" "$h/.sinan/todo/done/$id.md"; }
lt "$h" check
(( rc == 1 )) && [[ "$out" == *"closed withdrawn"* ]] \
  && ok "check names a pair that involves neither the open set nor a completion" \
  || bad "check missed a closed+withdrawn pair: rc=$rc $out"

# --- check: an ID is a filename stem, not a delimited field -------------------
# The aggregate that names each state beside its ID must key on the whole ID.
# Split on any byte a filename can hold, two different entries sharing a first
# field collapse into one key and check refuses a tracker with no defect — and
# sinan-land runs this last against the merged default, so a false refusal turns
# a completed landing into a failure. Both directions are asserted here,
# worktree and revision, and for two separators: a space, and the TAB an
# earlier fix used as the join character, which is why a space alone does not
# state the dimension.
h="$(host check-whitespace)"
mkdir -p "$h/.sinan/todo/done"
printf '%s' "$BODY" > "$h/.sinan/todo/20260101-a b.md"
printf '%s' "$BODY" > "$h/.sinan/todo/20260101-a c.md"
lt "$h" check
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "check passes on two different IDs that share a first word" \
  || bad "check invented a duplicate out of two whitespace IDs: rc=$rc $out"
( cd "$h" && git add -A && git commit -qm "two entries" ) >/dev/null 2>&1
lt "$h" check HEAD
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "check <rev> passes on two committed IDs that share a first word" \
  || bad "check HEAD invented a duplicate out of two whitespace IDs: rc=$rc $out"
# and the true positive keeps the whole ID and every state beside it
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/done/20260101-a b.md"
lt "$h" check
(( rc == 1 )) && [[ "$out" == *"20260101-a b open closed"* ]] \
  && ok "check names a whitespace ID in full, with each state beside it" \
  || bad "check truncated a whitespace ID or lost its states: rc=$rc $out"

# the same three claims with a TAB in the ID: a TAB is as legal in a filename
# as a space, so a join character an ID can also hold only relocates the bug
h="$(host check-tab)"
mkdir -p "$h/.sinan/todo/done"
printf '%s' "$BODY" > "$h/.sinan/todo/20260101-a"$'\t'"b.md"
printf '%s' "$BODY" > "$h/.sinan/todo/done/20260101-a"$'\t'"c.md"
lt "$h" check
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "check passes on two different TAB-bearing IDs sharing a first field" \
  || bad "check invented a duplicate out of two TAB IDs: rc=$rc $out"
( cd "$h" && git add -A && git commit -qm "two TAB entries" ) >/dev/null 2>&1
lt "$h" check HEAD
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "check <rev> passes on two committed TAB-bearing IDs" \
  || bad "check HEAD invented a duplicate out of two TAB IDs: rc=$rc $out"
printf '%s' "$CLOSED_BODY" > "$h/.sinan/todo/done/20260101-a"$'\t'"b.md"
lt "$h" check
(( rc == 1 )) && [[ "$out" == *"20260101-a"$'\t'"b open closed"* ]] \
  && ok "check names a TAB-bearing ID in full, with each state beside it" \
  || bad "check truncated a TAB ID or lost its states: rc=$rc $out"

# --- list: the backlog, newest first -----------------------------------------
h="$(host list)"
lt "$h" list
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "list on a repo with no tracker is an empty backlog, not an error" \
  || bad "list before the tracker exists: rc=$rc $out"
out="$(printf '%s' "$BODY" | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
# an older entry, filed by hand: list orders by the dated stem, not mtime
mkdir -p "$h/.sinan/todo"
printf -- '---\nowner: tool\ntags: docs, design\n---\n\n**What.** The older item.\n' > "$h/.sinan/todo/20200101-old-item.md"
lt "$h" list
[[ "$out" == "$id	"*$'\n'"20200101-old-item	The older item.	p-	docs, design" ]] \
  && ok "list prints open entries newest first, with each What line" \
  || bad "list printed: rc=$rc $out"
# the id and the What line stay the first two tab-separated columns: something
# already consumes them, so the index fields go after and never before
[[ "$(printf '%s\n' "$out" | head -1 | cut -f1,2)" == "$id	Fix the thing." ]] \
  && ok "list keeps <id><TAB><What> as its first two columns" \
  || bad "list changed the columns something already consumes: $out"
# a closed entry never appears in the backlog
(cd "$h" && git add -A && git commit -qm seed) >/dev/null 2>&1
sed -i.bak 's/^owner: tool$/owner: tool\ncompleted: 2026-08-23\nby: run/' "$h/.sinan/todo/20200101-old-item.md"
rm -f "$h/.sinan/todo/20200101-old-item.md.bak"
printf '\n**Resolution.** done\n' >> "$h/.sinan/todo/20200101-old-item.md"
(cd "$h" && git add -A && git commit -qm record) >/dev/null 2>&1
(cd "$h" && "$LT" close 20200101-old-item) >/dev/null 2>&1
lt "$h" list
[[ "$out" == "$id	"* && "$out" != *old-item* ]] \
  && ok "list never shows a closed entry" || bad "list after a close: rc=$rc $out"

# priority orders the backlog and tags filter it: the two fields the tracker
# had nothing to sort on before (20260827-priority-and-tags-fields). Three
# entries of three priorities plus one unset, filed newest-first so that the
# dated stem and the priority disagree — a listing that ignored priority would
# print them in exactly the opposite order.
h="$(host list-index)"
mkdir -p "$h/.sinan/todo"
seed_entry() {  # $1 id, $2 priority line or empty, $3 tags, $4 What
  { printf -- '---\nowner: tool\n'
    [[ -z "$2" ]] || printf 'priority: %s\n' "$2"
    printf 'tags: %s\n---\n\n**What.** %s\n' "$3" "$4"
  } > "$h/.sinan/todo/$1.md"
}
seed_entry 20260104-unset ""  'docs, design'   'The unranked one.'
seed_entry 20260103-three 3   'bin, hygiene'   'The lowest one.'
seed_entry 20260102-two   2   'tests, hygiene' 'The middle one.'
seed_entry 20260101-one   1   'skills, bug'    'The highest one.'
lt "$h" list
[[ "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" == "20260101-one 20260102-two 20260103-three 20260104-unset " ]] \
  && ok "list orders by priority, with an unset priority last" \
  || bad "list is not ordered by priority: $out"
[[ "$(printf '%s\n' "$out" | cut -f3 | tr '\n' ' ')" == "p1 p2 p3 p- " ]] \
  && ok "list shows each entry's priority, and shows an unset one as p-" \
  || bad "list did not show the priority column: $out"
[[ "$(printf '%s\n' "$out" | head -1 | cut -f4)" == "skills, bug" ]] \
  && ok "list shows each entry's tags" || bad "list did not show the tags column: $out"
# within one priority the recency the dated stem carries is what remains
seed_entry 20260105-three-b 3 'bin, hygiene' 'The other lowest one.'
lt "$h" list
[[ "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" == "20260101-one 20260102-two 20260105-three-b 20260103-three 20260104-unset " ]] \
  && ok "list keeps newest-first within one priority" \
  || bad "list lost the recency order inside a priority: $out"
lt "$h" list --tag hygiene
(( rc == 0 )) \
  && [[ "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" == "20260102-two 20260105-three-b 20260103-three " ]] \
  && ok "list --tag prints only the entries whose tags: carries it" \
  || bad "list --tag hygiene: rc=$rc $out"
lt "$h" list --tag skills
(( rc == 0 )) && [[ "$out" == "20260101-one	"* && "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]] \
  && ok "list --tag matches one tag of a multi-tag entry, not the whole line" \
  || bad "list --tag skills: rc=$rc $out"
# a tag outside the set is a typo that would otherwise print an empty backlog
lt "$h" list --tag hygeine
(( rc != 0 )) && [[ "$out" == *"hygiene"* && "$out" == *"experiment"* ]] \
  && ok "list --tag refuses a tag outside the set, and names the set" \
  || bad "list accepted an unknown tag: rc=$rc $out"
# The other arm of that property, and the pair is the whole reason the set is
# closed (design decision 17): a tag *in* the set that no entry carries is an
# empty listing at exit 0, so the typo above is distinguishable from a real
# empty result. Open the set and the two answers become one.
lt "$h" list --tag paid
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "list --tag on a tag in the set that no entry carries is empty at exit 0" \
  || bad "list --tag paid on a backlog carrying none: rc=$rc $out"
lt "$h" list --tag
(( rc == 2 )) && ok "list --tag with no tag is a usage error" || bad "list --tag alone: rc=$rc $out"
# An empty value is `--tag "$AREA"` with AREA unset. Validating only non-empty
# values lets it skip the filter too: the whole backlog at exit 0, which reads
# as every entry carrying the tag (20260824-todo-cli-silent-success).
lt "$h" list --tag=
(( rc != 0 )) && [[ "$out" == *"hygiene"* && "$out" == *"experiment"* ]] \
  && ok "list --tag= refuses an empty tag value, and names the set" \
  || bad "list --tag= printed the backlog instead of refusing: rc=$rc $out"
lt "$h" list --tag ""
(( rc != 0 )) && [[ "$out" == *"hygiene"* && "$out" == *"experiment"* ]] \
  && ok "list --tag '' refuses an empty tag value, and names the set" \
  || bad "list --tag '' printed the backlog instead of refusing: rc=$rc $out"

# --- the host's own tag vocabulary -------------------------------------------
# install.sh ships this script into hosts, so a host that added a tag by
# editing DEFAULT_TAGS would lose it on the next upgrade. It declares its own
# set as one `- **Tags:**` line in .sinan/bindings.md instead, and that set
# replaces the default rather than extending it (design decision 17). Every
# host that existed before the binding did has no such line, and the default is
# what it keeps getting.
bind() { mkdir -p "$1/.sinan" && printf -- '%s\n' "$2" > "$1/.sinan/bindings.md"; }
h="$(host host-tags)"
bind "$h" '- **Tags:** `bin, ops, draft`'
HOST_TAGGED='---
owner: tool
tags: ops, draft
---

**What.** Filed against the set the host declared.
'
out="$(printf '%s' "$HOST_TAGGED" | (cd "$h" && "$LT" add host-tagged) 2>&1)"; rc=$?
(( rc == 0 )) && ok "add accepts a tag the host declared and the default does not carry" \
  || bad "add refused the host's own tag: rc=$rc $out"
id="$(add_id "$out")"
lt "$h" list --tag ops
(( rc == 0 )) && [[ "$out" == "$id"* ]] \
  && ok "list --tag filters on a tag the host declared" \
  || bad "list --tag ops on the host's set: rc=$rc $out"
# The host's set replaces the default, so a default tag its line omits is as
# unknown as a typo — and the refusal names the host's set, not the default,
# or it sends the reader off to edit the wrong list.
lt "$h" list --tag hygiene
(( rc != 0 )) && [[ "$out" == *"bin ops draft"* && "$out" == *"bindings.md"* ]] \
  && ok "list refuses a default tag the host's set omits, and names the host's set" \
  || bad "list --tag hygiene against a host set: rc=$rc $out"
# `--tag=<value>` is the same filter through a different arm of the parse loop:
# it records the value and leaves the resolve to the filter below, where
# `--tag <value>` resolves in the arm itself. Both halves of the closed-set
# property have to hold for it, against the host's set and not the default.
lt "$h" list --tag=ops
(( rc == 0 )) && [[ "$out" == "$id"* ]] \
  && ok "list --tag=<t> filters on a tag the host declared" \
  || bad "list --tag=ops on the host's set: rc=$rc $out"
lt "$h" list --tag=hygiene
(( rc != 0 )) && [[ "$out" == *"bin ops draft"* && "$out" == *"bindings.md"* ]] \
  && ok "list --tag=<t> refuses a default tag the host's set omits, and names the host's set" \
  || bad "list --tag=hygiene against a host set: rc=$rc $out"
# `--tag` with no value names the set in its usage error, so that arm resolves
# the vocabulary before it can print it. The set it prints must be the host's:
# a reader sent to the built-in default edits a list that is not in force.
lt "$h" list --tag
(( rc == 2 )) && [[ "$out" == *"bin ops draft"* && "$out" == *"bindings.md"* ]] \
  && ok "list --tag with no value names the host's set, and where the set came from" \
  || bad "list --tag on a host that declared its own set: rc=$rc $out"
out="$(printf '%s' "$HOST_TAGGED" | sed 's/^tags: .*/tags: bin, hygiene/' \
  | (cd "$h" && "$LT" add host-refused) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"not a tracker tag"* && "$out" == *"bindings.md"* ]] \
  && ok "add refuses a default tag the host's set omits" \
  || bad "add filed against the default on a host that declared its own set: rc=$rc $out"
# The untagged-`add` refusal names the set too, and it must name this host's:
# resolving the vocabulary after that refusal rather than before it would send
# the reader to the built-in default, which is not the list `add` just judged
# the entry against.
out="$(printf '%s' "$HOST_TAGGED" | sed '/^tags:/d' \
  | (cd "$h" && "$LT" add host-untagged) 2>&1)"; rc=$?
(( rc == 1 )) && [[ "$out" == *"no tags:"* && "$out" == *"the Tags binding"* ]] \
  && ok "add refuses an untagged entry naming the host's binding, not the built-in default" \
  || bad "untagged add on a host that declared its own set: rc=$rc $out"
# A second open entry, filed while the binding is still good: `close` and
# `withdraw` each consume one below, against a binding that is not.
out="$(printf '%s' "$HOST_TAGGED" | (cd "$h" && "$LT" add host-tagged-two) 2>&1)"; rc=$?
(( rc == 0 )) && id2="$(add_id "$out")" \
  && ok "add files a second entry against the host's set" \
  || bad "could not seed a second entry on the host's set: rc=$rc $out"
# An improperly encoded byte in an entry's `tags:` value must not decide the
# verdict, and under a UTF-8 locale it very nearly does — twice, at two stages
# of split_tags, either one of which alone files the entry at rc 0 carrying a
# tag no set holds. GNU grep calls the split stream binary and drops that
# element; bash's `read` swallows the newline behind the trailing lead byte and
# discards the partial last line, so the element never reaches the check.
# Measured, for the second:
#   printf 'ops\ndraft\351\n' > f
#   LC_ALL=en_US.UTF-8 bash -c 'n=0; while IFS= read -r x; do n=$((n+1)); \
#     done < f; echo $n'
# prints 1, where the same loop with `IFS= LC_ALL=C read` prints 2. Both stages
# are pinned, so the refusal below is the same under every locale — deleting
# either pin from bin/sinan-todo turns this case from a refusal into an rc 0.
# The locale found here is reused by the U+2009 case further down.
utf8_locale="$(locale -a 2>/dev/null | grep -iE '\.(utf-?8)$' | head -1)"
if [[ -z "$utf8_locale" ]]; then
  printf '  note  no UTF-8 locale installed: a mis-encoded tags: element cannot be tested under one\n'
else
  out="$(printf -- '---\nowner: tool\ntags: ops, draft\351\n---\n\n**What.** A tags: element with a mis-encoded trailing byte.\n' \
    | (cd "$h" && LC_ALL="$utf8_locale" "$LT" add host-badbyte) 2>&1)"; rc=$?
  (( rc == 1 )) && [[ "$out" == *"not a tracker tag"* && "$out" != *"binary file"* ]] \
    && ok "a tags: element with a mis-encoded trailing byte is refused by name under LC_ALL=$utf8_locale" \
    || bad "a mis-encoded tags: element was not refused under a UTF-8 locale: rc=$rc $out"
fi
# The grammar is bin/sinan_defs.py's, restated in sinan-todo's own grep, and the
# invariant is that the two read the same line of any \n-terminated file whose
# whitespace is ASCII: what BINDING_LINE admits as a `tags` binding,
# resolve_tags admits, and nothing else. Each rule below is one of
# BINDING_LINE's, checked against a shape that separates it from the shape a
# narrower pattern would take.
#
# Two bounds on that, both real and deliberate, and the whitespace is the
# looser one. read_bindings splits with str.splitlines(), which also
# terminates on \v, \f, \r, \x1c-\x1e and U+0085, where a grep line ends at \n
# alone — so on ASCII-only input the two read different *lines*, either way
# round: `# h\013- **Tags:** `ops`` binds to read_bindings and not to the grep,
# and `- **\013Tags:**` binds to the grep and not to read_bindings. And
# BINDING_LINE is Python's Unicode `\s` where this grep is POSIX [[:space:]]
# under LC_ALL=C, so a Tags line whose list-marker or key whitespace is U+00A0
# or U+2009 is a `tags` binding to read_bindings and no binding at all to
# resolve_tags. Closing either costs more from bash than the class it buys;
# decision 17 carries both, with the commands that reproduce them, and closing
# them is tracker work rather than a case here.
bind "$h" '- **TAGS:** ops, draft'
lt "$h" list --tag ops
(( rc == 0 )) && ok "the Tags binding's key matches case-insensitively, and its value may be bare" \
  || bad "an upper-cased bare Tags binding was not read: rc=$rc $out"
# BINDING_LINE captures the key as `([^*]+?)` and then `.strip().lower()`s it,
# so the whitespace around the key is not part of the key: `** Tags :**` and a
# tab before the colon are the `tags` binding to read_bindings, and a grep
# demanding the literal `**tags:**` would read them as no binding at all —
# leaving sinan-todo on the default while every other reader has the host's set.
bind "$h" '- ** Tags :** `ops`'
lt "$h" list --tag ops
(( rc == 0 )) && ok "whitespace around the key is not part of the key, as read_bindings strips it" \
  || bad "a Tags binding with a spaced key was not read: rc=$rc $out"
bind "$h" $'- **Tags\t:** `ops`'
lt "$h" list --tag ops
(( rc == 0 )) && ok "a tab before the key's colon is stripped too" \
  || bad "a Tags binding with a tab before its colon was not read: rc=$rc $out"
bind "$h" '- **Tags:** `bin`
- **Tags:** `ops`'
lt "$h" list --tag bin
(( rc != 0 )) && [[ "$out" == *"The set is: ops"* ]] \
  && ok "a repeated Tags binding resolves to its last line, as read_bindings does" \
  || bad "a repeated Tags binding did not take the last line: rc=$rc $out"
# The two rules compounded, which is where a divergence stops being cosmetic:
# a repeated key whose lines differ only in key whitespace. read_bindings keys
# a dict, so the second line wins; a reader that matched only the first would
# resolve a *different line* of the same file than every other reader of it.
bind "$h" '- **Tags:** `bin`
- ** Tags :** `ops`'
lt "$h" list --tag bin
(( rc != 0 )) && [[ "$out" == *"The set is: ops"* ]] \
  && ok "a repeated key whose lines differ in key whitespace still takes the last line" \
  || bad "a repeated Tags binding with a spaced second key took the wrong line: rc=$rc $out"
# The line-form rules, in the other direction: what BINDING_LINE refuses, this
# grep must refuse too, or a bindings.md sentence *about* the binding becomes
# the binding. Both shapes below leave sinan-todo on the built-in default, and
# `ops` is not in it, so the refusal naming the default is the proof.
bind "$h" 'A host declares its vocabulary with a **Tags:** `ops` line.'
lt "$h" list --tag ops
(( rc != 0 )) && [[ "$out" == *"built-in default"* ]] \
  && ok "a prose sentence mentioning **Tags:** is not a binding — the list marker is required" \
  || bad "a prose mention of **Tags:** was read as the binding: rc=$rc $out"
bind "$h" '-**Tags:** `ops`'
lt "$h" list --tag ops
(( rc != 0 )) && [[ "$out" == *"built-in default"* ]] \
  && ok "a list marker with no space after it is not a binding, as BINDING_LINE's -\\s+ says" \
  || bad "a dash with no space after it was read as the binding: rc=$rc $out"
# Present and empty is refused, never read as no binding at all: the line
# exists to outrank the default, so falling through would file against the set
# the host bound away from and say nothing.
bind "$h" '- **Tags:**'
lt "$h" list --tag bin
(( rc == 1 )) && [[ "$out" == *"declares no tag"* ]] \
  && ok "an empty Tags binding is refused, not read as no binding" \
  || bad "an empty Tags binding fell through to the default: rc=$rc $out"
# A space-separated list is the plausible typo, and it parses as one tag no
# entry can carry: every `add` would refuse and every `--tag` would be unknown,
# with nothing naming the line that did it.
bind "$h" '- **Tags:** `bin ops`'
lt "$h" list --tag bin
(( rc == 1 )) && [[ "$out" == *"'bin ops'"* && "$out" == *"not a tag"* ]] \
  && ok "a Tags binding whose value is not tag-shaped is refused by name" \
  || bad "a space-separated Tags binding was accepted: rc=$rc $out"
# The refusal promises lowercase, so the shape rule has to be case-sensitive:
# admitting `Ops` would declare a tag no `tags:` line the message describes
# could ever match.
bind "$h" '- **Tags:** `Ops`'
lt "$h" list --tag ops
(( rc == 1 )) && [[ "$out" == *"'Ops'"* && "$out" == *"not a tag"* ]] \
  && ok "an upper-cased tag in the binding is refused by name, as the message promises" \
  || bad "the Tags binding admitted an upper-cased tag: rc=$rc $out"
# `check` is the subcommand bin/sinan-land runs after a landing, and only its
# exit 1 fails an intact landing — "the tracker as committed is inconsistent".
# It never consults the vocabulary, so it never resolves it: a repository whose
# bindings file is broken stays distinguishable from a tracker whose IDs are in
# two states at once, and `check <rev>` stays an answer about <rev> rather than
# about an uncommitted working-tree file. The binding here is still the
# malformed one above.
lt "$h" check
(( rc == 0 )) && ok "check does not resolve the tag vocabulary, so a malformed Tags binding is not its exit 1" \
  || bad "check failed over a malformed Tags binding: rc=$rc $out"
lt "$h" check HEAD
(( rc == 0 )) && ok "check <rev> answers about <rev>, not about the working tree's bindings file" \
  || bad "check HEAD failed over a working-tree Tags binding: rc=$rc $out"
lt "$h" resolve some-free-text
(( rc == 0 )) && ok "resolve does not resolve the tag vocabulary either" \
  || bad "resolve failed over a malformed Tags binding: rc=$rc $out"
# The rest of the lazy set, which the script's own header names: an unfiltered
# `list` (the `--tag` arms are the one part of it that consults the set),
# `search`, and the two moves *out* of the open set. None of them files an
# entry against a vocabulary, so none may stop on a broken one — and each of
# these still answers over the malformed binding above.
lt "$h" list
(( rc == 0 )) && [[ "$out" == *"$id"* && "$out" == *"$id2"* ]] \
  && ok "an unfiltered list does not resolve the tag vocabulary" \
  || bad "list failed over a malformed Tags binding: rc=$rc $out"
lt "$h" search 'the set the host declared'
(( rc == 0 )) && [[ "$out" == *"$id"* && "$out" == *"$id2"* ]] \
  && ok "search does not resolve the tag vocabulary" \
  || bad "search failed over a malformed Tags binding: rc=$rc $out"
# `close` and `withdraw` need the closure recorded on the entry first — that is
# move_entry's own guard, not the vocabulary's.
printf -- '---\nowner: tool\ntags: ops, draft\ncompleted: 2026-09-01\nby: abc1234\n---\n\n**What.** Filed against the set the host declared.\n\n**Resolution.** Done.\n' \
  > "$h/.sinan/todo/$id.md"
(cd "$h" && git commit -q -am 'record the closure') >/dev/null 2>&1
lt "$h" close "$id"
(( rc == 0 )) && [[ "$out" == *"done/$id.md"* ]] \
  && ok "close does not resolve the tag vocabulary" \
  || bad "close failed over a malformed Tags binding: rc=$rc $out"
printf -- '---\nowner: tool\ntags: ops, draft\nwithdrawn: 2026-09-01\nby: abc1234\n---\n\n**What.** Filed against the set the host declared.\n\n**Resolution.** withdrawn — overtaken by an unrelated change.\n' \
  > "$h/.sinan/todo/$id2.md"
(cd "$h" && git commit -q -am 'record the withdrawal') >/dev/null 2>&1
lt "$h" withdraw "$id2"
(( rc == 0 )) && [[ "$out" == *"withdrawn/$id2.md"* ]] \
  && ok "withdraw does not resolve the tag vocabulary" \
  || bad "withdraw failed over a malformed Tags binding: rc=$rc $out"
# A NUL anywhere in the file stops grep reading it as text: it reports `binary
# file matches` on stderr and prints no match, so the binding would vanish and
# `add` would file entries carrying tags the host bound away from, in silence.
# `draft` is in the built-in default, so a fall-through would answer 0 here.
printf -- '- **Tags:** `ops, draft`\nrepository\000notes\n' > "$h/.sinan/bindings.md"
lt "$h" list --tag draft
(( rc == 1 )) && [[ "$out" == *"NUL"* && "$out" != *"grep:"* ]] \
  && ok "a bindings.md holding a NUL is refused by name, with no grep noise relayed" \
  || bad "a bindings.md holding a NUL fell through to the default: rc=$rc $out"
# The other binary trigger: a byte that does not decode as strict UTF-8.
# bin/sinan-todo now reads `.sinan/bindings.md` through sinan_defs, so every
# strict-UTF-8 refusal fires identically on every host (no `iconv` gap).
printf -- '- **Tags:** `ops, draft` caf\351\n' > "$h/.sinan/bindings.md"
lt "$h" list --tag draft
(( rc == 1 )) && [[ "$out" == *"UTF-8"* && "$out" != *"grep:"* ]] \
  && ok "a Tags line holding a byte that is not UTF-8 is refused by name, with no grep noise relayed" \
  || bad "a mis-encoded Tags line fell through to the default: rc=$rc $out"
# and off the Tags line, where the line itself is clean: still one file whose
# readers must agree.
printf -- '- **Tags:** `ops, draft`\nnot caf\351\n' > "$h/.sinan/bindings.md"
lt "$h" list --tag draft
(( rc == 1 )) && [[ "$out" == *"UTF-8"* && "$out" != *"grep:"* ]] \
  && ok "a mis-encoded byte off the Tags line is refused by name too" \
  || bad "a mis-encoded bindings.md fell through to the default: rc=$rc $out"
# and a sequence above U+10FFFF that glibc iconv accepted and Python strict
# UTF-8 rejects — now refused by sinan-todo too.
printf -- '- **Tags:** `ops, draft`\n\364\220\200\200\n' > "$h/.sinan/bindings.md"
lt "$h" list --tag draft
(( rc == 1 )) && [[ "$out" == *"UTF-8"* ]] \
  && ok "a sequence above U+10FFFF is refused as invalid UTF-8" \
  || bad "above-U+10FFFF sequence was accepted: rc=$rc $out"
# One file, one verdict, whatever locale the caller has, and aligned with
# sinan_defs.parse_bindings (Unicode \s and str.splitlines()): a U+2009-indented
# Tags line and a \x0b-terminated Tags line both resolve identically to
# sinan_defs under both LC_ALL=C and a UTF-8 locale.
printf -- '\342\200\211- **Tags:** `ops`\n' > "$h/.sinan/bindings.md"
[[ -n "$utf8_locale" ]] \
  || printf '  note  no UTF-8 locale installed: the U+2009 Tags line is tested under C only\n'
for L in C ${utf8_locale:+"$utf8_locale"}; do
  out="$(cd "$h" && LC_ALL="$L" "$LT" list --tag ops 2>&1)"; rc=$?
  (( rc == 0 )) \
    && ok "a U+2009-indented Tags line resolves identically to sinan_defs under LC_ALL=$L" \
    || bad "U+2009-indented Tags line disagreed with sinan_defs (LC_ALL=$L): rc=$rc $out"
done
printf -- '# h\013- **Tags:** `ops`\n' > "$h/.sinan/bindings.md"
lt "$h" list --tag ops
(( rc == 0 )) \
  && ok "a vertical-tab-separated Tags line resolves identically to sinan_defs" \
  || bad "vertical-tab-separated Tags line disagreed with sinan_defs: rc=$rc $out"
# Only true absence is the unbound host. Every state below is one the host
# plainly put something at that path, and `-f` alone reads all three as absent
# — the fall-through bin/sinan-land's own probe exists to stop. `ops` is not in
# the built-in default, so an exit 2 here would be the silent fallback.
rm -f "$h/.sinan/bindings.md"
ln -s no-such-bindings.md "$h/.sinan/bindings.md"
lt "$h" list --tag ops
(( rc == 1 )) && [[ "$out" == *"cannot be read"* ]] \
  && ok "a dangling bindings.md symlink stops sinan-todo instead of falling back to the default" \
  || bad "a dangling bindings.md symlink fell through to the default: rc=$rc $out"
rm -f "$h/.sinan/bindings.md"
mkdir "$h/.sinan/bindings.md"
lt "$h" list --tag ops
(( rc == 1 )) && [[ "$out" == *"cannot be read"* && "$out" != *"Is a directory"* ]] \
  && ok "a directory at bindings.md is its own refusal, not a grep error" \
  || bad "a directory at bindings.md was not refused by name: rc=$rc $out"
rmdir "$h/.sinan/bindings.md"
bind "$h" '- **Tags:** `ops`'
chmod 000 "$h/.sinan/bindings.md"
if [[ -r "$h/.sinan/bindings.md" ]]; then
  printf '  note  running as root: an unreadable bindings.md cannot be built\n'
else
  lt "$h" list --tag ops
  (( rc == 1 )) && [[ "$out" == *"cannot be read"* ]] \
    && ok "an unreadable bindings.md stops sinan-todo instead of falling back to the default" \
    || bad "an unreadable bindings.md fell through to the default: rc=$rc $out"
fi
chmod 644 "$h/.sinan/bindings.md"
# the same broken source one level up: a .sinan/ without its search bit fails
# the stat of everything inside it, so `-e` on the binding answers false for a
# file that is plainly there — ENOENT and EACCES are one answer to it. 0444 and
# not 000: the probe tests the search bit specifically, and a directory that is
# also unreadable would pass a probe that tested the read bit by mistake.
chmod 0444 "$h/.sinan"
if [[ -e "$h/.sinan/bindings.md" ]]; then
  printf '  note  running as root: an unsearchable .sinan/ cannot be built\n'
else
  lt "$h" list --tag ops
  (( rc == 1 )) && [[ "$out" == *"cannot be read"* ]] \
    && ok "an unsearchable .sinan/ stops sinan-todo instead of falling back to the default" \
    || bad "an unsearchable .sinan/ fell through to the default: rc=$rc $out"
fi
chmod 755 "$h/.sinan"

# A host with no Tags line — every host that existed before the binding did —
# keeps the built-in default, whether or not it binds anything else.
h="$(host default-tags)"
DRAFTED='---
owner: tool
tags: docs, draft
---

**What.** Filed against the built-in default.
'
out="$(printf '%s' "$DRAFTED" | (cd "$h" && "$LT" add drafted) 2>&1)"; rc=$?
(( rc == 0 )) && ok "add accepts draft, which ships in the built-in default" \
  || bad "draft is not in the shipped default: rc=$rc $out"
id="$(add_id "$out")"
lt "$h" list --tag draft
(( rc == 0 )) && [[ "$out" == "$id"* ]] \
  && ok "list --tag draft filters on the built-in default, with no bindings file at all" \
  || bad "list --tag draft with no bindings file: rc=$rc $out"
bind "$h" '- **Default branch:** `main`'
lt "$h" list --tag draft
(( rc == 0 )) && [[ "$out" == "$id"* ]] \
  && ok "a bindings file that binds no Tags line leaves the default in place" \
  || bad "list --tag draft against a bindings file with no Tags line: rc=$rc $out"
lt "$h" list --tag ops
(( rc != 0 )) && [[ "$out" == *"built-in default"* ]] \
  && ok "the refusal says the set is the built-in default when the host declared none" \
  || bad "list --tag ops on a host that declared no set: rc=$rc $out"

# --- the frontmatter index reader, field by field -----------------------------
# fm_field is three defences in one line, and list is where each one shows:
# the ^ anchor, head -1, and the trailing-whitespace trim.
h="$(host fm-field)"
mkdir -p "$h/.sinan/todo"
# The ^ anchor: a `key: value` line whose *value* mentions another field is
# ordinary prose in this tracker. Unanchored, the first such line wins and
# list prints a phantom tag that --tag would then filter on.
printf -- '---\nadded: 2026-08-23\nfound-during: reading the tags: line\ntags: docs, design\n---\n\n**What.** Anchored.\n' \
  > "$h/.sinan/todo/20260101-anchored.md"
lt "$h" list
(( rc == 0 )) && [[ "$(printf '%s\n' "$out" | cut -f4)" == "docs, design" ]] \
  && ok "fm_field reads the field, not a line whose value names it" \
  || bad "fm_field matched an unanchored key: $out"
rm -f "$h/.sinan/todo/20260101-anchored.md"
# head -1: two tags: lines are one malformed entry, and the record list prints
# for it is still one line — the columns something already consumes.
printf -- '---\nadded: 2026-08-23\ntags: docs, design\ntags: bin, hygiene\n---\n\n**What.** Doubled.\n' \
  > "$h/.sinan/todo/20260101-doubled.md"
lt "$h" list
(( rc == 0 )) && [[ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]] \
  && ok "fm_field takes the first line of a repeated key, keeping list's record on one line" \
  || bad "fm_field emitted a multi-line record: $out"
rm -f "$h/.sinan/todo/20260101-doubled.md"
# the trailing-whitespace trim: a hand-edited `priority: 3 ` is a 3 and
# `tags: bin, hygiene ` is that tag line. Without the trim list prints the
# space back in both index columns — and the sort key, which is the same
# value, stops collating with the priorities it is supposed to sort among.
printf -- '---\nadded: 2026-08-23\npriority: 3 \ntags: bin, hygiene \n---\n\n**What.** Padded.\n' \
  > "$h/.sinan/todo/20260101-padded.md"
lt "$h" list
(( rc == 0 )) && [[ "$(printf '%s\n' "$out" | cut -f3)" == "p3" ]] \
  && [[ "$(printf '%s\n' "$out" | cut -f4)" == "bin, hygiene" ]] \
  && ok "fm_field trims a trailing space off the index values list prints" \
  || bad "fm_field kept a trailing space: $out"
rm -f "$h/.sinan/todo/20260101-padded.md"

# --- search ------------------------------------------------------------------
h="$(host search)"
lt "$h" search 'anything'
(( rc == 0 )) && [[ -z "$out" ]] \
  && ok "search on a repo with no tracker is an empty result, not an error" \
  || bad "search before the tracker exists: rc=$rc $out"
out="$(printf -- '---\nowner: tool\ntags: bin, bug\n---\n\n**What.** cache_key(**opts) ordering\n' \
  | (cd "$h" && "$LT" add cache-key) 2>&1)"
id="$(add_id "$out")"
lt "$h" search 'cache_key(**opts)'
(( rc == 0 )) && [[ "$out" == *".sinan/todo/$id.md"* ]] \
  && ok "search takes a subject with regex metacharacters literally" \
  || bad "search mishandled metacharacters: rc=$rc $out"
lt "$h" search 'a|b'
(( rc == 0 )) && [[ -z "$out" ]] && ok "search does not treat a subject as a pattern" \
  || bad "search matched 'a|b' as alternation: $out"
# the ID lives in the filename, not the body: a search that cannot see it is
# blind to the one name every entry has, and sinan-todo-add's duplicate scan
# with it (the body above never says "cache-key")
lt "$h" search 'cache-key'
(( rc == 0 )) && [[ "$out" == *".sinan/todo/$id.md"* ]] \
  && ok "search finds an entry by the slug in its filename" \
  || bad "search is blind to the ID: rc=$rc $out"
# and in every state: an ID parked or withdrawn is as taken as one that is
# closed, so sinan-todo-add's duplicate scan has to reach those too
mkdir -p "$h/.sinan/todo/parked" "$h/.sinan/todo/withdrawn"
printf '%s' "$BODY" > "$h/.sinan/todo/parked/20260801-parked-slug.md"
printf '%s' "$WITHDRAWN_BODY" > "$h/.sinan/todo/withdrawn/20260801-withdrawn-slug.md"
lt "$h" search 'parked-slug'
(( rc == 0 )) && [[ "$out" == *"parked/20260801-parked-slug.md"* ]] \
  && ok "search finds a parked entry by the slug in its filename" \
  || bad "search is blind to a parked ID: rc=$rc $out"
lt "$h" search 'withdrawn-slug'
(( rc == 0 )) && [[ "$out" == *"withdrawn/20260801-withdrawn-slug.md"* ]] \
  && ok "search finds a withdrawn entry by the slug in its filename" \
  || bad "search is blind to a withdrawn ID: rc=$rc $out"

# --- usage -------------------------------------------------------------------
lt "$WORK/search" bogus
(( rc == 2 )) && ok "an unknown subcommand is a usage error" || bad "unknown subcommand: rc=$rc"
lt "$WORK/search" resolve
(( rc == 2 )) && ok "resolve with no argument is a usage error" || bad "resolve with no argument: rc=$rc"
# help is the one thing that needs no repository
out="$(cd "$WORK" && "$LT" --help 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"usage: sinan-todo"* ]] \
  && ok "--help prints usage outside a git repository" \
  || bad "--help outside a repo: rc=$rc $out"

# --- bytecode hygiene --------------------------------------------------------
mkdir -p "$WORK/cache-bin"
cp "$SRC/bin/sinan-todo" "$SRC/bin/sinan_defs.py" "$WORK/cache-bin/"
chmod +x "$WORK/cache-bin/sinan-todo"
( cd "$WORK/search" && "$WORK/cache-bin/sinan-todo" list --tag draft >/dev/null 2>&1 )
[[ ! -e "$WORK/cache-bin/__pycache__" ]] \
  && ok "sinan-todo writes no __pycache__ beside sinan_defs.py" \
  || bad "sinan-todo wrote __pycache__ into its bin directory"

# --- --repo ------------------------------------------------------------------
h="$(host repoflag)"
other="$(host repoother)"
mkdir -p "$h/sub"
# From outside any git repo, --repo before and after the subcommand targets $h.
out="$(cd "$WORK" && printf '%s' "$BODY" | "$LT" --repo "$h" add remote-one 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"path=.sinan/todo/"*"-remote-one.md"* ]] \
  && ok "--repo before subcommand adds to the target repo from outside any git repo" \
  || bad "--repo before add failed: rc=$rc $out"
rid="$(add_id "$out")"
# From ANOTHER git repo, --repo targets $h and never touches cwd's repo.
out="$(cd "$other" && printf '%s' "$BODY" | "$LT" add --repo="$h" remote-two 2>&1)"; rc=$?
(( rc == 0 )) && [[ ! -d "$other/.sinan" ]] && [[ "$out" == *"remote-two"* ]] \
  && ok "--repo after subcommand targets $h without touching cwd's git repo" \
  || bad "--repo after add leaked or failed: rc=$rc $out"
out="$(cd "$WORK" && "$LT" list --repo "$h" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"$rid"* && "$out" == *"remote-two"* ]] \
  && ok "list --repo reads the target repo from outside any git repo" \
  || bad "list --repo failed: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo "$h/sub" resolve "$rid" 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"state=open"* ]] \
  && ok "--repo pointing to a subdirectory resolves the target repo root" \
  || bad "--repo subdir failed: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo "$h" check HEAD 2>&1)"; rc=$?
(( rc == 0 )) \
  && ok "check --repo <h> HEAD succeeds from outside any git repo" \
  || bad "check --repo HEAD failed: rc=$rc $out"
# --repo validation errors all exit 2
out="$(cd "$WORK" && "$LT" --repo "$WORK/no-such-dir" list 2>&1)"; rc=$?
(( rc == 2 )) && [[ "$out" == *"not a directory"* ]] \
  && ok "--repo refuses a nonexistent directory with exit 2" \
  || bad "--repo nonexistent dir: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo "$h/README.txt" list 2>&1)"; rc=$?
(( rc == 2 )) && [[ "$out" == *"not a directory"* ]] \
  && ok "--repo refuses a file path with exit 2" \
  || bad "--repo file path: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo "$WORK" list 2>&1)"; rc=$?
(( rc == 2 )) && [[ "$out" == *"not inside a git repository"* ]] \
  && ok "--repo refuses a non-git directory with exit 2" \
  || bad "--repo non-git dir: rc=$rc $out"
git init -q --bare "$WORK/bare.git"
out="$(cd "$WORK" && "$LT" --repo "$WORK/bare.git" list 2>&1)"; rc=$?
(( rc == 2 )) \
  && ok "--repo refuses a bare git repository with exit 2" \
  || bad "--repo bare repo: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo "" list 2>&1)"; rc=$?
(( rc == 2 )) && ok "--repo '' exits 2" || bad "--repo empty: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo= list 2>&1)"; rc=$?
(( rc == 2 )) && ok "--repo= exits 2" || bad "--repo=: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo 2>&1)"; rc=$?
(( rc == 2 )) && ok "bare --repo exits 2" || bad "bare --repo: rc=$rc $out"
out="$(cd "$WORK" && "$LT" --repo "$WORK/no-such-dir" --help 2>&1)"; rc=$?
(( rc == 0 )) && [[ "$out" == *"usage: sinan-todo"* ]] \
  && ok "--help with --repo still prints usage at exit 0" \
  || bad "--help with --repo: rc=$rc $out"

printf '\n  %d passed, %d failed\n\n' "$pass" "$fail"
(( fail == 0 )) || exit 1
