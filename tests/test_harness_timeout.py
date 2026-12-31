"""Regression checks for harness subprocesses and tool lookup."""
import inspect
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


JSON_DRIVERS = (
    "advanced_lean/run.py",
    "parity_corpus/run_parity.py",
    "adversarial/backends/run.py",
)
LEAN_DRIVERS = JSON_DRIVERS + (
    "self/run.py",
    "adversarial/bridge/run.py",
    "adversarial/lean/run.py",
    "adversarial/lean/probe.py",
    "adversarial/self/run.py",
)
NATIVE_TOOLS = ("clang", "cc", "ld")
PIN_ONLY_TOOLS = ("ld64.lld", "raven-path-sentinel")


def probe_driver(driver, mode, json_driver):
    """Run in the fixture's isolated interpreter and check live alias lookups."""
    import concurrent.futures
    import json
    import os
    import runpy
    import shutil
    import subprocess
    import sys
    from pathlib import Path
    from unittest import TestCase
    from unittest.mock import patch

    check = TestCase()
    root = Path.cwd()
    script = root / "tests" / driver
    inherited = root / "baseline"
    baseline = os.pathsep.join((str(inherited), str(root / "second entry")))
    pinned = root / "Lean distribution" / "bin"
    bridge = driver == "adversarial/bridge/run.py"
    self_driver = driver == "self/run.py"
    audit_self = driver == "adversarial/self/run.py"
    audit_lean = driver == "adversarial/lean/run.py"
    shadow = root / ".raven" / "self" / "adversarial" / "shadow" / "private copy"
    shadow.mkdir(parents=True)
    self_semantics = script.with_name("semantics.py")
    sys.argv = [str(script)]
    if self_driver:
        sys.argv.append("--fast")
    if driver == "adversarial/lean/probe.py":
        sys.argv.append("fixture.odin")

    os.environ.update({
        "PATH": str(root / "process tools") if json_driver else baseline,
        "LEAN_PATH": "inherited Lean modules",
        "RAVEN_BUILD_ROOT": "parent build root",
        "RAVEN_RUN_DIR": "parent run dir",
        "XDG_CONFIG_HOME": "parent config",
        "PYTHONPATH": str(root / "other modules"),
    })
    parent_env = dict(os.environ)
    search_path = sys.path.copy()
    bytecode = sys.dont_write_bytecode

    class ChildReached(Exception):
        pass

    discovery = []
    children = []

    def stub_run(argv, **kwargs):
        if argv[:1] == ["mise"]:
            discovery.append(argv[1])
            if argv == ["mise", "env", "--json"]:
                check.assertTrue(json_driver)
                check.assertEqual(kwargs["cwd"], root)
                check.assertTrue(kwargs["check"])
                if mode == "json nonzero":
                    raise subprocess.CalledProcessError(7, argv)
                return subprocess.CompletedProcess(
                    argv, 0, json.dumps({"PATH": baseline, "MISE_PROBE": "merged"})
                )

            check.assertEqual(argv, ["mise", "where", "github:leanprover/lean4"])
            checked = json_driver or self_driver
            check.assertEqual(kwargs.get("check", False), checked)
            check.assertEqual(kwargs.get("cwd"), root if json_driver or audit_self else None)
            timeout = 120 if audit_self else 60 if audit_lean else None
            check.assertEqual(kwargs.get("timeout"), timeout)
            if mode == "launch error":
                raise OSError("mise unavailable")
            if mode == "timeout":
                raise subprocess.TimeoutExpired(argv, timeout)
            if mode == "nonzero" and checked:
                raise subprocess.CalledProcessError(7, argv)
            output = {"blank": " \n", "missing bin": str(root / "absent")}.get(
                mode, f" {pinned.parent}\n"
            )
            return subprocess.CompletedProcess(argv, 7 if mode == "nonzero" else 0, output)

        expected = {
            "adversarial/self/run.py": ["dummy"],
            "adversarial/bridge/run.py": ["bin/raven-lean", "prove"],
            "parity_corpus/run_parity.py": [str(root / "bin" / "raven"), "ir", "build-worker"],
            "self/run.py": ["lean", "--version"],
        }.get(driver, ["odin", "build"])
        check.assertEqual(argv[:len(expected)], expected)
        env = kwargs.get("env")
        children.append(dict(os.environ if env is None else env))
        if audit_self:
            check.assertEqual(kwargs["cwd"], shadow)
            return subprocess.CompletedProcess(argv, 0, "", "")
        raise ChildReached

    expected_error = {
        "json nonzero": subprocess.CalledProcessError,
        "nonzero": subprocess.CalledProcessError if json_driver or self_driver else None,
        "launch error": None if bridge or audit_lean or audit_self else OSError,
        "timeout": None if audit_lean or audit_self else subprocess.TimeoutExpired,
        "link failure": OSError,
    }.get(mode)
    symlink_to = Path.symlink_to

    def link(alias, target):
        if mode == "link failure" and alias.name == "lake":
            raise OSError("cannot link Lake")
        symlink_to(alias, target)

    with patch("subprocess.run", side_effect=stub_run), patch.object(Path, "symlink_to", link):
        if mode == "shadow import":
            namespace = runpy.run_path(str(script))
            semantics = namespace["load_local_module"]("semantics", self_semantics)
            check.assertEqual(Path(semantics.__file__), self_semantics)
            check.assertTrue(callable(semantics.check))
            check.assertEqual(discovery, [])
            check.assertEqual(children, [])
        elif expected_error:
            with check.assertRaises(expected_error) as error:
                runpy.run_path(str(script), run_name="__main__")
            if expected_error is subprocess.CalledProcessError:
                check.assertEqual(error.exception.returncode, 7)
            if mode == "link failure":
                check.assertIn("cannot link Lake", str(error.exception))
            if mode == "launch error":
                check.assertIn("mise unavailable", str(error.exception))
            check.assertEqual(children, [])
            check.assertEqual(list((root / "bin").glob("lean-path.*")), [])
        elif audit_self:
            run = runpy.run_path(str(script))["run"]
            with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                jobs = [
                    pool.submit(run, f"probe{i}", ["dummy"], cwd=shadow,
                                env_extra={"LEAN_PATH": "shadow modules"})
                    for i in range(2)
                ]
                for job in jobs:
                    check.assertEqual(job.result(), (0, ""))
        else:
            with check.assertRaises(ChildReached):
                runpy.run_path(str(script), run_name="__main__")

    if mode != "shadow import":
        expected_mise = ["env"] if json_driver else []
        if mode != "json nonzero":
            expected_mise.append("where")
        check.assertEqual(discovery, expected_mise)
    check.assertEqual(sys.path, search_path)
    check.assertEqual(sys.dont_write_bytecode, bytecode)
    expected_children = 2 if audit_self else 1
    if expected_error or mode == "shadow import":
        expected_children = 0
    check.assertEqual(len(children), expected_children)

    pin_names = {
        "precedence": ("lean", "lake"),
        "filtered": ("lean", "lake"),
        "missing Lake": ("lean",),
        "non-executable Lake": ("lean",),
    }.get(mode, ())
    for env in children:
        effective = env["PATH"]
        unchanged_tools = ("clang", "cc", "ld", "ld64.lld", "raven-path-sentinel")
        check.assertEqual(
            {name: shutil.which(name, path=effective) for name in unchanged_tools},
            {name: shutil.which(name, path=baseline) for name in unchanged_tools},
            "native and distribution-only lookups changed",
        )
        for name in ("lean", "lake"):
            lookup = shutil.which(name, path=effective)
            if name in pin_names:
                check.assertIsNotNone(lookup, name)
                check.assertTrue(Path(lookup).samefile(pinned / name), f"{name}: {lookup}")
            else:
                check.assertEqual(lookup, shutil.which(name, path=baseline), name)

        if pin_names and mode != "filtered":
            prefix, suffix = effective.split(os.pathsep, 1)
            check.assertEqual(suffix, baseline)
            aliases = Path(prefix)
            check.assertEqual(aliases.parent, root / "bin")
            check.assertEqual(sorted(p.name for p in aliases.iterdir()), sorted(pin_names))
            check.assertTrue(all((aliases / name).is_symlink() for name in pin_names))
            check.assertEqual(list(aliases.parent.glob("lean-path.*")), [aliases])
        else:
            check.assertEqual(effective, baseline)

        if json_driver:
            check.assertEqual(env["MISE_PROBE"], "merged")
            check.assertNotIn("LEAN_PATH", env)
        elif audit_self:
            check.assertEqual(env["LEAN_PATH"], "shadow modules")
            check.assertNotIn("RAVEN_BUILD_ROOT", env)
            check.assertNotIn("RAVEN_RUN_DIR", env)
            check.assertEqual(env["XDG_CONFIG_HOME"], str(shadow / ".shadow-config"))
        else:
            check.assertEqual(env["LEAN_PATH"], parent_env["LEAN_PATH"])
        if bridge or self_driver:
            parent_env["PATH"] = effective
    check.assertEqual(dict(os.environ), parent_env)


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

    def test_lean_path_explicit_empty_ignores_process_path(self):
        inherited, pinned = self.lean_path_fixture()
        self.make_tools(pinned, "lean", "lake")
        self.make_tools(inherited, *NATIVE_TOOLS)
        for name in ("lean", "lake"):
            (inherited / name).symlink_to(pinned / name)
        env = {"PATH": "", "marker": "keep"}
        with patch.dict(os.environ, {"PATH": str(inherited)}):
            extract._lean_path.pin_lean_path(env, str(pinned.parent), inherited.parent)
            effective = env["PATH"]
            self.assertEqual(set(Path(effective).iterdir()), {Path(effective) / name for name in ("lean", "lake")})
            self.assertEqual(env["marker"], "keep")
            extract._lean_path.pin_lean_path(env, str(pinned.parent), inherited.parent)
            self.assertEqual(env["PATH"], effective)

    def run_driver_probe(self, driver, mode):
        with common.Harness("lean driver") as h:
            root = common.ROOT / h.dir
            tests = root / "tests"
            script = tests / driver
            script.parent.mkdir(parents=True)
            shutil.copyfile(common.ROOT / "tests" / driver, script)
            shutil.copyfile(common.ROOT / "tests" / "scratch.py", tests / "scratch.py")
            if mode != "shadow import":
                shutil.copyfile(common.ROOT / "tests" / "_lean_path.py", tests / "_lean_path.py")
            if driver in ("parity_corpus/run_parity.py", "adversarial/backends/run.py"):
                scripts = root / "scripts"
                scripts.mkdir()
                for module in ("check_modes.py", "fault_controls.py"):
                    shutil.copyfile(common.ROOT / "scripts" / module, scripts / module)
            if driver == "self/run.py":
                shutil.copyfile(common.ROOT / "tests/self/semantics.py", script.with_name("semantics.py"))

            inherited = root / "baseline"
            pinned = root / "Lean distribution" / "bin"
            inherited.mkdir()
            (root / "second entry").mkdir()
            pinned.mkdir(parents=True)
            self.make_tools(inherited, "odin", *NATIVE_TOOLS)
            self.make_tools(root / "second entry", "second-tool")
            self.make_tools(pinned, "lean", "lake", *NATIVE_TOOLS, *PIN_ONLY_TOOLS)
            if mode == "filtered":
                for name in ("lean", "lake"):
                    (inherited / name).symlink_to(pinned / name)
            else:
                self.make_tools(inherited, "lean", "lake")
            if mode == "missing Lean":
                (pinned / "lean").unlink()
            if mode == "missing Lake":
                (pinned / "lake").unlink()
            if mode == "non-executable Lake":
                (pinned / "lake").chmod(0o644)

            # A blank mise result must not select the checkout's own bin.
            (root / "bin").mkdir()
            self.make_tools(root / "bin", "lean")
            source = inspect.getsource(probe_driver) + "\nprobe_driver(*sys.argv[1:3], sys.argv[3] == 'True')"
            result = subprocess.run(
                [sys.executable, "-I", "-B", "-c", "import sys\n" + source,
                 driver, mode, str(driver in JSON_DRIVERS)],
                cwd=root, env={}, capture_output=True, text=True, timeout=15,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(list((root / "bin").glob("lean-path.*")), [])

    def test_lean_driver_path_precedence_and_partial_installations(self):
        for driver in LEAN_DRIVERS:
            for mode in ("precedence", "filtered", "missing Lake", "non-executable Lake"):
                with self.subTest(driver=driver, mode=mode):
                    self.run_driver_probe(driver, mode)

    def test_lean_driver_discovery_and_setup_failures(self):
        for driver in LEAN_DRIVERS:
            modes = ("nonzero", "blank", "missing bin", "launch error", "timeout", "link failure")
            if driver in JSON_DRIVERS:
                modes += ("json nonzero",)
            if driver == "adversarial/self/run.py":
                modes += ("missing Lean",)
            for mode in modes:
                with self.subTest(driver=driver, mode=mode):
                    self.run_driver_probe(driver, mode)

    def test_isolated_self_shadow_import(self):
        self.run_driver_probe("self/run.py", "shadow import")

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
