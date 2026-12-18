# Pins that do not pin, successes that did nothing, and tiers that are not cheap — 2026-08-25

## Context: harvested from `PLAN.md` and `HYBRID_ORCHESTRATION.md` immediately before both were dismantled into `docs/design/` — five measurements from the 2026-08-18 reviews, the 2026-08-19/20 acceptance runs, the container shakedown, and the fifteen-pair shadow-finder experiment, none of which were recorded anywhere else in the tree

### 1. A version build-arg pins a floor, not a lock

The devcontainer sets `CLAUDE_CODE_VERSION` as a build arg — 2.1.237, the
preflight-verified minimum. The container measured at the acceptance run was
running `claude` **2.1.238**: the image auto-updated past its own pin. The pin
selects what gets installed at build time and nothing afterwards stops the CLI
from updating itself, so a reader of `devcontainer.json` who believes the
container runs the pinned version is wrong, and any evidence that depends on
"we ran exactly 2.1.237" is unsupported.

This defeats precisely the reproducibility the pin exists to buy, and it does
so silently — nothing warns, and the version only appears if something asks.

**Kind:** world surprise

**Mitigation:** Treat a version build arg as a **minimum**, never as the
version. Any run whose evidence depends on an exact CLI version must measure it
in-run and record the measured value beside the claim, not cite the pin.

### 2. A runtime can return a success token for a child it never spawned

Verifying native Codex subagent spawning, both the standard and the
`multi_agent_v2` headless `codex exec` probes returned a main-thread success
token after an empty `wait`. Neither emitted a spawn event, and neither created
a receiver thread. The parent reported success; nothing had run.

Read as a pass, each probe would have certified a matrix cell that does not
work. They were correctly rejected as false positives, but only because
somebody looked past the return value at the event stream.

This is the same shape as a shell script that exits 0 after being truncated
mid-execution, and as `git status --porcelain` printing clean when it cannot
read a file — but one layer up, where the thing lying to you is an agent
runtime's own success token rather than a tool's exit code.

**Kind:** world surprise

**Mitigation:** Never accept a parent process's success value as proof a child
ran. Verify at the layer that would have to exist if the work happened — the
spawn event, the child session id, the receiver thread — and treat a success
token with no corresponding child event as a failure.

### 3. A fixture the test suite rebuilds cannot serve as a long-lived remote

The live-loop fixture `tests/.scratch/scenario` is rebuilt by the portability
suite on every run. Pointing an acceptance matrix cell at it as a long-lived
remote therefore lets `origin/main` move underneath concurrent cells and
invalidates the base-selection evidence they produce without any cell failing.
The matrix rules recorded this as a standing hazard, not as an incident that
occurred.

`AGENTS.md` already names the frozen-tree rule for the gate: run it alone, on a
tree nobody is editing, or it straddles two trees and reports green. This is the
same failure mode on a second axis — the *remote* is not frozen — and the
existing rule does not reach it, because every working tree involved can be
perfectly still.

**Kind:** cross-session recall

**Mitigation:** Any acceptance run must start from a stable no-origin clone or a
stable bare remote created for that run. Never point a cell at a path any test
suite regenerates, and state which remote a run used when reporting its
evidence.

### 4. A weaker reviewer tier saves dollars and wall clock, never tokens

Fifteen primary/shadow reviewer pairs were run with identical prompts and inputs
and mutual blindness — nine at the opus tier, six at the fable tier. The
pre-registered expectation was that a cheap shadow is cheap. It is not, in the
unit that governs context: shadows consumed **105.2% of paired primary tokens**
at the opus tier and **1.10–1.78× per pair** at the fable tier. The weaker tier
buys a lower price per token and roughly 30% less wall clock. It never buys
less volume.

Two adjacent measurements from the same runs are worth the same protection. A
single cross-runtime Claude reviewer smoke test cost about **$0.49** and created
**~24k cache-input tokens** before returning a tiny reply — that is the floor
for launching a reviewer at all, and native dispatch avoids a second top-level
child process but still loads substantial subagent context. And recall did not
behave as predicted: opus-tier shadows recovered 4/10 accepted primary findings
with a sharp round split, **4/4 on round 1 and 0/6 on rounds 2–3**, because
shadows reproduced committed verification faithfully but almost never
constructed the counterexample that refutes a fresh claim — which is exactly
what rounds 2 and 3 consist of.

**Kind:** world surprise · cross-session recall

**Mitigation:** Cost a proposed cheap-tier ensemble in tokens before adopting
it, not in price. And never read a weaker tier's silence as evidence of absence
— its blindness is correlated with the primary's, mechanistically, at both tiers
measured.

### 5. `git branch -d` checks reachability, not push state

The loop's landing prose claimed `git branch -d` refuses to delete an unpushed
branch, and prescribed `-D` when it refused. `-d` checks neither: it checks
reachability from HEAD or the upstream. Verified directly.

The compounding part is what the refusal actually means. When `-d` does refuse,
the usual cause is that the merge did not land — which is precisely the moment
the prescribed `-D` destroys the loop's entire commit chain. The false belief
and the prescribed remedy fail together, and they fail hardest exactly when the
thing they were guarding went wrong.

**Kind:** world surprise

**Mitigation:** Never prescribe `-D` as the remedy for a `-d` refusal. Establish
where the commits actually are first — `git branch --contains`, or the
upstream's ref — and treat a `-d` refusal as evidence the land failed rather
than as a flag to override.
