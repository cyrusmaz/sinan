#!/usr/bin/env python3
"""Binding-class differential harness for default-branch resolution and validation.

Compares parent commit `8f1be5317c099b1c4aa5867945f06e6bddf9b9df` against the
current tree across 49 enumerated host states:

  - Canonical 13 host states S1–S13 (plus sub-states S8b/S9b/S11a–S11e)
  - Boundary cases: empty/NUL bindings, tags, other remotes (`upstream`),
    rev-parse expressions, `sinan-setup` placeholders (`<branch>`, `<name>`),
    `HEAD` vs `refs/remotes/origin/HEAD`, non-`refs/remotes/origin/`
    `origin/HEAD`, deleted `origin/HEAD` target with surviving local branch
    (F1), detached `origin/HEAD`, slash-bearing and non-ASCII UTF-8 branch
    names, precedence interactions, S6 + newer tag ambiguity, colliding
    `origin/<name>` / `<default>` refs (F2), and static S13 refusal wording
    without concrete `(bind '...')` recommendations (F4/F14).

For every state, runs:
  1. Parent vs branch preflight deciding functions (`check_default_branch` +
     `base_ref`), plus real `bin/sinan-preflight` CLI skeleton `**Base:**`
     extraction and `git worktree add` validation (exit status and exact
     intended commit SHA) on every passing state.
  2. Parent vs branch landing deciding function (`resolve_default_branch` +
     `sinan-land`'s local-branch existence check).
  3. End-to-end byte-exact CLI parity check (`bin/sinan-preflight`,
     `bin/sinan-land`, and `bin/sinan-land-squash`) plus case-specific
     diagnostic name/reason assertions for every invalid state (S7, S12, S13,
     `HEAD`, empty, NUL, and all invalid boundary states).

Exits 0 iff all invariants hold; writes a Markdown report when given `--out`.
Standard library only; Python 3.11+.
"""

from __future__ import annotations

import argparse
import importlib.util
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
from contextlib import redirect_stderr
from dataclasses import dataclass
from pathlib import Path
from typing import Any

PARENT_SHA = "8f1be5317c099b1c4aa5867945f06e6bddf9b9df"
REPO_ROOT = Path(__file__).resolve().parent.parent.parent


@dataclass(frozen=True)
class PreflightOutcome:
    status: str  # "ok" | "fail"
    default: str = ""
    base: str = ""
    why: str = ""
    error: str = ""


@dataclass(frozen=True)
class LandOutcome:
    status: str  # "ok" | "fail"
    default: str = ""
    source: str = ""
    error: str = ""


@dataclass(frozen=True)
class CaseSpec:
    case_id: str
    category: str
    description: str
    expected_class: str  # "valid" | "unresolvable" | "invalid_s7" | "invalid_s12" | "invalid_s13" | "invalid_head" | "invalid_other" | "fixed_bug" | "fixed_collision"
    setup_fn: Any
    expected_error_parts: tuple[str, ...] = ()


def git(cwd: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["LC_ALL"] = "C"
    return subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
        check=check,
    )


def init_repo(root: Path, initial_branch: str = "trunk") -> Path:
    repo = root / "repo"
    repo.mkdir(parents=True, exist_ok=True)
    git(repo, "init", "-q")
    git(repo, "symbolic-ref", "HEAD", f"refs/heads/{initial_branch}")
    git(repo, "config", "user.email", "diff@example.invalid")
    git(repo, "config", "user.name", "diff-harness")
    (repo / "README.md").write_text("base\n", encoding="utf-8")
    git(repo, "add", "README.md")
    git(repo, "commit", "-qm", "base")
    return repo


def write_bindings(repo: Path, default_line: str | None) -> None:
    sinan = repo / ".sinan"
    sinan.mkdir(parents=True, exist_ok=True)
    lines = ["# sinan bindings", "", "## Repository facts", ""]
    if default_line is not None:
        lines.append(default_line)
    lines += [
        "",
        "## sinan settings",
        "",
        "- **Builder:** `claude` · `claude-opus-5` · `high`",
        "- **Reviewer:** `claude` · `claude-opus-5` · `high`",
        "",
    ]
    (sinan / "bindings.md").write_text("\n".join(lines), encoding="utf-8")


def commit_file(repo: Path, name: str, content: str, msg: str) -> str:
    (repo / name).write_text(content, encoding="utf-8")
    git(repo, "add", name)
    git(repo, "commit", "-qm", msg)
    return git(repo, "rev-parse", "HEAD").stdout.strip()


def add_origin_ref(repo: Path, branch: str, sha: str) -> None:
    git(repo, "update-ref", f"refs/remotes/origin/{branch}", sha)


def load_module_from_file(mod_name: str, path: Path, bin_dir: Path) -> Any:
    saved_path = list(sys.path)
    saved_defs = sys.modules.pop("sinan_defs", None)
    try:
        sys.path.insert(0, str(bin_dir))
        loader = importlib.machinery.SourceFileLoader(mod_name, str(path))
        spec = importlib.util.spec_from_loader(mod_name, loader)
        assert spec is not None
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        sys.path[:] = saved_path
        sys.modules.pop("sinan_defs", None)
        if saved_defs is not None:
            sys.modules["sinan_defs"] = saved_defs


class VersionUnderTest:
    def __init__(self, label: str, bin_dir: Path):
        self.label = label
        self.bin_dir = bin_dir
        self.defs = load_module_from_file(f"{label}_sinan_defs", bin_dir / "sinan_defs.py", bin_dir)
        self.preflight = load_module_from_file(
            f"{label}_sinan_preflight", bin_dir / "sinan-preflight", bin_dir
        )

    def eval_preflight(self, repo: Path) -> PreflightOutcome:
        bindings_path = repo / ".sinan" / "bindings.md"
        bindings = self.defs.read_bindings(bindings_path) if bindings_path.is_file() else {}
        sink = io.StringIO()
        try:
            with redirect_stderr(sink):
                default = self.preflight.check_default_branch(repo, bindings)
                base, why = self.preflight.base_ref(repo, default)
            return PreflightOutcome(status="ok", default=default, base=base, why=why)
        except (self.preflight.Failure, self.preflight.BindingError, self.defs.BindingError) as exc:
            return PreflightOutcome(status="fail", error=str(exc))

    def eval_land(self, repo: Path) -> LandOutcome:
        try:
            default, source = self.defs.resolve_default_branch(repo, None)
        except self.defs.BindingError as exc:
            return LandOutcome(status="fail", error=str(exc))
        if not default:
            return LandOutcome(
                status="fail",
                error="cannot resolve the default branch — bind it in .sinan/bindings.md or pass --default-branch",
            )
        if self.defs.git_opt(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{default}") is None:
            return LandOutcome(
                status="fail",
                error=(
                    f"no local branch named {default} — the default branch came from "
                    f"{source}; fix that source with the user"
                ),
            )
        return LandOutcome(status="ok", default=default, source=source)


def verify_cli_base_and_worktree(
    repo: Path, expected_base: str, expected_sha: str | None = None
) -> tuple[bool, str]:
    """Run real bin/sinan-preflight, check emitted `**Base:**` matches `expected_base`,
    and verify `git worktree add -b` accepts that emitted ref (and checks out `expected_sha`
    when specified)."""
    install_preflight_fixture_files(repo)
    pf = subprocess.run(
        [
            str(REPO_ROOT / "bin" / "sinan-preflight"),
            "--repo",
            str(repo),
            "--orchestrator-runtime",
            "claude",
            "--orchestrator-model",
            "claude-opus-5",
            "--orchestrator-effort",
            "high",
            "--branch",
            "diff-preflight-probe",
        ],
        capture_output=True,
        check=False,
    )
    if pf.returncode != 0:
        err = pf.stderr.decode("utf-8", "replace").strip()
        return False, f"preflight CLI exited {pf.returncode}: {err}"
    stdout_text = pf.stdout.decode("utf-8", "replace")
    m = re.search(r"^\*\*Base:\*\* `([^`]+)`$", stdout_text, re.MULTILINE)
    if m is None:
        return False, "preflight CLI stdout omitted **Base:** line"
    emitted_base = m.group(1)
    if emitted_base != expected_base:
        return False, f"CLI **Base:** {emitted_base!r} != helper base_ref() {expected_base!r}"

    with tempfile.TemporaryDirectory() as wt_parent:
        wt_path = Path(wt_parent) / "wt"
        proc = git(
            repo,
            "worktree",
            "add",
            "-q",
            "-b",
            "diff-probe-branch",
            str(wt_path),
            emitted_base,
            check=False,
        )
        if proc.returncode != 0:
            detail = (
                proc.stderr.strip().splitlines()[-1]
                if proc.stderr.strip()
                else f"exit {proc.returncode}"
            )
            return False, detail
        checked_sha = git(wt_path, "rev-parse", "HEAD").stdout.strip()
        git(repo, "worktree", "remove", "--force", str(wt_path), check=False)
        git(repo, "branch", "-D", "diff-probe-branch", check=False)
        if expected_sha is not None and checked_sha != expected_sha:
            return (
                False,
                f"worktree checked out {checked_sha[:12]}, expected {expected_sha[:12]}",
            )
        return True, ""


def install_preflight_fixture_files(repo: Path) -> None:
    agents = repo / ".claude" / "agents"
    agents.mkdir(parents=True, exist_ok=True)
    for src in (REPO_ROOT / "agents" / "claude").glob("*.md"):
        shutil.copy2(src, agents / src.name)
    bin_dst = repo / ".sinan" / "bin"
    bin_dst.mkdir(parents=True, exist_ok=True)
    for name in ("sinan-agent-run", "sinan_defs.py"):
        shutil.copy2(REPO_ROOT / "bin" / name, bin_dst / name)
    (bin_dst / "sinan-agent-run").chmod(0o755)
    subprocess.run(
        [str(REPO_ROOT / "bin" / "sinan-preflight"), "--stamp", "--repo", str(repo)],
        check=True,
        capture_output=True,
    )


def cli_parity_check(repo: Path) -> tuple[str, str, str]:
    """Run real bin/sinan-preflight, bin/sinan-land, and bin/sinan-land-squash CLIs
    on an invalid host; return stripped refusal lines (byte-verified UTF-8)."""
    install_preflight_fixture_files(repo)
    git(repo, "branch", "diff-loop-branch", check=False)
    pf = subprocess.run(
        [
            str(REPO_ROOT / "bin" / "sinan-preflight"),
            "--repo",
            str(repo),
            "--orchestrator-runtime",
            "claude",
            "--orchestrator-model",
            "claude-opus-5",
            "--orchestrator-effort",
            "high",
            "--branch",
            "diff-preflight-probe",
        ],
        capture_output=True,
        check=False,
    )
    assert pf.returncode == 1, f"expected preflight exit 1, got {pf.returncode}: {pf.stderr!r}"
    assert pf.stdout == b"", f"expected empty preflight stdout, got: {pf.stdout!r}"
    pf_lines = [line for line in pf.stderr.splitlines() if line.strip()]
    assert all(line.startswith(b"sinan-preflight: ") for line in pf_lines), (
        f"unexpected stray line in preflight stderr: {pf.stderr!r}"
    )
    pf_fail_lines = [
        line for line in pf_lines if line.startswith(b"sinan-preflight: FAIL ")
    ]
    assert len(pf_fail_lines) == 1 and pf_lines[-1] == pf_fail_lines[0], (
        f"expected sole final FAIL line, got {pf_lines!r}"
    )
    pf_bytes = pf_fail_lines[0].removeprefix(b"sinan-preflight: FAIL ")

    land = subprocess.run(
        [
            str(REPO_ROOT / "bin" / "sinan-land"),
            "diff-loop-branch",
            "--repo",
            str(repo),
        ],
        capture_output=True,
        check=False,
    )
    assert land.returncode == 1, f"expected land exit 1, got {land.returncode}: {land.stderr!r}"
    land_lines = land.stderr.splitlines()
    assert len(land_lines) == 1 and land_lines[0].startswith(b"sinan-land: "), (
        f"expected sole sinan-land line, got {land_lines!r}"
    )
    land_bytes = land_lines[0].removeprefix(b"sinan-land: ")

    sq = subprocess.run(
        [
            str(REPO_ROOT / "bin" / "sinan-land-squash"),
            "diff-loop-branch",
            "--repo",
            str(repo),
        ],
        capture_output=True,
        check=False,
    )
    assert sq.returncode == 1, f"expected land-squash exit 1, got {sq.returncode}: {sq.stderr!r}"
    sq_lines = sq.stderr.splitlines()
    assert len(sq_lines) == 1 and sq_lines[0].startswith(b"sinan-land-squash: "), (
        f"expected sole sinan-land-squash line, got {sq_lines!r}"
    )
    sq_bytes = sq_lines[0].removeprefix(b"sinan-land-squash: ")
    return (
        pf_bytes.decode("utf-8"),
        land_bytes.decode("utf-8"),
        sq_bytes.decode("utf-8"),
    )


def build_cases() -> list[CaseSpec]:
    cases: list[CaseSpec] = []

    def add(
        cid: str,
        cat: str,
        desc: str,
        cls: str,
        error_parts: tuple[str, ...] = (),
    ):
        def deco(fn):
            cases.append(CaseSpec(cid, cat, desc, cls, fn, error_parts))
            return fn
        return deco

    # --- Canonical S1–S13 ---
    @add("S1", "S1-S13", "bound `trunk`, local `trunk` only, no `origin/trunk`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add("S2", "S1-S13", "bound `trunk`, local `trunk` + `origin/trunk` equal", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        add_origin_ref(r, "trunk", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add("S3", "S1-S13", "bound `trunk`, local `trunk` behind `origin/trunk`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        ahead = commit_file(r, "remote.txt", "r\n", "remote")
        git(r, "reset", "--hard", "-q", base)
        add_origin_ref(r, "trunk", ahead)
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add("S4", "S1-S13", "bound `trunk`, local `trunk` ahead of `origin/trunk`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        add_origin_ref(r, "trunk", base)
        commit_file(r, "local.txt", "l\n", "local")
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add("S5", "S1-S13", "bound `trunk`, local `trunk` diverged from `origin/trunk`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        rem = commit_file(r, "remote.txt", "r\n", "remote")
        git(r, "reset", "--hard", "-q", base)
        commit_file(r, "local.txt", "l\n", "local")
        add_origin_ref(r, "trunk", rem)
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add("S6", "S1-S13", "bound `trunk`, remote-only (`origin/trunk` exists, no local `trunk`)", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "other")
        add_origin_ref(r, "trunk", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add(
        "S7",
        "S1-S13",
        "bound `nosuchbranch`, exists nowhere (neither local nor `origin/`)",
        "invalid_s7",
        ("names 'nosuchbranch'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        write_bindings(r, "- **Default branch:** `nosuchbranch`")
        return r

    @add("S8", "S1-S13", "unbound, `origin/HEAD -> origin/trunk`, equal", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        add_origin_ref(r, "trunk", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        write_bindings(r, None)
        return r

    @add("S8b", "S1-S13", "unbound, `origin/HEAD -> origin/trunk`, local behind", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        rem = commit_file(r, "remote.txt", "r\n", "remote")
        git(r, "reset", "--hard", "-q", base)
        add_origin_ref(r, "trunk", rem)
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        write_bindings(r, None)
        return r

    @add("S9", "S1-S13", "unbound, `origin/HEAD -> origin/trunk`, local ahead", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        add_origin_ref(r, "trunk", base)
        commit_file(r, "local.txt", "l\n", "local")
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        write_bindings(r, None)
        return r

    @add("S9b", "S1-S13", "unbound, `origin/HEAD -> origin/trunk`, diverged", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        rem = commit_file(r, "remote.txt", "r\n", "remote")
        git(r, "reset", "--hard", "-q", base)
        commit_file(r, "local.txt", "l\n", "local")
        add_origin_ref(r, "trunk", rem)
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        write_bindings(r, None)
        return r

    @add("S10", "S1-S13", "unbound, `origin/HEAD -> origin/trunk`, remote-only (no local `trunk`)", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "other")
        add_origin_ref(r, "trunk", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        write_bindings(r, None)
        return r

    @add("S11a", "S1-S13", "unbound, no `origin/HEAD`, local `main` only", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, None)
        return r

    @add("S11b", "S1-S13", "unbound, no `origin/HEAD`, local `master` only (no `main`)", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "master")
        write_bindings(r, None)
        return r

    @add("S11c", "S1-S13", "unbound, no `origin/HEAD`, local `main` + `origin/main` equal", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        add_origin_ref(r, "main", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, None)
        return r

    @add("S11d", "S1-S13", "unbound, no `origin/HEAD`, local `main` ahead of `origin/main`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        base = git(r, "rev-parse", "HEAD").stdout.strip()
        add_origin_ref(r, "main", base)
        commit_file(r, "local.txt", "l\n", "local")
        write_bindings(r, None)
        return r

    @add("S11e", "S1-S13", "unbound, no `origin/HEAD`, neither `main` nor `master`", "unresolvable")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        write_bindings(r, None)
        return r

    @add(
        "S12",
        "S1-S13",
        "unbound, `origin/HEAD -> origin/gone` with target deleted and no local `gone`",
        "invalid_s12",
        ("origin/HEAD points to refs/remotes/origin/gone,", "does not exist on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/gone")
        write_bindings(r, None)
        return r

    @add(
        "S13",
        "S1-S13",
        "bound literally `origin/trunk` (with local `trunk` + `origin/trunk`)",
        "invalid_s13",
        (
            "is 'origin/trunk'",
            "which is not a branch name (bind the branch name without the 'origin/' prefix)",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        add_origin_ref(r, "trunk", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, "- **Default branch:** `origin/trunk`")
        return r

    # --- Boundary & Cross-Product Cases ---
    @add(
        "B01",
        "boundary",
        "bound empty `- **Default branch:**`",
        "invalid_other",
        ("present but empty",),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:**")
        return r

    @add(
        "B02",
        "boundary",
        "bound NUL-bearing `dev\\x00el`",
        "invalid_other",
        ("holds a NUL byte",),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "branch", "devel")
        write_bindings(r, "- **Default branch:** `dev\x00el`")
        return r

    @add(
        "B03",
        "boundary",
        "bound `origin/` (empty after `origin/` prefix)",
        "invalid_s13",
        (
            "is 'origin/'",
            "which is not a branch name (bind the branch name without the 'origin/' prefix)",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `origin/`")
        return r

    @add(
        "B04",
        "boundary",
        "bound `nosuchbranch` with tag `refs/tags/nosuchbranch`",
        "invalid_s7",
        ("names 'nosuchbranch'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "tag", "nosuchbranch")
        write_bindings(r, "- **Default branch:** `nosuchbranch`")
        return r

    @add(
        "B05",
        "boundary",
        "bound `nosuchbranch` with `refs/remotes/upstream/nosuchbranch`",
        "invalid_s7",
        ("names 'nosuchbranch'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "update-ref", "refs/remotes/upstream/nosuchbranch", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, "- **Default branch:** `nosuchbranch`")
        return r

    @add(
        "B06",
        "boundary",
        "bound `<branch>` placeholder",
        "invalid_s7",
        ("names '<branch>'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `<branch>`")
        return r

    @add(
        "B07",
        "boundary",
        "bound `<name>` placeholder (sinan-setup template)",
        "invalid_s7",
        ("names '<name>'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `<name>`")
        return r

    @add(
        "B08",
        "boundary",
        "bound rev-parse expression `main~0` (local `main` exists)",
        "invalid_s7",
        ("names 'main~0'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `main~0`")
        return r

    @add(
        "B09",
        "boundary",
        "bound rev-parse expression `main^{commit}` (local `main` exists)",
        "invalid_s7",
        ("names 'main^{commit}'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `main^{commit}`")
        return r

    @add(
        "B10",
        "boundary",
        "bound `HEAD` when `refs/remotes/origin/HEAD` exists (no local `HEAD`)",
        "invalid_head",
        ("is 'HEAD', which is not a branch name",),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        add_origin_ref(r, "main", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        write_bindings(r, "- **Default branch:** `HEAD`")
        return r

    @add("B11", "boundary", "S6 remote-only `origin/trunk` + newer tag `refs/tags/trunk` (base_ref tag bug)", "fixed_bug")
    def _(root: Path) -> Path:
        r = init_repo(root, "other")
        add_origin_ref(r, "trunk", git(r, "rev-parse", "HEAD").stdout.strip())
        commit_file(r, "new.txt", "n\n", "newer")
        git(r, "tag", "trunk")
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add(
        "B12",
        "boundary",
        "S12 + tag `refs/tags/gone` + local `main` (must fail closed, never fall through)",
        "invalid_s12",
        ("origin/HEAD points to refs/remotes/origin/gone,", "does not exist on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "tag", "gone")
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/gone")
        write_bindings(r, None)
        return r

    @add(
        "B13",
        "boundary",
        "S12 + `refs/remotes/upstream/gone` + local `main`",
        "invalid_s12",
        ("origin/HEAD points to refs/remotes/origin/gone,", "does not exist on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "update-ref", "refs/remotes/upstream/gone", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/gone")
        write_bindings(r, None)
        return r

    @add(
        "B14",
        "boundary",
        "deleted `origin/HEAD -> origin/main` (`git branch -dr`) with local `main` surviving (F1)",
        "invalid_s12",
        ("origin/HEAD points to refs/remotes/origin/main,", "does not exist on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        add_origin_ref(r, "main", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        git(r, "branch", "-dr", "origin/main")
        write_bindings(r, None)
        return r

    @add(
        "B15",
        "boundary",
        "non-`refs/remotes/origin/` `origin/HEAD -> refs/heads/main` (target exists)",
        "invalid_s12",
        (
            "origin/HEAD points to refs/heads/main,",
            "not a remote-tracking branch under refs/remotes/origin/",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/heads/main")
        write_bindings(r, None)
        return r

    @add(
        "B16",
        "boundary",
        "non-`refs/remotes/origin/` `origin/HEAD -> refs/heads/develop` (target missing)",
        "invalid_s12",
        (
            "origin/HEAD points to refs/heads/develop,",
            "not a remote-tracking branch under refs/remotes/origin/",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/heads/develop")
        write_bindings(r, None)
        return r

    @add(
        "B17",
        "boundary",
        "non-`refs/remotes/origin/` `origin/HEAD -> refs/remotes/upstream/main`",
        "invalid_s12",
        (
            "origin/HEAD points to refs/remotes/upstream/main,",
            "not a remote-tracking branch under refs/remotes/origin/",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "update-ref", "refs/remotes/upstream/main", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/upstream/main")
        write_bindings(r, None)
        return r

    @add(
        "B18",
        "boundary",
        "chained dangling `origin/HEAD -> origin/alias -> origin/gone`",
        "invalid_s12",
        ("origin/HEAD points to refs/remotes/origin/gone,", "does not exist on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "symbolic-ref", "refs/remotes/origin/alias", "refs/remotes/origin/gone")
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/alias")
        write_bindings(r, None)
        return r

    @add("B19", "boundary", "detached (non-symbolic) `refs/remotes/origin/HEAD` falls through to local `main`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        git(r, "update-ref", "--no-deref", "refs/remotes/origin/HEAD", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, None)
        return r

    @add("B20", "boundary", "slash branch `release/1.0` bound, local + `origin/release/1.0` equal", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "release/1.0")
        add_origin_ref(r, "release/1.0", git(r, "rev-parse", "HEAD").stdout.strip())
        write_bindings(r, "- **Default branch:** `release/1.0`")
        return r

    @add("B21", "boundary", "slash branch `release/1.0` via `origin/HEAD -> refs/remotes/origin/release/1.0`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "release/1.0")
        add_origin_ref(r, "release/1.0", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/release/1.0")
        write_bindings(r, None)
        return r

    @add("B22", "boundary", "non-ASCII UTF-8 bound branch `déve`, local-only", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "déve")
        write_bindings(r, "- **Default branch:** `déve`")
        return r

    @add("B23", "precedence", "bound valid `trunk` outranks valid `origin/HEAD -> origin/main`", "valid")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        git(r, "branch", "main")
        add_origin_ref(r, "main", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add(
        "B24",
        "precedence",
        "bound invalid S7 `nosuchbranch` outranks valid `origin/HEAD -> origin/main`",
        "invalid_s7",
        ("names 'nosuchbranch'", "exists nowhere on this host"),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        add_origin_ref(r, "main", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        write_bindings(r, "- **Default branch:** `nosuchbranch`")
        return r

    @add(
        "B25",
        "precedence",
        "bound invalid S13 `origin/main` outranks valid `origin/HEAD -> origin/main`",
        "invalid_s13",
        (
            "is 'origin/main'",
            "which is not a branch name (bind the branch name without the 'origin/' prefix)",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        add_origin_ref(r, "main", git(r, "rev-parse", "HEAD").stdout.strip())
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        write_bindings(r, "- **Default branch:** `origin/main`")
        return r

    @add("B26", "collision", "live `origin/HEAD -> origin/trunk` + colliding local branch `origin/trunk` (F2a)", "fixed_collision")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        c1 = git(r, "rev-parse", "HEAD").stdout.strip()
        add_origin_ref(r, "trunk", c1)
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        c2 = commit_file(r, "collide.txt", "c2\n", "c2")
        git(r, "branch", "origin/trunk", c2)
        git(r, "reset", "--hard", "-q", c1)
        write_bindings(r, None)
        return r

    @add("B27", "collision", "live `origin/HEAD -> origin/trunk` + colliding tag `origin/trunk` (F2a)", "fixed_collision")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        c1 = git(r, "rev-parse", "HEAD").stdout.strip()
        add_origin_ref(r, "trunk", c1)
        git(r, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        c2 = commit_file(r, "collide.txt", "c2\n", "c2")
        git(r, "tag", "origin/trunk", c2)
        git(r, "reset", "--hard", "-q", c1)
        write_bindings(r, None)
        return r

    @add("B28", "collision", "local `trunk` ahead of `origin/trunk` + colliding tag `trunk` (F2b)", "fixed_collision")
    def _(root: Path) -> Path:
        r = init_repo(root, "trunk")
        c1 = git(r, "rev-parse", "HEAD").stdout.strip()
        add_origin_ref(r, "trunk", c1)
        git(r, "tag", "trunk", c1)
        commit_file(r, "ahead.txt", "c2\n", "c2")
        write_bindings(r, "- **Default branch:** `trunk`")
        return r

    @add(
        "B29",
        "boundary",
        "bound S13 `origin/HEAD` uses static refusal without recommending a concrete binding (F4/F14)",
        "invalid_s13",
        (
            "is 'origin/HEAD'",
            "which is not a branch name (bind the branch name without the 'origin/' prefix)",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `origin/HEAD`")
        return r

    @add(
        "B30",
        "boundary",
        "bound S13 `origin/origin/release` uses static refusal without recommending a concrete binding (F4/F14)",
        "invalid_s13",
        (
            "is 'origin/origin/release'",
            "which is not a branch name (bind the branch name without the 'origin/' prefix)",
        ),
    )
    def _(root: Path) -> Path:
        r = init_repo(root, "main")
        write_bindings(r, "- **Default branch:** `origin/origin/release`")
        return r

    return cases


def extract_parent_bin(dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    for name in ("sinan_defs.py", "sinan-preflight", "sinan-land"):
        raw = subprocess.check_output(
            ["git", "-C", str(REPO_ROOT), "show", f"{PARENT_SHA}:bin/{name}"],
        )
        out = dest / name
        out.write_bytes(raw)
        if name != "sinan_defs.py":
            out.chmod(0o755)


def fmt_pf(o: PreflightOutcome) -> str:
    if o.status == "ok":
        return f"OK default=`{o.default}` base=`{o.base}`"
    return f"FAIL: {o.error}"


def fmt_land(o: LandOutcome) -> str:
    if o.status == "ok":
        return f"OK default=`{o.default}` ({o.source})"
    return f"FAIL: {o.error}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Differential check for default-branch resolution.")
    parser.add_argument("--out", type=Path, help="write Markdown report to this path")
    args = parser.parse_args()

    branch_sha = git(REPO_ROOT, "rev-parse", "--short", "HEAD").stdout.strip()
    cases = build_cases()

    with tempfile.TemporaryDirectory() as tmp:
        tmp_root = Path(tmp)
        parent_bin = tmp_root / "parent_bin"
        extract_parent_bin(parent_bin)

        parent_ver = VersionUnderTest("parent", parent_bin)
        branch_ver = VersionUnderTest("branch", REPO_ROOT / "bin")

        rows: list[dict[str, Any]] = []
        failures: list[str] = []

        for spec in cases:
            case_dir = tmp_root / f"case_{spec.case_id}"
            case_dir.mkdir()
            repo = spec.setup_fn(case_dir)

            p_pf = parent_ver.eval_preflight(repo)
            b_pf = branch_ver.eval_preflight(repo)
            p_land = parent_ver.eval_land(repo)
            b_land = branch_ver.eval_land(repo)

            wt_ok = None
            wt_err = ""
            if b_pf.status == "ok":
                target_ref = (
                    f"refs/remotes/origin/{b_pf.default}"
                    if b_pf.base
                    in (f"origin/{b_pf.default}", f"refs/remotes/origin/{b_pf.default}")
                    else f"refs/heads/{b_pf.default}"
                )
                expected_sha = git(
                    repo, "show-ref", "--hash", "--verify", "--", target_ref
                ).stdout.strip()
                wt_ok, wt_err = verify_cli_base_and_worktree(repo, b_pf.base, expected_sha)
                if not wt_ok:
                    failures.append(
                        f"{spec.case_id}: branch Base `{b_pf.base}` failed CLI/worktree check: {wt_err}"
                    )

            parity_checked = False
            parity_match = None
            if spec.expected_class in (
                "invalid_s7",
                "invalid_s12",
                "invalid_s13",
                "invalid_head",
                "invalid_other",
            ):
                if b_pf.status != "fail" or b_land.status != "fail":
                    failures.append(
                        f"{spec.case_id}: expected fail on both preflight and land, got pf={b_pf} land={b_land}"
                    )
                elif b_pf.error != b_land.error:
                    failures.append(
                        f"{spec.case_id}: preflight vs land error mismatch: {b_pf.error!r} != {b_land.error!r}"
                    )
                else:
                    if not spec.expected_error_parts:
                        failures.append(
                            f"{spec.case_id}: missing expected_error_parts specification"
                        )
                    for part in spec.expected_error_parts:
                        if part not in b_pf.error:
                            failures.append(
                                f"{spec.case_id}: diagnostic missing {part!r}: {b_pf.error!r}"
                            )
                    if spec.expected_class == "invalid_s13" and "(bind '" in b_pf.error:
                        failures.append(
                            f"{spec.case_id}: S13 emitted concrete (bind '...') suggestion: {b_pf.error!r}"
                        )
                    if spec.expected_class == "invalid_other" and p_pf.status != "fail":
                        failures.append(
                            f"{spec.case_id}: expected parent fail for invalid_other: {p_pf}"
                        )
                    pf_cli_msg, land_cli_msg, sq_cli_msg = cli_parity_check(repo)
                    parity_checked = True
                    parity_match = pf_cli_msg == land_cli_msg == sq_cli_msg == b_pf.error
                    if not parity_match:
                        failures.append(
                            f"{spec.case_id}: CLI parity mismatch: "
                            f"pf={pf_cli_msg!r} land={land_cli_msg!r} squash={sq_cli_msg!r}"
                        )
            elif spec.expected_class == "valid":
                if p_pf != b_pf:
                    failures.append(f"{spec.case_id}: valid preflight binding flipped: parent={p_pf} branch={b_pf}")
                if p_land != b_land:
                    failures.append(f"{spec.case_id}: valid land binding flipped: parent={p_land} branch={b_land}")
            elif spec.expected_class == "unresolvable":
                if p_pf.status != "fail" or b_pf.status != "fail":
                    failures.append(f"{spec.case_id}: expected unresolvable preflight fail")
                if p_land.status != "fail" or b_land.status != "fail":
                    failures.append(f"{spec.case_id}: expected unresolvable land fail")
            elif spec.expected_class == "fixed_bug":
                if b_pf.status != "ok" or b_pf.base != "origin/trunk":
                    failures.append(f"{spec.case_id}: expected branch base `origin/trunk`, got {b_pf}")
            elif spec.expected_class == "fixed_collision":
                want_base = (
                    "refs/remotes/origin/trunk"
                    if spec.case_id in ("B26", "B27")
                    else "refs/heads/trunk"
                )
                if b_pf.status != "ok" or b_pf.base != want_base:
                    failures.append(
                        f"{spec.case_id}: expected disambiguated base {want_base!r}, got {b_pf}"
                    )

            changed = (p_pf != b_pf) or (p_land != b_land)
            rows.append(
                {
                    "spec": spec,
                    "p_pf": p_pf,
                    "b_pf": b_pf,
                    "p_land": p_land,
                    "b_land": b_land,
                    "wt_ok": wt_ok,
                    "parity": parity_match if parity_checked else None,
                    "changed": changed,
                }
            )

    total = len(rows)
    valid_count = sum(1 for r in rows if r["spec"].expected_class == "valid")
    changed_count = sum(1 for r in rows if r["changed"])
    cli_parity_count = sum(1 for r in rows if r["parity"] is True)
    wt_checked_count = sum(1 for r in rows if r["wt_ok"] is True)

    md: list[str] = [
        "# Default-Branch Binding Differential Report",
        "",
        f"- **Parent SHA:** `{PARENT_SHA}`",
        f"- **Branch HEAD at recording:** `{branch_sha}`",
        "- **Reproducing command:** `python3 tests/fixtures/diff_default_branch.py`",
        f"- **States evaluated:** {total} ({valid_count} valid, {changed_count} outcome diffs vs parent, "
        f"{wt_checked_count} passing CLI `**Base:**` refs verified with real `git worktree add`, "
        f"{cli_parity_count} invalid shapes verified for byte-identical `sinan-preflight` / `sinan-land` / `sinan-land-squash` CLI messages)",
        f"- **Invariant verdict:** {'PASS (0 violations)' if not failures else f'FAIL ({len(failures)} violations)'}",
        "",
        "## Invariants Asserted",
        "",
        "1. **No valid host state flips:** Every valid state (`S1`–`S6`, `S8`–`S11d`, `B19`–`B23`) "
        "produces the exact same `(default, base_ref, why)` on `sinan-preflight` and `(default, source)` on "
        "`sinan-land` as parent `8f1be531`.",
        "2. **Every passing CLI `**Base:**` ref is accepted by `git worktree add`:** Every state where branch "
        "preflight exits 0 was run through the real `bin/sinan-preflight` CLI, its emitted `**Base:**` line "
        "matched `base_ref()`, and `git worktree add -b ... <emitted-base>` succeeded and checked out the "
        "exact intended commit SHA on every passing state.",
        "3. **All invalid shapes (`S7`, `S12`, `S13`, `HEAD`, empty, NUL, and all invalid boundary states) "
        "fail closed with case-specific diagnostics and byte-identical CLI messages** across `bin/sinan-preflight` "
        "(`sinan-preflight: FAIL <msg>` as the sole final non-empty stderr line with no traceback, exit 1, empty "
        "stdout), `bin/sinan-land` (`sinan-land: <msg>`, exit 1, single stderr line), and `bin/sinan-land-squash` "
        "(`sinan-land-squash: <msg>`, exit 1, single stderr line). Every invalid state is independently asserted "
        "to name its staged offending branch/`origin/HEAD` target and expected failure reason, and `S13` states "
        "must use the static `not a branch name (bind the branch name without the 'origin/' prefix)` wording "
        "without recommending a concrete `(bind '...')` value.",
        "4. **Deleted `origin/HEAD` target with surviving local branch (`B14`, F1):** Deleting `origin/main` via "
        "`git branch -dr origin/main` while local `main` survives still fails closed naming `origin/HEAD`.",
        "5. **Tag-ambiguity fix (`B11`, F13) and ref-collision disambiguation (`B26`–`B28`, F2):** On `B11`, branch "
        "`base_ref()` sees `refs/heads/trunk` does not exist via `ref_exists()`, skips `rev-list`, and returns "
        "`origin/trunk`; on `B26`–`B28`, colliding `origin/trunk` or `trunk` refs disambiguate to "
        "`refs/remotes/origin/trunk` or `refs/heads/trunk`.",
        "",
        "## Outcome Matrix",
        "",
        "| ID | Class | Host state | Parent preflight | Branch preflight | Parent land | Branch land | CLI parity |",
        "| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |",
    ]
    for r in rows:
        spec = r["spec"]
        parity_cell = "identical" if r["parity"] is True else ("MISMATCH" if r["parity"] is False else "—")
        md.append(
            f"| {spec.case_id} | {spec.expected_class} | {spec.description} | "
            f"{fmt_pf(r['p_pf'])} | {fmt_pf(r['b_pf'])} | "
            f"{fmt_land(r['p_land'])} | {fmt_land(r['b_land'])} | {parity_cell} |"
        )

    md += [
        "",
        "## Excluded States (Out of Scope)",
        "",
        "1. **Non-git directory or corrupt `.git` object store:** Out of scope — this harness evaluates git "
        "repositories. `sinan-land` and `sinan-land-squash` reject non-git directories with exit 2 via "
        "`git rev-parse --is-inside-work-tree` before calling `resolve_default_branch()`; in `sinan-preflight`, "
        "`load_bindings()` runs first (so an empty non-git directory stops on missing `.sinan/bindings.md`), and "
        "only when `.sinan/bindings.md` is present and readable does `check_branch()` (`git check-ref-format`, "
        "which does not require a git repo) pass so preflight reaches `check_default_branch()` and fails closed there.",
        "2. **Unreadable `.sinan/bindings.md` (dangling symlink, `/dev/null`, directory, mode 000):** Out of scope "
        "here — already covered by dedicated filesystem fixtures in `tests/land.sh` (mutants 123, 132).",
        "3. **Explicit `--default-branch` CLI override (`sinan-land` / `sinan-land-squash`):** Out of scope here — "
        "bypasses `.sinan/bindings.md` and `origin/HEAD` by design (`if explicit: return explicit, '--default-branch'`). "
        "Override precedence over `.sinan/bindings.md` is pinned by `tests/land.sh`'s `over` fixture, and nonexistent "
        "explicit `--default-branch` refusal naming its source is pinned by `tests/land.sh`'s `dtypo` fixture.",
        "4. **Non-commit git object under `refs/remotes/origin/` or `refs/heads/`:** Out of scope — reachable via "
        "`git fetch origin refs/tags/<blob-or-tree-tag>:refs/remotes/origin/<name>` or `git update-ref`; "
        "`ref_exists()` checks ref presence via `git show-ref --verify` without peeling to `^{commit}`.",
        "5. **Self-loop symbolic ref (`refs/remotes/origin/HEAD -> refs/remotes/origin/HEAD`):** Out of scope — "
        "reachable via `git remote set-head origin HEAD` or `git symbolic-ref refs/remotes/origin/HEAD "
        "refs/remotes/origin/HEAD` and inspectable with `git symbolic-ref --no-recurse`, while "
        "`git symbolic-ref --quiet refs/remotes/origin/HEAD` exits 128 (`fatal: No such ref`), causing "
        "`resolve_default_branch()` to treat `origin/HEAD` as absent and fall through to `main`/`master`.",
        "",
    ]

    report = "\n".join(md)
    if args.out is not None:
        args.out.write_text(report, encoding="utf-8")
    else:
        sys.stdout.write(report)

    if failures:
        sys.stderr.write("\nINVARIANT FAILURES:\n")
        for f in failures:
            sys.stderr.write(f"  - {f}\n")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
