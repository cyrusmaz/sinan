# A mount-point check, its seam, and the worktree it ran from — 2026-08-27

## Context: the loop on 20260826-preflight-worktrees-binding-inside-mount (4 iterations — 2 build, a closing round, one raised — 11 reviewer launches, 21 raw findings, 14 unique, 0 open at landing)

### 1. `git rev-parse --show-toplevel` inside a linked worktree names the worktree, so any "repository root" property read there is read off the wrong directory

`loop-preflight`'s `--repo` defaults to `--show-toplevel`. The new mount-point
check tested that directory, and README's own launch order for the container
parks the agent in `/workspace/.worktrees/home` before it runs loop-run — so
on the incident's own host the check printed `ok … (root is not a mount
point)` for the binding it was written to refuse. Builder and orchestrator
both missed it; two reviewers proved it with a real tmpfs mount under
`unshare -m -r`: same host, same binding, same commit — refused from the
primary, passed from the worktree.

**Kind:** world surprise · cross-session recall

**Mitigation:** For any property of "the repository" that is about its
boundary (a mount, a filesystem, a parent directory), **resolve the primary
checkout, not the toplevel**: `git rev-parse --git-common-dir` run with
`cwd=<repo>`, joined against that cwd (it prints relative from the primary),
`.resolve().parent`. Then **test it from a linked worktree**, because that is
where a loop's orchestrator stands. A submodule's common dir is
`<super>/.git/modules/<name>`, whose parent is not a checkout — open entry
`20260827-preflight-primary-checkout-in-submodule`.

### 2. A test seam that stands in for a predicate leaves the real predicate asserted by nothing, and a real mount is not something a suite can make everywhere

Every case for the check set `LOOPKIT_FAKE_ROOT_IS_MOUNT=1`; the one
off-seam case ran on a tmpdir, where `os.path.ismount` is False anyway.
Deleting `or os.path.ismount(root)` from the check left `tests/preflight.sh`
134/0 and `tests/portability.sh` 294/0 — a check inert on every real host
with the gate stamping PASS. Three reviewers found it independently. The
obvious repair — a case that builds a real mount with `unshare -m -r` +
`mount -t tmpfs` — worked on the dev host and was declined: it is blocked
under docker's default seccomp and on userns-restricted hosts, and a case
that skips there is a case not run.

**Kind:** agent process failure · cross-session recall

**Mitigation:** **Split the predicate into a function that takes its root as
an argument, and call it against `/`** — a mount point on every POSIX host,
in the container, and on macOS CI, with no seam, no privilege, no filesystem
change. Import the script by path (`importlib.util.spec_from_loader` +
`SourceFileLoader`) under **`python3 -B`**: the loader writes
`bin/__pycache__/` before the script's own `sys.dont_write_bytecode = True`
runs, and a stdlib-only `bin/` must ship no bytecode. Assert **which branch
answered** (the log line), not the exit status — under `/` every relative
path is "inside".

### 3. A fixture value that carries the host's own path through a product regex ties the gate's verdict to `TMPDIR`

The closing round added an absolute-path case binding `$HOST/.worktrees/`.
`$HOST` lives under `$TMPDIR` (resolved with `pwd -P`), and the shape rule
judged every segment of an absolute value — including the host's — with
`PATH_SEGMENT`, which rejects a segment starting with `-` or containing a
space. Result: `TMPDIR='…/-odd dir'` → 151/2 on a correct commit; this
harness's own scratchpad path has a leading-dash segment one level up. The
product rule was wrong too (a legal `/home/my user/repo/.worktrees/` was
refused with advice that did not apply), and the first fix — normalise the
value, then `relative_to(root)` — let `/workspace/$HOME/..` collapse to the
root and pass; the builder's own differential caught that before review.

**Kind:** agent process failure · world surprise

**Mitigation:** When a rule judges path segments, **say whose segments** (the
binding author's) and **strip the root as a literal prefix, never after
normalising** — `normpath` cancels `x/..` pairs and drops the segment the
rule exists to catch. **Never make a `$TMPDIR`-derived path the thing under
test** in a product validator; a direct-call case with a synthetic root
(`/x/-odd dir/my repo`) is portable and needs no filesystem. Reviewers
checking a gate suite should **run it once under
`TMPDIR='<scratch>/-odd dir'`**.

### 4. A reviewer briefed READ-ONLY mutated the shared repository through one skipped `cd`

Fixture setup ran `rm -rf $D; mkdir -p $D && cd $D && git init -q . && git
config user.email a@b.c && git config user.name t && echo x>f && git add f
&& git commit -qm i`. In one call the `cd` did not happen and the chain ran
in the agent's default cwd — the shared loop worktree. `git init .` in an
existing repository is a no-op, so `git config` rewrote the **shared
`.git/config`** (every worktree of the repository then committed as
`t <a@b.c>`) and `git commit` put a stray `init` on the loop branch with a
clean tree. It was noticed only because another reviewer's sign-off named a
HEAD the orchestrator had not made.

**Kind:** agent process failure

**Mitigation:** Briefs require **`git -C "$ABS"` and absolute filenames for
every git command — never a bare `.` or a relative name** (absolute paths for
arguments alone did not help). Before each adjudication and before landing
the orchestrator checks **the tip against the last SHA it made** (a clean
tree is not the check) and **`git config user.name` against the identity the
history carries**. Recovery: restore the config from the uniform history,
`git reset --hard <known tip>` on a clean tree (the reflog keeps the stray),
tell the agent to stop, record it. Open entry
`20260827-subagent-git-chain-in-shared-worktree`.

### 5. `posixpath.ismount` returns False for a bind mount of a subdirectory on the same device

It compares `st_dev` with the parent's and falls back to `st_ino`; a
same-device bind mount differs in neither, so `/proc/self/mountinfo` lists
the mount while `ismount()` says False. A docker bind mount of the repository
crosses a device (overlayfs root vs the host filesystem), which is why
`/workspace` reads True in the devc container and why the check works there
— and why a reviewer who tests it with a same-device bind mount would
conclude the check is broken.

**Kind:** world surprise

**Mitigation:** **Build test mounts with `tmpfs`** (a different device), or
read `/proc/self/mountinfo` when the question is "is this a mount" rather
than "is this a device boundary". Where `ismount` is the specified property,
**state the bound in the docstring** so the next reader does not file it as a
defect.
