"""Managed CLI placement checks in disposable working directories."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BINARY = Path(__file__).resolve().parents[1] / 'bin' / 'raven'


class PlacementCLI(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='placement-cli-')
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.project = self.base / 'checkout'
        self.project.mkdir()
        self.env = os.environ.copy()
        for name in tuple(self.env):
            if name.startswith('RAVEN_'):
                del self.env[name]
        self.env['RAVEN_BUILD_ROOT'] = str(self.base / 'outputs')
        self.env['HOME'] = str(self.base / 'home')
        self.env['XDG_CONFIG_HOME'] = str(self.base / 'config')

    def invoke(self, *args, alias=None):
        executable = BINARY if alias is None else BINARY.with_name(alias)
        return subprocess.run([str(executable), *args], cwd=self.project, env=self.env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def quint(self, alias, *args):
        if alias:
            return self.invoke(*args, alias='raven-quint')
        return self.invoke('quint', *args)

    def fake_tool(self, name, source):
        path = self.base / name
        path.write_text(f'#!{sys.executable}\n{source}\n')
        path.chmod(0o755)
        return path

    def assert_slots_unchanged(self, stale, slot='_apalache-out'):
        other = '.raven' if slot == '_apalache-out' else '_apalache-out'
        self.assertFalse(os.path.lexists(self.project / other))
        paired = self.project / slot
        if stale:
            self.assertEqual(sorted(p.name for p in paired.iterdir()), ['sentinel'])
            self.assertEqual((paired / 'sentinel').read_text(), 'keep')
        else:
            self.assertFalse(os.path.lexists(paired))
        self.assertFalse((self.base / 'outputs').exists())

    def stale_pair(self, slot='_apalache-out'):
        paired = self.project / slot
        paired.mkdir()
        (paired / 'sentinel').write_text('keep')

    def assert_conflict(self, result, slot=b'_apalache-out', code=1):
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertIn(b'output setup failed', result.stderr)
        self.assertIn(slot, result.stderr)
        if code == 3:
            self.assertIn(b'no verdict:', result.stderr)

    def test_fresh_managed_install_prepares_both_slots(self):
        result = self.invoke('install', '././.raven/child')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.project / '.raven').is_symlink())
        self.assertTrue((self.project / '_apalache-out').is_symlink())
        self.assertTrue((self.project / '.raven' / 'child' / 'raven').is_file())

    def test_root_targeted_slot_rejects_before_writing(self):
        for slot in ('.raven', '_apalache-out'):
            for command in ('install', 'self-link'):
                with self.subTest(slot=slot, command=command):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        link = self.project / slot
                        link.symlink_to('/', target_is_directory=True)
                        destination = self.base / 'absent-destination'
                        result = self.invoke(command, slot + str(destination))
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(b'output setup failed', result.stderr)
                        self.assertIn(os.fsencode(slot), result.stderr)
                        self.assertEqual(os.readlink(link), '/')
                        self.assertFalse(destination.exists())
                        self.assertFalse((self.base / 'outputs').exists())

    def test_alias_to_absent_slot_prepares_or_reports_conflict(self):
        for slot in ('.raven', '_apalache-out'):
            for command in ('install', 'self-link'):
                for stale in (False, True):
                    with self.subTest(slot=slot, command=command, stale=stale):
                        with tempfile.TemporaryDirectory(dir=self.base) as directory:
                            self.project = Path(directory)
                            self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                            (self.project / 'alias').symlink_to(slot, target_is_directory=True)
                            if stale:
                                self.stale_pair()
                            result = self.invoke(command, 'alias/child')
                            if stale:
                                self.assert_conflict(result)
                                self.assertFalse((self.project / '.raven').exists())
                                self.assertEqual((self.project / '_apalache-out' / 'sentinel').read_text(), 'keep')
                                self.assertFalse((self.project / 'outputs').exists())
                            else:
                                self.assertEqual(result.returncode, 0, result.stderr)
                                self.assertTrue((self.project / slot / 'child' / 'raven-quint').exists())

    def test_missing_slot_descendant_alias(self):
        for slot in ('.raven', '_apalache-out'):
            for command in ('install', 'self-link'):
                for stale in (False, True):
                    with self.subTest(slot=slot, command=command, stale=stale):
                        with tempfile.TemporaryDirectory(dir=self.base) as directory:
                            self.project = Path(directory)
                            self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                            (self.project / 'via').symlink_to(slot + '/nested')
                            if stale:
                                self.stale_pair()
                            result = self.invoke(command, 'via/child')
                            if stale:
                                self.assert_conflict(result)
                                self.assert_slots_unchanged(True)
                            else:
                                self.assertEqual(result.returncode, 0, result.stderr)
                                self.assertTrue((self.project / slot / 'nested/child/raven-quint').exists())

    def test_file_at_managed_slot_reports_conflict(self):
        for slot in ('.raven', '_apalache-out'):
            for command in ('install', 'self-link'):
                with self.subTest(slot=slot, command=command):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        (self.project / slot).write_text('keep')
                        result = self.invoke(command, slot + '/child')
                        self.assertEqual(result.returncode, 1)
                        self.assertIn(b'output setup failed', result.stderr)
                        self.assertIn(os.fsencode(slot), result.stderr)
                        self.assertEqual((self.project / slot).read_text(), 'keep')

    def test_two_hop_invalid_target_does_not_write(self):
        for command in ('install', 'self-link'):
            for target in ('ordinary', '.raven'):
                with self.subTest(command=command, target=target):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        (self.project / 'blocked').write_text('keep')
                        (self.project / target).mkdir()
                        (self.project / 'inner').symlink_to('blocked/../' + target)
                        (self.project / 'outer').symlink_to('inner')
                        result = self.invoke(command, 'outer/child')
                        self.assertEqual(result.stderr, b'raven: cannot create outer/child\n')
                        self.assertEqual(result.returncode, 1)
                        self.assertEqual(list((self.project / target).iterdir()), [])
                        self.assertFalse((self.project / '_apalache-out').exists())

    def test_ordinary_install_does_not_prepare(self):
        (self.project / '_apalache-out').mkdir()
        result = self.invoke('install', '_apalache-out/../ordinary')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.project / 'ordinary' / 'raven').is_file())
        self.assertFalse((self.project / '.raven').exists())

    def test_empty_install_and_self_link_destinations_do_not_write(self):
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, '')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stderr, b'raven: cannot create \n')
                self.assertEqual(list(self.project.iterdir()), [])
                self.assert_slots_unchanged(False)

    def test_file_parent_preserves_operand_diagnostic(self):
        (self.project / 'blocked').write_text('keep')
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, 'blocked/child')
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stderr, b'raven: cannot create blocked/child\n')
                self.assert_slots_unchanged(False)

    def test_later_filesystem_errors_preserve_operand(self):
        ordinary = self.project / 'ordinary'
        ordinary.mkdir()
        for command, name, message in (
            ('install', 'raven', b'cannot publish ordinary/raven:'),
            ('self-link', 'raven-ir', b'cannot create ordinary/raven-ir:'),
        ):
            with self.subTest(command=command):
                collision = ordinary / name
                collision.mkdir()
                (collision / 'sentinel').write_text('keep')
                result = self.invoke(command, 'ordinary')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(message, result.stderr)
                self.assertNotIn(os.fsencode(self.project), result.stderr)
                self.assertEqual((collision / 'sentinel').read_text(), 'keep')
                self.assert_slots_unchanged(False)
                (collision / 'sentinel').unlink()
                collision.rmdir()

    def test_case_insensitive_missing_managed_slot(self):
        if not (self.base / 'CHECKOUT').exists():
            self.skipTest('case-sensitive filesystem')
        for checkout in ('checkout', '123'):
            if self.project.name != checkout:
                self.project.rename(self.base / checkout)
                self.project = self.base / checkout
            for command in ('install', 'self-link'):
                for slot, conflict in (('.RAVEN', '_apalache-out'), ('_APALACHE-OUT', '.raven')):
                    with self.subTest(checkout=checkout, command=command, slot=slot):
                        path = self.project / conflict
                        path.mkdir()
                        (path / 'sentinel').write_text('keep')
                        result = self.invoke(command, slot + '/child')
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(b'output setup failed', result.stderr)
                        self.assertEqual([p.name for p in path.iterdir()], ['sentinel'])
                        self.assertFalse((self.project / slot).exists())
                        (path / 'sentinel').unlink()
                        path.rmdir()

    def test_case_equivalent_dangling_alias_rejects_conflict(self):
        if not (self.base / 'CHECKOUT').exists():
            self.skipTest('case-sensitive filesystem')
        for slot, conflict in (('.RAVEN', '_apalache-out'), ('_APALACHE-OUT', '.raven')):
            for command in ('install', 'self-link'):
                with self.subTest(slot=slot, command=command):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                        (self.project / 'alias').symlink_to(slot, target_is_directory=True)
                        blocked = self.project / conflict
                        blocked.mkdir()
                        (blocked / 'sentinel').write_text('keep')
                        result = self.invoke(command, 'alias/child')
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(b'output setup failed', result.stderr)
                        self.assertEqual((blocked / 'sentinel').read_text(), 'keep')
                        self.assertFalse((self.project / 'outputs').exists())
                        self.assertFalse((self.project / 'alias').exists())

    def test_uppercase_direct_dangling_managed_slot(self):
        if not (self.base / 'CHECKOUT').exists():
            self.skipTest('case-sensitive filesystem')
        for slot in ('.raven', '_apalache-out'):
            for command in ('install', 'self-link'):
                with self.subTest(slot=slot, command=command):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                        (self.project / slot).symlink_to('missing')
                        result = self.invoke(command, slot.upper() + '/child')
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(b'output setup failed', result.stderr)
                        self.assertFalse((self.project / 'missing').exists())
                        self.assertFalse((self.project / 'outputs').exists())

    def test_reserved_links_to_file_or_self_report_conflict(self):
        for slot in ('.raven', '_apalache-out'):
            for target in ('sentinel', slot):
                for command in ('install', 'self-link'):
                    with self.subTest(slot=slot, target=target, command=command):
                        with tempfile.TemporaryDirectory(dir=self.base) as directory:
                            self.project = Path(directory)
                            self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                            (self.project / 'sentinel').write_text('keep')
                            (self.project / slot).symlink_to(target)
                            expected = self.invoke('builds', 'prepare')
                            result = self.invoke(command, slot + '/child')
                            self.assertEqual(result.returncode, 1)
                            self.assertEqual(result.stderr, expected.stderr)
                            self.assertIn(os.fsencode(slot), result.stderr)
                            self.assertIn(os.fsencode(target), result.stderr)
                            self.assertEqual((self.project / 'sentinel').read_text(), 'keep')
                            self.assertEqual(os.readlink(self.project / slot), target)
                            self.assertFalse((self.project / 'outputs').exists())
                            self.assertFalse(os.path.lexists(self.project / ('_apalache-out' if slot == '.raven' else '.raven')))

    def test_symlink_parent_is_resolved_before_classification(self):
        slot = self.project / '.raven'
        (slot / 'nested').mkdir(parents=True)
        (self.project / 'via').symlink_to(slot / 'nested', target_is_directory=True)
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, 'via/..')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(b'output setup failed', result.stderr)
                self.assertFalse((slot / 'raven-ir').exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_symlink_parent_with_missing_child_blocks_both_commands(self):
        slot = self.project / '.raven'
        (slot / 'nested').mkdir(parents=True)
        (self.project / 'via').symlink_to(slot / 'nested', target_is_directory=True)
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, 'via/../child')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(b'output setup failed', result.stderr)
                self.assertFalse((slot / 'child').exists())
                self.assertFalse((self.project / 'child').exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_normalization_exposes_managed_alias(self):
        slot = self.project / '.raven'
        slot.mkdir()
        (self.project / 'via').symlink_to(slot, target_is_directory=True)
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, 'missing/../via/child')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b'cannot create missing/../via/child', result.stderr)
                self.assertEqual(list(slot.iterdir()), [])
                self.assertFalse((self.project / 'missing').exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_symlink_parent_to_ordinary_destination(self):
        (self.project / '.raven').mkdir()
        sibling = self.base / 'sibling'
        (sibling / 'nested').mkdir(parents=True)
        (sibling / '.raven').mkdir()
        (self.project / 'jump').symlink_to(sibling / 'nested', target_is_directory=True)
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, 'jump/../.raven')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((sibling / '.raven' / 'raven-ir').exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_missing_ordinary_destination_through_symlink_parent(self):
        sibling = self.base / 'sibling'
        (sibling / 'nested').mkdir(parents=True)
        (self.project / 'jump').symlink_to(sibling / 'nested', target_is_directory=True)
        for slot in ('.raven', '_apalache-out'):
            stale = self.project / slot
            stale.mkdir()
            (stale / 'sentinel').write_text('keep')
            for command in ('install', 'self-link'):
                with self.subTest(slot=slot, command=command):
                    result = self.invoke(command, 'jump/../' + slot + '/' + command)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual([p.name for p in stale.iterdir()], ['sentinel'])
                    self.assertTrue((sibling / slot / command / 'raven-ir').exists())

    def test_invalid_aliases_do_not_write(self):
        for command in ('install', 'self-link'):
            for slot in ('.raven', '_apalache-out'):
                with self.subTest(command=command, slot=slot):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                        managed = self.project / slot
                        managed.mkdir()
                        (managed / 'sentinel').write_text('keep')
                        (self.project / 'loop').symlink_to('loop')
                        operand = 'loop/../' + slot + '/leaf'
                        result = self.invoke(command, operand)
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(os.fsencode('cannot create ' + operand), result.stderr)
                        self.assertEqual([p.name for p in managed.iterdir()], ['sentinel'])
                        (self.project / 'alias').symlink_to('missing')
                        result = self.invoke(command, 'alias/child')
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(b'cannot create alias/child', result.stderr)
                        self.assertFalse((self.project / 'missing').exists())
                        (self.project / 'blocked').write_text('file')
                        (self.project / 'ordinary').mkdir()
                        result = self.invoke(command, 'blocked/../ordinary')
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(b'cannot create blocked/../ordinary', result.stderr)
                        self.assertEqual(list((self.project / 'ordinary').iterdir()), [])

    def test_invalid_parent_traversals_never_prepare(self):
        for command in ('install', 'self-link'):
            for stale in (False, True):
                for target in (None, 'blocked/../ordinary', 'blocked/../.raven'):
                    with self.subTest(command=command, stale=stale, target=target):
                        with tempfile.TemporaryDirectory(dir=self.base) as directory:
                            self.project = Path(directory)
                            self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                            if stale:
                                self.stale_pair()
                            (self.project / 'blocked').write_text('keep')
                            (self.project / 'ordinary').mkdir()
                            operand = '.raven/../ordinary' if target is None else 'via/child'
                            if target is not None:
                                (self.project / 'via').symlink_to(target)
                            result = self.invoke(command, operand)
                            self.assertEqual(result.returncode, 1, result.stderr)
                            self.assertEqual(result.stderr, os.fsencode('raven: cannot create ' + operand + '\n'))
                            self.assertEqual(list((self.project / 'ordinary').iterdir()), [])
                            self.assert_slots_unchanged(stale)

    def test_broken_managed_links_through_alias_and_parent(self):
        for command in ('install', 'self-link'):
            for slot in ('.raven', '_apalache-out'):
                for target in ('sentinel', slot):
                    with self.subTest(command=command, slot=slot, target=target):
                        with tempfile.TemporaryDirectory(dir=self.base) as directory:
                            self.project = Path(directory)
                            self.env['RAVEN_BUILD_ROOT'] = str(self.project / 'outputs')
                            (self.project / 'sentinel').write_text('keep')
                            (self.project / slot).symlink_to(target)
                            (self.project / 'via').symlink_to(slot)
                            (self.project / 'existing').mkdir()
                            (self.project / 'via-parent').symlink_to('existing/../' + slot)
                            for operand in ('via/child', 'existing/../' + slot + '/child',
                                            'existing/../via/child', 'via-parent/child'):
                                result = self.invoke(command, operand)
                                self.assertEqual(result.returncode, 1, result.stderr)
                                self.assertIn(b'output setup failed', result.stderr)
                                self.assertIn(os.fsencode(slot), result.stderr)
                            operand = slot + '/../ordinary'
                            result = self.invoke(command, operand)
                            self.assertEqual(result.returncode, 1)
                            self.assertEqual(result.stderr, os.fsencode('raven: cannot create ' + operand + '\n'))
                            self.assertEqual(os.readlink(self.project / slot), target)
                            self.assertEqual((self.project / 'sentinel').read_text(), 'keep')
                            self.assertFalse((self.project / 'outputs').exists())
                            self.assertFalse((self.project / 'ordinary').exists())

    def test_alias_does_not_accept_private_callback_command(self):
        result = subprocess.run([str(BINARY.parent / 'raven-quint'), 'builds', 'prepare'],
                                cwd=self.project, env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 2)
        self.assertFalse((self.project / '.raven').exists())
        self.assertFalse((self.project / '_apalache-out').exists())

    def test_explicit_shrink_trace_errors_preserve_diagnostics(self):
        (self.project / 'quint-odin').symlink_to(BINARY.parent.parent / 'quint-odin')
        probe = self.fake_tool('probe', 'from pathlib import Path\nPath("probe-ran").touch()')
        trace = self.project / 'trace.json'
        cases = (
            (None, b"Error: [Errno 2] No such file or directory: 'trace.json'\n"),
            ('{', b'Error: Cannot shrink trace.json: expected object key\n'),
            ('{"states": []}', b'Error: Missing states\n'),
        )
        for stale in (False, True):
            if stale:
                self.stale_pair('.raven')
            for alias in (False, True):
                for content, diagnostic in cases:
                    with self.subTest(stale=stale, alias=alias, content=content):
                        if content is None:
                            trace.unlink(missing_ok=True)
                        else:
                            trace.write_text(content)
                        result = self.quint(alias, 'shrink', 'trace.json', 'out.json',
                                            '--runner', str(probe))
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertEqual(result.stderr, diagnostic)
                        self.assert_slots_unchanged(stale, '.raven')
                        self.assertFalse((self.project / 'out.json').exists())
                        self.assertFalse((self.project / 'probe-ran').exists())

    def test_explicit_shrink_conflict_blocks_probe_and_output(self):
        (self.project / 'quint-odin').symlink_to(BINARY.parent.parent / 'quint-odin')
        self.stale_pair('.raven')
        probe = self.fake_tool('probe', 'from pathlib import Path\nPath("probe-ran").touch()')
        (self.project / 'trace.json').write_text('{"#meta": {}, "vars": [], "states": [{}]}')
        output = self.project / 'dest'
        output.mkdir()
        for alias in (False, True):
            with self.subTest(alias=alias):
                result = self.quint(alias, 'shrink', 'trace.json', 'dest/out.json',
                                    '--runner', '', '--runner', str(probe))
                self.assert_conflict(result, b'.raven')
                self.assert_slots_unchanged(True, '.raven')
                self.assertEqual(list(output.iterdir()), [])
                self.assertFalse((self.project / 'probe-ran').exists())

    def test_codegen_validates_spec_before_preparing(self):
        (self.project / 'quint-odin').symlink_to(BINARY.parent.parent / 'quint-odin')
        self.stale_pair('.raven')
        self.fake_tool('quint', 'from pathlib import Path\nPath("typecheck-ran").touch()')
        self.env['PATH'] = f"{self.base}{os.pathsep}{self.env['PATH']}"
        (self.project / 'manifest.json').write_text(
            '{"spec":"spec.qnt","package":"example","prefix":"Example"}')
        spec = self.project / 'spec.qnt'
        for alias in (False, True):
            for mode in ('codegen', 'check-codegen'):
                with self.subTest(alias=alias, mode=mode):
                    spec.unlink(missing_ok=True)
                    result = self.quint(alias, mode, 'manifest.json')
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertEqual(result.stderr.splitlines()[-1],
                                     b"FileNotFoundError: [Errno 2] No such file or directory: 'spec.qnt'")
                    self.assert_slots_unchanged(True, '.raven')
                    spec.write_text('module Example {}')
                    self.assert_conflict(self.quint(alias, mode, 'manifest.json'), b'.raven')
                    self.assert_slots_unchanged(True, '.raven')
                    self.assertFalse((self.project / 'typecheck-ran').exists())
                    self.assertEqual(list(self.project.glob('*.gen.odin')), [])

    def codegen_fixture(self):
        (self.project / 'manifest.json').write_text(
            '{"spec":"spec.qnt","package":"example","prefix":"Example","action":{"vars":[]}}')
        (self.project / 'spec.qnt').write_text('module Example {}')
        return '''import json, sys
from pathlib import Path
assert sys.argv[1:3] == ['typecheck', 'spec.qnt']
output = Path(sys.argv[sys.argv.index('--out') + 1])
output.write_text(json.dumps({'modules': [{'name': 'Example', 'declarations': [
    {'kind': 'var', 'name': 'count', 'typeAnnotation': {'kind': 'int'}}]}]}))
'''

    def test_codegen_configured_quint_takes_precedence(self):
        source = self.codegen_fixture()
        self.fake_tool('quint', 'raise SystemExit(87)')
        self.env['PATH'] = f"{self.base}{os.pathsep}{self.env['PATH']}"
        self.env['RAVEN_TOOL_QUINT'] = str(self.fake_tool('configured quint', source))
        for mode in ('codegen', 'check-codegen'):
            result = self.quint(True, mode, 'manifest.json')
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_codegen_preserves_identical_files_and_updates_stale_links(self):
        self.fake_tool('quint', self.codegen_fixture())
        self.env['PATH'] = f"{self.base}{os.pathsep}{self.env['PATH']}"
        types = self.project / 'Example_types.gen.odin'
        adapter = self.project / 'Example_adapter.gen.odin'

        def generate():
            return self.quint(False, 'codegen', 'manifest.json')

        result = generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        before = [(p.stat().st_ino, p.stat().st_mtime_ns) for p in (types, adapter)]
        result = generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([(p.stat().st_ino, p.stat().st_mtime_ns) for p in (types, adapter)], before)

        target = self.project / 'adapter-target'
        adapter.rename(target)
        adapter.symlink_to(target.name)
        target.chmod(0o640)
        result = generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(adapter.is_symlink())
        self.assertEqual(target.stat().st_ino, before[1][0])
        want = target.read_bytes()
        target.chmod(0o440)
        result = generate()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(b'PermissionError', result.stderr)
        self.assertIn(b'Example_adapter.gen.odin', result.stderr)
        self.assertEqual(target.read_bytes(), want)
        target.chmod(0o640)
        target.write_text('old')
        result = generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(target.read_bytes(), want)
        self.assertEqual(target.stat().st_mode & 0o777, 0o640)
        self.assertEqual(types.stat().st_ino, before[0][0])

    def test_helper_children_receive_caller_environment_without_callback(self):
        (self.project / 'quint-odin').symlink_to(BINARY.parent.parent / 'quint-odin')
        self.env['RAVEN_PREPARE_CALLBACK'] = 'caller-value'
        self.env['PLACEMENT_MARKER'] = 'preserved value'
        source = '''import json, os
from pathlib import Path
Path("child-env.json").write_text(json.dumps([os.environ.get("RAVEN_PREPARE_CALLBACK"), os.environ.get("PLACEMENT_MARKER")]))
raise SystemExit(23)
'''
        probe = self.fake_tool('probe', source)
        self.fake_tool('quint', source)
        self.env['PATH'] = f"{self.base}{os.pathsep}{self.env['PATH']}"
        (self.project / 'trace.json').write_text('{"#meta": {}, "vars": [], "states": [{}]}')
        (self.project / 'manifest.json').write_text(
            '{"spec":"spec.qnt","package":"example","prefix":"Example"}')
        (self.project / 'spec.qnt').write_text('module Example {}')
        self.fake_tool('odin', '''import os, shutil, sys
out = next(arg[5:] for arg in sys.argv if arg.startswith('-out:'))
shutil.copyfile(os.environ['PROBE_SOURCE'], out)
os.chmod(out, 0o755)
''')
        self.env['PROBE_SOURCE'] = str(probe)
        for alias in (False, True):
            for args in (('shrink', 'trace.json', 'out.json'),
                         ('shrink', 'trace.json', 'out.json', '--runner', str(probe)),
                         ('codegen', 'manifest.json'), ('check-codegen', 'manifest.json')):
                with self.subTest(alias=alias, args=args):
                    log = self.project / 'child-env.json'
                    log.unlink(missing_ok=True)
                    result = self.quint(alias, *args)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertTrue(log.exists(), result.stderr)
                    self.assertEqual(json.loads(log.read_text()), [None, 'preserved value'])

    def test_stale_managed_link_blocks_install_and_self_link(self):
        stale = self.base / 'missing-output'
        slot = self.project / '.raven'
        slot.symlink_to(stale, target_is_directory=True)
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, '.raven/child')
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(slot.is_symlink())
                self.assertEqual(os.readlink(slot), str(stale))
                self.assertFalse(stale.exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_live_pin_alias_blocks_both_commands_on_policy_conflict(self):
        stale = self.base / 'stale-output'
        stale.mkdir()
        (stale / 'sentinel').write_text('keep')
        slot = self.project / '.raven'
        slot.symlink_to(stale, target_is_directory=True)
        (self.project / 'alias').symlink_to(stale, target_is_directory=True)
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, 'alias/child')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b'output setup failed', result.stderr)
                self.assertIn(b'.raven', result.stderr)
                self.assertTrue(slot.is_symlink())
                self.assertTrue(slot.samefile(stale))
                self.assertEqual(sorted(p.name for p in stale.iterdir()), ['sentinel'])
                self.assertEqual((stale / 'sentinel').read_text(), 'keep')
                self.assertFalse((self.project / '_apalache-out').exists())
                self.assertFalse((self.base / 'outputs').exists())

    def test_invalid_shrink_preserves_usage_without_preparing(self):
        raven_usage = self.invoke('quint', '--help').stdout
        helper_usage = b'usage: shrink.py TRACE NEW_FILE [--runner BIN]\n'
        cases = (
            ((), raven_usage),
            (('trace',), raven_usage),
            (('--runner',), raven_usage),
            (('trace', 'out', 'extra'), raven_usage),
            (('trace', '--runner'), helper_usage),
            (('trace', 'out', '--runner', ''), helper_usage),
            (('trace', 'out', '--runner', '--runner', 'extra'), helper_usage),
        )
        for stale in (False, True):
            if stale:
                self.stale_pair('.raven')
            for alias in (False, True):
                for args, diagnostic in cases:
                    with self.subTest(stale=stale, alias=alias, args=args):
                        result = self.quint(alias, 'shrink', *args)
                        self.assertEqual(result.returncode, 2, result.stderr)
                        self.assertEqual(result.stderr, diagnostic)
                        self.assert_slots_unchanged(stale, '.raven')
                        self.assertFalse((self.project / 'out').exists())

    def test_invalid_ir_option_does_not_prepare(self):
        result = self.invoke('ir', 'dump', '--bogus')
        self.assertEqual(result.returncode, 2)
        self.assertFalse((self.project / '.raven').exists())

    def test_ir_missing_option_value_does_not_prepare(self):
        result = self.invoke('ir', 'dump', 'source.odin', '--module')
        self.assertEqual(result.returncode, 2)
        self.assertIn(b'--module needs a value', result.stderr)
        self.assertFalse((self.project / '.raven').exists())

    def test_invalid_ir_numeric_options_do_not_prepare(self):
        for option, value in [('--seed', 'bad'), ('--count', '0'),
                              ('--count', '100001'), ('--quint-bound', 'f=0')]:
            with self.subTest(option=option, value=value):
                result = self.invoke('ir', 'dump', 'source.odin', option, value)
                self.assertEqual(result.returncode, 2)
                self.assertFalse((self.project / '.raven').exists())

    def test_ir_invalid_options_preserve_worker_diagnostics(self):
        cases = [
            (('--count', '0'), b'--count needs an integer in 1..100000'),
            (('--seed', 'bad'), b'--seed needs an unsigned integer'),
            (('--quint-bound', 'f=0'), b'--quint-bound needs PROC=K with K > 0, got f=0'),
            (('--bogus',), b'unknown option --bogus'),
        ]
        for options, diagnostic in cases:
            with self.subTest(options=options):
                result = self.invoke('ir', 'dump', 'source.odin', *options)
                self.assertEqual(result.returncode, 2)
                self.assertIn(diagnostic, result.stderr)
                self.assertFalse((self.project / '.raven').exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_checkout_alias_with_absent_slot_rejects_conflict(self):
        for command in ('install', 'self-link'):
            for slot, conflict in (('.raven', '_apalache-out'),
                                   ('_apalache-out', '.raven')):
                with self.subTest(command=command, slot=slot):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        (self.project / 'via-checkout').symlink_to('.', target_is_directory=True)
                        (self.project / conflict).mkdir()
                        result = self.invoke(command, f'via-checkout/{slot}/child')
                        self.assertNotEqual(result.returncode, 0)
                        self.assertFalse((self.project / slot).exists())
                        self.assertEqual(list((self.project / conflict).iterdir()), [])

    def test_invalid_native_options_do_not_prepare(self):
        cases = [
            ('dump', 'source.odin', '--native', 'probe'),
            ('lean-vectors', 'source.odin', '-o', 'out', '--native', 'probe'),
            ('lean-vectors', 'source.odin', '-o', 'out', '--native', 'probe',
             '--native-import', 'bad!path'),
        ]
        for args in cases:
            with self.subTest(args=args):
                result = self.invoke('ir', *args)
                self.assertEqual(result.returncode, 2)
                self.assertFalse((self.project / '.raven').exists())
                self.assertFalse((self.project / '_apalache-out').exists())

    def test_ir_warm_worker_checks_paired_native_destinations(self):
        worker = self.fake_tool('ir-worker', 'from pathlib import Path\nPath("dispatched").touch()')
        self.env['IR_WORKER_SOURCE'] = str(worker)
        self.env['RAVEN_TOOL_ODIN'] = str(self.fake_tool('odin', '''import os, shutil, sys
if sys.argv[1] == 'version':
    print('test compiler')
else:
    assert sys.argv[1] == 'build'
    destination = next(arg[5:] for arg in sys.argv if arg.startswith('-out:'))
    shutil.copyfile(os.environ['IR_WORKER_SOURCE'], destination)
    os.chmod(destination, 0o755)
'''))
        self.env['RAVEN_IR_NO_ODIN_CHECK'] = '1'
        (self.project / 'ir/cmd').mkdir(parents=True)
        (self.project / 'ir/cmd/main.odin').touch()
        for args in (('builds', 'prepare'), ('ir', 'build-worker')):
            result = self.invoke(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
        slot = self.project / '_apalache-out'
        slot.unlink()
        stale = self.base / 'stale-pair'
        stale.mkdir()
        slot.symlink_to(stale, target_is_directory=True)
        (self.project / 'alias').symlink_to(slot.name, target_is_directory=True)
        (self.project / 'driver.odin').symlink_to('alias/driver.odin')
        for prefix in ('_apalache-out/driver', 'alias/driver', 'driver'):
            with self.subTest(prefix=prefix):
                result = self.invoke('ir', 'quint-vectors', 'source.odin', '-o', 'vectors.qnt',
                                     '--native', prefix, '--native-import', 'example:source')
                self.assert_conflict(result)
                self.assertFalse((self.project / 'dispatched').exists())
                self.assertFalse((self.project / 'vectors.qnt').exists())
                self.assertEqual(list(stale.iterdir()), [])
                self.assertEqual(slot.readlink(), stale)
        result = self.invoke('ir', 'dump', 'source.odin')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.project / 'dispatched').exists())

    def test_ir_warm_worker_preserves_files_at_conflicting_slots(self):
        root = BINARY.parents[1]
        source = str(root / 'examples/gate_controller')
        advanced = str(root / 'tests/parity_native/packages/01_fixed_arrays')
        self.env['RAVEN_IR_NO_ODIN_CHECK'] = '1'
        for args in (('builds', 'prepare'), ('ir', 'build-worker')):
            result = self.invoke(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
        worker = self.project / '.raven' / 'raven-ir'
        before = worker.stat()

        slot = self.project / '_apalache-out'
        slot.unlink()
        stale = self.base / 'stale-pair'
        stale.mkdir()
        protected = self.base / 'protected.qnt'
        output_link = stale / 'out.qnt'
        output_link.symlink_to(protected)
        slot.symlink_to(stale, target_is_directory=True)
        alias = self.project / 'alias.qnt'
        alias.symlink_to('_apalache-out/out.qnt')
        for output in ('_apalache-out/out.qnt', alias.name):
            with self.subTest(output=output):
                protected.write_bytes(b'keep extraction target')
                result = self.invoke('ir', 'extract-quint', source, '-o', output)
                self.assertEqual(protected.read_bytes(), b'keep extraction target')
                self.assert_conflict(result)
                self.assertEqual(slot.readlink(), stale)
                self.assertEqual(output_link.readlink(), protected)
                self.assertEqual(alias.readlink(), Path('_apalache-out/out.qnt'))
                self.assertEqual(list(stale.iterdir()), [output_link])
        slot.unlink()

        with self.subTest(output=slot.name):
            slot.write_bytes(b'keep reserved slot')
            result = self.invoke('ir', 'extract-quint', source, '-o', slot.name)
            self.assertEqual(slot.read_bytes(), b'keep reserved slot')
            self.assert_conflict(result)

        with self.subTest(output='driver.expected'):
            slot.write_bytes(b'keep reserved slot')
            driver = self.project / 'driver.odin'
            expected = self.project / 'driver.expected'
            vectors = self.project / 'vectors.qnt'
            expected.symlink_to(slot.name)
            driver.write_bytes(b'keep driver')
            vectors.write_bytes(b'keep vectors')
            result = self.invoke('ir', 'quint-vectors', '--fragment=advanced', advanced,
                                 '-o', vectors.name, '--native', 'driver', '--native-import',
                                 'raven:packages/01_fixed_arrays')
            self.assertEqual((slot.read_bytes(), driver.read_bytes(), vectors.read_bytes()),
                             (b'keep reserved slot', b'keep driver', b'keep vectors'))
            self.assert_conflict(result)
            self.assertEqual(expected.readlink(), Path(slot.name))

        after = worker.stat()
        self.assertEqual((before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns))

    def test_lean_overrides_are_blocked_before_output_creation(self):
        self.stale_pair('.raven')
        (self.project / 'Example.lean').write_text('def x := 1\n')
        lean = self.fake_tool('lean', 'from pathlib import Path\nPath("lean-ran").touch()')
        self.env['RAVEN_TOOL_LEAN'] = str(lean)
        for command in ('prove', 'audit', 'olean', 'bindings', 'build', 'run'):
            with self.subTest(command=command):
                output = self.base / (command + '-output')
                self.env['RAVEN_LEAN_OLEAN'] = str(output)
                self.env['RAVEN_LEAN_OUT'] = str(output)
                self.assert_conflict(self.invoke('lean', command, 'Example.lean'), b'.raven')
                self.assertFalse(output.exists())
                self.assertFalse((self.project / 'lean-ran').exists())
                self.assert_slots_unchanged(True, '.raven')

    def test_runner_and_simulation_block_before_managed_writes(self):
        self.stale_pair('.raven')
        writer = self.fake_tool('writer', 'from pathlib import Path\nPath("writer-ran").touch()')
        self.env['RAVEN_TOOL_ODIN'] = str(writer)
        self.env['RAVEN_TOOL_QUINT'] = str(writer)
        (self.project / 'trace.itf.json').write_text('{"states":[{}]}')
        for args in (('replay', 'trace.itf.json'), ('shrink', 'trace.itf.json', 'out.json'),
                     ('simulate',), ('test',)):
            with self.subTest(args=args):
                self.assert_conflict(self.invoke('quint', *args), b'.raven')
                self.assert_slots_unchanged(True, '.raven')
                self.assertFalse((self.project / 'writer-ran').exists())
                self.assertFalse((self.project / 'out.json').exists())

    def test_invalid_lean_module_does_not_prepare(self):
        self.env["RAVEN_TOOL_LEAN"] = str(self.fake_tool("lean", "raise AssertionError('invalid module started Lean')"))
        source = self.base / 'outside.lean'
        source.write_text('def x := 1\n')
        (self.project / 'not-a-module.lean').write_text('def x := 1\n')
        for stale in (False, True):
            if stale:
                self.stale_pair('.raven')
            result = self.invoke('lean', 'olean', str(source))
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stderr, f'{source} is not under RAVEN_LEAN_SRC=.\n'.encode())
            result = self.invoke('lean', 'olean', 'not-a-module.lean')
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stderr,
                             b'raven: not-a-module.lean is not a valid module under RAVEN_LEAN_SRC=.\n')
            self.assert_slots_unchanged(stale, '.raven')

    def test_root_verify_prepares_after_check_and_raw_verify_delegates(self):
        self.stale_pair('.raven')
        veil_home = tempfile.TemporaryDirectory(prefix='raven-placement-veil-', dir='/tmp')
        self.addCleanup(veil_home.cleanup)
        self.env['RAVEN_VEIL_HOME'] = veil_home.name
        fake = self.fake_tool('quint', """
import json
import os
from pathlib import Path
import sys
with Path("quint-log").open("a") as log:
    print(json.dumps([sys.argv[1:], os.environ["HOME"]]), file=log)
sys.exit(17 if sys.argv[1] == "verify" else 0)
""")
        self.env['RAVEN_TOOL_QUINT'] = str(fake)
        self.assert_conflict(self.invoke('verify'), b'.raven', code=3)
        log = self.project / 'quint-log'
        check = [['typecheck', 'specs/counter.qnt'], self.env['HOME']]
        self.assertEqual([json.loads(line) for line in log.read_text().splitlines()], [check])
        args = ('verify', 'a spec.qnt', '--out', 'a report.json')
        for extra in ((), ('--server-endpoint', 'localhost:12345')):
            self.assert_conflict(self.invoke('quint', *args, *extra), b'.raven', code=3)
        self.assertEqual([json.loads(line) for line in log.read_text().splitlines()], [check])
        self.assert_slots_unchanged(True, '.raven')
        self.assertFalse((self.project / 'a report.json').exists())

    def test_raw_verify_prepares_and_forwards(self):
        fake = self.fake_tool('quint', """
import json, os, sys
from pathlib import Path
root = Path(os.environ['EXPECTED_BUILD'])
assert not Path('.raven').exists() and not Path('_apalache-out').exists()
out = Path(os.environ['OUT_DIR'])
assert out == root / '_apalache-out'
out.mkdir()
(out / 'marker').write_text('written')
with Path('quint-log').open('a') as log:
    print(json.dumps([sys.argv[1:], os.environ['HOME']]), file=log)
sys.exit(17)
""")
        self.env['RAVEN_TOOL_QUINT'] = str(fake)
        args = ('verify', 'a spec.qnt', '--out', 'a report.json', '--backend', 'tlc')
        for alias in (False, True):
            for extra in ((), ('--server-endpoint', 'localhost:12345')):
                with self.subTest(alias=alias, extra=extra):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        path = self.invoke('builds', 'path')
                        self.assertEqual(path.returncode, 0, path.stderr)
                        build = Path(os.fsdecode(path.stdout.strip()))
                        self.env['EXPECTED_BUILD'] = str(build)
                        result = self.quint(alias, *args, *extra)
                        self.assertEqual(result.returncode, 17, result.stderr)
                        lines = (self.project / 'quint-log').read_text().splitlines()
                        self.assertEqual(len(lines), 1)
                        forwarded, home = json.loads(lines[0])
                        self.assertEqual(home, self.env['HOME'])
                        self.assertEqual(forwarded[:-2], list(args))
                        self.assertEqual(forwarded[-2], '--server-endpoint')
                        self.assertRegex(forwarded[-1], r'^localhost:[0-9]+$')
                        port = int(forwarded[-1].split(':')[1])
                        self.assertTrue(1 <= port <= 65535)
                        if extra:
                            self.assertEqual(forwarded[-1], extra[-1])
                        self.assertFalse(os.path.lexists(self.project / '.raven'))
                        self.assertFalse(os.path.lexists(self.project / '_apalache-out'))
                        self.assertEqual((build / '_apalache-out/marker').read_text(), 'written')
                        self.assertFalse((self.project / 'a report.json').exists())

    def test_standalone_verify_explicit_endpoint_and_conflict(self):
        fake = self.fake_tool('quint', """
from pathlib import Path
import os, sys
assert not Path('.raven').exists() and not Path('_apalache-out').exists()
out = Path(os.environ['OUT_DIR'])
assert out == Path(os.environ['RAVEN_OUTPUT_DIR']) / '_apalache-out'
out.mkdir()
(out / 'marker').write_text('written')
print('checker stdout')
print('checker stderr', file=sys.stderr)
sys.exit(23)
""")
        self.env['RAVEN_TOOL_QUINT'] = str(fake)
        args = ('verify', 'spec.qnt', '--backend=apalache', '--server-endpoint', 'localhost:12345')
        result = self.quint(True, *args)
        self.assertEqual(result.returncode, 23)
        self.assertEqual(result.stdout, b'checker stdout\n')
        self.assertTrue(result.stderr.startswith(b'raven: engine apalache (--backend):'), result.stderr)
        self.assertTrue(result.stderr.endswith(b'checker stderr\n'), result.stderr)
        build = Path(os.fsdecode(self.invoke('home').stdout.strip()))
        self.assertEqual((build / '_apalache-out/marker').read_text(), 'written')
        self.stale_pair('.raven')
        self.assert_conflict(self.quint(True, *args), b'.raven', code=3)
        self.assertEqual((self.project / '.raven/sentinel').read_text(), 'keep')

    def test_verify_reports_checker_start_failure_after_preparation(self):
        self.env['RAVEN_TOOL_QUINT'] = str(self.base / 'missing-checker')
        for alias in (False, True):
            with self.subTest(alias=alias):
                with tempfile.TemporaryDirectory(dir=self.base) as directory:
                    self.project = Path(directory)
                    result = self.quint(alias, 'verify', 'spec.qnt', '--backend=apalache', '--server-endpoint',
                                        'localhost:12345')
                    self.assertEqual(result.returncode, 126, result.stderr)
                    self.assertIn(b'cannot start', result.stderr)
                    self.assertFalse(os.path.lexists(self.project / '.raven'))
                    self.assertFalse(os.path.lexists(self.project / '_apalache-out'))

    def test_verify_information_forms_leave_no_placement(self):
        fake = self.fake_tool('quint', """
import json, sys
from pathlib import Path
with Path('quint-log').open('a') as log:
    print(json.dumps(sys.argv[1:]), file=log)
sys.exit(19)
""")
        self.env['RAVEN_TOOL_QUINT'] = str(fake)
        for alias in (False, True):
            for stale in (False, True):
                for args in (('verify',), ('verify', 'help'), ('verify', '--help'),
                             ('verify', '--version')):
                    with self.subTest(alias=alias, stale=stale, args=args):
                        with tempfile.TemporaryDirectory(dir=self.base) as directory:
                            self.project = Path(directory)
                            if stale:
                                self.stale_pair('.raven')
                            self.assertEqual(self.quint(alias, *args).returncode, 19)
                            self.assertEqual([json.loads(line) for line in
                                              (self.project / 'quint-log').read_text().splitlines()],
                                             [list(args)])
                            self.assert_slots_unchanged(stale, '.raven')

    def test_verify_help_tokens_in_non_information_forms_reject_stale_output(self):
        self.stale_pair('.raven')
        fake = self.fake_tool('quint', "from pathlib import Path\nPath('checker-ran').touch()")
        self.env['RAVEN_TOOL_QUINT'] = str(fake)
        for alias in (False, True):
            for args in (('verify', '--help', 'false'), ('verify', '--help', '--no-help'),
                         ('verify', 'spec.qnt', '--', '--help')):
                with self.subTest(alias=alias, args=args):
                    self.assert_conflict(self.quint(alias, *args), b'.raven', code=3)
                    self.assert_slots_unchanged(True, '.raven')
                    self.assertFalse((self.project / 'checker-ran').exists())

    def test_fallback_capture_survives_home_change(self):
        del self.env['RAVEN_BUILD_ROOT']
        result = self.invoke('install', '.raven/installed')
        self.assertEqual(result.returncode, 0, result.stderr)
        capture = self.invoke('home')
        self.assertEqual(capture.returncode, 0, capture.stderr)
        active = Path(os.fsdecode(capture.stdout.strip()))
        self.assertTrue(active.samefile(self.project / '.raven'))
        self.assertTrue((active / '_apalache-out').samefile(self.project / '_apalache-out'))
        self.env['HOME'] = str(self.base / 'new-home')
        self.env['XDG_CONFIG_HOME'] = str(self.base / 'new-config')
        policy = self.invoke('builds', 'path')
        self.assertEqual(policy.returncode, 0, policy.stderr)
        self.assertNotEqual(policy.stdout, capture.stdout)
        result = self.invoke('self-link', str(active / 'linked'))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((active / 'linked' / 'raven-quint').is_symlink())
        self.assertEqual(self.invoke('home').stdout, capture.stdout)
        self.assertFalse(Path(os.fsdecode(policy.stdout.strip())).exists())

    def test_install_through_alias_rejects_conflicting_output(self):
        output = self.project / '.raven'
        output.mkdir()
        (self.project / 'alias').symlink_to(output, target_is_directory=True)
        result = self.invoke('install', 'alias')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((output / 'raven').exists())
        self.assertFalse((output / 'raven-ir').exists())

    def test_normalized_managed_install_rejects_conflict(self):
        (self.project / '_apalache-out').mkdir()
        result = self.invoke('install', '././.raven')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.project / '.raven').exists())

    def test_normalized_paired_slot_rejects_conflict(self):
        (self.project / '.raven').mkdir()
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                result = self.invoke(command, '././_apalache-out/child')
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((self.project / '_apalache-out').exists())
                self.assertEqual(list((self.project / '.raven').iterdir()), [])

    def test_normalized_ordinary_self_link_does_not_prepare(self):
        (self.project / '.raven').mkdir()
        result = self.invoke('self-link', '.raven/../ordinary')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.project / 'ordinary' / 'raven-ir').is_symlink())
        self.assertFalse((self.project / '_apalache-out').exists())

    def test_both_commands_classify_managed_and_ordinary_bases(self):
        for command in ('install', 'self-link'):
            for base, managed in (('././.raven/child', True),
                                  ('_apalache-out/child', True),
                                  ('.raven/../ordinary', False)):
                with self.subTest(command=command, base=base):
                    with tempfile.TemporaryDirectory(dir=self.base) as directory:
                        self.project = Path(directory)
                        (self.project / '.raven').mkdir()
                        result = self.invoke(command, base)
                        target = self.project / ('.raven/child' if base.startswith('./')
                                                 else base)
                        if managed:
                            self.assertNotEqual(result.returncode, 0)
                            self.assertFalse(target.exists())
                        else:
                            self.assertEqual(result.returncode, 0, result.stderr)
                            self.assertTrue((self.project / 'ordinary' / 'raven-ir').is_symlink())
                        self.assertFalse((self.project / '_apalache-out').exists())

    def test_alias_to_slot_ancestor_with_missing_descendants_rejects_conflict(self):
        for command in ('install', 'self-link'):
            with self.subTest(command=command):
                with tempfile.TemporaryDirectory(dir=self.base) as directory:
                    self.project = Path(directory)
                    output = self.project / '.raven'
                    output.mkdir()
                    (output / 'existing').mkdir()
                    (self.project / 'alias').symlink_to(output / 'existing',
                                                        target_is_directory=True)
                    result = self.invoke(command, 'alias/missing/deeper')
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse((output / 'existing' / 'missing').exists())
                    self.assertFalse((self.project / '_apalache-out').exists())

    def test_self_link_through_alias_with_missing_leaf_rejects_conflict(self):
        output = self.project / '_apalache-out'
        output.mkdir()
        (self.project / 'alias').symlink_to(output, target_is_directory=True)
        result = self.invoke('self-link', 'alias/child')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((output / 'child').exists())


if __name__ == '__main__':
    unittest.main()
