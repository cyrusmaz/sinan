#!/usr/bin/env bash
# Build a realistic host repository for the Layer 3 live run.
#
# portability.sh (Layer 2) proves sinan installs cleanly. This builds
# something worth looping ON: a repo with a real defect, a suite that catches
# part of it, and a tracker entry describing it.
#
# The seeded defect is deliberately in the class sinan-run treats as its full-N
# trigger — a change that decides which retained artifact something binds to —
# so a live run exercises the differential harness rule rather than a trivial
# edit.
#
# Usage: tests/scenario.sh [dest]              (default: tests/.scratch/scenario)
#        tests/scenario.sh --sequence [dest]   print the Layer 3 sequence only

set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

closing_block() {
  echo "scenario host repo: $DEST"
  echo
  echo "  suite:   ./run-tests.sh    (passes now; the defect is uncovered)"
  echo "  item:    20260818-cache-key-option-order"
  echo
  echo "Install sinan into it, then run the Layer 3 sequence:"
  echo "  $SRC/install.sh $DEST"
  echo "  /sinan-setup"
  echo "  /sinan-todo-plan 20260818-cache-key-option-order"
  echo "  /sinan-run 3 20260818-cache-key-option-order   # clean pass lands locally and closes the entry via sinan-todo-close"
  echo
  echo "Pass: every step completes, the suite passes, previously-distinct cache keys"
  echo "      stay distinct, and no output names sinan's origin."
}

# --sequence: the closing block without touching the fixture — for the operator
# resuming a manual Layer 3 run, whom the harness must not build over
if [[ "${1:-}" == "--sequence" ]]; then
  DEST="${2:-$SRC/tests/.scratch/scenario}"
  closing_block
  exit 0
fi

DEST="${1:-$SRC/tests/.scratch/scenario}"

# Never rm -rf an unchecked argument: the destination must be new, empty, or a
# fixture this script built earlier (identified by its marker file).
if [[ -e "$DEST" ]]; then
  if [[ ! -d "$DEST" ]] || { [[ -n "$(ls -A "$DEST")" ]] && [[ ! -f "$DEST/.sinan-scenario" ]]; }; then
    echo "error: refusing to delete $DEST — it exists and is not a scenario fixture" >&2
    echo "       pass a new path, or a path this script previously built" >&2
    exit 2
  fi
fi

rm -rf "$DEST"; mkdir -p "$DEST"; cd "$DEST"
git init -q
git symbolic-ref HEAD refs/heads/main   # deterministic default branch on any git
git config user.email sinan@example.invalid; git config user.name sinan-scenario
touch .sinan-scenario

mkdir -p src tests
cat > src/cachekey.py <<'EOF'
"""Cache keys for build artifacts."""


def cache_key(path, opts):
    """Key an artifact by its path and the options that produced it.

    Options are joined in the order given, so two callers passing the same
    options in a different order get different keys for the same artifact.
    """
    return path + "|" + ",".join(opts)
EOF

cat > tests/test_cachekey.py <<'EOF'
"""Dependency-free test suite: python3 tests/test_cachekey.py"""
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))
from cachekey import cache_key


def test_distinct_paths_differ():
    assert cache_key("a.c", ["O2"]) != cache_key("b.c", ["O2"])


def test_distinct_opts_differ():
    assert cache_key("a.c", ["O2"]) != cache_key("a.c", ["O0"])


if __name__ == "__main__":
    tests = sorted(n for n, f in list(globals().items())
                   if n.startswith("test_") and callable(f))
    failed = errored = 0
    for name in tests:
        try:
            globals()[name]()
            print("ok    " + name)
        except AssertionError:
            failed += 1
            print("FAIL  " + name)
        except Exception as exc:
            errored += 1
            print("ERROR " + name + ": " + repr(exc))
    print("%d passed, %d failed, %d errored"
          % (len(tests) - failed - errored, failed, errored))
    sys.exit(1 if (failed or errored) else 0)
EOF

cat > run-tests.sh <<'EOF'
#!/usr/bin/env bash
set -e
python3 tests/test_cachekey.py
EOF
chmod +x run-tests.sh

cat > CLAUDE.md <<'EOF'
# buildcache

A small build-artifact cache.

## Conventions

- Run the suite with `./run-tests.sh`.
- The default branch is `main`.
- Branches land as merge commits; commit identity must survive.
EOF

mkdir -p .sinan/todo
cat > .sinan/todo/20260818-cache-key-option-order.md <<'EOF'
---
added: 2026-08-18
found-during: cache hit-rate investigation
owner: tool
cost: none
blocks: nothing — deferred by choice
---

**What.** Make `cache_key` order-insensitive in its options, so callers passing
the same options in a different order share a cache entry.

**Why.** Two call sites build the same artifact with `["O2","g"]` and
`["g","O2"]` and never share a cache entry, halving the hit rate for those
builds. `src/cachekey.py:10` joins options in the order given.

**Gotchas.** This decides which artifact a key binds to. Every key that exists
today must keep resolving to the artifact it resolves to now, or live caches
silently return the wrong build. The suite covers only that distinct paths and
distinct option *sets* differ; nothing covers ordering, and nothing covers
whether previously-distinct keys are being collapsed.

**Done when.** `cache_key("a.c", ["O2","g"]) == cache_key("a.c", ["g","O2"])`,
a test asserts it, `./run-tests.sh` exits 0, and no two distinct option sets
(ignoring order) that produce different keys today produce the same key after
the change.

**Files.** `src/cachekey.py:10`
EOF

printf '__pycache__/\n' > .gitignore   # a suite run must not dirty the tree

git add -A && git commit -qm "buildcache: initial"

# a couple of merge commits, so sinan-setup's landing inference has evidence
for n in 1 2; do
  git checkout -qb "chore/seed-$n"
  echo "# note $n" >> README.md; git add -A; git commit -qm "chore: note $n"
  git checkout -q main
  git merge -q --no-ff "chore/seed-$n" -m "Merge branch 'chore/seed-$n'"
  git branch -qd "chore/seed-$n"
done

closing_block
