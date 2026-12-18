#!/usr/bin/env python3
"""Shared Sinan vocabularies, definition validation, `.sinan/bindings.md`
grammar, and common git/status/markdown helpers — shared by sinan-agent-run,
sinan-preflight, sinan-config, sinan-todo, sinan-land, sinan-land-squash,
sinan-report, sinan-verify, and sinan-uninstall.

The scripts ship side by side in `.sinan/bin/` and must agree on the role
names, the effort and sandbox vocabularies and defaults, and the shape of a
Claude, Codex, or Antigravity definition: preflight must never pass what the
runner refuses mid-loop.
They must equally agree on the bindings grammar: sinan-preflight, sinan-config,
sinan-todo, sinan-land and sinan-land-squash all read `.sinan/bindings.md`
through this module, so the grammar lives once and cannot drift across readers
(design decisions 12 and 17). The trailer names are the same span:
sinan-preflight composes the block and sinan-report validates what the commits
carry, so one list answers both. The shared landing/status/markdown primitives
live here once for `sinan-land`, `sinan-land-squash`, `sinan-report`, and
`sinan-verify`. Each script imports this module from its own directory; it is
not an executable, and it is standard library only.
"""

from __future__ import annotations

import importlib
import json
import os
import re
import subprocess
import sys
from collections.abc import Iterator
from pathlib import Path
from typing import Any

MIN_PYTHON = (3, 11)
if sys.version_info < MIN_PYTHON:  # tomllib
    print("sinan: Python 3.11+ is required", file=sys.stderr)
    raise SystemExit(2)

decimal = importlib.import_module("decimal")
math = importlib.import_module("math")
tomllib = importlib.import_module("tomllib")

ROLES = ("builder", "reviewer")
CLAUDE_ROLE_NAMES = {
    "builder": "sinan-agent-builder",
    "reviewer": "sinan-agent-reviewer",
}
CODEX_ROLE_NAMES = {
    "builder": "sinan_agent_builder",
    "reviewer": "sinan_agent_reviewer",
}
AGY_ROLE_NAMES = {
    "builder": "sinan-agent-builder",
    "reviewer": "sinan-agent-reviewer",
}
CODEX_AGENT_NAME = re.compile(r"^[a-z0-9_]+$")
EFFORTS = ("low", "medium", "high", "xhigh", "max", "ultra")
CLAUDE_EFFORTS = frozenset(EFFORTS[:-1])
AGY_EFFORTS = CLAUDE_EFFORTS
CODEX_SANDBOXES = ("read-only", "workspace-write", "danger-full-access")
# Per-role defaults when `--sandbox` is omitted (measured 2026-12-16 against
# codex-cli 0.178.0 with --ignore-user-config): `read-only` blocks `/tmp`
# writes even with `--add-dir /tmp`, so both roles need `workspace-write` —
# builder adds `--add-dir` for git metadata in sinan-agent-run, and reviewer
# clones to `/tmp` via `.sinan/bin/sinan-clone`.
CODEX_DEFAULT_SANDBOXES = {
    "builder": "workspace-write",
    "reviewer": "workspace-write",
}
# The adapter's whole budget for one child, in seconds: the default its
# `--timeout-seconds` falls back to and the value sinan-preflight prints on the
# launch line. It is the run's only timeout — a host tool's foreground cap
# returns without stopping the child, so it must never be the one that fires
# (design decision 18).
ADAPTER_TIMEOUT_SECONDS = 1800.0
# Portable upper bound on adapter timeouts (in seconds): safely within signed
# 32-bit poll(2) milliseconds (2,147,483,647 ms), Python's C _PyTime_t, and
# Claude's millisecond Bash timeout env vars so subprocess.Popen.communicate()
# never raises OverflowError after spawning a child process group.
ADAPTER_MAX_TIMEOUT_SECONDS = 2_147_483.0
# Execution settings are passed at launch, never pinned in a definition.
CODEX_FORBIDDEN_KEYS = ("model", "model_reasoning_effort", "sandbox_mode")
AGY_FORBIDDEN_KEYS = ("model", "effort", "commandExecutionPolicy")
# Custom agy agents without an explicit tools list default to read-only
# (measured 2026-12-03 against agy 1.5.23: omitting tools strips edit_file,
# write_file, and run_command from the session).
AGY_REQUIRED_TOOLS = ("read_file", "edit_file", "write_file", "run_command")
# The frontmatter fields sinan reads and rewrites. They are constrained to
# plain YAML scalars, so no YAML dependency is needed.
CLAUDE_FIELDS = frozenset({"name", "model", "effort"})

# The `Sinan-*` trailer block every loop commit carries, and the whole
# `Sinan-Role` vocabulary, defined here once. sinan-preflight composes the
# block's per-commit half through per_commit_lines() and interpolates its
# actor lines from the resolved actors; sinan-report validates what the commits
# carry against trailer_fields() and the role vocabulary. One owner means the
# role vocabulary cannot diverge between them — but the actor field set is
# shared by pinning, not by construction: a field added to trailer_fields()
# does not change what sinan-preflight emits, and tests/preflight.sh is what
# catches that.
#
# `Sinan-Role` has exactly three values (design decision 14):
#   worker       — a build iteration's first-pass commits.
#   fixer        — a later iteration's commits applying confirmed findings.
#   orchestrator — the orchestrator's own report and docs commits, which no
#                  builder authors and which are not build iterations.
# BUILD_ROLES is the pair the per-commit instruction names, because that
# instruction addresses the builder and a builder never commits as the
# orchestrator. sinan-report validates against SINAN_ROLES and reports the
# orchestrator's commits apart from the build iterations.
BUILD_ROLES = ("worker", "fixer")
ORCHESTRATOR_ROLE = "orchestrator"
SINAN_ROLES = (*BUILD_ROLES, ORCHESTRATOR_ROLE)
TRAILER_ACTORS = ("Orchestrator", "Builder", "Reviewer")
# Only the two launch boundaries carry a Launch field; the orchestrator is the
# session itself and has none.
TRAILER_LAUNCHED = ("Builder", "Reviewer")
TRAILER_LAUNCHES = ("native", "adapter")


def resolve_codex_sandbox(role: str, explicit: str | None) -> str:
    """Resolve the effective Codex adapter sandbox for `role`.

    An explicit `--sandbox` value overrides the role default; omitting it
    selects `CODEX_DEFAULT_SANDBOXES[role]`.
    """
    if explicit is not None:
        return explicit
    return CODEX_DEFAULT_SANDBOXES[role]


def actor_trailer_fields() -> tuple[str, ...]:
    """The 11 actor `Sinan-*` trailers (orchestrator, builder, reviewer), in block order."""
    names: list[str] = []
    for actor in TRAILER_ACTORS:
        names.append(f"Sinan-{actor}-Runtime")
        if actor in TRAILER_LAUNCHED:
            names.append(f"Sinan-{actor}-Launch")
        names.append(f"Sinan-{actor}-Model")
        names.append(f"Sinan-{actor}-Effort")
    return tuple(names)


def trailer_fields() -> tuple[str, ...]:
    """Every `Sinan-*` trailer name a loop commit must carry, in block order."""
    return ("Sinan-Iteration", "Sinan-Role", *actor_trailer_fields())


def per_commit_lines() -> tuple[str, str]:
    """The block's two per-commit lines, as sinan-preflight emits them.

    The placeholders are the builder's instruction, so the role line names
    BUILD_ROLES only. Emitted here rather than in sinan-preflight so the one
    owner of the vocabulary is also what prints it.
    """
    return (
        "Sinan-Iteration: <i>/<N>",
        f"Sinan-Role: <{' | '.join(BUILD_ROLES)}>",
    )


class DefinitionError(Exception):
    """An installed agent definition is missing or malformed."""


class BindingError(Exception):
    """A `.sinan/bindings.md` binding is present but unusable."""


RUNTIMES = {"claude": "Claude Code", "codex": "Codex", "agy": "Antigravity"}
STAMPED_FIELDS = ("model", "effort")
# Family selectors and placeholders are not model ids. A binding must name the
# exact id the runtime reports back, or the trailers record a lie.
FAMILY_ALIASES = frozenset(
    {
        "opus",
        "sonnet",
        "haiku",
        "fable",
        "mythos",
        "claude",
        "gpt",
        "codex",
        "gemini",
        "agy",
        "antigravity",
        "default",
        "latest",
        "best",
        "inherit",
        "auto",
    }
)
MODEL_CHARS = re.compile(r"[A-Za-z0-9][A-Za-z0-9._\-\[\]]*")


# --- bindings ----------------------------------------------------------------
# The `- **Key:** value` grammar of `.sinan/bindings.md`, and the one answer
# every reader of the `Default branch`, `Tags`, `Auto-land`, `Timeout`, and
# `Rounds` bindings takes. It lives here so sinan-preflight, sinan-config,
# sinan-todo, sinan-land, and sinan-land-squash share one implementation.

BINDING_LINE = re.compile(r"^\s*-\s+\*\*([^*]+?):\*\*\s*(.*?)\s*$")


def strip_code(value: str) -> str:
    """A binding value with its leading and trailing backtick runs removed.

    Not a code-span match: it takes the outermost backticks off whatever is
    there, so an interior one stays. `release`-x resolves to release`-x — the
    text the host wrote minus the delimiter it opened with, and never a
    rewritten release-x, which would name a branch the host never wrote,
    silently, since that is a legal refname too.

    Measured, from bin/:
        python3 -c 'from sinan_defs import strip_code as s; print(s("`x`-y"))'
    prints x`-y.
    """
    return value.strip().strip("`").strip()


def read_bindings(path: Path) -> dict[str, str]:
    """Binding lines `- **Key:** value`, keyed by lower-cased name."""
    return parse_bindings(path.read_text(encoding="utf-8"))


def parse_bindings(text: str) -> dict[str, str]:
    bindings: dict[str, str] = {}
    for line in text.splitlines():
        match = BINDING_LINE.match(line)
        if match:
            bindings[match.group(1).strip().lower()] = match.group(2)
    return bindings


def split_triple(value: str) -> list[str]:
    parts = [strip_code(p) for p in value.split("·")]
    if len(parts) == 1:
        parts = [strip_code(p) for p in value.split("/")]
    return parts


def validate_selection(label: str, runtime: str, model: str, effort: str) -> None:
    if runtime not in RUNTIMES:
        raise BindingError(
            f"{label}: runtime {runtime!r} is not one of {', '.join(RUNTIMES)}"
        )
    if not model:
        raise BindingError(f"{label}: no model id")
    if MODEL_CHARS.fullmatch(model) is None or "/" in model or " " in model:
        raise BindingError(f"{label}: {model!r} is not a model id")
    is_alias = model.lower() in FAMILY_ALIASES or not any(c.isdigit() for c in model)
    if runtime == "claude" and not model.lower().startswith("claude-"):
        is_alias = True
    if is_alias:
        raise BindingError(
            f"{label}: {model!r} is a family alias, not an exact model id — "
            "bind the id the runtime reports back (for example claude-opus-5, "
            "gpt-5.6-sol)"
        )
    if not effort:
        raise BindingError(f"{label}: no effort")
    allowed = frozenset(EFFORTS) if runtime == "codex" else CLAUDE_EFFORTS
    if effort not in allowed:
        raise BindingError(
            f"{label}: effort {effort!r} is not one of "
            f"{', '.join(e for e in EFFORTS if e in allowed)} for {RUNTIMES[runtime]}"
        )
    if runtime == "agy":
        lower_model = model.lower()
        for suffix in AGY_EFFORTS:
            if lower_model.endswith(f"-{suffix}") and suffix != effort:
                raise BindingError(
                    f"{label}: model {model!r} effort suffix {suffix!r} "
                    f"conflicts with effort {effort!r}"
                )


def role_selection(role: str, raw: str) -> tuple[str, str, str]:
    parts = split_triple(raw)
    if len(parts) != 3:
        raise BindingError(
            f"{role.capitalize()} binding {raw.strip()!r} is not a "
            "`runtime · exact model id · effort` triple"
        )
    runtime, model, effort = parts
    validate_selection(f"{role.capitalize()} binding", runtime, model, effort)
    return runtime, model, effort


def validate_role_pair(roles: dict[str, tuple[str, str, str]]) -> str | None:
    """Reject a weaker reviewer where an ordering exists; otherwise name the limit.

    Claude family tiers are the maintained ordering, not a ranking of model
    generations. Codex has no maintained model ordering here. Model equality
    needs no ranking, and effort is ordered for every runtime pair.
    """
    if not all(role in roles for role in ROLES):
        return None
    builder, reviewer = roles["builder"], roles["reviewer"]
    if EFFORTS.index(reviewer[2]) < EFFORTS.index(builder[2]):
        raise BindingError("Reviewer effort is weaker than Builder effort")
    if builder[:2] == reviewer[:2]:
        return None
    if builder[0] == reviewer[0] == "claude":
        tiers = {"haiku": 1, "sonnet": 2, "opus": 3, "fable": 4, "mythos": 4}
        families = [model.split("-")[1] for _, model, _ in (builder, reviewer)]
        if all(family in tiers for family in families):
            if tiers[families[1]] < tiers[families[0]]:
                raise BindingError(
                    "Reviewer model family is weaker than Builder model family"
                )
            # Different versions within a tier have no maintained ordering.
            if tiers[families[1]] > tiers[families[0]]:
                return None
    return "Model strength is not ordered for this exact pair; user approval of the pair is required."


# The default tracker tag vocabulary and tag shape (design decisions 16 and 17).
# Declared once here so sinan-todo, bound_tags(), and the portability harness
# cannot drift.
DEFAULT_TAGS = (
    "bin",
    "skills",
    "tests",
    "docs",
    "ci",
    "bug",
    "hygiene",
    "design",
    "experiment",
    "paid",
    "draft",
)
TAG_PATTERN = re.compile(r"^[a-z0-9][a-z0-9-]*$")


def bound_tags(bindings: dict[str, str]) -> tuple[str, ...] | None:
    """The host's `Tags` binding, or None when it binds none.

    A present-but-empty binding or a non-tag element is refused by name, never
    read as no binding at all: the line exists to replace DEFAULT_TAGS, so
    falling through would file against a set the host bound away from.
    """
    bound = bindings.get("tags")
    if bound is None:
        return None
    value = strip_code(bound)
    declared = [part.strip() for part in value.split(",") if part.strip()]
    if not declared:
        raise BindingError(
            "the Tags binding in .sinan/bindings.md declares no tag — "
            "write the vocabulary on that line, or delete the line to take "
            f"sinan-todo's built-in set: {' '.join(DEFAULT_TAGS)}"
        )
    for tag in declared:
        if TAG_PATTERN.fullmatch(tag) is None:
            raise BindingError(
                f"the Tags binding in .sinan/bindings.md declares '{tag}', "
                "which is not a tag: lowercase letters, digits and hyphens, "
                "separated by commas. A space-separated list is one tag no "
                "entry can carry."
            )
    return tuple(declared)


def bound_default_branch(bindings: dict[str, str]) -> str | None:
    """The host's `Default branch` binding, or None when it binds none.

    A present-but-empty binding, a NUL-bearing value, `'HEAD'`, or a
    remote-tracking spelling (`origin/<name>`) is refused by name, never read
    as no binding at all: the line exists precisely to outrank origin/HEAD
    discovery, so falling through would land the run on the branch the host
    bound away from, and say nothing. A refusal names the broken line instead.
    """
    bound = bindings.get("default branch")
    if bound is None:
        return None
    value = strip_code(bound)
    if not value:
        raise BindingError(
            "the Default branch binding in .sinan/bindings.md is present but"
            " empty — repair it with the user"
        )
    # A NUL cannot name a branch, and it is the one byte a value may hold that
    # a bash command substitution silently drops: sinan-land would land on the
    # shortened name while this script kept the long one. Refused here, so
    # both readers stop on it instead of resolving to two branches.
    if "\x00" in value:
        raise BindingError(
            "the Default branch binding in .sinan/bindings.md holds a NUL"
            " byte, which no branch name may carry — repair it with the user"
        )
    if value == "HEAD":
        raise BindingError(
            "the Default branch binding in .sinan/bindings.md is 'HEAD', "
            "which is not a branch name — repair it with the user"
        )
    if value.startswith("origin/"):
        raise BindingError(
            f"the Default branch binding in .sinan/bindings.md is {value!r}, "
            "which is not a branch name (bind the branch name without the "
            "'origin/' prefix) — repair it with the user"
        )
    return value


AUTO_LAND_VALUES = ("on", "off")
AUTO_LAND_DEFAULT = "on"


def validate_auto_land(value: str) -> str:
    """Validate an explicit `auto-land` setting value (`on` or `off`)."""
    normalized = value.lower()
    if normalized not in AUTO_LAND_VALUES:
        raise BindingError(
            f"auto-land: {value!r} is not one of {', '.join(AUTO_LAND_VALUES)}"
        )
    return normalized


def bound_auto_land(bindings: dict[str, str]) -> str | None:
    """The host's `Auto-land` binding (`'on'` or `'off'`), or None when omitted.

    A present-but-empty or invalid binding is refused by name, never silently
    treated as omitted: a typo like `Auto-land: false` must fail closed instead
    of silently landing onto the default branch.
    """
    bound = bindings.get("auto-land")
    if bound is None:
        return None
    value = strip_code(bound).lower()
    if not value:
        raise BindingError(
            "the Auto-land binding in .sinan/bindings.md is present but empty — "
            "bind 'on' or 'off', or delete the line to default to 'on'"
        )
    if value not in AUTO_LAND_VALUES:
        raise BindingError(
            f"the Auto-land binding in .sinan/bindings.md is {value!r}, "
            f"which is not one of {', '.join(AUTO_LAND_VALUES)} — "
            "bind 'on' or 'off', or delete the line to default to 'on'"
        )
    return value


ROUNDS_DEFAULT = (3, 6)
TIMEOUT_PATTERN = re.compile(
    r"^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"
)
ROUNDS_PATTERN = re.compile(r"^(0|[1-9][0-9]*)/(0|[1-9][0-9]*)$")


def format_timeout(value: float) -> str:
    """Format a validated positive finite timeout in seconds without scientific notation."""
    if not math.isfinite(value) or value <= 0 or value > ADAPTER_MAX_TIMEOUT_SECONDS:
        raise ValueError(
            "timeout must be positive, finite, and at most "
            f"{int(ADAPTER_MAX_TIMEOUT_SECONDS)}: {value!r}"
        )
    if value.is_integer():
        return str(int(value))
    return format(decimal.Decimal(str(value)), "f")


def _parse_timeout(value: str) -> float | None:
    if TIMEOUT_PATTERN.fullmatch(value) is None:
        return None
    try:
        dec = decimal.Decimal(value)
    except decimal.InvalidOperation:
        return None
    if not dec.is_finite() or dec <= 0:
        return None
    if dec > decimal.Decimal(int(ADAPTER_MAX_TIMEOUT_SECONDS)):
        return None
    seconds = float(value)
    if not math.isfinite(seconds) or seconds <= 0:
        return None
    if seconds > ADAPTER_MAX_TIMEOUT_SECONDS:
        return None
    return seconds


def validate_timeout(value: str) -> float:
    """Validate an explicit `timeout` setting value (0 < seconds <= ADAPTER_MAX_TIMEOUT_SECONDS)."""
    seconds = _parse_timeout(value)
    if seconds is None:
        max_str = format_timeout(ADAPTER_MAX_TIMEOUT_SECONDS)
        raise BindingError(
            f"timeout: {value!r} is not a positive finite number of seconds "
            f"(at most {max_str})"
        )
    return seconds


def bound_timeout(bindings: dict[str, str]) -> float | None:
    """The host's `Timeout` binding in seconds, or None when omitted.

    A present-but-empty or invalid binding is refused by name, never silently
    treated as omitted: a typo, non-positive value, or value above
    `ADAPTER_MAX_TIMEOUT_SECONDS` must fail closed instead of silently falling
    back to `ADAPTER_TIMEOUT_SECONDS`.
    """
    bound = bindings.get("timeout")
    if bound is None:
        return None
    value = strip_code(bound)
    default_str = format_timeout(ADAPTER_TIMEOUT_SECONDS)
    max_str = format_timeout(ADAPTER_MAX_TIMEOUT_SECONDS)
    if not value:
        raise BindingError(
            "the Timeout binding in .sinan/bindings.md is present but empty — "
            f"bind a positive finite number of seconds (at most {max_str}), or "
            f"delete the line to default to {default_str}"
        )
    seconds = _parse_timeout(value)
    if seconds is None:
        raise BindingError(
            f"the Timeout binding in .sinan/bindings.md is {value!r}, "
            f"which is not a positive finite number of seconds (at most {max_str}) — "
            f"bind a positive finite number of seconds (at most {max_str}), or "
            f"delete the line to default to {default_str}"
        )
    return seconds


def format_rounds(rounds: tuple[int, int]) -> str:
    """Format a validated `(soft, hard)` round budget as `<soft>/<hard>`."""
    return f"{rounds[0]}/{rounds[1]}"


def _parse_rounds(value: str) -> tuple[int, int] | str:
    match = ROUNDS_PATTERN.fullmatch(value)
    if match is None:
        return "format"
    try:
        soft, hard = int(match.group(1)), int(match.group(2))
    except ValueError:
        return "format"
    if soft < 1 or hard < 1:
        return "positive"
    if soft > hard:
        return "order"
    return (soft, hard)


def validate_rounds(value: str) -> tuple[int, int]:
    """Validate an explicit `rounds` setting value (`<soft>/<hard>`, `1 <= soft <= hard`)."""
    parsed = _parse_rounds(value)
    if isinstance(parsed, str):
        if parsed == "order":
            raise BindingError(
                f"rounds: {value!r} has soft cap greater than hard cap "
                "(require 1 <= soft <= hard)"
            )
        raise BindingError(
            f"rounds: {value!r} is not '<soft>/<hard>' positive integers "
            "(1 <= soft <= hard)"
        )
    return parsed


def bound_rounds(bindings: dict[str, str]) -> tuple[int, int] | None:
    """The host's `Rounds` binding (`(soft, hard)`), or None when omitted.

    A present-but-empty or invalid binding is refused by name, never silently
    treated as omitted: a malformed value or inverted cap (`4/3`) must fail
    closed instead of silently falling back to `3/6`.
    """
    bound = bindings.get("rounds")
    if bound is None:
        return None
    value = strip_code(bound)
    default_str = format_rounds(ROUNDS_DEFAULT)
    if not value:
        raise BindingError(
            "the Rounds binding in .sinan/bindings.md is present but empty — "
            "bind '<soft>/<hard>' with positive integers (1 <= soft <= hard), "
            f"or delete the line to default to '{default_str}'"
        )
    parsed = _parse_rounds(value)
    if isinstance(parsed, str):
        if parsed == "order":
            raise BindingError(
                f"the Rounds binding in .sinan/bindings.md is {value!r}, "
                "which has soft cap greater than hard cap "
                "(require 1 <= soft <= hard) — "
                f"repair it or delete the line to default to '{default_str}'"
            )
        raise BindingError(
            f"the Rounds binding in .sinan/bindings.md is {value!r}, "
            "which is not '<soft>/<hard>' positive integers "
            "(1 <= soft <= hard) — "
            f"repair it or delete the line to default to '{default_str}'"
        )
    return parsed


def split_frontmatter(
    text: str, path: Path, runtime_label: str = "Claude"
) -> tuple[str, str]:
    if not text.startswith("---\n"):
        raise DefinitionError(
            f"{runtime_label} agent definition has no frontmatter: {path}"
        )
    closing = text.find("\n---\n", 4)
    if closing < 0:
        raise DefinitionError(
            f"{runtime_label} agent definition has unterminated frontmatter: {path}"
        )
    return text[4:closing], text[closing + len("\n---\n") :]


def all_frontmatter_fields(frontmatter: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    for line in frontmatter.splitlines():
        key, separator, value = line.partition(":")
        if separator and key.strip():
            fields[key.strip()] = value.strip().strip("'\"")
    return fields


def frontmatter_list_field(frontmatter: str, name: str) -> list[str]:
    """Read a plain YAML block sequence (`name:\n  - item`) from frontmatter."""
    items: list[str] = []
    in_list = False
    for line in frontmatter.splitlines():
        if not in_list:
            key, separator, value = line.partition(":")
            if separator and key.strip() == name:
                if value.strip().startswith("[") and value.strip().endswith("]"):
                    inner = value.strip()[1:-1]
                    return [
                        p.strip().strip("'\"") for p in inner.split(",") if p.strip()
                    ]
                in_list = True
            continue
        stripped = line.strip()
        if not stripped:
            continue
        if line[:1].isspace() and stripped.startswith("- "):
            items.append(stripped[2:].strip().strip("'\""))
        else:
            break
    return items


def load_agy_definition(path: Path, role: str) -> tuple[str, dict[str, str]]:
    """Parse and validate an Antigravity role definition; return (body, fields)."""
    role_name = AGY_ROLE_NAMES[role]
    if not path.is_file():
        raise DefinitionError(
            f"installed Antigravity agent definition not found: {path}"
        )
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        raise DefinitionError(
            f"cannot read Antigravity agent definition {path}: {exc}"
        ) from exc
    frontmatter, body = split_frontmatter(text, path, runtime_label="Antigravity")
    fields = all_frontmatter_fields(frontmatter)
    if fields.get("name") != role_name:
        raise DefinitionError(
            f"Antigravity agent name {fields.get('name')!r} does not match {role_name!r}"
        )
    if not fields.get("description"):
        raise DefinitionError(f"Antigravity agent {path} has no description")
    for forbidden in AGY_FORBIDDEN_KEYS:
        if forbidden in fields:
            raise DefinitionError(
                f"Antigravity agent {path} must not set {forbidden}; pass it at launch"
            )
    tools = frontmatter_list_field(frontmatter, "tools")
    missing_tools = [t for t in AGY_REQUIRED_TOOLS if t not in tools]
    if missing_tools:
        raise DefinitionError(
            f"Antigravity agent {path} is missing required tools: {', '.join(missing_tools)}"
        )
    if not body.strip():
        raise DefinitionError(f"Antigravity agent {path} has no role instructions")
    return body, fields


def frontmatter_fields(frontmatter: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    for line in frontmatter.splitlines():
        key, separator, value = line.partition(":")
        if separator and key in CLAUDE_FIELDS:
            fields[key] = value.strip().strip("'\"")
    return fields


def read_claude_definition(path: Path) -> tuple[str, dict[str, str]]:
    """The definition's text and its sinan frontmatter fields."""
    if not path.is_file():
        raise DefinitionError(f"installed Claude agent definition not found: {path}")
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        raise DefinitionError(
            f"cannot read Claude agent definition {path}: {exc}"
        ) from exc
    return text, frontmatter_fields(split_frontmatter(text, path)[0])


def stamp_claude_text(text: str, path: Path, model: str, effort: str) -> str:
    frontmatter, body = split_frontmatter(text, path)
    lines = frontmatter.splitlines()
    wanted = {"model": model, "effort": effort}
    seen: set[str] = set()
    for index, line in enumerate(lines):
        key, separator, _ = line.partition(":")
        if separator and key in wanted:
            lines[index] = f"{key}: {wanted[key]}"
            seen.add(key)
    for key in STAMPED_FIELDS:
        if key not in seen:
            lines.append(f"{key}: {wanted[key]}")
    return "---\n" + "\n".join(lines) + "\n---\n" + body


def load_codex_definition(path: Path, role: str) -> dict[str, Any]:
    """Parse and validate a Codex role definition; return its TOML table."""
    role_name = CODEX_ROLE_NAMES[role]
    if not path.is_file():
        raise DefinitionError(f"installed Codex agent definition not found: {path}")
    try:
        with path.open("rb") as handle:
            data = tomllib.load(handle)
    except tomllib.TOMLDecodeError as exc:
        raise DefinitionError(f"invalid Codex agent TOML {path}: {exc}") from exc
    if data.get("name") != role_name:
        raise DefinitionError(
            f"Codex agent name {data.get('name')!r} does not match {role_name!r}"
        )
    if CODEX_AGENT_NAME.fullmatch(role_name) is None:
        raise DefinitionError(
            f"Codex agent name {role_name!r} must use lowercase letters, digits, and underscores"
        )
    for forbidden in CODEX_FORBIDDEN_KEYS:
        if forbidden in data:
            raise DefinitionError(
                f"Codex agent {path} must not set {forbidden}; pass it at launch"
            )
    for key in ("description", "developer_instructions"):
        value = data.get(key)
        if not isinstance(value, str) or not value.strip():
            raise DefinitionError(f"Codex agent {path} has no {key}")
    return data


def split_lf_lines(text: str) -> list[str]:
    """Split text strictly on LF (`\\n`), stripping an optional trailing CR (`\\r`).

    Unlike `str.splitlines()`, Unicode line separators (such as U+2028,
    U+2029, or U+0085) never break lines, preserving valid RFC 8259 JSON
    string payloads across NDJSON/JSONL streams. A single trailing LF does
    not produce a phantom trailing empty line.
    """
    raw_lines = text.split("\n")
    if raw_lines and raw_lines[-1] == "":
        raw_lines.pop()
    return [line.removesuffix("\r") for line in raw_lines]


def claude_result_payload(stdout: str) -> dict[str, Any]:
    """The one JSON result object in a `claude --print --output-format json`
    stdout.

    The CLI does not keep stdout clean: measured 2026-08-25, an MCP client
    diagnostic ("Client.listTools() called but server does not advertise
    tools capability - returning empty list") followed the result object, so
    parsing the whole stream broke a probe whose own call had succeeded.
    Non-JSON lines are skipped; exactly one JSON object must remain, with the
    CLI's own `"type": "result"` marker breaking ties. Raises ValueError
    naming what stdout held instead — sinan-preflight and sinan-agent-run wrap
    it in their own named failures.
    """
    try:
        whole = json.loads(stdout)
    except json.JSONDecodeError:
        whole = None
    if isinstance(whole, dict):
        return whole
    if whole is not None:
        raise ValueError("stdout is JSON but not an object")
    objects: list[dict[str, Any]] = []
    for raw_line in split_lf_lines(stdout):
        line = raw_line.strip(" \t")
        if not line.startswith("{"):
            continue
        try:
            candidate = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(candidate, dict):
            objects.append(candidate)
    if not objects:
        raise ValueError("no JSON result object on stdout")
    if len(objects) > 1:
        results = [obj for obj in objects if obj.get("type") == "result"]
        if len(results) != 1:
            raise ValueError(
                f"{len(objects)} JSON objects on stdout and {len(results)} "
                f'marked "type": "result"'
            )
        return results[0]
    return objects[0]


def agy_stream_result(stdout: str) -> tuple[dict[str, Any] | None, dict[str, Any], int]:
    """Parse `agy --output-format stream-json` NDJSON into (init, result, event_count).

    Measured 2026-12-03 against agy 1.5.23: `--output-format json` omits the
    active model and agent, while `--output-format stream-json` opens with an
    `init` event carrying `init.model` and `init.agent` and closes with a
    `result` event carrying `status`, `response`, `error`, and `usage`.
    Fails closed on malformed JSONL or a missing `result` event.
    """
    init_payload: dict[str, Any] | None = None
    result_payload: dict[str, Any] | None = None
    event_count = 0
    for line_number, line in enumerate(split_lf_lines(stdout), start=1):
        if not line.strip(" \t"):
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ValueError(f"malformed JSONL at line {line_number}: {exc}") from exc
        event_obj = event if isinstance(event, dict) else None
        if event_obj is None:
            raise ValueError(f"JSONL event at line {line_number} is not an object")
        event_count += 1
        kind = event_obj.get("event")
        if kind == "init" and isinstance(event_obj.get("init"), dict):
            init_payload = event_obj["init"]
        elif kind == "result" and isinstance(event_obj.get("result"), dict):
            result_payload = event_obj["result"]
    if event_count == 0:
        raise ValueError("no JSONL events on stdout")
    if result_payload is None:
        raise ValueError("no result event in stream")
    return init_payload, result_payload, event_count


# --- markdown & report header helpers ----------------------------------------
# Shared by sinan-report, sinan-land, and sinan-verify.


STATUS_IN_PROGRESS_RE = re.compile(r"^in[\s-]progress($|[^A-Za-z0-9])", re.IGNORECASE)


LineIterator = Iterator[str]
FenceLineIterator = Iterator[tuple[int, str, bool]]


def _leading_indent(line: str) -> tuple[int, str]:
    """Measure leading ASCII space/tab indentation (4-column tab stops)."""
    col = 0
    idx = 0
    for ch in line:
        if ch == " ":
            col += 1
            idx += 1
        elif ch == "\t":
            col += 4 - (col % 4)
            idx += 1
        else:
            break
    return col, line[idx:]


def _iter_fenced_lines(text: str) -> FenceLineIterator:
    """Yield `(lineno, line, is_fenced)` across Markdown fenced code blocks.

    Splits on LF only (stripping an optional trailing CR) via `split_lf_lines`
    so control characters like form feed (`\\x0c`) or U+2028 never create
    phantom line breaks and a trailing LF never invents an extra line number.
    Measures leading indentation strictly over ASCII spaces (`+1`) and tabs
    (advancing to the next 4-column tab stop) without stripping non-ASCII or
    control whitespace. Outside a fence, accepts opening delimiters (at least 3
    backticks or tildes; backtick info strings may not contain backticks) at
    any leading space/tab column so list-contained fences are preserved, and
    records the opener's column. Inside a fence, tracks delimiter character
    (`` ` `` vs `~`) and minimum length, recognizing a closing delimiter only
    at column `<= opener_col + 3` with the same character, at least the opening
    length, and no trailing info string (optional trailing spaces/tabs only).
    This is line-oriented fence tracking, not full CommonMark block-container
    parsing. Opening and closing delimiter lines are marked fenced.
    """
    fence_char = ""
    fence_len = 0
    fence_col = 0
    for lineno, line in enumerate(split_lf_lines(text), start=1):
        indent_col, after_indent = _leading_indent(line)
        if not fence_char:
            if after_indent.startswith(("```", "~~~")):
                ch = after_indent[0]
                run = len(after_indent) - len(after_indent.lstrip(ch))
                rest = after_indent[run:]
                if ch == "~" or "`" not in rest:
                    fence_char = ch
                    fence_len = run
                    fence_col = indent_col
                    yield lineno, line, True
                    continue
            yield lineno, line, False
        else:
            yield lineno, line, True
            if indent_col <= fence_col + 3:
                closing = after_indent.rstrip(" \t")
                if len(closing) >= fence_len and set(closing) == {fence_char}:
                    fence_char = ""
                    fence_len = 0
                    fence_col = 0


def iter_unfenced_lines(text: str) -> LineIterator:
    """Yield lines outside Markdown fenced code blocks (``` / ~~~).

    Delegates to `_iter_fenced_lines()`, splitting on LF only (stripping
    trailing CR) and tracking opener indentation, delimiter character, and
    minimum closing length (line-oriented fence tracking, not full CommonMark
    block-container parsing).
    """
    for _lineno, line, is_fenced in _iter_fenced_lines(text):
        if not is_fenced:
            yield line


def fenced_line_numbers(text: str) -> set[int]:
    """Return 1-based line numbers inside Markdown fenced code blocks.

    Opening and closing delimiter lines are included. Shares line-oriented,
    delimiter-aware fence tracking with `iter_unfenced_lines()`.
    """
    return {
        lineno for lineno, _line, is_fenced in _iter_fenced_lines(text) if is_fenced
    }


def status_is_in_progress(text: str) -> bool:
    """Whether a report header's `**Status:**` still reads `in progress`.

    Only the top-level header (before the first `## ` heading and outside
    fenced code blocks) is inspected, so a quoted skeleton example later in
    the report never triggers a false refusal.
    """
    for line in iter_unfenced_lines(text):
        stripped = line.strip()
        if stripped.startswith("## "):
            break
        if stripped.lower().startswith("**status:**"):
            value = stripped[len("**status:**") :].strip()
            if STATUS_IN_PROGRESS_RE.match(value):
                return True
    return False


# --- shared landing & git status primitives ----------------------------------
# Shared by bin/sinan-land and bin/sinan-land-squash (D9: two readers), with
# tests/portability.sh holding bin/sinan-clone's Bash copy of
# is_unreadable_status_line in behavioral parity.


def git_error(output: str) -> str:
    """Return the highest-severity diagnostic line from git stderr/stdout.

    Prefers `fatal:`, then `error:`, then `warning:`, so a leading benign
    warning never outranks the fatal error after it; falls back to the first
    non-blank line. Splits on LF only to preserve git record boundaries.
    """
    lines = [line.rstrip("\r") for line in output.split("\n")]
    for prefix in ("fatal:", "error:", "warning:"):
        for line in lines:
            if line.startswith(prefix):
                return line
    for line in lines:
        if line.strip():
            return line
    return ""


def _to_fs_bytes(value: str | Path) -> bytes:
    """Encode an argv/path string to raw UTF-8/surrogateescape bytes.

    Passing bytes to subprocess.run bypasses sys.getfilesystemencoding(), so
    UTF-8 bound branch names (e.g. `déve`) and legal non-UTF-8 refs round-trip
    even under `LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0`.
    """
    return str(value).encode("utf-8", "surrogateescape")


def git_run(
    cwd: Path,
    *args: str,
    input_bytes: bytes | None = None,
    lc_all_c: bool = False,
) -> subprocess.CompletedProcess[bytes]:
    """Run git in `cwd` via subprocess cwd (not `-C`), capturing raw bytes."""
    run_env = os.environ.copy()
    if lc_all_c:
        run_env["LC_ALL"] = "C"
    cmd = [b"git", *(_to_fs_bytes(a) for a in args)]
    return subprocess.run(
        cmd,
        cwd=_to_fs_bytes(cwd),
        input=input_bytes,
        capture_output=True,
        env=run_env,
        check=False,
    )


def git_opt(cwd: Path, *args: str) -> str | None:
    """Run git in `cwd`; return stdout with trailing CR/LF stripped on rc 0, else None."""
    proc = git_run(cwd, *args)
    if proc.returncode != 0:
        return None
    return proc.stdout.decode("utf-8", "surrogateescape").rstrip("\r\n")


def merge_result_tree(repo: Path, default_tip: str, branch_tip: str) -> str:
    """Predict the default-first merge without changing the index, refs or checkout."""
    proc = git_run(repo, "merge-tree", "--write-tree", default_tip, branch_tip)
    # Even a conflicted merge prints a tree ID. Never certify it.
    if proc.returncode == 1:
        raise ValueError("merge conflicts: " + proc.stdout.decode("utf-8", "replace").strip())
    if proc.returncode:
        raise ValueError("git merge-tree failed: " + git_error(proc.stderr.decode("utf-8", "replace")))
    tree = proc.stdout.partition(b"\n")[0]
    if not re.fullmatch(rb"[0-9a-f]{40}(?:[0-9a-f]{24})?", tree):
        raise ValueError("git merge-tree did not return a tree ID")
    return tree.decode("ascii")


def resolve_abs_path(raw: str, base_cwd: Path) -> Path:
    """Resolve an absolute physical path even when the leaf directory is gone.

    For an existing directory, resolves the directory itself. For a file or
    removed leaf whose parent exists, resolves the existing parent physically
    and preserves the leaf name (so a symlink inside a worktree still reports
    its path inside that worktree). When neither the path nor its parent
    exists, preserves the uncollapsed spelling instead of normalizing `..` past
    nonexistent components.
    """
    p = Path(raw)
    if not p.is_absolute():
        p = base_cwd / p
    if p.is_dir():
        return p.resolve()
    if p.parent.is_dir():
        return p.parent.resolve() / p.name
    if Path(raw).is_absolute():
        return Path(raw)
    return Path(f"{base_cwd.resolve()}/{raw}")


def parse_worktrees(toplevel: Path) -> list[tuple[Path, str | None]]:
    """Return [(resolved_path, branch_or_None), ...] from `git worktree list --porcelain`.

    Splits on LF bytes only (never `str.splitlines()`) so Unicode line
    separators such as U+2028 inside legal git branch names or paths are never
    mistaken for record boundaries. Raises RuntimeError if git fails so callers
    fail closed instead of reading a transient porcelain error as "unregistered".
    """
    proc = git_run(toplevel, "worktree", "list", "--porcelain")
    if proc.returncode != 0:
        raise RuntimeError(
            "git worktree list --porcelain failed — cannot read the worktree registry"
        )
    items: list[tuple[Path, str | None]] = []
    cur_path: Path | None = None
    cur_branch: str | None = None
    for raw_line in proc.stdout.split(b"\n"):
        raw_stripped = raw_line.rstrip(b"\r")
        if raw_stripped.startswith(b"worktree "):
            if cur_path is not None:
                items.append((cur_path, cur_branch))
            cur_path = resolve_abs_path(
                os.fsdecode(raw_stripped[len(b"worktree ") :]), toplevel
            )
            cur_branch = None
        elif raw_stripped.startswith(b"branch refs/heads/"):
            cur_branch = raw_stripped[len(b"branch refs/heads/") :].decode(
                "utf-8", "surrogateescape"
            )
    if cur_path is not None:
        items.append((cur_path, cur_branch))
    return items


def find_rebase_in_progress(common_dir: Path, branch: str) -> str | None:
    """Return the relative rebase state dir if a rebase of `branch` is active."""
    wanted = f"refs/heads/{branch}"
    dirs = [common_dir / "rebase-merge", common_dir / "rebase-apply"]
    wt_root = common_dir / "worktrees"
    if wt_root.is_dir():
        for entry in sorted(wt_root.iterdir()):
            dirs.append(entry / "rebase-merge")
            dirs.append(entry / "rebase-apply")
    for rdir in dirs:
        head_name = rdir / "head-name"
        if not head_name.is_file():
            continue
        try:
            content = (
                head_name.read_bytes()
                .rstrip(b"\r\n")
                .decode("utf-8", "surrogateescape")
            )
        except OSError:
            continue
        if content == wanted:
            return str(rdir.relative_to(common_dir))
    return None


def is_unreadable_status_line(line: str) -> bool:
    """Classify one line of `LC_ALL=C git status --porcelain` stderr.

    Returns True only when git reports it could not inspect a working-tree
    path. Git-prefixed lines (`warning:`, `error:`, `fatal:`) are classified
    by prefix and never by trailing strerror text — except dir.c's untracked
    scan warning (`warning: could not open directory '...'`). Bare perror
    lines from diff-lib.c match the two staged strerror tails.

    bin/sinan-clone carries a Bash copy of this classifier;
    tests/portability.sh enforces behavioral parity across every arm.
    """
    if line.startswith("warning: could not open directory '"):
        return True
    if line.startswith(("warning:", "error:", "fatal:")):
        return False
    return line.endswith((": Permission denied", ": Too many levels of symbolic links"))


def render_index_path(path: str) -> str:
    """Render an index path safely onto one stderr line (reversible).

    Escapes backslashes first so literal backslashes stay distinct from
    rendered whitespace escapes (`\\n`, `\\r`, `\\t`).
    """
    return (
        path.replace("\\", "\\\\")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def find_unreadable_submodule_root(directory: Path) -> str | None:
    """Return the first gitlink directory in `directory`'s index lacking +x.

    Git skips an unsearchable submodule root silently (empty porcelain,
    empty stderr, exit 0). Only gitlinks standing as directories on disk
    are probed, and only the search bit (`os.X_OK`) is tested: git enters
    and reads mode-111 roots in full.

    Raises RuntimeError if `git ls-files --stage -z` itself fails.
    """
    proc = git_run(directory, "ls-files", "--stage", "-z")
    if proc.returncode != 0:
        err = git_error(proc.stderr.decode("utf-8", "replace"))
        raise RuntimeError(f"git ls-files failed in {directory}: {err}")
    for rec in proc.stdout.split(b"\x00"):
        if not rec.startswith(b"160000 "):
            continue
        _, sep, path_bytes = rec.partition(b"\t")
        if not sep:
            continue
        rel = path_bytes.decode("utf-8", "surrogateescape")
        full = directory / rel
        if not full.is_dir():
            continue
        if os.access(full, os.X_OK):
            continue
        return rel
    return None


def ref_exists(repo: Path, full_ref: str) -> bool:
    """Whether `full_ref` (e.g. `refs/heads/main`) resolves in `repo`'s ref store.

    Uses `git show-ref --verify --quiet --` rather than `git rev-parse` of a
    bare name or revision expression, so tags, other remotes' tracking refs,
    and rev-parse suffixes like `main~0` do not match.
    """
    return (
        git_run(repo, "show-ref", "--verify", "--quiet", "--", full_ref).returncode == 0
    )


def default_branch_exists(repo: Path, branch: str) -> bool:
    """Whether `branch` exists as `refs/heads/<branch>` or `refs/remotes/origin/<branch>`.

    Excludes `refs/remotes/origin/HEAD` (a symbolic ref, not a branch named
    `HEAD`) from the remote-tracking check.
    """
    if ref_exists(repo, f"refs/heads/{branch}"):
        return True
    return branch != "HEAD" and ref_exists(repo, f"refs/remotes/origin/{branch}")


def resolve_default_branch(
    toplevel: Path,
    explicit: str | None = None,
    *,
    bindings: dict[str, str] | None = None,
) -> tuple[str | None, str]:
    """Resolve and validate the default branch and its source label.

    Order (shared by sinan-preflight, sinan-land, and sinan-land-squash):
      1. explicit `--default-branch`
      2. `.sinan/bindings.md` `Default branch` binding (refused if empty,
         NUL-bearing, `'HEAD'`, written as `origin/<name>`, or absent from
         both `refs/heads/` and `refs/remotes/origin/`)
      3. `refs/remotes/origin/HEAD` (refused if its target is outside
         `refs/remotes/origin/` or does not exist as a ref on this host)
      4. local `main`, then `master`

    Raises BindingError when `.sinan/bindings.md` exists (including dangling
    symlinks, special files like `/dev/null` or FIFOs, directories, or an
    unsearchable `.sinan/` directory) and cannot be read as a regular file,
    when the `Default branch` binding is unusable or absent from the host, or
    when `origin/HEAD` is broken. Returns `(None, "")` if none of the four
    sources answers.
    """
    if explicit:
        return explicit, "--default-branch"
    if bindings is None:
        bindings_path = toplevel / ".sinan" / "bindings.md"
        try:
            os.lstat(bindings_path)
        except FileNotFoundError:
            bindings_present = False
        except OSError as exc:
            raise BindingError(f"{bindings_path} could not be read: {exc}") from exc
        else:
            bindings_present = True
        if bindings_present:
            if not bindings_path.is_file():
                raise BindingError(
                    f"{bindings_path} could not be read: not a regular file"
                )
            try:
                bindings = read_bindings(bindings_path)
            except (OSError, UnicodeError) as exc:
                raise BindingError(f"{bindings_path} could not be read: {exc}") from exc
    if bindings is not None:
        bound = bound_default_branch(bindings)
        if bound is not None:
            if not default_branch_exists(toplevel, bound):
                raise BindingError(
                    f"the Default branch binding in .sinan/bindings.md names "
                    f"{bound!r}, which exists nowhere on this host (neither "
                    f"refs/heads/{bound} nor refs/remotes/origin/{bound}) "
                    "— repair it with the user"
                )
            return bound, "the .sinan/bindings.md binding"
    origin_head = git_opt(
        toplevel, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"
    )
    if origin_head:
        if not origin_head.startswith("refs/remotes/origin/"):
            raise BindingError(
                f"origin/HEAD points to {origin_head}, which is not a "
                "remote-tracking branch under refs/remotes/origin/ — "
                "the default branch came from origin/HEAD; repair it or "
                "bind Default branch in .sinan/bindings.md"
            )
        target = origin_head[len("refs/remotes/origin/") :]
        if not target or not ref_exists(toplevel, origin_head):
            raise BindingError(
                f"origin/HEAD points to {origin_head}, which does not exist "
                "on this host — repair it (for example `git fetch origin && "
                "git remote set-head origin -a`) or bind Default branch in "
                ".sinan/bindings.md"
            )
        return target, "origin/HEAD"
    for candidate in ("main", "master"):
        if ref_exists(toplevel, f"refs/heads/{candidate}"):
            return candidate, "the main/master fallback"
    return None, ""


# --- host-path and local-session hygiene -------------------------------------
# Lightweight, explicitly bounded guard shared by bin/sinan-report and
# bin/sinan-land to keep committed run reports and batch records repo-portable.

_HOST_PATH_RESOLVE_ERRORS = (OSError, RuntimeError, UnicodeError)
_URL_RE = re.compile(r"https?://(?:\[[^\s/\[\]`'\"<>)]+\][^\s`'\"<>)\]]*|[^\s`'\"<>)\]]+)")
_PATH_TOKEN = r"[^\s`'\"()\[\]<>,;:|]"
_PATH_SEG = r"[^\s`'\"()\[\]<>,;:|/]"
_PATH_BEFORE = r"(?<![^\s`'\"()\[<>,;|:=])"
_ABS_PATH_START = r"~?/(?:[\w~-]|\.(?:[\w-]))"
_UUID_RE = (
    r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
)
_STATIC_TEMP_ROOTS = (
    "/tmp",
    "/private/tmp",
    "/var/tmp",
    "/var/folders",
    "/private/var/folders",
)
_HOST_PATTERNS: tuple[tuple[re.Pattern[str], str], ...] = (
    (
        re.compile(
            rf"{_PATH_BEFORE}(?:"
            rf"(?:~(?:/{_PATH_TOKEN}+)?|/{_PATH_TOKEN}+)/\.(?:gemini|claude)"
            rf"(?:/{_PATH_TOKEN}*|(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-]))"
            rf"|/\.(?:gemini|claude)/(?![.?!]+(?!{_PATH_TOKEN})){_PATH_TOKEN}+"
            rf")"
        ),
        "agent scratch path",
    ),
    (
        re.compile(
            rf"(?<![A-Za-z0-9_-])--message-file[`'\"]?(?:[ \t]+|=)[`'\"]?{_ABS_PATH_START}"
        ),
        "expanded --message-file path",
    ),
    (
        re.compile(
            r"^[ \t]*(?:>[ \t]*)*(?:(?:[-*+]|\d+[.)])[ \t]+)?"
            r"(?:\*\*|__)?(?:Primary checkout|Worktree|Verdict file)(?:\*\*|__)?"
            rf"[ \t]*:[ \t]*(?:\*\*|__)?[ \t]*[`'\"]?{_ABS_PATH_START}",
            re.IGNORECASE,
        ),
        "host-local metadata path",
    ),
    (
        re.compile(
            rf"(?:"
            rf"(?<![A-Za-z0-9_-])(?:child[\s_]+orchestrator|continuation[\s_]+orchestrator|"
            rf"supervisor[\s_]+conversation|local[\s_]+session(?:[\s_]+uuid)?|"
            rf"session[\s_]+(?:uuid|id)|child[\s_]+session|conversation[\s_]+(?:uuid|id))"
            rf"(?:(?:\*\*|[`'\"]|[ \t])*[:=](?:\*\*|[`'\"]|[ \t])*"
            rf"|(?:\*\*|[`'\"])*[ \t]+(?:\*\*|[`'\"])*)"
            rf"{_UUID_RE}"
            rf"|(?<![A-Za-z0-9_-])conversation://{_UUID_RE}"
            rf"|(?<![A-Za-z0-9_-])(?:in\s+(?:supervisor\s+)?conversation|child(?:\s+orchestrator)?)"
            rf"[`'\"]?\s+[`'\"]?{_UUID_RE}"
            rf")(?![0-9a-fA-F-])",
            re.IGNORECASE,
        ),
        "local session UUID",
    ),
)


def _add_exact_path(
    targets: dict[str, str],
    raw: str | Path | None,
    label: str,
    *,
    resolve_relative: bool = False,
) -> None:
    if raw is None:
        return
    text = str(raw).strip()
    if not text:
        return
    if resolve_relative and not text.startswith("/"):
        text = os.path.abspath(text)
    if not text.startswith("/"):
        return
    candidates = [text]
    raw_bytes: bytes | None = None
    try:
        raw_bytes = os.fsencode(text)
    except UnicodeError:
        try:
            raw_bytes = _to_fs_bytes(text)
        except UnicodeError:
            raw_bytes = None
    if raw_bytes is not None:
        candidates.append(raw_bytes.decode("utf-8", "surrogateescape"))
        try:
            real_bytes = os.path.realpath(raw_bytes)
        except _HOST_PATH_RESOLVE_ERRORS:
            real_bytes = None
        if real_bytes is not None:
            candidates.append(real_bytes.decode("utf-8", "surrogateescape"))
            candidates.append(os.fsdecode(real_bytes))
    try:
        candidates.append(str(Path(text).resolve()))
    except _HOST_PATH_RESOLVE_ERRORS:
        pass
    for item in candidates:
        norm = item.rstrip("/")
        if norm.startswith("/") and len(norm) > 1 and norm not in targets:
            targets[norm] = label


def find_host_path_issues(
    text: str,
    *,
    repo: Path | str | None = None,
    extra_paths: tuple[Path | str | None, ...] | list[Path | str | None] = (),
    message_files: tuple[Path | str | None, ...] | list[Path | str | None] = (),
) -> list[str]:
    """Check Markdown report or batch-record text for host-local paths and session UUIDs.

    Lightweight belt-and-suspenders guard for ordinary agent-authored Markdown
    (not a CommonMark, RFC 3986 URL, or POSIX-shell parser). Checks exact live
    `$HOME`, live repo/registered worktrees (failing closed via `RuntimeError`
    on git discovery failure), caller roots, and `--message-file` paths, plus
    best-effort patterns for `/.gemini/`/`/.claude/` scratch paths, temp
    `sinan-branch-review` filenames, expanded `--message-file /...` flags,
    single-line absolute-path `Primary checkout:`/`Worktree:`/`Verdict file:`
    metadata lines, and explicitly labeled local session UUIDs. Ignores
    `http(s)://` URLs, repo-relative paths, directory components, bare pattern
    mentions, and generic non-session UUIDs.

    Explicit non-goals:
      - Unquoted or other-host multi-word space-bearing paths outside live
        `$HOME`, live repo/worktrees, and `--message-file`.
      - Exotic Markdown syntax: typographic smart/curly quotes (`“...”`),
        task-list checkboxes (`- [ ]`/`- [x]`), multi-line indented
        metadata/UUID continuations, compact pipe-adjacent table cells without
        spaces, or arbitrary emphasis/heading/table wrappers.
      - Exotic characters (`'`, `(`, `)`) inside synthetic URLs or nested temp
        directory names.
      - Unnormalized dot-segments (`/./`, `/../`), doubled leading slashes
        (`//...`), or internal doubled slashes inside caller-supplied flags.
    """
    exact_targets: dict[str, str] = {}
    for mf in message_files:
        _add_exact_path(exact_targets, mf, "--message-file", resolve_relative=True)
    if repo is not None:
        repo_path = Path(repo)
        try:
            top_proc = git_run(repo_path, "rev-parse", "--show-toplevel")
        except OSError as exc:
            raise RuntimeError(f"cannot run git in {repo_path}: {exc}") from exc
        if top_proc.returncode != 0:
            err = git_error(top_proc.stderr.decode("utf-8", "replace"))
            raise RuntimeError(f"git rev-parse --show-toplevel failed in {repo_path}: {err}")
        top_raw = top_proc.stdout.decode("utf-8", "surrogateescape").rstrip("\r\n")
        if not top_raw:
            raise RuntimeError(f"git rev-parse --show-toplevel returned empty output in {repo_path}")
        toplevel = Path(top_raw)
        _add_exact_path(exact_targets, toplevel, "live repo/worktree")
        _add_exact_path(exact_targets, repo_path, "live repo/worktree", resolve_relative=True)
        try:
            prefix_proc = git_run(repo_path, "rev-parse", "--show-prefix")
        except OSError as exc:
            raise RuntimeError(f"cannot run git in {repo_path}: {exc}") from exc
        if prefix_proc.returncode != 0:
            err = git_error(prefix_proc.stderr.decode("utf-8", "replace"))
            raise RuntimeError(f"git rev-parse --show-prefix failed in {repo_path}: {err}")
        prefix = os.fsdecode(prefix_proc.stdout.rstrip(b"\r\n")).rstrip("/")
        abs_repo = os.path.abspath(str(repo_path)).rstrip("/")
        if prefix and abs_repo.endswith(f"/{prefix}"):
            _add_exact_path(exact_targets, abs_repo[: -(len(prefix) + 1)], "live repo/worktree")
        for wt_path, _branch in parse_worktrees(toplevel):
            _add_exact_path(exact_targets, wt_path, "live repo/worktree")
    for extra in extra_paths:
        _add_exact_path(exact_targets, extra, "live repo/worktree", resolve_relative=True)
    _add_exact_path(exact_targets, os.environ.get("HOME"), "live $HOME")
    try:
        _add_exact_path(exact_targets, Path.home(), "live $HOME")
    except _HOST_PATH_RESOLVE_ERRORS:
        pass

    exact_re: re.Pattern[str] | None = None
    if exact_targets:
        ordered = sorted(exact_targets, key=lambda p: (-len(p), p))
        exact_re = re.compile(
            rf"(?<![A-Za-z0-9_.-])(?:{'|'.join(re.escape(p) for p in ordered)})"
            r"(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-])"
        )

    temp_roots: dict[str, str] = {r: "" for r in _STATIC_TEMP_ROOTS}
    _add_exact_path(temp_roots, os.environ.get("TMPDIR"), "")
    ordered_temp = sorted(temp_roots, key=lambda p: (-len(p), p))
    temp_verdict_re = re.compile(
        rf"{_PATH_BEFORE}(?:{'|'.join(re.escape(r) for r in ordered_temp)})"
        rf"/(?:{_PATH_SEG}+/)*{_PATH_SEG}*sinan-branch-review{_PATH_SEG}*(?!{_PATH_TOKEN})"
    )

    checks = (*_HOST_PATTERNS, (temp_verdict_re, "scratch verdict path"))
    issues: list[str] = []
    for lineno, line in enumerate(split_lf_lines(text), start=1):
        masked = _URL_RE.sub(" ", line)
        if exact_re is not None:
            match = exact_re.search(masked)
            if match:
                issues.append(f"line {lineno}: host-local path ({exact_targets[match.group(0)]})")
        for pattern, label in checks:
            if pattern.search(masked):
                issues.append(f"line {lineno}: {label}")
    return issues
