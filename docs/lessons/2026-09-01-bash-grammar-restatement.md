# Restating a Python grammar in bash, and the pin that silenced a symptom — 2026-09-01

## Context: the host-declared tag allowlist loop (PR #49) — `bin/loop-todo` grew a grep restatement of `loop_defs`'s bindings grammar, and four review rounds each falsified the previous round's claims about it

### 1. A `LC_ALL=C` pin on one end of a pipe silenced the only symptom of a defect at the other end

Under a UTF-8 locale, bash's `read` builtin drops a final line that ends in a
multibyte lead byte: the stray byte swallows the newline and the unterminated
line never reaches the loop body. Measured — `printf 'ops\ndraft\351\n' | …
while IFS= read -r x` counts 2 lines under `LC_ALL=C` and 1 under
`en_US.UTF-8`. So a mis-encoded trailing tag silently vanished from a
validated list and `loop-todo add` accepted an entry the closed set should
refuse. The defect pre-existed, but it used to print `grep: (standard input):
binary file matches` on stderr; pinning the *producing* grep to `LC_ALL=C`
(to fix a different, real bug) removed that noise and left the wrong verdict
with no symptom at all. Only the loop's closing round caught it.

**Kind:** world surprise (the `read` behaviour) + agent process failure (a
diagnostic that disappears during a fix is a finding, not a cleanup)

**Mitigation:** **pin both ends of a pipeline, not the end that showed the
symptom** — `while IFS= LC_ALL=C read -r x` scopes the pin to the one
invocation and does not leak. And when a fix makes stderr noise disappear,
ask what that noise was the last surviving symptom of before celebrating.

### 2. A bash restatement of a Python line-grammar diverges on three axes, and only one of them is the character class

Three successive rounds falsified three successively narrowed "the two
readers agree" claims, each on a different axis:

- **Line termination.** `str.splitlines()` ends lines on `\r`, `\x0b`,
  `\x0c`, `\x1c`–`\x1e`, `\x85`; `grep` ends them on `\n` only. Diverges on
  pure-ASCII input, in both directions — no whitespace-class wording covers it.
- **Character classes.** Python `\s` is Unicode; `[[:space:]]` is
  locale-dependent, and glibc's UTF-8 locales are not a superset shortcut:
  `en_US.UTF-8` *excludes* NBSP from `space` but *includes* U+1680, U+2009,
  U+3000. Two reviewers measured different code points and both generalized;
  only an instructed re-measurement settled it. `LC_ALL=C` makes the class
  exactly ASCII — measure with
  `printf '\342\200\211' | LC_ALL=C grep -c '[[:space:]]'` vs the same
  without the pin.
- **Encoding acceptance.** GNU grep's binary heuristic (a NUL, or bytes
  invalid for the locale) prints a stderr note and *no matching lines* — a
  silent no-match, not an error exit. And validating "is this UTF-8" with
  `iconv -f UTF-8 -t UTF-8` is not Python's `decode("utf-8")`: glibc iconv
  accepts `F4 90 80 80`, `F5 80 80 80`, `F7 BF BF BF`, 5- and 6-byte forms
  that Python strict-rejects.

**Kind:** world surprise · cross-session recall (applies to any bash
restatement of a structured-text reader, not just this one)

**Mitigation:** **when two implementations must read one file identically,
enumerate the axes — line termination, character classes, encoding
acceptance — and bound every agreement claim to the measured axis, with the
measuring command beside the sentence.** An unbounded "the two agree" claim
was falsified three rounds running; the bounded one with its commands beside
it is the one that survived review.
