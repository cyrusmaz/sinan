# A shipped script's grep is a claim about the host — 2026-09-03

## Context: the dirty-guard submodule-root loop (PR #54) closed a false cost claim in round 3 with a `grep -z` filter; round 3's review found the filter silently blind on two hosts, and the closing round reverted it.

### 1. Under ugrep `-z` means decompress, and "no match" is indistinguishable from "no gitlinks"

`bin/loop-land`'s round-3 filter, `LC_ALL=C grep -z '^160000 ' || (( $? == 1 ))`
over the `-z` index listing, was correct on GNU grep 3.11 and on BSD grep by
its man page. On a host whose `grep` resolves to ugrep — this development
machine's interactive shell — `-z` selects decompression, the NUL-delimited
listing yields no match, grep exits 1, and the arm that reads exit 1 as "this
index names no gitlink" left the listing empty: the guard landed over a
modified submodule at mode 000, the state the branch exists to refuse, where
round 2's pure-bash loop refused on the same host. A second silent host
needed no ugrep: GNU grep under a UTF-8 locale reports "binary file matches"
on stderr, writes nothing to stdout and exits 0 when a matched record holds a
byte invalid in that locale, so a gitlink name with such a byte blinded the
probe unless `LC_ALL=C` was pinned — a pin the suite could never see, because
`tests/land.sh` exports `LC_ALL=C` for every fixture. Cost: one build round
and the closing round. The BSD CI leg has been paused since 2026-08-22, so
nothing exercises a second grep automatically.

**Kind:** world surprise; cross-session recall — a session memory about the
interactive shell's ugrep shim was a fact about the product's hosts, not
about the terminal.

**Mitigation:** in `bin/`, anything that decides a verdict uses git and bash
only. Where an external tool cannot be avoided, treat each of its flags as a
cross-implementation claim (GNU, BSD, ugrep, busybox): spell the long option,
pin `LC_ALL=C`, and stage the divergent host as a PATH shim in the suite the
way `tests/land.sh` stages a python-less host (`SHIM_NOPY`), so the tool's
behaviour is a fixture and not a comment. Run the shipped script under the
interactive PATH as well as under `command grep` before claiming it holds.

### 2. A false cost claim was closed with code, and the code carried the regression

`loop-run` §3.5's default for a false categorical claim is to narrow the
claim. Round 2 found the observer's cost comment false — its read loop walks
every index record, about twenty times the `git status` beside it at 50,000
tracked files — and the loop chose the code fix on the merits, because the
cost was real and the tracker entry had asked for it to be weighed. The
filter made the claim true and gave the shipped script its first dependence
on which `grep` a host installs, which is what regressed. What finally
landed, a round later, was the narrowing: the cost stated as a ratio with the
loop that reproduces it, and why the filter is absent.

**Kind:** agent process failure — a rule-in-waiting.

**Mitigation:** when a false claim is about cost and the acceptance contract
does not bound the cost, narrow the claim and land; a code change that makes
a claim true is a new deliverable with its own review surface and belongs in
its own loop. Before accepting such a fix inside a loop, ask whether it adds
a dependency the parent commit did not have — if it does, it is not a
closing move, whatever the measured gain.
