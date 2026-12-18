# Git path encoding and textconv — 2026-12-16

## Context: `sinan-run` on `20261216-sinan-verify-citations-diff-and-line-count-bugs`

### 1. Encoding CLI-derived `sys.argv` paths with `_to_fs_bytes()` breaks under non-UTF-8 locales, and Latin-1 working-tree fixtures fail on macOS APFS

`bin/sinan-verify` initially fixed `LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0` and raw Latin-1 Git tree paths by encoding every `git()` argument through `_sinan_defs._to_fs_bytes()` (UTF-8/`surrogateescape`) at `adca9ad35403d819d27fc0580ceff88dc2f80e1a`. Under an `ISO-8859-1` filesystem locale, Python decodes `sys.argv` with `latin-1`, so re-encoding CLI-supplied `--repo` paths and refs as UTF-8 double-encodes them (`répo` -> `rÃ©po`), causing `git -C` to fail or target a sibling directory; meanwhile, materializing a non-UTF-8 Latin-1 filename directly in a test working tree fails on macOS APFS, and monkey-patching `mod.os.fsencode` globally in an in-process probe breaks `subprocess` `PATH` lookup whenever `PATH` contains a valid UTF-8 non-Latin-1 directory (`e49c71f94197d701297b214be8aa98084e69d974`).

**Kind:** world surprise · cross-session recall

**Mitigation:** **Split subprocess argv encoding by origin:** encode CLI-derived `Path` and `str` arguments (`--repo`, refs, ranges) with `os.fsencode(...)`, and pass Git-stdout-derived paths (decoded as UTF-8/`surrogateescape`) as explicit `bytes` via `_sinan_defs._to_fs_bytes(...)` (e.g., `os.fsencode(head_ref) + b":" + _sinan_defs._to_fs_bytes(path)` in `bin/sinan-verify` at `edb369de5e3f2fe088f6a548ea002a6e0c1d02e0`, verified by `bash tests/verify.sh` across UTF-8, `PYTHONIOENCODING=ascii`, `LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0`, and Unicode `PATH`). In fixtures testing non-UTF-8 Git tree paths, stage blobs directly into the index via `git hash-object -w --stdin` + `git update-index -z --index-info` instead of writing non-UTF-8 filenames to disk, and scope any in-process `os.fsencode` stub to `mod.os = types.SimpleNamespace(fsencode=...)` restored in `finally`.

### 2. Passing `--no-textconv` to `git diff` to align Markdown fences silently disables citation checks on converted documents

To prevent `diff.<driver>.textconv` (such as stripping YAML frontmatter from `*.md`) from shifting diff hunk line numbers out of alignment with raw `git show` fence line numbers, commit `e49c71f94197d701297b214be8aa98084e69d974` added `--no-textconv` to `cmd_citations()`'s `git diff` call. That regressed UTF-16 `.txt` documents configured with `diff.utf16.textconv`: `git diff --no-textconv` emitted `Binary files /dev/null and b/docs/café.txt differ`, causing `sinan-verify citations` to exit 0 with `0 citation(s) verified` instead of catching broken citations.

**Kind:** world surprise

**Mitigation:** **Align diff and fence views with `git show --textconv` instead of disabling `textconv` on `git diff`:** keep `git diff` textconv enabled so converted documents (such as UTF-16 `.txt`) remain verifiable, pass `--textconv` to `git show` when reading Markdown blobs for fence detection so fence line numbers match `git diff` hunk lines, and keep raw `git show` (without `--textconv`) when counting physical lines in cited target files (verified at `edb369de5e3f2fe088f6a548ea002a6e0c1d02e0` by `bash tests/verify.sh`).
