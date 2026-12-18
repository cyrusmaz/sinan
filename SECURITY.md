# Security Policy

## Reporting a vulnerability

Please do not open a public GitHub issue for security vulnerabilities.

Report them privately through [GitHub Security Advisories](https://github.com/cyrusmaz/sinan/security/advisories/new). Include:

- The affected script or file (for example `install.sh` or a script under `bin/`).
- Minimal reproduction steps or a proof of concept.
- The security impact you observed.

## Scope

Security reports are most relevant for deterministic tooling shipped by Sinan (`install.sh` and `bin/*`):

- Command injection, argument injection, symlink escape, path traversal, or unintended overwrite/deletion (for example bypassing `install.sh`'s overwrite/ignore guards, `sinan-preflight`'s path containment, or `sinan-land`'s branch/worktree checks).
- Untrusted repository data (branch names, file paths, commit subjects, diffs, or bindings) breaking out of shell, Git, or subprocess boundaries in `bin/*`.
- Unintended leakage of credentials, tokens, or sensitive host paths by Sinan's scripts.

## Trust model and out of scope

- **Agent permissions:** Sinan invokes authenticated coding-agent CLIs (`agy`, `codex`, `claude`) that run shell commands and edit files under the permissions you grant on the host. A Git worktree separates file changes; it is not an OS or network sandbox. Run Sinan only on trusted repositories and prompts, or inside an isolated container/VM. See [Permissions and worktrees](README.md#permissions-and-worktrees) and [Execution environments](docs/design/architecture.md#execution-environments).
- **Third-party CLIs and providers:** Vulnerabilities in `agy`, `codex`, `claude`, `git`, `gh`, or model providers belong with their respective vendors.
- **Unpinned remote install:** The `curl` one-liner in `README.md` tracks `master` for convenience. To pin both the installer and its contents, clone the repository and check out a verified commit or tag before running the local `install.sh`. Setting `SINAN_REF` only selects the temporary checkout fetched inside `install.sh`; it does not pin a bootstrap script already fetched from `master`.
