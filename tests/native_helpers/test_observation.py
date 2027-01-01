"""Synthetic tests of the helper entry point with intercepted subprocesses."""
from contextlib import contextmanager, redirect_stderr, redirect_stdout
import base64
import hashlib
import importlib
import io
import json
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
from threading import Event
import unittest
from unittest.mock import Mock, patch

# Also support the isolated script invocation used for native helper tests.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run as helper


class ObservationTests(unittest.TestCase):
    def setUp(self):
        self.addCleanup(os.umask, os.umask(0o022))
        parent = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="observer tests "))).resolve()
        self.root = parent / "staged checkout"
        self.root.mkdir()
        (self.root / ".raven").mkdir()
        (self.root / "bin").mkdir()
        self.binary = self.root / "bin/raven"
        self.binary.write_bytes(b"synthetic staged CLI\n")
        self.sink = parent / "launch token"
        self.sink.mkdir(mode=0o700)
        self.fixture = helper.cases.case("fixture/ordinary", "unused", [], ["fixture"])
        self.lean = helper.cases.case(
            "real-lean/synthetic/axioms", "unused", [], ["case", "<W>/p/Input.lean"],
            setup=[helper.cases.file("p/Input.lean", b"synthetic\xff"), helper.cases.file("p/remove", b"old")],
            tools="lean", env={"SYNTHETIC_SECRET": "omit me"},
        )
        self.quint = helper.cases.case(
            "real-quint/synthetic/root", "unused", [], ["root-case", "path with spaces.json"],
            tools="quint", cwd="<ROOT>",
        )
        self.expected = {
            self.fixture["id"]: {"exit": 0, "stdout": "", "stderr": "", "files": {}},
            self.lean["id"]: {
                "exit": 0, "stdout": "audit <W>/p (3 declarations, 1 theorems)\n",
                "stderr": "\\xff\n", "files": {
                    "p/out": {"mode": "0o640", "text": "out <W>\n"},
                    "p/link": {"link": "<W>/p/out"},
                    "p/remove": None,
                },
            },
            self.quint["id"]: {"exit": -signal.SIGTERM, "stdout": "", "stderr": "", "files": {}},
        }
        self.commands = []
        self.completed = []
        self.work = {}
        self.second_ready = Event()
        self.out_of_order = False
        self.child_error = None
        self.rewrite_binary = False
        self.mutate_result = False
        self.compared = {}
        compare = helper.compare

        def watch_compare(item, golden, actual):
            result = compare(item, golden, actual)
            self.compared[item["id"]] = result
            if self.mutate_result and item is self.lean:
                actual["files"]["p/out"]["text"] = "compare mutation"
            if self.out_of_order and item is self.quint:
                self.second_ready.set()
            return result

        self.enterContext(patch.object(helper, "ROOT", self.root))
        self.enterContext(patch.object(helper, "static_checks", side_effect=list))
        self.enterContext(patch.object(helper, "load_golden", return_value=self.expected))
        self.enterContext(patch.object(helper.cases, "golden_cases", return_value=[self.fixture]))
        self.enterContext(patch.object(helper.cases, "repository_cases", return_value=[self.lean, self.quint]))
        self.enterContext(patch.object(helper.shutil, "which", return_value="/synthetic/odin"))
        self.enterContext(patch.object(helper.subprocess, "run", side_effect=self.child))
        self.enterContext(patch.object(helper, "compare", side_effect=watch_compare))
        for name in ("check_live", "check_live_digests", "check_allocation_faults", "check_setup_faults",
                     "check_partial_writes", "check_killed"):
            self.enterContext(patch.object(helper, name, return_value=[]))
        self.enterContext(patch.object(helper, "gate"))

    def child(self, argv, **options):
        self.assertNotIn(helper.OBSERVATION_ENV, os.environ)
        self.assertNotIn(helper.OBSERVATION_ENV, options.get("env", {}))
        self.commands.append(tuple(argv))
        if argv[0] == "git":
            return subprocess.CompletedProcess(argv, 0, b"base\n", b"")
        if argv[0] == "odin":
            if argv[1] == "build":
                out = next(arg.removeprefix("-out:") for arg in argv if arg.startswith("-out:"))
                Path(out).write_bytes(b"synthetic built CLI\n")
            return subprocess.CompletedProcess(argv, 0, "", "")
        if argv[0] == "mise":
            return subprocess.CompletedProcess(argv, 0, f"/synthetic tools/{argv[-1]}\n", "")

        self.assertEqual(options["capture_output"], True)
        self.assertEqual(options["stdin"], subprocess.DEVNULL)
        self.assertEqual(options["timeout"], helper.TIMEOUT)
        mode = argv[1]
        cwd = options["cwd"]
        env = options["env"]
        if mode == "case":
            work = cwd.parent
            self.work[mode] = work
            self.assertEqual(argv[2], str(cwd / "Input.lean"))
            self.assertEqual(env["RAVEN_TOOL_LEAN"], "/synthetic tools/lean")
            self.assertEqual(env["SYNTHETIC_SECRET"], "omit me")
            self.assertIn("native helpers ", str(work))
            self.assertTrue(env["PATH"].split(os.pathsep)[0].endswith("/tools/forbidden"))
            if self.child_error is not None:
                raise self.child_error
            if self.out_of_order:
                self.assertTrue(self.second_ready.wait(10))
            (cwd / "out").write_bytes(os.fsencode(f"out {work}\n"))
            (cwd / "out").chmod(0o640)
            (cwd / "link").symlink_to(cwd / "out")
            (cwd / "remove").unlink()
            self.completed.append(mode)
            return subprocess.CompletedProcess(argv, 0, os.fsencode(f"audit {work}/p (5 declarations, 2 theorems)\n"), b"\xff\n")
        if mode == "root-case":
            self.assertEqual(cwd, self.root)
            self.assertEqual(argv[2], "path with spaces.json")
            self.assertEqual(env["PATH"].split(os.pathsep)[1], "/synthetic tools")
            self.assertNotIn("XDG_CONFIG_HOME", env)
            if self.rewrite_binary:
                self.binary.write_bytes(b"changed staged CLI\n")
            self.completed.append(mode)
            return subprocess.CompletedProcess(argv, -signal.SIGTERM, b"", b"")

        self.assertEqual(mode, "fixture")
        self.work[mode] = cwd.parent
        self.assertEqual(env["HOME"], str(cwd.parent / "home"))
        return subprocess.CompletedProcess(argv, 0, b"", b"")

    def invoke(self, request=None, *, argv=None, workers=1):
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch.dict(os.environ), patch.object(helper, "WORKERS", workers), redirect_stdout(stdout), redirect_stderr(stderr):
            os.environ.pop(helper.OBSERVATION_ENV, None)
            if request is not None:
                os.environ[helper.OBSERVATION_ENV] = str(request)
            status = helper.main(["--shared-binary"] if argv is None else argv)
            self.assertNotIn(helper.OBSERVATION_ENV, os.environ)
        return status, stdout.getvalue(), stderr.getvalue()

    def evidence(self):
        path = self.sink / helper.OBSERVATION_FILE
        self.assertEqual(list(self.sink.iterdir()), [path])
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        document = path.read_bytes()
        self.assertTrue(document.endswith(b"\n"))
        envelope = json.loads(document)
        self.assertEqual(envelope["version"], 1)
        payload = envelope["payload"]
        canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii")
        self.assertEqual(envelope["sha256"], hashlib.sha256(canonical).hexdigest())
        self.assertNotIn(b"omit me", document)
        self.assertEqual(payload["token"], self.sink.name)
        self.assertEqual(payload["binary"]["path"], str(self.binary))
        self.assertEqual(payload["binary"]["inode"], self.binary.stat().st_ino)
        self.assertEqual(payload["binary"]["sha256"], hashlib.sha256(self.binary.read_bytes()).hexdigest())
        self.assertEqual(payload["row_count"], 2)
        lean, quint = payload["rows"]
        for ordinal, row, item in ((1, lean, self.lean), (2, quint, self.quint)):
            self.assertEqual((row["ordinal"], row["case_id"]), (ordinal, item["id"]))
            self.assertEqual(row["input_digest"], helper.object_digest(item))
            self.assertFalse(Path(row["work"]).exists())
            self.assertTrue(row["base"].endswith("/base"))
            self.assertEqual(row["argv"][0], str(self.binary))
        return lean, quint

    def assert_bytes(self, encoded, expected):
        self.assertEqual(encoded, {"base64": base64.b64encode(expected).decode("ascii"), "length": len(expected)})

    def test_opt_in_parity_and_immutable_raw_result_with_one_worker(self):
        with patch.object(helper, "binary_identity", side_effect=AssertionError("opt-out read")) as identify:
            baseline = self.invoke()
            identify.assert_not_called()
        self.assertEqual(baseline[0], 0)
        self.assertEqual(list(self.sink.iterdir()), [])
        baseline_verdicts = dict(self.compared)
        baseline_call_count = len(self.commands)
        self.commands.clear()
        self.mutate_result = True
        self.assertEqual(self.invoke(self.sink), baseline)
        self.assertEqual(len(self.commands), baseline_call_count)
        self.assertEqual(self.compared, baseline_verdicts)
        lean, quint = self.evidence()
        self.assertEqual(lean["cwd"], lean["work"] + "/p")
        self.assertEqual(lean["argv"], [str(self.binary), "case", lean["cwd"] + "/Input.lean"])
        self.assertEqual(lean["tool_paths"]["RAVEN_TOOL_LEAN"], "/synthetic tools/lean")
        self.assertEqual(lean["projects"], [["p", helper.digest(Path(lean["cwd"]))]])
        self.assert_bytes(lean["stdout"], os.fsencode(f"audit {lean['cwd']} (5 declarations, 2 theorems)\n"))
        self.assert_bytes(lean["stderr"], b"\xff\n")
        self.assertEqual(lean["result"]["stdout"], "audit <W>/p (5 declarations, 2 theorems)\n")
        self.assertEqual(lean["result"]["files"]["p/out"]["text"], "out <W>\n")
        self.assertEqual(lean["inputs"]["p/Input.lean"]["sha256"], hashlib.sha256(b"synthetic\xff").hexdigest())
        self.assert_bytes(lean["raw_files"]["p/remove"]["before"]["data"], b"old")
        self.assertIsNone(lean["raw_files"]["p/remove"]["after"])
        self.assertEqual(lean["raw_files"]["p/out"]["after"]["mode"], "0o640")
        self.assert_bytes(lean["raw_files"]["p/out"]["after"]["data"], os.fsencode(f"out {lean['work']}\n"))
        self.assertEqual(lean["raw_files"]["p/link"]["after"]["link"], lean["cwd"] + "/out")
        self.assertEqual(quint["cwd"], str(self.root))
        self.assertEqual(quint["exit"], -signal.SIGTERM)
        self.assertEqual(quint["result"]["exit"], -signal.SIGTERM)

    def test_two_workers_complete_out_of_order(self):
        self.out_of_order = True
        baseline = self.invoke(workers=2)
        self.assertEqual(baseline[0], 0)
        self.assertEqual(list(self.sink.iterdir()), [])
        self.assertEqual(self.completed, ["root-case", "case"])
        baseline_verdicts = dict(self.compared)
        baseline_call_count = len(self.commands)

        self.second_ready.clear()
        self.completed.clear()
        self.commands.clear()
        self.work.clear()
        self.compared.clear()

        self.assertEqual(self.invoke(self.sink, workers=2), baseline)
        self.assertEqual(self.completed, ["root-case", "case"])
        self.assertEqual(self.compared, baseline_verdicts)
        self.assertEqual(len(self.commands), baseline_call_count)
        self.evidence()

    def test_variable_is_stripped_in_other_modes_before_subprocesses(self):
        mutants = importlib.import_module("mutants")
        with patch.object(helper, "record", return_value=0), patch.object(mutants, "run", return_value=0), \
                patch.object(helper, "tables", return_value="tables\n"):
            for argv in ([], ["--only", "fixture"], ["--record"], ["--record-live"], ["--mutants"], ["--tables"]):
                with self.subTest(argv=argv):
                    self.assertEqual(self.invoke(self.sink, argv=argv)[0], 0)
                    self.assertEqual(list(self.sink.iterdir()), [])
        self.assertTrue(any(command[0] == "git" for command in self.commands))
        self.assertTrue(any(command[0] == "odin" for command in self.commands))

    def test_write_failure_preserves_success_and_comparison_failure(self):
        for expected_exit in (-signal.SIGTERM, 0):
            with self.subTest(expected_exit=expected_exit):
                self.expected[self.quint["id"]]["exit"] = expected_exit
                baseline = self.invoke()
                self.assertEqual(baseline[0], int(expected_exit == 0))
                with patch.object(helper.os, "fsync", side_effect=OSError("synthetic sink failure")) as sync:
                    self.assertEqual(self.invoke(self.sink), baseline)
                    sync.assert_called_once()
                self.assertEqual(list(self.sink.iterdir()), [])

    def test_timeout_and_interrupt_escape_with_cleanup_and_without_evidence(self):
        for error in (subprocess.TimeoutExpired(["synthetic"], helper.TIMEOUT, b"partial", b""), KeyboardInterrupt()):
            with self.subTest(error=type(error)):
                self.child_error = error
                with self.assertRaises(type(error)) as caught:
                    self.invoke(self.sink)
                self.assertIs(caught.exception, error)
                self.assertFalse(self.work["case"].exists())
                self.assertEqual(list((self.root / ".raven").iterdir()), [])
                self.assertEqual(list(self.sink.iterdir()), [])

    def test_interrupt_at_fsync_escapes_and_cleans_up_pending_file(self):
        interrupt = KeyboardInterrupt()
        with patch.object(helper.os, "fsync", side_effect=interrupt) as sync:
            with self.assertRaises(KeyboardInterrupt) as caught:
                self.invoke(self.sink)
        sync.assert_called_once()
        self.assertIs(caught.exception, interrupt)
        self.assertEqual(list((self.root / ".raven").iterdir()), [])
        self.assertEqual(list(self.sink.iterdir()), [])

    def test_replaced_sink_discards_evidence_and_preserves_verdict(self):
        baseline = self.invoke()
        self.assertEqual(baseline[0], 0)
        original_sink = self.sink.with_name("original launch token")
        write = helper.Observation.write

        def replace_sink(observation, document):
            self.sink.rename(original_sink)
            self.sink.mkdir(mode=0o700)
            write(observation, document)

        with patch.object(helper.Observation, "write", autospec=True, side_effect=replace_sink) as write_call:
            self.assertEqual(self.invoke(self.sink), baseline)
        write_call.assert_called_once()
        self.assertEqual(list((self.root / ".raven").iterdir()), [])
        self.assertEqual(list(original_sink.iterdir()), [])
        self.assertEqual(list(self.sink.iterdir()), [])

    def test_altered_readback_discards_evidence_and_preserves_verdict(self):
        baseline = self.invoke()
        self.assertEqual(baseline[0], 0)
        open_fd = helper.os.fdopen
        altered_reads = []

        @contextmanager
        def altered_readback(stream):
            def read(size):
                data = stream.read(size)
                altered = bytes([data[0] ^ 1]) + data[1:]
                altered_reads.append(altered)
                return altered

            with stream:
                yield Mock(read=read)

        def fdopen(fd, mode, **options):
            stream = open_fd(fd, mode, **options)
            # The binary identity read borrows its descriptor with closefd=False.
            if mode == "rb" and options.get("closefd", True):
                return altered_readback(stream)
            return stream

        with patch.object(helper.os, "fdopen", side_effect=fdopen):
            self.assertEqual(self.invoke(self.sink), baseline)
        self.assertEqual(len(altered_reads), 1)
        self.assertEqual(list((self.root / ".raven").iterdir()), [])
        self.assertEqual(list(self.sink.iterdir()), [])

    def test_invalid_sinks_have_no_evidence(self):
        alias = self.sink.parent / "alias"
        alias.symlink_to(self.sink, target_is_directory=True)
        child = self.sink / "private child"
        child.mkdir(mode=0o700)
        inside = self.root / "inside"
        inside.mkdir(mode=0o700)
        for request in ("relative", alias, alias / child.name, inside, self.sink):
            with self.subTest(request=request):
                self.assertEqual(self.invoke(request)[0], 0)
                self.assertEqual(list(child.iterdir()), [])
                self.assertEqual(list(inside.iterdir()), [])
                self.assertEqual(list(self.sink.iterdir()), [child])
        child.rmdir()
        self.sink.chmod(0o755)
        self.assertEqual(self.invoke(self.sink)[0], 0)
        self.assertEqual(list(self.sink.iterdir()), [])

    def test_binary_change_discards_evidence(self):
        self.rewrite_binary = True
        self.assertEqual(self.invoke(self.sink)[0], 0)
        self.assertEqual(list(self.sink.iterdir()), [])

    def test_unreadable_snapshot_entry_preserves_upstream_verdict(self):
        read_bytes = Path.read_bytes

        def read(path):
            if path.name == "Input.lean":
                raise PermissionError("synthetic snapshot loss")
            return read_bytes(path)

        with patch.object(Path, "read_bytes", autospec=True, side_effect=read):
            baseline = self.invoke()
            self.assertEqual(baseline[0], 0)
            self.assertEqual(self.invoke(self.sink), baseline)
        self.assertEqual(list(self.sink.iterdir()), [])

    def test_missing_golden_discards_evidence(self):
        del self.expected[self.quint["id"]]
        status, stdout, stderr = self.invoke(self.sink)
        self.assertEqual(status, 1)
        self.assertIn("no golden result", stdout)
        self.assertEqual(stderr, "")
        self.assertEqual(list(self.sink.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
