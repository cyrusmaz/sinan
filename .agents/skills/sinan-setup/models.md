# Models and effort — the values a binding may take

Read at §2, before offering a Builder or Reviewer choice. A binding names a
runtime, an **exact model id**, and an effort level; this file is the set of
values those three fields may hold, and the pairings that are invalid. It
changes nothing in `SKILL.md`: not the never-weaker-than-builder ordering, not
the refusal to choose or substitute silently, not the requirement that the
user approve the pair.

**This list goes stale, and that is expected.** Models ship faster than
sinan releases. It exists so the question can be asked with real options
instead of remembered ones — it is not an authority over the host. A value the
user names that is absent here is not thereby wrong: bind it, and say plainly
that the list did not carry it. What proves a bound model can actually run is
`sinan-run`'s preflight availability probe, never this file.

Two rules hold regardless of what is listed:

- **Exact ids only.** Both CLIs accept family aliases — `claude --model opus`,
  a bare GPT family name — and both resolve them to whatever is current at
  that moment. A binding that names an alias records no decision and cannot be
  corroborated in a run report's trailers. Bind the full id.
- **Never name a model or effort from memory.** If it is not in this file and
  the user did not name it, ask. Do not offer a plausible id.

## Effort

`.sinan/bin/sinan-agent-run` validates effort before it launches anything
(`EFFORTS` in that file is the enforced list). Ordered weakest to strongest:

    low · medium · high · xhigh · max

`ultra` is additionally accepted for Codex roles — on some models only, see
below — and rejected for Antigravity (`agy`) and Claude roles, whose `--effort`
flags document exactly the five above.

Effort is where a loop's cost is decided, so it is worth deciding rather than
defaulting: `high` is the usual sweet spot, `xhigh` suits most coding and
agentic work on current frontier models, and `max` is for runs where
correctness outweighs cost. `low` and `medium` are real choices for a cheap
loop, not degraded ones.

The reviewer is never weaker than the builder in effort. The harness enforces
this mechanically against the shipped defaults; `sinan-run` enforces it against
the bindings at preflight.

## Antigravity (`agy`)

Antigravity exposes its live model catalogue directly from the CLI:

```bash
agy models
```

Confirm any `agy` binding against that output on the host.

<!-- sinan-models:agy:begin -->
Read from `agy models` on 2026-12-13 (subject to the same staleness warning as everything else here).

| Model family (catalogue slugs) | Effort levels accepted |
|---|---|
| `gemini-4-neon-{low,medium,high,xhigh}` (or base `gemini-4-neon`) | `low` `medium` `high` `xhigh` |
| `gemini-4-carbon-{low,medium,high}` (or base `gemini-4-carbon`) | `low` `medium` `high` |
| `gemini-4-hydrogen-{low,medium,high,xhigh}` (or base `gemini-4-hydrogen`) | `low` `medium` `high` `xhigh` |
| `claude-opus-5-5-{low,medium,high}` | `low` `medium` `high` |
| `claude-sonnet-5-5-{low,medium,high}` | `low` `medium` `high` |
<!-- sinan-models:agy:end -->

Invalid pairings:

- `ultra` with any `agy` model (`agy --effort` accepts `low`, `medium`, `high`,
  `xhigh`, `max` only).
- An effort-suffixed model slug whose suffix disagrees with the bound effort
  (for example `gemini-4-neon-low` with effort `high`); `sinan_defs.py` and
  `agy` both refuse mismatches. Either bind the matching catalogue slug
  (`gemini-4-neon-xhigh` · `xhigh`) or the unsuffixed versioned id
  (`gemini-4-neon` · `xhigh`).

Neither within `agy` nor across vendors is there a maintained strength ordering
to apply. `SKILL.md` requires the exact pair to be approved as policy instead.

## Codex

Check available models and effort levels in the host's Codex catalogue.
The table lists only effort levels Sinan accepts.

```bash
codex debug models            # live, network-refreshed
codex debug models --bundled  # the binary's offline fallback
```

<!-- sinan-models:codex:begin -->
Read from `codex debug models` on 2026-12-13 (subject to the same staleness warning as everything else here).

| Model id | Effort levels accepted |
|---|---|
| `gpt-6.3-astra` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6.2-sol` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6.2-astra` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6.1-terra` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6.1-sol` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6-astra` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6-sol` | `low` `medium` `high` `xhigh` `max` `ultra` |
| `gpt-6-luna` | `low` `medium` `high` `xhigh` `max` |
| `gpt-5.6-luna` | `low` `medium` `high` `xhigh` `max` |
<!-- sinan-models:codex:end -->

Invalid pairings:

- `max` on anything older than the GPT-5.6 family.
- `ultra` on `luna` models (`gpt-6-luna`, `gpt-5.6-luna`) or older; check the
  table above or `codex debug models` for which models offer `ultra`.
- `minimal` with any model. It exists in Codex's own client-side enum and in
  its published docs, but no model in the live catalogue advertises it and its
  server behaviour is unconfirmed — treat it as unavailable rather than
  offering it. `none` is not an effort at all; it belongs to a different
  configuration key.

A Codex role's sandbox is not set here: Codex adapter roles resolve it at launch
(defaulting to `workspace-write`; override with `--sandbox`: `read-only`,
`workspace-write`, or `danger-full-access`), while native Codex roles inherit
the parent session's sandbox and cannot take `--sandbox` via `sinan-preflight`.

## Claude

<!-- sinan-models:claude:begin -->
Checked 2026-12-13 against Anthropic's [model IDs](https://platform.claude.com/docs/en/about-claude/model-deprecations)
and [effort levels](https://platform.claude.com/docs/en/build-with-claude/effort).
Availability depends on the host account.

| Model id | Model | Effort levels accepted |
|---|---|---|
| `claude-fable-5-2` | Claude Fable 5.2 | all five |
| `claude-fable-5-1` | Claude Fable 5.1 | all five |
| `claude-fable-5` | Claude Fable 5 | all five |
| `claude-opus-5-5` | Claude Opus 5.5 | all five |
| `claude-opus-5` | Claude Opus 5 | all five |
| `claude-opus-4-8` | Claude Opus 4.8 | all five |
| `claude-opus-4-7` | Claude Opus 4.7 | all five |
| `claude-opus-4-6` | Claude Opus 4.6 | `low` `medium` `high` `max` — **no `xhigh`** |
| `claude-sonnet-5-5` | Claude Sonnet 5.5 | all five |
| `claude-sonnet-5` | Claude Sonnet 5 | all five |
| `claude-sonnet-4-6` | Claude Sonnet 4.6 | `low` `medium` `high` `max` — **no `xhigh`** |
| `claude-haiku-5-5` | Claude Haiku 5.5 | all five |
<!-- sinan-models:claude:end -->

`claude-mythos-5` exists with the same capabilities as Fable 5 but is
restricted to approved organizations; bind it only for a host that has it.

Invalid pairings fail the launch, not the binding, so they surface late —
check them here instead:

- `claude-opus-4-6` or `claude-sonnet-4-6` with `xhigh`. That level arrived
  with Opus 4.7 and does not exist on the 4.6 generation.
- Haiku 4.5 with any effort. Use an effort-capable model for a Sinan role.

Use the exact IDs shown. Never append a date suffix.

The strength ordering sinan applies within Claude, weakest first:

    haiku · sonnet · opus · fable / mythos
