#!/usr/bin/env bash
# Offline behavior tests for the installed role editor and shared validation.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 - "$SRC" <<'PY'
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SRC = Path(sys.argv.pop())
sys.dont_write_bytecode = True
sys.path.insert(0, str(SRC / 'bin'))
loader = importlib.machinery.SourceFileLoader('config', str(SRC / 'bin/sinan-config'))
spec = importlib.util.spec_from_loader(loader.name, loader)
config = importlib.util.module_from_spec(spec)
loader.exec_module(config)

class Config(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='sinan-config-')
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name)
        subprocess.run(['git', 'init', '-q', str(self.repo)], check=True)
        self.bindings = self.repo / '.sinan/bindings.md'
        self.bindings.parent.mkdir()
        self.initial = ('# host notes\r\n\r\n- **Tags:** `bug, feature`\r\n'
                        '- **Publication:** pr\r\n- **Default branch:** `release`\r\n'
                        '- **Builder:** `codex` · `gpt-5.6-sol` · `high`\r\n'
                        '- **Reviewer:** `codex` · `gpt-5.6-sol` · `high`\r\n'
                        '\r\nKeep this café prose exactly.\r\n').encode()
        self.bindings.write_bytes(self.initial)
        agents = self.repo / '.claude/agents'
        agents.mkdir(parents=True)
        for source in (SRC / 'agents/claude').glob('*.md'):
            shutil.copyfile(source, agents / source.name)
        self.cli = SRC / 'bin/sinan-config'

    def call(self, *args, code=0, cwd=None):
        result = subprocess.run([str(self.cli), *args], cwd=cwd or self.repo,
                                capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertNotIn('Traceback', result.stderr)
        return result

    def snapshot(self):
        return {str(p.relative_to(self.repo)): p.read_bytes()
                for root in (self.repo / '.sinan', self.repo / '.claude')
                for p in root.rglob('*') if p.is_file()}

    def test_get_and_subdirectory_are_read_only(self):
        before = self.snapshot()
        self.assertIn('builder: codex / gpt-5.6-sol / high', self.call().stdout)
        result = self.call('get', 'reviewer', cwd=self.repo / '.claude')
        self.assertEqual(result.stdout, 'reviewer: codex / gpt-5.6-sol / high\n')
        self.assertEqual(before, self.snapshot())

    def test_partial_update_preserves_unrelated_bytes(self):
        self.call('set', 'reviewer', 'effort', 'xhigh')
        expected = self.initial.replace(b'**Reviewer:** `codex` \xc2\xb7 `gpt-5.6-sol` \xc2\xb7 `high`',
                                    b'**Reviewer:** `codex` \xc2\xb7 `gpt-5.6-sol` \xc2\xb7 `xhigh`')
        self.assertEqual(self.bindings.read_bytes(), expected)

    def test_both_roles_change_together(self):
        self.call('set', 'builder', 'effort', 'xhigh', code=1)
        self.assertEqual(self.bindings.read_bytes(), self.initial)
        self.call('set', 'builder', 'effort', 'xhigh', 'reviewer', 'effort', 'xhigh')
        self.assertEqual(self.bindings.read_bytes().count(b'`xhigh`'), 2)

    def test_invalid_updates_write_nothing(self):
        for fields in [('model', 'opus'), ('effort', 'banana'), ('runtime', 'invalid'),
                       ('model', 'bad\nmodel'), ('model', 'bad`id')]:
            with self.subTest(fields=fields):
                before = self.snapshot()
                self.call('set', 'reviewer', *fields, code=1)
                self.assertEqual(before, self.snapshot())
        self.bindings.write_bytes(self.initial.replace(b'gpt-5.6-sol', b'gpt-5.6\0sol'))
        self.call('get', code=1)

    def test_dry_run_projects_without_writing(self):
        before = self.snapshot()
        result = self.call('set', '--dry-run', 'reviewer', 'runtime', 'claude',
                           'model', 'claude-fable-5', 'effort', 'xhigh')
        self.assertIn('b/.claude/agents/sinan-agent-reviewer.md', result.stdout)
        self.assertIn('user approval', result.stderr)
        self.assertEqual(before, self.snapshot())

    def test_claude_projection_and_restart(self):
        agent = self.repo / '.claude/agents/sinan-agent-reviewer.md'
        body = agent.read_text(encoding='utf-8').split('\n---\n', 1)[1]
        result = self.call('set', 'reviewer', 'runtime', 'claude',
                           'model', 'claude-fable-5', 'effort', 'xhigh')
        self.assertIn('model: claude-fable-5\neffort: xhigh', agent.read_text(encoding='utf-8'))
        self.assertEqual(agent.read_text(encoding='utf-8').split('\n---\n', 1)[1], body)
        self.assertIn('restart', result.stderr)
        before = self.snapshot()
        self.call('set', 'reviewer', 'effort', 'xhigh')
        self.assertEqual(before, self.snapshot())

    def test_bad_projection_refuses_before_any_write(self):
        for name in ('missing', 'wrong-name', 'bad-frontmatter'):
            with self.subTest(name=name):
                agent = self.repo / '.claude/agents/sinan-agent-reviewer.md'
                if name == 'missing':
                    agent.unlink()
                elif name == 'wrong-name':
                    agent.write_text('---\nname: someone-else\n---\nbody\n')
                else:
                    agent.write_text('not frontmatter\n')
                before = self.snapshot()
                self.call('set', 'reviewer', 'runtime', 'claude', 'model', 'claude-fable-5', code=1)
                self.assertEqual(before, self.snapshot())

    def test_duplicate_roles_resolve_last_then_canonicalize(self):
        self.bindings.write_bytes(b'- **Reviewer:** codex / gpt-5.6-sol / low\n' + self.initial)
        self.assertIn('/ high', self.call('get', 'reviewer').stdout)
        self.call('set', 'reviewer', 'effort', 'xhigh')
        self.assertEqual(self.bindings.read_bytes().count(b'**Reviewer:**'), 1)
        self.assertIn(b'Keep this caf', self.bindings.read_bytes())

    def test_missing_roles_and_full_repair(self):
        self.bindings.unlink()
        self.assertIn('builder: unbound', self.call().stdout)
        self.call('set', 'reviewer', 'effort', 'high', code=1)
        self.assertFalse(self.bindings.exists())
        self.call('set', 'reviewer', 'runtime', 'codex', 'model', 'gpt-5.6-sol', 'effort', 'high')
        self.assertIn('builder: unbound', self.call().stdout)
        self.bindings.write_text('- **Reviewer:** broken\n')
        self.call('set', 'reviewer', 'effort', 'high', code=1)
        self.call('set', 'reviewer', 'runtime', 'codex', 'model', 'gpt-5.6-sol', 'effort', 'high')
        self.assertIn('reviewer: codex / gpt-5.6-sol / high', self.call().stdout)

    def test_no_final_newline_and_legacy_triples(self):
        self.bindings.write_text('notes\n- **Reviewer:** codex / gpt-5.6-sol / high')
        self.call('set', 'reviewer', 'effort', 'xhigh')
        self.assertFalse(self.bindings.read_bytes().endswith(b'\n'))
        self.call('set', 'builder', 'runtime', 'codex', 'model', 'gpt-5.6-sol', 'effort', 'high')
        self.assertIn('builder: codex', self.call().stdout)

    def test_effort_and_claude_family_order(self):
        self.call('set', 'builder', 'runtime', 'claude', 'model', 'claude-opus-5',
                  'reviewer', 'runtime', 'claude', 'model', 'claude-sonnet-5', code=1)
        self.assertEqual(self.bindings.read_bytes(), self.initial)
        self.call('set', 'builder', 'runtime', 'claude', 'model', 'claude-sonnet-5',
                  'reviewer', 'runtime', 'claude', 'model', 'claude-opus-5')
        self.call('set', 'reviewer', 'effort', 'ultra', code=1)
        self.call('set', 'reviewer', 'effort', 'low', code=1)

    def test_unranked_exact_ids_are_not_rejected(self):
        result = self.call('set', 'reviewer', 'model', 'future-model-99')
        self.assertIn('user approval', result.stderr)
        self.assertIn('future-model-99', self.call('get', 'reviewer').stdout)

    def test_agy_runtime_and_validation(self):
        result = self.call('set', 'builder', 'runtime', 'agy', 'model', 'gemini-4-neon-high', 'effort', 'high',
                           'reviewer', 'runtime', 'agy', 'model', 'gemini-4-neon-xhigh', 'effort', 'xhigh')
        self.assertIn('user approval', result.stderr)
        self.assertIn('builder: agy / gemini-4-neon-high / high', self.call('get', 'builder').stdout)
        self.assertIn('reviewer: agy / gemini-4-neon-xhigh / xhigh', self.call('get', 'reviewer').stdout)
        # Same agy model on both roles needs no cross-model approval note.
        same = self.call('set', 'builder', 'model', 'gemini-4-neon', 'effort', 'high',
                         'reviewer', 'model', 'gemini-4-neon', 'effort', 'xhigh')
        self.assertNotIn('user approval', same.stderr)
        # Conflicting effort suffix, unsupported effort ultra, and aliases fail closed.
        for bad_args in [
            ('set', 'reviewer', 'model', 'gemini-4-neon-low', 'effort', 'high'),
            ('set', 'reviewer', 'effort', 'ultra'),
            ('set', 'reviewer', 'model', 'gemini'),
            ('set', 'reviewer', 'model', 'gemini-neon'),
        ]:
            with self.subTest(bad_args=bad_args):
                before = self.snapshot()
                self.call(*bad_args, code=1)
                self.assertEqual(before, self.snapshot())

    def test_usage_errors_are_read_only(self):
        for args in [('set',), ('set', 'builder'), ('set', 'builder', 'foo', 'bar'),
                     ('set', 'builder', 'effort', 'high', 'effort', 'low'),
                     ('set', 'builder', 'reviewer', 'effort', 'high')]:
            self.call(*args, code=2)
            self.assertEqual(self.bindings.read_bytes(), self.initial)

    def test_symlink_write_is_refused(self):
        target = self.repo / 'elsewhere.md'
        self.bindings.rename(target)
        self.bindings.symlink_to(target)
        self.call('get')
        self.call('set', 'reviewer', 'effort', 'xhigh', code=1)
        self.assertEqual(target.read_bytes(), self.initial)
        self.assertTrue(self.bindings.is_symlink())

    def test_write_error_rolls_back_and_cleans_staging(self):
        agent = self.repo / '.claude/agents/sinan-agent-reviewer.md'
        before = self.snapshot()
        _, _, files = config.plan(self.repo, {'reviewer': {'runtime': 'claude', 'model': 'claude-fable-5'}})
        original = os.replace
        def fail_second(source, destination):
            if destination == agent:
                raise OSError('simulated second write failure')
            original(source, destination)
        with patch.object(config.os, 'replace', side_effect=fail_second):
            with self.assertRaises(OSError):
                config.write_plan(files)
        self.assertEqual(self.snapshot(), before)

    def test_stale_plan_refuses_concurrent_edit(self):
        _, _, files = config.plan(self.repo, {'reviewer': {'effort': 'xhigh'}})
        self.bindings.write_bytes(self.initial + b'concurrent note\n')
        with self.assertRaises(config.defs.BindingError):
            config.write_plan(files)
        self.assertEqual(self.bindings.read_bytes(), self.initial + b'concurrent note\n')

    def test_installed_entrypoint(self):
        # The installer refuses untracked destinations; put the fixture in git.
        subprocess.run(['git', '-C', str(self.repo), 'add', '.'], check=True)
        subprocess.run(['git', '-C', str(self.repo), '-c', 'user.name=Test',
                        '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'fixture'], check=True)
        result = subprocess.run([str(SRC / 'install.sh'), str(self.repo)], capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.cli = self.repo / '.sinan/bin/sinan-config'
        self.call('set', 'reviewer', 'effort', 'xhigh')
        self.assertIn('/ xhigh', self.call('get', 'reviewer').stdout)
        self.assertTrue((self.repo / '.agents/skills/sinan-config/SKILL.md').is_file())
        self.assertTrue((self.repo / '.claude/skills/sinan-config/SKILL.md').is_file())
        self.assertFalse((self.repo / '.sinan/bin/__pycache__').exists())

    def _make_fake_cli_dir(self, name='fake-bin', *, codex=True, codex_live_bad=False, agy=True, claude=False):
        bin_dir = self.repo / name
        if bin_dir.exists():
            shutil.rmtree(bin_dir)
        bin_dir.mkdir(parents=True)
        # Keep real git, bash, cat, and python3 available on PATH while isolating provider CLIs.
        for tool in ('git', 'bash', 'cat', 'python3'):
            tool_path = shutil.which(tool)
            self.assertIsNotNone(tool_path, f'missing {tool} on PATH')
            (bin_dir / tool).symlink_to(tool_path)
        if codex:
            script = bin_dir / 'codex'
            if codex_live_bad:
                # Live call returns non-object JSON `[]`; --bundled returns valid catalogue.
                script.write_text(
                    '#!/usr/bin/env bash\n'
                    'if [[ "$*" == *"--bundled"* ]]; then\n'
                    '  cat <<\'JSON\'\n'
                    '{"models":[{"slug":"gpt-6.2-bundled","visibility":"list","supported_reasoning_levels":[{"effort":"high"}]}]}\n'
                    'JSON\n'
                    'else\n'
                    '  printf "[]\\n"\n'
                    'fi\n'
                )
            else:
                script.write_text(
                    '#!/usr/bin/env bash\n'
                    'cat <<\'JSON\'\n'
                    '{"models":[\n'
                    '  {"slug":"gpt-6.2-astra","visibility":"list","supported_reasoning_levels":[{"effort":"high"},{"effort":"xhigh"},{"effort":"ultra"}]},\n'
                    '  {"slug":"gpt-99-hidden","visibility":"hide","supported_reasoning_levels":[{"effort":"high"}]},\n'
                    '  {"slug":"gpt-alias-no-digit","visibility":"list","supported_reasoning_levels":[{"effort":"high"}]},\n'
                    '  {"slug":"gpt-6.2-numlvl","visibility":"list","supported_reasoning_levels":42}\n'
                    ']}\n'
                    'JSON\n'
                )
            script.chmod(0o755)
        if agy:
            script = bin_dir / 'agy'
            script.write_text(
                '#!/usr/bin/env bash\n'
                'printf "Fetching available models...\\n"\n'
                'printf "gemini-4-neon\\tGemini 4 Neon\\n"\n'
                'printf "gemini-4-neon-xhigh\\tGemini 4 Neon (XHigh)\\n"\n'
                'printf "gemini-4-neon-high\\tGemini 4 Neon (High)\\n"\n'
                'printf "gemini-4-solo\\tGemini 4 Solo\\n"\n'
                'printf "gemini-4-solo-high\\tGemini 4 Solo (High)\\n"\n'
                'printf "gemini-pro-orchestrator-neon\\tOrchestrator (Neon)\\n"\n'
                'printf "claude-opus-5-5-high\\tClaude Opus 5.5 (High)\\n"\n'
            )
            script.chmod(0o755)
        if claude:
            script = bin_dir / 'claude'
            script.write_text(
                '#!/usr/bin/env bash\n'
                'alias=""\n'
                'while [[ $# -gt 0 ]]; do\n'
                '  if [[ "$1" == "--model" ]]; then alias="$2"; shift 2; continue; fi\n'
                '  shift\n'
                'done\n'
                'case "$alias" in\n'
                '  fable)\n'
                '    # Pretty-printed JSON with haiku auxiliary usage first, fable second.\n'
                '    cat <<\'JSON\'\n'
                '{\n'
                '  "type": "result",\n'
                '  "is_error": false,\n'
                '  "modelUsage": {\n'
                '    "claude-haiku-4-5": {"inputTokens": 1},\n'
                '    "claude-fable-5-1": {"inputTokens": 5}\n'
                '  }\n'
                '}\n'
                'JSON\n'
                '    ;;\n'
                '  opus)\n'
                '    # Pre-4.7 Opus 4.5 must not advertise xhigh.\n'
                '    printf \'{"type":"result","is_error":false,"modelUsage":{"claude-opus-4-5":{"inputTokens":1}}}\\n\'\n'
                '    ;;\n'
                '  sonnet)\n'
                '    # is_error:true must be rejected even with modelUsage present.\n'
                '    printf \'{"type":"result","is_error":true,"modelUsage":{"claude-sonnet-5-5":{"inputTokens":1}}}\\n\'\n'
                '    ;;\n'
                '  haiku)\n'
                '    # Unversioned alias key must be rejected.\n'
                '    printf \'{"type":"result","is_error":false,"modelUsage":{"claude-haiku":{"inputTokens":1}}}\\n\'\n'
                '    ;;\n'
                '  *) exit 1 ;;\n'
                'esac\n'
            )
            script.chmod(0o755)
        return bin_dir

    def test_refresh_models_host_and_dry_run(self):
        installed_models = self.repo / '.claude/skills/sinan-setup/models.md'
        installed_models.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SRC / 'skills/sinan-setup/models.md', installed_models)
        installed_before = installed_models.read_bytes()
        fake_bin = self._make_fake_cli_dir('fake-bin-1', codex=True, agy=True, claude=False)
        env = {**os.environ, 'PATH': str(fake_bin)}

        # --dry-run prints a diff and writes nothing.
        dry = subprocess.run(
            [str(self.cli), 'refresh-models', '--dry-run'],
            cwd=self.repo, env=env, capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertFalse((self.repo / '.sinan/models.md').exists())
        self.assertIn('b/.sinan/models.md', dry.stdout)
        self.assertIn('gpt-6.2-astra', dry.stdout)

        # Normal run writes .sinan/models.md, preserves prose & Claude rows,
        # filters hidden/non-versioned models, preserves explicit Agy base slug,
        # and leaves installed skill untouched.
        run = subprocess.run(
            [str(self.cli), 'refresh-models'],
            cwd=self.repo, env=env, capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        out_path = self.repo / '.sinan/models.md'
        self.assertTrue(out_path.is_file())
        text = out_path.read_text(encoding='utf-8')
        self.assertIn('| `gpt-6.2-astra` | `high` `xhigh` `ultra` |', text)
        self.assertIn('| `gpt-6.2-numlvl` | — |', text)
        self.assertNotIn('gpt-99-hidden', text)
        self.assertNotIn('gpt-alias-no-digit', text)
        self.assertIn('| `gemini-4-neon-{high,xhigh}` (or base `gemini-4-neon`) | `high` `xhigh` |', text)
        self.assertIn('| `gemini-4-solo-high` (or base `gemini-4-solo`) | `high` |', text)
        self.assertIn('| `claude-opus-5-5-high` | `high` |', text)
        self.assertNotIn('gemini-pro-orchestrator-neon', text)
        self.assertIn('Invalid pairings', text)
        self.assertIn('`claude-fable-5`', text)
        self.assertEqual(installed_models.read_bytes(), installed_before)

        # Live codex returning non-object JSON `[]` cleanly falls back to --bundled.
        fallback_bin = self._make_fake_cli_dir('fake-bin-bundled', codex=True, codex_live_bad=True, agy=False)
        fb_run = subprocess.run(
            [str(self.cli), 'refresh-models'],
            cwd=self.repo, env={**os.environ, 'PATH': str(fallback_bin)},
            capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(fb_run.returncode, 0, fb_run.stderr)
        self.assertIn('| `gpt-6.2-bundled` | `high` |', out_path.read_text(encoding='utf-8'))

    def test_refresh_models_probe_claude_and_errors(self):
        installed_models = self.repo / '.claude/skills/sinan-setup/models.md'
        installed_models.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SRC / 'skills/sinan-setup/models.md', installed_models)

        # --probe-claude handles pretty-printed JSON, matches alias over haiku
        # background usage, rejects is_error:true and non-versioned aliases,
        # and does not claim xhigh for pre-4.7 Claude Opus 4.5.
        claude_bin = self._make_fake_cli_dir('fake-bin-claude', codex=False, agy=False, claude=True)
        claude_env = {**os.environ, 'PATH': str(claude_bin)}
        run = subprocess.run(
            [str(self.cli), 'refresh-models', '--probe-claude'],
            cwd=self.repo, env=claude_env, capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        text = (self.repo / '.sinan/models.md').read_text(encoding='utf-8')
        self.assertIn('| `claude-fable-5-1` | Claude Fable 5 1 | all five |', text)
        self.assertIn('| `claude-opus-4-5` | Claude Opus 4 5 | `low` `medium` `high` `max` — **no `xhigh`** |', text)
        self.assertNotIn('| `claude-sonnet-5-5` |', text)
        self.assertNotIn('| `claude-haiku` |', text)

        # Malformed/duplicate/missing markers fail closed and preserve host prose.
        valid_models = (self.repo / '.sinan/models.md').read_text(encoding='utf-8')
        codex_bin = self._make_fake_cli_dir('fake-bin-codex', codex=True, agy=False, claude=False)
        codex_env = {**os.environ, 'PATH': str(codex_bin)}
        for label, mutated in [
            ('duplicate-open', valid_models.replace(
                '<!-- sinan-models:codex:begin -->',
                '<!-- sinan-models:codex:begin -->\nHOST PROSE\n<!-- sinan-models:codex:begin -->',
                1,
            )),
            ('missing-unrelated-end', valid_models.replace('<!-- sinan-models:claude:end -->', '')),
            ('overlapping', valid_models.replace('<!-- sinan-models:agy:end -->', '', 1).replace(
                '<!-- sinan-models:codex:begin -->',
                '<!-- sinan-models:codex:begin -->\n<!-- sinan-models:agy:end -->',
                1,
            )),
        ]:
            with self.subTest(malformed=label):
                (self.repo / '.sinan/models.md').write_text(mutated, encoding='utf-8')
                bad = subprocess.run(
                    [str(self.cli), 'refresh-models'],
                    cwd=self.repo, env=codex_env, capture_output=True, text=True, encoding='utf-8',
                )
                self.assertEqual(bad.returncode, 1)
                self.assertEqual((self.repo / '.sinan/models.md').read_text(encoding='utf-8'), mutated)
        (self.repo / '.sinan/models.md').write_text(valid_models, encoding='utf-8')

        # No CLIs available fails closed with exit 1.
        empty_bin = self._make_fake_cli_dir('fake-bin-empty', codex=False, agy=False, claude=False)
        fail = subprocess.run(
            [str(self.cli), 'refresh-models'],
            cwd=self.repo, env={**os.environ, 'PATH': str(empty_bin)},
            capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(fail.returncode, 1)

        # --shipped fails cleanly outside the sinan source repo even when a host
        # happens to hold a copy at skills/sinan-setup/models.md and live CLIs exist.
        host_shipped = self.repo / 'skills/sinan-setup/models.md'
        host_shipped.parent.mkdir(parents=True, exist_ok=True)
        host_shipped.write_text(valid_models, encoding='utf-8')
        ship_fail = subprocess.run(
            [str(self.cli), 'refresh-models', '--shipped'],
            cwd=self.repo, env=codex_env, capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(ship_fail.returncode, 1)
        self.assertEqual(host_shipped.read_text(encoding='utf-8'), valid_models)

        # Symlink target at .sinan/models.md (pointing to a valid marked file,
        # with live provider CLI available) is refused before writing.
        other = self.repo / 'outside-models.md'
        other.write_text(valid_models, encoding='utf-8')
        (self.repo / '.sinan/models.md').unlink()
        (self.repo / '.sinan/models.md').symlink_to(other)
        sym_fail = subprocess.run(
            [str(self.cli), 'refresh-models'],
            cwd=self.repo, env=codex_env, capture_output=True, text=True, encoding='utf-8',
        )
        self.assertEqual(sym_fail.returncode, 1)
        self.assertEqual(other.read_text(encoding='utf-8'), valid_models)

    def test_auto_land_get_set_unset_and_dry_run(self):
        # Omitted Auto-land defaults to on; bare get shows Builder, Reviewer,
        # and auto-land together, while get reviewer stays single-line.
        self.assertEqual(
            self.call('get').stdout,
            'builder: codex / gpt-5.6-sol / high\n'
            'reviewer: codex / gpt-5.6-sol / high\n'
            'auto-land: on (default)\n'
            'timeout: 1800 (default)\n'
            'rounds: 3/6 (default)\n',
        )
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: on (default)\n')
        self.assertEqual(self.call('get', 'reviewer').stdout, 'reviewer: codex / gpt-5.6-sol / high\n')

        # set --dry-run prints the planned diff and writes nothing.
        before = self.snapshot()
        dry = self.call('set', '--dry-run', 'auto-land', 'off')
        self.assertIn('+- **Auto-land:** `off`', dry.stdout)
        self.assertIn('auto-land: off\n', dry.stdout)
        self.assertEqual(before, self.snapshot())

        # set auto-land off preserves CRLF and unrelated UTF-8 prose verbatim.
        res = self.call('set', 'auto-land', 'off')
        self.assertEqual(res.stdout, 'auto-land: off\n')
        self.assertEqual(self.bindings.read_bytes(), self.initial + b'- **Auto-land:** `off`\r\n')
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: off\n')
        self.assertEqual(
            self.call().stdout,
            'builder: codex / gpt-5.6-sol / high\n'
            'reviewer: codex / gpt-5.6-sol / high\n'
            'auto-land: off\n'
            'timeout: 1800 (default)\n'
            'rounds: 3/6 (default)\n',
        )

        # Role-only update preserves Auto-land verbatim.
        self.call('set', 'reviewer', 'effort', 'xhigh')
        self.assertIn(b'- **Auto-land:** `off`\r\n', self.bindings.read_bytes())

        # Case-insensitive set updates in place to canonical lowercase.
        self.call('set', 'auto-land', 'ON')
        self.assertEqual(self.bindings.read_bytes().count(b'**Auto-land:**'), 1)
        self.assertIn(b'- **Auto-land:** `on`\r\n', self.bindings.read_bytes())
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: on\n')

        # Combined atomic update of roles and auto-land together: read back both.
        combo = self.call('set', 'builder', 'effort', 'xhigh', 'auto-land', 'off')
        self.assertIn('builder: codex / gpt-5.6-sol / xhigh\n', combo.stdout)
        self.assertIn('auto-land: off\n', combo.stdout)
        self.assertEqual(
            self.call('get').stdout,
            'builder: codex / gpt-5.6-sol / xhigh\n'
            'reviewer: codex / gpt-5.6-sol / xhigh\n'
            'auto-land: off\n'
            'timeout: 1800 (default)\n'
            'rounds: 3/6 (default)\n',
        )
        self.assertIn(b'- **Builder:** `codex` \xc2\xb7 `gpt-5.6-sol` \xc2\xb7 `xhigh`\r\n', self.bindings.read_bytes())
        self.assertIn(b'- **Auto-land:** `off`\r\n', self.bindings.read_bytes())

        # Duplicate Auto-land lines: get reads last, set collapses to one, unset drops all
        # without collateral deletion of immediately following unrelated settings.
        self.bindings.write_bytes(b'- **Auto-land:** on\r\n' + self.bindings.read_bytes())
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: off\n')
        self.call('set', 'auto-land', 'on')
        self.assertEqual(self.bindings.read_bytes().count(b'**Auto-land:**'), 1)
        expected_remaining = (
            self.initial.replace(b'`high`', b'`xhigh`')
            + b'- **Publication:** `pr`\r\n'
        )
        self.bindings.write_bytes(
            b'- **Auto-land:** off\r\n'
            + self.initial.replace(b'`high`', b'`xhigh`')
            + b'- **Auto-land:** `on`\r\n'
            + b'- **Publication:** `pr`\r\n'
        )

        # unset --dry-run prints the removal diff and writes nothing.
        before = self.snapshot()
        dry_unset = self.call('unset', '--dry-run', 'auto-land')
        self.assertIn('-- **Auto-land:** `on`', dry_unset.stdout)
        self.assertIn('auto-land: on (default)\n', dry_unset.stdout)
        self.assertEqual(before, self.snapshot())

        # unset removes all Auto-land lines and preserves every remaining byte verbatim.
        unset_res = self.call('unset', 'auto-land')
        self.assertEqual(unset_res.stdout, 'auto-land: on (default)\n')
        self.assertEqual(self.bindings.read_bytes(), expected_remaining)
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: on (default)\n')

        # Idempotent unset writes nothing and reports already unset.
        before = self.snapshot()
        again = self.call('unset', 'auto-land')
        self.assertIn('already unset', again.stderr)
        self.assertEqual(before, self.snapshot())

        # Missing bindings file: unset creates nothing; set auto-land off works without roles.
        self.bindings.unlink()
        self.call('unset', 'auto-land')
        self.assertFalse(self.bindings.exists())
        self.call('set', 'auto-land', 'off')
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: off\n')

    def test_auto_land_validation_errors_and_symlinks(self):
        # Invalid values exit 1 with clean single-line diagnostic and write nothing.
        for bad in ('false', 'yes', '`off`', '', 'off\n', ' on '):
            with self.subTest(bad=bad):
                before = self.snapshot()
                res = self.call('set', 'auto-land', bad, code=1)
                err_lines = res.stderr.splitlines()
                self.assertEqual(len(err_lines), 1, res.stderr)
                self.assertTrue(err_lines[0].startswith('sinan-config: '), res.stderr)
                self.assertEqual(before, self.snapshot())

        # Usage errors exit 2 and write nothing.
        for bad_args in [
            ('set', 'auto-land'),
            ('set', 'auto-land', 'on', 'auto-land', 'off'),
            ('set', 'builder', 'auto-land', 'off'),
            ('set', 'auto-land', 'off', 'effort', 'high'),
            ('unset',),
            ('unset', 'builder'),
        ]:
            with self.subTest(bad_args=bad_args):
                before = self.snapshot()
                self.call(*bad_args, code=2)
                self.assertEqual(before, self.snapshot())

        # Broken Auto-land in bindings.md: get and get auto-land exit 1, get reviewer still works,
        # and both set auto-land and unset auto-land can repair/remove it.
        self.bindings.write_bytes(self.initial + b'- **Auto-land:** bogus\r\n')
        for get_args in [('get',), ('get', 'auto-land')]:
            res = self.call(*get_args, code=1)
            self.assertEqual(len(res.stderr.splitlines()), 1, res.stderr)
            self.assertTrue(res.stderr.startswith('sinan-config: the Auto-land binding'), res.stderr)
        self.assertEqual(self.call('get', 'reviewer').stdout, 'reviewer: codex / gpt-5.6-sol / high\n')
        self.call('set', 'auto-land', 'off')
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: off\n')
        self.bindings.write_bytes(self.initial + b'- **Auto-land:** \r\n')
        self.call('get', 'auto-land', code=1)
        self.call('unset', 'auto-land')
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: on (default)\n')

        # Symlink .sinan/bindings.md refuses both set auto-land and unset auto-land.
        self.bindings.write_bytes(self.initial + b'- **Auto-land:** `off`\r\n')
        target = self.repo / 'elsewhere-auto-land.md'
        self.bindings.rename(target)
        self.bindings.symlink_to(target)
        saved = target.read_bytes()
        self.call('set', 'auto-land', 'on', code=1)
        self.call('unset', 'auto-land', code=1)
        self.assertEqual(target.read_bytes(), saved)
        self.assertTrue(self.bindings.is_symlink())

    def test_patch_bindings_preserves_unicode_line_separators(self):
        # R1-F8: non-ASCII line terminators recognized by str.splitlines()
        # (U+2028, U+2029, U+0085) must be preserved on in-place edits and
        # recognized as final line terminators so adjacent lines never fuse.
        self.bindings.write_text(
            '- **Builder:** `codex` · `gpt-5.6-sol` · `high`\u2029'
            '- **Reviewer:** `codex` · `gpt-5.6-sol` · `xhigh`\n'
            '- **Auto-land:** `on`\u2028'
            '- **Publication:** `pr`\u0085',
            encoding='utf-8',
        )
        self.call('set', 'builder', 'effort', 'xhigh', 'auto-land', 'off')
        self.assertEqual(
            self.bindings.read_text(encoding='utf-8'),
            '- **Builder:** `codex` · `gpt-5.6-sol` · `xhigh`\u2029'
            '- **Reviewer:** `codex` · `gpt-5.6-sol` · `xhigh`\n'
            '- **Auto-land:** `off`\u2028'
            '- **Publication:** `pr`\u0085',
        )
        self.assertEqual(
            self.call('get').stdout,
            'builder: codex / gpt-5.6-sol / xhigh\n'
            'reviewer: codex / gpt-5.6-sol / xhigh\n'
            'auto-land: off\n'
            'timeout: 1800 (default)\n'
            'rounds: 3/6 (default)\n',
        )

        # Appending Auto-land after a final line terminated by U+0085 must not
        # fuse lines or inject a duplicate newline before the appended line.
        self.call('unset', 'auto-land')
        self.assertEqual(
            self.bindings.read_text(encoding='utf-8'),
            '- **Builder:** `codex` · `gpt-5.6-sol` · `xhigh`\u2029'
            '- **Reviewer:** `codex` · `gpt-5.6-sol` · `xhigh`\n'
            '- **Publication:** `pr`\u0085',
        )
        self.call('set', 'auto-land', 'off')
        self.assertEqual(
            self.bindings.read_text(encoding='utf-8'),
            '- **Builder:** `codex` · `gpt-5.6-sol` · `xhigh`\u2029'
            '- **Reviewer:** `codex` · `gpt-5.6-sol` · `xhigh`\n'
            '- **Publication:** `pr`\u0085'
            '- **Auto-land:** `off`\n',
        )
        self.assertEqual(self.call('get', 'auto-land').stdout, 'auto-land: off\n')

    def test_dry_run_ascii_locale_and_non_lf_separators(self):
        # R2-F4: --dry-run must emit UTF-8 cleanly under ASCII stdio encoding
        # without crashing on canonical `·` role lines or UTF-8 host prose,
        # while keeping the host locale intact so non-ASCII TMPDIR paths still
        # decode cleanly in `git rev-parse --show-toplevel`.
        ascii_env = {
            **os.environ,
            'PYTHONIOENCODING': 'ascii',
        }
        before = self.snapshot()
        dry_set = subprocess.run(
            [str(self.cli), 'set', '--dry-run', 'auto-land', 'off'],
            cwd=self.repo, env=ascii_env, capture_output=True,
        )
        self.assertEqual(dry_set.returncode, 0, dry_set.stderr.decode('utf-8', 'replace'))
        self.assertNotIn(b'Traceback', dry_set.stderr)
        set_out = dry_set.stdout.decode('utf-8')
        self.assertIn('·', set_out)
        self.assertIn('+- **Auto-land:** `off`', set_out)
        self.assertEqual(before, self.snapshot())

        self.bindings.write_bytes(self.initial + b'- **Auto-land:** `off`\r\n')
        before_unset = self.snapshot()
        dry_unset = subprocess.run(
            [str(self.cli), 'unset', '--dry-run', 'auto-land'],
            cwd=self.repo, env=ascii_env, capture_output=True,
        )
        self.assertEqual(dry_unset.returncode, 0, dry_unset.stderr.decode('utf-8', 'replace'))
        self.assertNotIn(b'Traceback', dry_unset.stderr)
        unset_out = dry_unset.stdout.decode('utf-8')
        self.assertIn('·', unset_out)
        self.assertIn('-- **Auto-land:** `off`', unset_out)
        self.assertEqual(before_unset, self.snapshot())

        # R2-F4: unified diff must split only on physical LF so bare CR and
        # Unicode line separators (U+2028/U+2029/U+0085) never emit false
        # mid-file `\ No newline at end of file` markers and pass `git apply --check`.
        lf_terminated = (
            '- **Builder:** `codex` · `gpt-5.6-sol` · `high`\r'
            '- **Reviewer:** `codex` · `gpt-5.6-sol` · `xhigh`\n'
            '- **Auto-land:** `on`\u2028'
            '- **Publication:** `pr`\n'
        ).encode('utf-8')
        self.bindings.write_bytes(lf_terminated)
        before_lf = self.snapshot()
        for cmd in (['set', '--dry-run', 'auto-land', 'off'], ['unset', '--dry-run', 'auto-land']):
            with self.subTest(cmd=cmd, case='lf_terminated'):
                res = subprocess.run(
                    [str(self.cli), *cmd],
                    cwd=self.repo, env=ascii_env, capture_output=True,
                )
                self.assertEqual(res.returncode, 0, res.stderr.decode('utf-8', 'replace'))
                self.assertNotIn(b'\\ No newline at end of file', res.stdout)
                check = subprocess.run(
                    ['git', '-C', str(self.repo), 'apply', '--check', '-'],
                    input=res.stdout, capture_output=True,
                )
                self.assertEqual(check.returncode, 0, check.stderr.decode('utf-8', 'replace'))
                self.assertEqual(before_lf, self.snapshot())

        no_final_lf = (
            '- **Builder:** `codex` · `gpt-5.6-sol` · `high`\r'
            '- **Reviewer:** `codex` · `gpt-5.6-sol` · `xhigh`\n'
            '- **Auto-land:** `on`\u2028'
            '- **Publication:** `pr`\u0085'
        ).encode('utf-8')
        self.bindings.write_bytes(no_final_lf)
        before_nolf = self.snapshot()
        for cmd in (['set', '--dry-run', 'auto-land', 'off'], ['unset', '--dry-run', 'auto-land']):
            with self.subTest(cmd=cmd, case='no_final_lf'):
                res = subprocess.run(
                    [str(self.cli), *cmd],
                    cwd=self.repo, env=ascii_env, capture_output=True,
                )
                self.assertEqual(res.returncode, 0, res.stderr.decode('utf-8', 'replace'))
                out_text = res.stdout.decode('utf-8')
                self.assertNotIn('\r\n\\ No newline at end of file', out_text)
                self.assertNotIn('\u2028\n\\ No newline at end of file', out_text)
                check = subprocess.run(
                    ['git', '-C', str(self.repo), 'apply', '--check', '-'],
                    input=res.stdout, capture_output=True,
                )
                self.assertEqual(check.returncode, 0, check.stderr.decode('utf-8', 'replace'))
                self.assertEqual(before_nolf, self.snapshot())

    def test_auto_land_isolation_and_mixed_set(self):
        # R2-F7: standalone set/unset auto-land ignores stale Claude agent
        # frontmatter and malformed unrelated role bindings, leaving both
        # completely unchanged byte-for-byte.
        builder_agent = self.repo / '.claude/agents/sinan-agent-builder.md'
        reviewer_agent = self.repo / '.claude/agents/sinan-agent-reviewer.md'
        stale_builder = builder_agent.read_text(encoding='utf-8').replace('model: claude-opus-5', 'model: claude-haiku-4-5')
        stale_reviewer = reviewer_agent.read_text(encoding='utf-8').replace('effort: high', 'effort: low')
        builder_agent.write_text(stale_builder, encoding='utf-8')
        reviewer_agent.write_text(stale_reviewer, encoding='utf-8')
        stale_builder_bytes = builder_agent.read_bytes()
        stale_reviewer_bytes = reviewer_agent.read_bytes()

        malformed_bindings = (
            b'# host notes\r\n\r\n'
            b'- **Builder:** bogus\r\n'
            b'- **Reviewer:** `claude` \xc2\xb7 `claude-opus-5` \xc2\xb7 `high`\r\n'
        )
        self.bindings.write_bytes(malformed_bindings)

        set_res = self.call('set', 'auto-land', 'off')
        self.assertEqual(set_res.stdout, 'auto-land: off\n')
        self.assertEqual(self.bindings.read_bytes(), malformed_bindings + b'- **Auto-land:** `off`\r\n')
        self.assertEqual(builder_agent.read_bytes(), stale_builder_bytes)
        self.assertEqual(reviewer_agent.read_bytes(), stale_reviewer_bytes)

        unset_res = self.call('unset', 'auto-land')
        self.assertEqual(unset_res.stdout, 'auto-land: on (default)\n')
        self.assertEqual(self.bindings.read_bytes(), malformed_bindings)
        self.assertEqual(builder_agent.read_bytes(), stale_builder_bytes)
        self.assertEqual(reviewer_agent.read_bytes(), stale_reviewer_bytes)

        # R2-F7: mixed set (role + auto-land) validates role pair atomically
        # before writing anything, and projects Claude frontmatter on valid updates.
        self.bindings.write_bytes(self.initial)
        before_bad = self.snapshot()
        bad_mixed = self.call('set', 'builder', 'effort', 'xhigh', 'auto-land', 'off', code=1)
        err_lines = bad_mixed.stderr.splitlines()
        self.assertEqual(len(err_lines), 1, bad_mixed.stderr)
        self.assertTrue(err_lines[0].startswith('sinan-config: '), bad_mixed.stderr)
        self.assertEqual(before_bad, self.snapshot())

        reviewer_body = reviewer_agent.read_text(encoding='utf-8').split('\n---\n', 1)[1]
        good_mixed = self.call(
            'set', 'reviewer', 'runtime', 'claude', 'model', 'claude-fable-5', 'effort', 'xhigh',
            'auto-land', 'off',
        )
        self.assertIn('reviewer: claude / claude-fable-5 / xhigh\n', good_mixed.stdout)
        self.assertIn('auto-land: off\n', good_mixed.stdout)
        self.assertIn('restart', good_mixed.stderr)
        self.assertIn(b'- **Reviewer:** `claude` \xc2\xb7 `claude-fable-5` \xc2\xb7 `xhigh`\r\n', self.bindings.read_bytes())
        self.assertIn(b'- **Auto-land:** `off`\r\n', self.bindings.read_bytes())
        updated_reviewer = reviewer_agent.read_text(encoding='utf-8')
        self.assertIn('model: claude-fable-5\neffort: xhigh', updated_reviewer)
        self.assertEqual(updated_reviewer.split('\n---\n', 1)[1], reviewer_body)

    def test_timeout_and_rounds_get_set_unset_and_dry_run(self):
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 1800 (default)\n')
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 3/6 (default)\n')

        # set --dry-run prints the planned diff and writes nothing.
        before = self.snapshot()
        dry_t = self.call('set', '--dry-run', 'timeout', '3600')
        self.assertIn('+- **Timeout:** `3600`', dry_t.stdout)
        self.assertIn('timeout: 3600\n', dry_t.stdout)
        self.assertEqual(before, self.snapshot())

        dry_r = self.call('set', '--dry-run', 'rounds', '2/4')
        self.assertIn('+- **Rounds:** `2/4`', dry_r.stdout)
        self.assertIn('rounds: 2/4\n', dry_r.stdout)
        self.assertEqual(before, self.snapshot())

        # set timeout preserves CRLF and unrelated UTF-8 prose verbatim.
        res_t = self.call('set', 'timeout', '3600')
        self.assertEqual(res_t.stdout, 'timeout: 3600\n')
        self.assertEqual(self.bindings.read_bytes(), self.initial + b'- **Timeout:** `3600`\r\n')
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 3600\n')

        # Float timeout, canonical integer float, scientific notation, trailing/leading
        # decimal, small decimal, and portable max round-trip cleanly without scientific notation.
        for raw, expected in (
            ('90.5', '90.5'),
            ('1800.0', '1800'),
            ('1800.', '1800'),
            ('.5', '0.5'),
            ('1e3', '1000'),
            ('3.6e3', '3600'),
            ('1E+3', '1000'),
            ('1e-05', '0.00001'),
            ('0.00001', '0.00001'),
            ('2147483', '2147483'),
        ):
            with self.subTest(raw=raw, expected=expected):
                self.call('set', 'timeout', raw)
                self.assertEqual(self.bindings.read_bytes().count(b'**Timeout:**'), 1)
                self.assertIn(f'- **Timeout:** `{expected}`\r\n'.encode('utf-8'), self.bindings.read_bytes())
                self.assertEqual(self.call('get', 'timeout').stdout, f'timeout: {expected}\n')

        # set rounds appends cleanly alongside Timeout; trailing --dry-run works too.
        before = self.snapshot()
        dry_trail = self.call('set', 'timeout', '3600', '--dry-run')
        self.assertIn('+- **Timeout:** `3600`', dry_trail.stdout)
        self.assertEqual(before, self.snapshot())

        res_r = self.call('set', 'rounds', '2/4')
        self.assertEqual(res_r.stdout, 'rounds: 2/4\n')
        self.assertIn(b'- **Rounds:** `2/4`\r\n', self.bindings.read_bytes())
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 2/4\n')

        # Combined role + optional-setting set --dry-run writes nothing across bindings
        # and Claude agent frontmatter (R1-F12).
        before_combo = self.snapshot()
        dry_combo = self.call(
            'set', '--dry-run',
            'reviewer', 'runtime', 'claude', 'model', 'claude-fable-5', 'effort', 'xhigh',
            'auto-land', 'off', 'timeout', '2400', 'rounds', '1/1',
        )
        self.assertIn('--- a/.sinan/bindings.md', dry_combo.stdout)
        self.assertIn('+- **Reviewer:** `claude` \u00b7 `claude-fable-5` \u00b7 `xhigh`', dry_combo.stdout)
        self.assertIn('+- **Auto-land:** `off`', dry_combo.stdout)
        self.assertIn('+- **Timeout:** `2400`', dry_combo.stdout)
        self.assertIn('+- **Rounds:** `1/1`', dry_combo.stdout)
        self.assertIn('--- a/.claude/agents/sinan-agent-reviewer.md', dry_combo.stdout)
        self.assertIn('reviewer: claude / claude-fable-5 / xhigh\n', dry_combo.stdout)
        self.assertIn('auto-land: off\n', dry_combo.stdout)
        self.assertIn('timeout: 2400\n', dry_combo.stdout)
        self.assertIn('rounds: 1/1\n', dry_combo.stdout)
        self.assertEqual(before_combo, self.snapshot())

        # Combined atomic update of roles and all three optional settings together.
        combo = self.call(
            'set', 'builder', 'effort', 'xhigh', 'reviewer', 'effort', 'xhigh',
            'auto-land', 'off', 'timeout', '2400', 'rounds', '1/1',
        )
        self.assertIn('builder: codex / gpt-5.6-sol / xhigh\n', combo.stdout)
        self.assertIn('auto-land: off\n', combo.stdout)
        self.assertIn('timeout: 2400\n', combo.stdout)
        self.assertIn('rounds: 1/1\n', combo.stdout)
        self.assertEqual(
            self.call('get').stdout,
            'builder: codex / gpt-5.6-sol / xhigh\n'
            'reviewer: codex / gpt-5.6-sol / xhigh\n'
            'auto-land: off\n'
            'timeout: 2400\n'
            'rounds: 1/1\n',
        )

        # Role-only set (as /sinan-setup §3 runs) preserves noncanonical Timeout and
        # Rounds lines verbatim byte-for-byte (R1-F9).
        noncanon_timeout = b'- **Timeout:**   3.6e3  \r\n'
        noncanon_rounds = b'- **Rounds:**   `2/4`  \r\n'
        self.bindings.write_bytes(self.initial + noncanon_timeout + noncanon_rounds)
        self.call(
            'set',
            'builder', 'runtime', 'codex', 'model', 'gpt-5.6-sol', 'effort', 'high',
            'reviewer', 'runtime', 'codex', 'model', 'gpt-5.6-sol', 'effort', 'xhigh',
        )
        after_role_only = self.bindings.read_bytes()
        self.assertIn(noncanon_timeout, after_role_only)
        self.assertIn(noncanon_rounds, after_role_only)
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 3600\n')
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 2/4\n')

        # Duplicate Timeout and Rounds lines: get reads last, set collapses to one,
        # and targeted unset removes only the requested setting (R1-F11).
        self.bindings.write_bytes(
            b'- **Timeout:** 900\r\n'
            b'- **Rounds:** 1/2\r\n'
            + self.initial
            + b'- **Auto-land:** `off`\r\n'
            + b'- **Timeout:** `3600`\r\n'
            + b'- **Rounds:** `2/4`\r\n'
            + b'- **Publication:** `pr`\r\n'
        )
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 3600\n')
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 2/4\n')
        self.call('set', 'timeout', '2700', 'rounds', '4/8')
        self.assertEqual(self.bindings.read_bytes().count(b'**Timeout:**'), 1)
        self.assertEqual(self.bindings.read_bytes().count(b'**Rounds:**'), 1)
        self.assertEqual(
            self.bindings.read_bytes(),
            self.initial
            + b'- **Auto-land:** `off`\r\n'
            + b'- **Timeout:** `2700`\r\n'
            + b'- **Rounds:** `4/8`\r\n'
            + b'- **Publication:** `pr`\r\n',
        )

        # unset --dry-run prints only the targeted removal diff and writes nothing.
        before = self.snapshot()
        dry_ut = self.call('unset', '--dry-run', 'timeout')
        self.assertIn('-- **Timeout:** `2700`', dry_ut.stdout)
        self.assertNotIn('-- **Auto-land:**', dry_ut.stdout)
        self.assertNotIn('-- **Rounds:**', dry_ut.stdout)
        self.assertIn('timeout: 1800 (default)\n', dry_ut.stdout)

        dry_ur = self.call('unset', '--dry-run', 'rounds')
        self.assertIn('-- **Rounds:** `4/8`', dry_ur.stdout)
        self.assertNotIn('-- **Auto-land:**', dry_ur.stdout)
        self.assertNotIn('-- **Timeout:**', dry_ur.stdout)
        self.assertIn('rounds: 3/6 (default)\n', dry_ur.stdout)

        dry_ua = self.call('unset', '--dry-run', 'auto-land')
        self.assertIn('-- **Auto-land:** `off`', dry_ua.stdout)
        self.assertNotIn('-- **Timeout:**', dry_ua.stdout)
        self.assertNotIn('-- **Rounds:**', dry_ua.stdout)
        self.assertIn('auto-land: on (default)\n', dry_ua.stdout)
        self.assertEqual(before, self.snapshot())

        # Each targeted unset removes only its own line, preserving BOTH other
        # optional settings and exact remaining bytes; a second unset is idempotent.
        all_three = (
            self.initial
            + b'- **Auto-land:** `off`\r\n'
            + b'- **Timeout:** `2700`\r\n'
            + b'- **Rounds:** `4/8`\r\n'
            + b'- **Publication:** `pr`\r\n'
        )
        self.bindings.write_bytes(all_three)
        ut = self.call('unset', 'timeout')
        self.assertEqual(ut.stdout, 'timeout: 1800 (default)\n')
        self.assertEqual(
            self.bindings.read_bytes(),
            self.initial
            + b'- **Auto-land:** `off`\r\n'
            + b'- **Rounds:** `4/8`\r\n'
            + b'- **Publication:** `pr`\r\n',
        )
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 1800 (default)\n')
        before = self.snapshot()
        ut_again = self.call('unset', 'timeout')
        self.assertIn('already unset', ut_again.stderr)
        self.assertEqual(before, self.snapshot())

        self.bindings.write_bytes(all_three)
        ur = self.call('unset', 'rounds')
        self.assertEqual(ur.stdout, 'rounds: 3/6 (default)\n')
        self.assertEqual(
            self.bindings.read_bytes(),
            self.initial
            + b'- **Auto-land:** `off`\r\n'
            + b'- **Timeout:** `2700`\r\n'
            + b'- **Publication:** `pr`\r\n',
        )
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 3/6 (default)\n')
        before = self.snapshot()
        ur_again = self.call('unset', 'rounds')
        self.assertIn('already unset', ur_again.stderr)
        self.assertEqual(before, self.snapshot())

        self.bindings.write_bytes(all_three)
        ua = self.call('unset', 'auto-land')
        self.assertEqual(ua.stdout, 'auto-land: on (default)\n')
        self.assertEqual(
            self.bindings.read_bytes(),
            self.initial
            + b'- **Timeout:** `2700`\r\n'
            + b'- **Rounds:** `4/8`\r\n'
            + b'- **Publication:** `pr`\r\n',
        )
        before = self.snapshot()
        ua_again = self.call('unset', 'auto-land')
        self.assertIn('already unset', ua_again.stderr)
        self.assertEqual(before, self.snapshot())

        # Missing bindings file: unset creates nothing; standalone set works without roles.
        self.bindings.unlink()
        self.call('unset', 'timeout')
        self.call('unset', 'rounds')
        self.assertFalse(self.bindings.exists())
        self.call('set', 'timeout', '2400', 'rounds', '2/4')
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 2400\n')
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 2/4\n')

    def test_timeout_and_rounds_validation_errors_and_isolation(self):
        # Invalid timeout values exit 1 with clean single-line diagnostic and write nothing.
        for bad in (
            '0', '0.0', '-1', '-1800', '-0.5', '+1800', '.', '.e3', '1e', '1e+', '1e-400',
            'nan', 'inf', '-inf', 'abc', '1800s', '`1800`', '', ' 1800 ', '1800\n',
            '1_800', '2147483.0000000001', '21474830000000001e-10', '2147483.5',
            '2147484', '2592000', '1e20', '1e309', '1e99999999999999999999', '9' * 309,
        ):
            with self.subTest(setting='timeout', bad=bad):
                before = self.snapshot()
                res = self.call('set', 'timeout', bad, code=1)
                err_lines = res.stderr.splitlines()
                self.assertEqual(len(err_lines), 1, res.stderr)
                self.assertTrue(err_lines[0].startswith('sinan-config: timeout: '), res.stderr)
                self.assertEqual(before, self.snapshot())

        # Invalid rounds values (including dash-prefixed '-1/6') exit 1 cleanly and write nothing.
        for bad in (
            '0/6', '3/0', '0/0', '-1/6', '3/-6', '4/3', '3', '3/', '/6', '3/6/9',
            '3 / 6', '3.5/6', '03/06', '`2/4`', '', ' 2/4 ', '2/4\n', 'abc/def',
        ):
            with self.subTest(setting='rounds', bad=bad):
                before = self.snapshot()
                res = self.call('set', 'rounds', bad, code=1)
                err_lines = res.stderr.splitlines()
                self.assertEqual(len(err_lines), 1, res.stderr)
                self.assertTrue(err_lines[0].startswith('sinan-config: rounds: '), res.stderr)
                self.assertEqual(before, self.snapshot())

        # Dash-prefixed setting values with --dry-run (before or after), with --,
        # or combined with other edits reach shared validation (exit 1) instead of argparse exit 2 (R1-F3, R2-F1).
        for dash_args, prefix in (
            (('set', 'rounds', '-1/6'), 'sinan-config: rounds: '),
            (('set', 'rounds', '-2/4'), 'sinan-config: rounds: '),
            (('set', '--dry-run', 'rounds', '-1/6'), 'sinan-config: rounds: '),
            (('set', 'rounds', '-1/6', '--dry-run'), 'sinan-config: rounds: '),
            (('set', 'rounds', '--', '-1/6'), 'sinan-config: rounds: '),
            (('set', '--dry-run', 'rounds', '--', '-1/6'), 'sinan-config: rounds: '),
            (('set', '--dry-run', '--', 'rounds', '-1/6'), 'sinan-config: rounds: '),
            (('set', '--dry-run', 'timeout', '-inf'), 'sinan-config: timeout: '),
            (('set', 'timeout', '-inf', '--dry-run'), 'sinan-config: timeout: '),
            (('set', 'timeout', '--', '-inf'), 'sinan-config: timeout: '),
            (('set', '--dry-run', 'timeout', '--', '-inf'), 'sinan-config: timeout: '),
            (('set', '--dry-run', 'timeout', '-1'), 'sinan-config: timeout: '),
            (('set', 'timeout', '-1', '--dry-run'), 'sinan-config: timeout: '),
            (('set', 'timeout', '--', '-1'), 'sinan-config: timeout: '),
            (('set', 'timeout', '-0.5', '--dry-run'), 'sinan-config: timeout: '),
            (('set', 'auto-land', 'off', 'rounds', '-1/6'), 'sinan-config: rounds: '),
            (('set', '--dry-run', 'auto-land', 'off', 'timeout', '-inf'), 'sinan-config: timeout: '),
            (('set', 'auto-land', 'off', '--dry-run', 'timeout', '-inf'), 'sinan-config: timeout: '),
            (('set', 'timeout', '--', '--bogus'), 'sinan-config: timeout: '),
            (('set', 'timeout', '--', '-h'), 'sinan-config: timeout: '),
            (('set', 'timeout', '--', '--dry-run'), 'sinan-config: timeout: '),
            (('set', 'builder', 'effort', '--', '--bogus'), 'sinan-config: Builder: '),
            (('set', 'builder', 'effort', '--', '--help'), 'sinan-config: Builder: '),
        ):
            with self.subTest(dash_args=dash_args):
                before = self.snapshot()
                res = self.call(*dash_args, code=1)
                err_lines = res.stderr.splitlines()
                self.assertEqual(len(err_lines), 1, res.stderr)
                self.assertTrue(err_lines[0].startswith(prefix), res.stderr)
                self.assertEqual(before, self.snapshot())

        # Parent option semantics for `set` (R2-F1):
        # 1. `--` terminates options anywhere, including between field and value.
        before_dd = self.snapshot()
        dry_dd = self.call('set', '--dry-run', 'builder', 'effort', '--', 'medium')
        self.assertIn('builder: codex / gpt-5.6-sol / medium\n', dry_dd.stdout)
        self.assertEqual(before_dd, self.snapshot())
        dd = self.call('set', 'builder', 'effort', '--', 'medium')
        self.assertIn('builder: codex / gpt-5.6-sol / medium\n', dd.stdout)
        self.assertEqual(self.call('get', 'builder').stdout, 'builder: codex / gpt-5.6-sol / medium\n')
        self.bindings.write_bytes(self.initial)

        # 2. `-h` / `--help` anywhere before `--` prints `set` help and exits 0 without writes.
        for help_args in (
            ('set', '-h'),
            ('set', '--help'),
            ('set', 'builder', 'effort', 'medium', '--help'),
            ('set', 'reviewer', '--help'),
            ('set', 'reviewer', 'effort', 'high', '-h'),
            ('set', 'reviewer', 'model', '--help'),
            ('set', 'builder', 'effort', '-h'),
            ('set', 'timeout', '-h'),
            ('set', 'rounds', '--help'),
            ('set', '--dry-run', 'builder', 'effort', '-h'),
        ):
            with self.subTest(help_args=help_args):
                before = self.snapshot()
                res = self.call(*help_args, code=0)
                self.assertIn('usage:', res.stdout)
                self.assertIn(' set ', res.stdout)
                self.assertIn('--dry-run', res.stdout)
                self.assertEqual(res.stderr, '')
                self.assertEqual(before, self.snapshot())

        # Usage errors (including unknown flags before `--`, even in value slots) exit 2 and write nothing.
        for bad_args in [
            ('set',),
            ('set', '--dry-run'),
            ('set', 'timeout'),
            ('set', 'rounds'),
            ('set', 'timeout', '--dry-run'),
            ('set', 'timeout', '--dry-run', '3600'),
            ('set', 'timeout', '--'),
            ('set', 'builder', 'effort', '--dry-run'),
            ('set', 'builder', 'effort', '--'),
            ('set', 'builder', 'effort', '--bogus'),
            ('set', 'builder', 'effort', '-x'),
            ('set', 'auto-land', '--bogus'),
            ('set', 'auto-land', '-x'),
            ('set', 'timeout', '--bogus'),
            ('set', 'timeout', '-x'),
            ('set', 'rounds', '--bogus'),
            ('set', 'rounds', '-x'),
            ('set', '--bogus', 'rounds', '2/4'),
            ('set', 'rounds', '2/4', '--bogus'),
            ('set', '--dry-run', '--bogus', 'timeout', '1800'),
            ('set', '--', '--help'),
            ('set', 'builder', 'effort', '--', 'medium', '--dry-run'),
            ('set', '-1/6'),
            ('set', 'timeout', '1800', 'timeout', '3600'),
            ('set', 'rounds', '2/4', 'rounds', '3/6'),
            ('set', 'builder', 'timeout', '3600'),
            ('set', 'timeout', '3600', 'effort', 'high'),
        ]:
            with self.subTest(bad_args=bad_args):
                before = self.snapshot()
                self.call(*bad_args, code=2)
                self.assertEqual(before, self.snapshot())

        # Broken Timeout or Rounds in bindings.md: bare get and targeted get exit 1,
        # unrelated targets still work, and set/unset can repair or remove the broken line.
        self.bindings.write_bytes(self.initial + b'- **Timeout:** 0\r\n')
        for get_args in [('get',), ('get', 'timeout')]:
            res = self.call(*get_args, code=1)
            self.assertEqual(len(res.stderr.splitlines()), 1, res.stderr)
            self.assertTrue(res.stderr.startswith('sinan-config: the Timeout binding'), res.stderr)
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 3/6 (default)\n')
        self.call('set', 'timeout', '2400')
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 2400\n')

        self.bindings.write_bytes(self.initial + b'- **Rounds:** 4/3\r\n')
        for get_args in [('get',), ('get', 'rounds')]:
            res = self.call(*get_args, code=1)
            self.assertEqual(len(res.stderr.splitlines()), 1, res.stderr)
            self.assertTrue(res.stderr.startswith('sinan-config: the Rounds binding'), res.stderr)
        self.assertEqual(self.call('get', 'timeout').stdout, 'timeout: 1800 (default)\n')
        self.call('unset', 'rounds')
        self.assertEqual(self.call('get', 'rounds').stdout, 'rounds: 3/6 (default)\n')

        # Standalone set/unset timeout and rounds ignore stale Claude frontmatter and
        # malformed unrelated role bindings; mixed invalid updates write nothing.
        builder_agent = self.repo / '.claude/agents/sinan-agent-builder.md'
        stale_builder = builder_agent.read_text(encoding='utf-8').replace('model: claude-opus-5', 'model: claude-haiku-4-5')
        builder_agent.write_text(stale_builder, encoding='utf-8')
        stale_builder_bytes = builder_agent.read_bytes()
        malformed = b'# notes\r\n- **Builder:** bogus\r\n'
        self.bindings.write_bytes(malformed)
        self.call('set', 'timeout', '3600', 'rounds', '2/4')
        self.assertEqual(builder_agent.read_bytes(), stale_builder_bytes)
        self.call('unset', 'timeout')
        self.call('unset', 'rounds')
        self.assertEqual(self.bindings.read_bytes(), malformed)
        self.assertEqual(builder_agent.read_bytes(), stale_builder_bytes)

        self.bindings.write_bytes(self.initial)
        before_bad = self.snapshot()
        self.call('set', 'builder', 'effort', 'xhigh', 'timeout', '3600', code=1)
        self.call('set', 'reviewer', 'effort', 'xhigh', 'rounds', '4/3', code=1)
        self.assertEqual(before_bad, self.snapshot())

        # Symlink .sinan/bindings.md refuses set/unset for timeout and rounds.
        target = self.repo / 'elsewhere-tr.md'
        self.bindings.rename(target)
        self.bindings.symlink_to(target)
        saved = target.read_bytes()
        for cmd in [
            ('set', 'timeout', '3600'),
            ('set', 'rounds', '2/4'),
            ('unset', 'timeout'),
            ('unset', 'rounds'),
        ]:
            self.call(*cmd, code=1)
        self.assertEqual(target.read_bytes(), saved)
        self.assertTrue(self.bindings.is_symlink())

unittest.main(verbosity=2, failfast=bool(os.environ.get('SINAN_FAIL_FAST')))
PY
