"""Focused lifecycle checks; runnable with python -I."""
import importlib.util
import os
from pathlib import Path
import tempfile
import subprocess
import sys
import shutil
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location('scratch', Path(__file__).with_name('scratch.py'))
scratch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scratch)


class Lifecycle(unittest.TestCase):
    def test_driver_finalizers_retain_on_unwinding(self):
        tests = Path(__file__).parent
        script = """import runpy, sys
def trace(frame, event, arg):
    if event == 'call' and frame.f_code.co_name == 'main':
        sys.settrace(None)
        raise {'exit': SystemExit(3), 'error': ValueError('failure'),
               'interrupt': KeyboardInterrupt()}[sys.argv[2]]
    return trace
sys.settrace(trace)
runpy.run_path(sys.argv[1], run_name='__main__')
"""
        with tempfile.TemporaryDirectory() as base:
            root = Path(base)
            (root / 'tests').mkdir()
            shutil.copy(tests / 'scratch.py', root / 'tests' / 'scratch.py')
            for driver in ('frontend', 'itf'):
                target = root / 'tests' / 'adversarial' / driver / 'run.py'
                target.parent.mkdir(parents=True)
                shutil.copy(tests / 'adversarial' / driver / 'run.py', target)
                for error in ('exit', 'error', 'interrupt'):
                    with self.subTest(driver=driver, error=error):
                        before = set((root / '.raven').iterdir()) if (root / '.raven').exists() else set()
                        result = subprocess.run([sys.executable, '-I', '-B', '-c', script,
                                                 str(target), error], capture_output=True)
                        self.assertNotEqual(result.returncode, 0)
                        created = set((root / '.raven').iterdir()) - before
                        self.assertEqual(len(created), 1)
                        self.assertIn('summary', (created.pop() / 'run.log').read_text())

    def setUp(self):
        self.env = mock.patch.dict(os.environ, {'RAVEN_KEEP_TEST_SCRATCH': '0'})
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_foreign_leaf_and_diagnostic(self):
        import contextlib
        import io
        with tempfile.TemporaryDirectory() as parent:
            run = scratch.Scratch(parent, 'run.')
            foreign = Path(parent) / 'foreign-secret'
            foreign.mkdir()
            (foreign / 'keep').touch()
            run.path.rename(Path(parent) / 'displaced')
            run.path.symlink_to(foreign, target_is_directory=True)
            output = io.StringIO()
            with contextlib.redirect_stderr(output):
                self.assertNotEqual(run.finish(0), 0)
            self.assertNotIn(str(foreign), output.getvalue())
            self.assertTrue((foreign / 'keep').exists())

    def test_unwinding_retains(self):
        for error in (SystemExit(3), ValueError('failed'), KeyboardInterrupt()):
            with self.subTest(error=error), tempfile.TemporaryDirectory() as parent:
                run = scratch.Scratch(parent, 'run.')
                try:
                    raise error
                except BaseException:
                    run.close()
                self.assertTrue(run.path.exists())

    def test_linked_parent_and_symlink_contents(self):
        with tempfile.TemporaryDirectory() as base:
            base = Path(base)
            parent, target, link = base / 'parent space', base / 'target', base / 'link'
            parent.mkdir()
            target.mkdir()
            (target / 'keep').write_text('safe')
            link.symlink_to(parent, target_is_directory=True)
            run = scratch.Scratch(link, 'run.')
            (run.path / 'external').symlink_to(target, target_is_directory=True)
            self.assertEqual(run.finish(0), 0)
            self.assertFalse(run.path.exists())
            self.assertEqual((target / 'keep').read_text(), 'safe')

    def test_interrupted_process_retains_directory(self):
        with tempfile.TemporaryDirectory() as parent:
            script = ("import importlib.util, os, pathlib, sys; "
                      "s=importlib.util.spec_from_file_location('scratch', sys.argv[1]); "
                      "m=importlib.util.module_from_spec(s); s.loader.exec_module(m); "
                      "r=m.Scratch(sys.argv[2], 'run.'); "
                      "(r.path / 'evidence').write_text('kept'); os._exit(3)")
            result = subprocess.run([sys.executable, '-I', '-B', '-c', script,
                                     str(Path(__file__).with_name('scratch.py')), parent])
            self.assertEqual(result.returncode, 3)
            runs = list(Path(parent).iterdir())
            self.assertEqual(len(runs), 1)
            self.assertEqual((runs[0] / 'evidence').read_text(), 'kept')

    def test_success_failure_and_opt_in(self):
        with tempfile.TemporaryDirectory() as parent:
            old = Path(parent) / 'old'
            old.mkdir()
            first = scratch.Scratch(parent, 'run.')
            second = scratch.Scratch(parent, 'run.')
            self.assertEqual(first.finish(0), 0)
            self.assertFalse(first.path.exists())
            self.assertTrue(second.path.exists())
            self.assertEqual(second.finish(2), 2)
            with mock.patch.dict(os.environ, {'RAVEN_KEEP_TEST_SCRATCH': '1'}):
                kept = scratch.Scratch(parent, 'run.')
                self.assertEqual(kept.finish(0), 0)
                self.assertTrue(kept.path.exists())
            self.assertTrue(old.exists())

    def test_leaf_replacement(self):
        with tempfile.TemporaryDirectory() as parent:
            run = scratch.Scratch(parent, 'run.')
            displaced = Path(parent) / 'displaced'
            run.path.rename(displaced)
            run.path.symlink_to(displaced, target_is_directory=True)
            self.assertNotEqual(run.finish(0), 0)
            self.assertTrue(displaced.is_dir())

    def test_linked_parent_retarget(self):
        with tempfile.TemporaryDirectory() as base:
            base = Path(base)
            a, b, link = base / 'a space', base / 'b', base / 'link'
            a.mkdir()
            b.mkdir()
            link.symlink_to(a, target_is_directory=True)
            run = scratch.Scratch(link, 'run.')
            link.unlink()
            link.symlink_to(b, target_is_directory=True)
            self.assertNotEqual(run.finish(0), 0)
            self.assertTrue((a / run.name).exists())

    def test_removal_error(self):
        with tempfile.TemporaryDirectory() as parent:
            run = scratch.Scratch(parent, 'run.')
            with mock.patch.object(scratch.shutil, 'rmtree', side_effect=OSError('failure')) as remove:
                remove.avoids_symlink_attacks = True
                self.assertNotEqual(run.finish(0), 0)
            self.assertTrue(run.path.exists())


if __name__ == '__main__':
    unittest.main()
