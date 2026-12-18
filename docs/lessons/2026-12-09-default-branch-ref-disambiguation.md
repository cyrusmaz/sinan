# Default-Branch Ref Disambiguation and Stateless Hints — 2026-12-09

## Context: Four-round adversarial loop (`fix/todo-20260827-default-branch-binding-validate-existence`) validating `Default branch` bindings, `origin/HEAD` targets, and `Base:` ref disambiguation across `sinan_defs.py`, `sinan-preflight`, `sinan-land`, and `sinan-land-squash`.

### 1. Checking `rev-parse --symbolic-full-name` equality and empty stderr breaks symbolic branches and `GIT_TRACE=1`

When disambiguating a short Git ref (`<default>` or `origin/<default>`) via `git -c core.warnAmbiguousRefs=true rev-parse --verify --symbolic-full-name <short>`, comparing stdout solely against `full` (`refs/heads/<default>`) flips unique symbolic branches (`refs/heads/stable -> refs/heads/main`) to full refs because `--symbolic-full-name` prints the referent `refs/heads/main` (reproduced on `9db609dca`). Checking `not proc.stderr` to catch Git's ambiguity warning then treats ordinary `GIT_TRACE=1` stderr lines as ref ambiguity, failing 21 states in `GIT_TRACE=1 python3 tests/fixtures/diff_default_branch.py` on `d92d41d59`, and running without `LC_ALL=C` lets localized warning strings evade English text matching.

**Kind:** world surprise

**Mitigation:** **Run the ambiguity probe with `LC_ALL=C`, match stdout against either `full` or `git symbolic-ref --quiet <full>`, and inspect stderr lines specifically for `warning: refname ... is ambiguous` / `error: refname ... is ambiguous` instead of checking `not proc.stderr`** (implemented in `bin/sinan-preflight`'s `disambiguate_ref()` at `04975cda5`).

### 2. Echoing a stripped user slice in a stateless binding validator creates an unclosable tail of self-defeating repair hints

`bound_default_branch()` parses `.sinan/bindings.md` without a repository handle. Emitting `(bind '<bare>' instead)` after stripping an `origin/` prefix produced recommendations that the validator or host immediately refused: `origin/HEAD` suggested `'HEAD'`, `origin/origin/release` suggested `'origin/release'` (Round 1, `89364f8f6`), and after adding a four-arm filter, `origin/develop` still suggested nonexistent `'develop'`, `origin/main~1` suggested invalid `'main~1'`, and ``origin/`HEAD`` normalized to `'HEAD'` while leaving the whitespace filter arm unkilled by tests (Round 2, `9db609dca`).

**Kind:** agent process failure

**Mitigation:** **In stateless format/prefix validators, emit a static repair instruction (such as `bind the branch name without the 'origin/' prefix`) rather than echoing an unvalidated slice of the bad input as a concrete replacement command.** Only suggest a concrete target name when the validator holds repository state to confirm that target exists and passes its own parser.
