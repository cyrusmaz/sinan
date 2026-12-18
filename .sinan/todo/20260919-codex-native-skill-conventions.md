---
added: 2026-09-19
found-during: user noticed Claude slash invocations in Codex skill descriptions and requested a broader consistency todo
owner: skills, Codex agent definitions, and installer
cost: source and installer edits, documentation audit, regression coverage, and the offline gate
blocks: nothing — deferred by user request to file a todo
tags: skills, bug
---

**What.** Make sinan's Codex-facing artifacts use Codex conventions, starting
with `$sinan-…` skill invocations instead of `/sinan-…`. Audit the shipped skill
metadata and bodies, companion resources, Codex agent definitions, and user
examples for other conventions copied from Claude; fix confirmed mismatches
and record the audit's scope and evidence.

**Why.** 9 of the 10 shipped `skills/*/SKILL.md` descriptions (line 3 in each,
all except `sinan-config`) advertise slash invocations. `install.sh` copies the
same source files into both `.claude/skills/` and `.agents/skills/`, so all 9
Codex descriptions inherit them. OpenAI's [Build skills documentation](https://learn.chatgpt.com/docs/build-skills#how-chatgpt-and-codex-use-skills),
checked 2026-09-19, documents `$` for mentioning a skill in Codex CLI/IDE
(and `/skills` for opening the selector). The advertised invocation therefore
does not match the documented Codex syntax. Other inconsistencies are audit
scope, not defects established by this filing.

**Gotchas.** Editing `.agents/skills/` alone is overwritten by reinstall.
`tests/portability.sh` requires source and self-hosted skills to be
byte-identical, and requires the same for fresh
installs. Any runtime-specific rendering must update these expectations while
retaining drift detection, installer overwrite safeguards, and repeat-install
coverage. Choose the source/rendering boundary during implementation; do not
maintain two independently drifting copies of the workflow.

Keep Claude invocations correct in Claude artifacts and label runtime-specific
examples in shared documentation. Do not globally replace slashes: filesystem
paths, shell commands, Codex's `/skills` selector, and explicitly labelled
Claude instructions are valid. `skills/sinan-run/runtime-boundaries.md`
already distinguishes native Codex and Claude dispatch; audit such distinctions
against the supported runtime and exposed tools before changing them. Optional
Codex metadata is not automatically a missing requirement. Follow AGENTS.md's
prose-anchor policy when adding regression coverage.

**Done when.**
- prose: All installed Codex skill descriptions and Codex invocation examples use `$sinan-…`; Claude examples retain `/sinan-…`, with the runtime identified wherever documentation is shared.
- prose: The implementation report records an audit of skill frontmatter, bodies and companion resources, Codex agent schemas and tool references, installation/discovery paths, and user-facing examples; every confirmed mismatch is corrected and supported by current official documentation or the supported runtime's actual interface.
- prose: Fresh installation, self-installation, and repeated installation reproduce the intended runtime-specific artifacts, with regression coverage retaining meaningful drift and overwrite checks.
- command: `tests/gate.sh HEAD`

**Files.**
`skills/sinan-run/SKILL.md:3` — representative of all 10 descriptions.
`skills/sinan-run/runtime-boundaries.md` — existing runtime distinctions.
`agents/codex/sinan_agent_builder.toml:1` — Codex builder definition.
`agents/codex/sinan_agent_reviewer.toml:1` — Codex reviewer definition.
`install.sh` — shared skill installation.
`tests/portability.sh` — self-hosted and fresh-install equality checks.
`README.md` — setup and invocation examples.
