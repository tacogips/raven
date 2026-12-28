"""Regression checks for harness subprocesses and tool lookup."""
import os
import shutil
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import _port_base_common as common
import _port_extract_common as extract
from _port_extract_common import ensure_lean_on_path


class HarnessTest(unittest.TestCase):
    def lean_path_fixture(self):
        h = self.enterContext(common.Harness("lean path"))
        inherited = common.ROOT / h.path("inherited")
        distribution = common.ROOT / h.path("distribution")
        pinned = distribution / "bin"
        inherited.mkdir()
        pinned.mkdir(parents=True)
        return inherited, pinned

    def make_tools(self, directory, *names):
        for name in names:
            tool = directory / name
            tool.write_text(f"{directory.name}/{name}\n", encoding="utf-8")
            tool.chmod(0o755)

    def tool_lookups(self, names):
        return {
            name: (shutil.which(name), shutil.which(name, path=common.base_env()["PATH"]))
            for name in names
        }

    def assert_pinned(self, pinned, *names):
        for name, lookups in self.tool_lookups(names).items():
            for lookup in lookups:
                self.assertIsNotNone(lookup, name)
                self.assertTrue(Path(lookup).samefile(pinned / name), f"{name}: {lookup}")

    def test_lean_path_pins_only_lean_and_lake(self):
        inherited, pinned = self.lean_path_fixture()
        native = ("clang", "cc", "ld")
        absent = ("ld64.lld", "raven-path-sentinel")
        self.make_tools(inherited, "lean", "lake", *native)
        self.make_tools(pinned, "lean", "lake", *native, *absent)
        inherited_path = os.pathsep.join((str(inherited), str(inherited / "unused")))
        result = subprocess.CompletedProcess([], 0, f"{pinned.parent}\n")
        with patch.dict(os.environ, {"PATH": inherited_path}), patch("subprocess.run", return_value=result):
            before = self.tool_lookups(native)
            ensure_lean_on_path()
            self.assert_pinned(pinned, "lean", "lake")
            for name, lookups in self.tool_lookups(native + absent).items():
                with self.subTest(tool=name):
                    self.assertEqual(lookups, before.get(name, (None, None)))
            path = os.environ["PATH"]
            self.assertEqual(path.split(os.pathsep)[1:], inherited_path.split(os.pathsep))
            ensure_lean_on_path()
            self.assertEqual(os.environ["PATH"], path)

    def test_lean_path_filtered_and_partial_installations(self):
        for installation in ("filtered", "no inherited Lean", "missing Lake", "non-executable Lake"):
            with self.subTest(installation=installation):
                inherited, pinned = self.lean_path_fixture()
                self.make_tools(inherited, "clang")
                self.make_tools(pinned, "lean")
                if installation in ("filtered", "no inherited Lean"):
                    self.make_tools(pinned, "lake")
                if installation == "filtered":
                    for name in ("lean", "lake"):
                        (inherited / name).symlink_to(pinned / name)
                if installation in ("missing Lake", "non-executable Lake"):
                    self.make_tools(inherited, "lake")
                if installation == "non-executable Lake":
                    (pinned / "lake").touch()
                    (pinned / "lake").chmod(0o644)

                result = subprocess.CompletedProcess([], 0, f"{pinned.parent}\n")
                with patch.dict(os.environ, {"PATH": str(inherited)}), patch("subprocess.run", return_value=result):
                    before = self.tool_lookups(("clang", "lake"))
                    ensure_lean_on_path()
                    self.assert_pinned(pinned, "lean")
                    self.assertEqual(self.tool_lookups(("clang",))["clang"], before["clang"])
                    if installation == "filtered":
                        self.assertEqual(os.environ["PATH"], str(inherited))
                    if installation in ("filtered", "no inherited Lean"):
                        self.assert_pinned(pinned, "lake")
                    else:
                        self.assertEqual(self.tool_lookups(("lake",))["lake"], before["lake"])

    def test_lean_path_discovery_failures(self):
        inherited, pinned = self.lean_path_fixture()
        names = ("lean", "lake", "clang")
        self.make_tools(inherited, *names)
        self.make_tools(pinned, *names)
        cases = (
            ("nonzero", {"return_value": subprocess.CompletedProcess([], 1, str(pinned.parent))}),
            ("blank", {"return_value": subprocess.CompletedProcess([], 0, " \n")}),
            ("missing bin", {"return_value": subprocess.CompletedProcess([], 0, str(inherited))}),
            ("launch error", {"side_effect": OSError("mise unavailable")}),
            ("timeout", {"side_effect": subprocess.TimeoutExpired(["mise", "where"], 60)}),
        )
        for name, mock in cases:
            with self.subTest(failure=name), patch.dict(os.environ, {"PATH": str(inherited)}):
                before = self.tool_lookups(names)
                with patch("subprocess.run", **mock):
                    ensure_lean_on_path()
                self.assertEqual(os.environ["PATH"], str(inherited))
                self.assertEqual(self.tool_lookups(names), before)

    def test_lean_path_unset_preserves_default_search(self):
        _, pinned = self.lean_path_fixture()
        self.make_tools(pinned, "lean", "lake")
        result = subprocess.CompletedProcess([], 0, str(pinned.parent))
        with patch.dict(os.environ), patch("subprocess.run", return_value=result):
            os.environ.pop("PATH", None)
            names = ("clang", "sh", "env")
            before = [shutil.which(name) for name in names]
            ensure_lean_on_path()
            self.assert_pinned(pinned, "lean", "lake")
            self.assertEqual([shutil.which(name) for name in names], before)

    def test_lean_path_setup_failure_removes_partial_aliases(self):
        inherited, pinned = self.lean_path_fixture()
        self.make_tools(pinned, "lean", "lake")
        result = subprocess.CompletedProcess([], 0, str(pinned.parent))
        symlink_to = Path.symlink_to

        def fail_on_lake(alias, target):
            if alias.name == "lake":
                raise OSError("cannot link Lake")
            symlink_to(alias, target)

        with (
            patch.dict(os.environ, {"PATH": str(inherited)}),
            patch("subprocess.run", return_value=result),
            patch.object(extract, "ROOT", inherited.parent),
            patch.object(Path, "symlink_to", autospec=True, side_effect=fail_on_lake),
        ):
            with self.assertRaisesRegex(OSError, "cannot link Lake"):
                ensure_lean_on_path()
            self.assertEqual(os.environ["PATH"], str(inherited))
            self.assertEqual(list((inherited.parent / "bin").iterdir()), [])

    def test_exit_and_output(self):
        with common.Harness("status") as h:
            cmd = [sys.executable, "-c", "import sys; print('error', file=sys.stderr); sys.exit(7)"]
            self.assertEqual(h.run_to_log(cmd), 7)
            self.assertEqual(h.log_text().strip(), "error")
            with self.assertRaises(common.TestFailure) as failure:
                h.run([sys.executable, "-c", "raise SystemExit(7)"])
            self.assertEqual(failure.exception.code, 7)

    @unittest.skipUnless(os.name == "posix", "POSIX process groups")
    def test_timeout_releases_descendant_lock(self):
        import fcntl

        child = """
import fcntl, sys, time
with open(sys.argv[1], 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    lock.write('ready')
    lock.flush()
    time.sleep(15)
"""
        parent = """
import subprocess, sys
subprocess.run([sys.executable, '-c', sys.argv[1], sys.argv[2]], check=True)
"""
        with common.Harness("timeout") as h, patch.object(common, "CMD_TIMEOUT", 2):
            for run in (h.run, h.run_to_log):
                with self.subTest(mode=run.__name__):
                    lock = Path(h.path(run.__name__))
                    with self.assertRaisesRegex(common.TestFailure, "timed out"):
                        run([sys.executable, "-c", parent, child, str(lock)])
                    with lock.open() as stream:
                        self.assertEqual(stream.read(), "ready")
                        deadline = time.monotonic() + 2
                        while True:
                            try:
                                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
                                break
                            except BlockingIOError:
                                if time.monotonic() >= deadline:
                                    self.fail("server still owns lock after timeout")
                                time.sleep(0.02)


if __name__ == "__main__":
    unittest.main()
