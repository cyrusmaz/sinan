# Model bake-off and blind reviewer benchmark — 2026-12-07

## Context: three-way builder/reviewer bake-off (2026-12-05) and follow-up blind reviewer benchmark (2026-12-07) on a Python host repository (CLI modularization refactor of ~1,818 lines into 10–13 submodules with strict parser/facade compatibility; CLI versions `codex-cli 0.172.0`, `Claude Code 2.1.332`, `agy 1.5.24`)

### 1. Three-way full-loop bake-off: same-family review hides blocking regressions; cross-review separates real quality from reviewer leniency

Three full `loop-run` arms ran sequentially and uncontended off the same code baseline (3-round user budget, updated tail-patch and Round 3+ defense-cap rules), then each arm's clean-pass branch was blind-audited by the other two model families strictly for real deliverable defects and backward-compatibility regressions:

| Arm (Builder / Reviewer) | Self Verdict | Wall Clock | Adapter Tokens | Foreign Cross-Review Findings |
|---|---|---|---|---|
| **Codex Astra** (`gpt-6.2-astra` `high` / `xhigh`) | clean pass (3 rounds + test-only tail-patch) | `1h 27m 50s` (0 timeouts) | `46.4M` | **0 blocking, 0 minor** (Neon `high`: 0; Claude `xhigh`: 0; byte-identical 69 KB parser dump) |
| **Claude Opus 5.5** (`claude-opus-5-5` `high` / `xhigh`) | clean pass (2 rounds + 1-reviewer tail-patch) | `3h 39m 59s` (**6 × 1800s timeouts**) | `~48.8M` (+6 timed-out calls) | **3 blocking, 2 minor** (Astra `xhigh`: 3B+2M; Neon `high`: confirmed `args.fn` bypass) |
| **Antigravity Neon** (`gemini-4-neon-high` `high` / `high`) | clean pass (2 rounds + 1-reviewer tail-patch) | **`1h 13m 58s`** (0 timeouts) | **`2.8M`** (~16× fewer) | **3 blocking, 1 minor** (Astra `xhigh`: 3B+1M; Claude `xhigh`: timed out at 1200s) |

Notable regressions missed by same-family review and caught by Codex Astra:
- On the Claude arm: `build_parser().parse_args(...); args.fn(args)` bypassed all pre-dispatch refusals (writing an immutable plan); a cached `Option` spec reused one mutable `default=[]` across `build_parser()` calls (silently leaking a selection into a later command); and an unasked exit-code change broke strict refactor compatibility.
- On the Neon arm: forwarding wrappers added `digest=False` and `text=None` kwargs (breaking 3-arg monkeypatches with `TypeError`), dropped existing facade patch targets (`read_json`, `config`), and renamed a re-exported helper's keyword parameter.
- As a **builder**, Neon was fast, ~16× cheaper on tokens (`794k` across 2 build rounds vs. `18M+` for a single Astra build round), produced clean compact modules (longest function `79` lines, `0` pyright errors), and reliably fixed subtle facade findings when handed them. The weakness in `neon + neon` was the reviewer, not the builder.

**Kind:** cross-session recall (empirical model/runtime behavior)

### 2. Blind reviewer benchmark on the two known-bug branches: `gpt-6.2-astra` at `high` matches `xhigh` on real bugs (~18% cheaper), while `gemini-4-carbon-high` and `gemini-4-neon-xhigh` timed out or missed them

Using the two preserved clean-pass branches with independently verified defects (Arm B: 3 blocking + 2 minor; Arm C: 3 blocking + 1 minor) as a fixed ground-truth benchmark under a 900s per-call cap:

| Reviewer | Arm B (3B+2M) | Arm C (3B+1M) | Real-Bug Recall | Wall Clock | Tokens / Review | Reliability |
|---|---|---|---|---|---|---|
| `codex / gpt-6.2-astra` (`xhigh`) | **3B + 2M** (`7m 47s`, `3.13M`) | **3B + 1M** (`6m 00s`, `2.81M`) | **6/6 blocking, 3/3 minor** | `6–8 min` | `~3.0M` | **2/2 clean** |
| `codex / gpt-6.2-astra` (`high`) | **3B + 1M** (`7m 40s`, `2.76M`) | **3B + 2M** (`4m 44s`, `2.15M`) | **100% of real technical bugs** (+1 extra valid minor spec bug on Arm C; omitted only Arm B's scope-creep call) | **`5–8 min`** | **`~2.45M`** (~18% less) | **2/2 clean** |
| `agy / gemini-4-neon-high` (`high`) | 1B (`args.fn` only; `8m 17s`, `252k`) | 0B (self-review) | 1/6 blocking | `8–10 min` | `~250k` | 2/2 clean |
| `agy / gemini-4-neon-xhigh` (`xhigh`) | Timed out at 900s (`400k`) | **0B** (`13m 12s`, `372k`) | 0/3 blocking on completed run | `13–15+ min` | `~385k` | 1/2 timed out |
| `agy / gemini-4-carbon-high` (`high`) | Timed out at 900s (`646k`) | Timed out at 900s (`376k`) | 0/2 completed | `>15 min` | `~510k` | **2/2 timed out** |

**Kind:** cross-session recall (empirical reviewer recall, cost, and timeout behavior)

**Mitigation / guidance for role bindings (`sinan-setup` / `sinan-config`):**
- **Strongest quality-per-quota pairing (cross-vendor, requires explicit pair approval):** Builder `agy · gemini-4-neon-high · high` + Reviewer `codex · gpt-6.2-astra · high`. Preserves near-100% real-bug recall in 5–8 min/review while avoiding 18M+ Codex builder passes and adding cross-family diversity.
- **When to step up to `codex · gpt-6.2-astra · xhigh` reviewer:** Binding-class, provenance, or strict contract-scope work where extra scope-creep scrutiny justifies ~18% more reviewer tokens.
- **Avoid `claude-opus-5-5` at `xhigh` under 1200–1800s adapter caps:** Hit 7 timeouts across the Claude arm (6 × 1800s) and cross-review (1 × 1200s); prefer `high` when using Claude.
- **Do not use `gemini-4-carbon-high` or `gemini-4-neon-xhigh` as adversarial reviewers under 900s caps:** Both spent their budget in large pytest/mutant runs and timed out (`carbon` 2/2, `neon-xhigh` 1/2), and `neon-xhigh` still missed all 3 blocking regressions on the run that finished.
- **Fast zero-Codex fallback (`agy · gemini-4-neon-high · high` / `high`):** Good for low-risk hygiene, docs, or when Codex quota is exhausted, but expect weaker adversarial recall on subtle facade/compatibility regressions.
