"""Regression tests for evidence from the current Quint REPL invocation."""

from collections import deque
from contextlib import redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SOURCE = Path(__file__).resolve()
E4_INPUT = (
    "(flip({ first: T_mode_off, second: 255 }), toggle({ first: T_mode_off, second: 4 }), "
    "flip({ first: T_mode_on, second: 255 }), toggle({ first: T_mode_on, second: 4 }), true)"
)
E4_ANSWER = (
    "( { fault: false, ret: { first: T_mode_on, second: 255 } }, "
    "{ fault: false, ret: T_mode_on, st: { first: T_mode_on, second: 4 } }, "
    "{ fault: false, ret: { first: T_mode_off, second: 0 } }, "
    "{ fault: false, ret: T_mode_off, st: { first: T_mode_off, second: 5 } }, true )"
)
E4_RAW = (
    b'Quint REPL 0.35.1 (using the Rust backend)\n'
    b'Type ".exit" to exit, or ".help" for more information\n'
    b'>>> (\n'
    b'  { fault: false, ret: { first: T_mode_on, second: 255 } },\n'
    b'  { fault: false, ret: T_mode_on, st: { first: T_mode_on, second: 4 } },\n'
    b'  { fault: false, ret: { first: T_mode_off, second: 0 } },\n'
    b'  { fault: false, ret: T_mode_off, st: { first: T_mode_off, second: 5 } },\n'
    b'  true\n)\n>>> \n'
)
EDIT = "s/old/new/"


def framed(*answers):
    return ("banner\n" + "".join(f">>> {answer}\n" for answer in answers) + ">>> \n").encode()


class ReplEvidence(unittest.TestCase):
    def setUp(self):
        scratch = SOURCE.parents[3] / ".raven"
        scratch.mkdir(exist_ok=True)
        self.root = Path(self.enterContext(
            tempfile.TemporaryDirectory(prefix="repl-evidence-", dir=scratch)
        )).resolve()
        copied = self.root / "tests/adversarial/quint/run.py"
        copied.parent.mkdir(parents=True)
        shutil.copyfile(SOURCE.with_name("run.py"), copied)
        shutil.copyfile(SOURCE.parents[2] / "scratch.py", self.root / "tests/scratch.py")
        self.addCleanup(os.chdir, Path.cwd())
        self.enterContext(patch.object(sys, "argv", [str(copied)]))
        self.enterContext(patch.dict(os.environ))
        for key in ("RAVEN_COMPARE_TYPESCRIPT", "RAVEN_QUINT_CMD_TIMEOUT"):
            os.environ.pop(key, None)
        spec = importlib.util.spec_from_file_location("quint_repl_evidence_subject", copied)
        self.h = importlib.util.module_from_spec(spec)
        self.enterContext(patch.dict(sys.modules, {spec.name: self.h}))
        spec.loader.exec_module(self.h)
        self.addCleanup(self.h._scratch.close)
        self.addCleanup(self.h._logf.close)
        self.commands = deque()
        self.repl_calls = []
        self.enterContext(patch.object(self.h.subprocess, "run", self.child))
        self.addCleanup(self.assertFalse, self.commands)
        self.console = self.enterContext(redirect_stdout(io.StringIO()))

    def child(self, argv, *, stdout, stderr, stdin, cwd, timeout):
        self.assertTrue(self.commands, f"unexpected command: {argv}")
        expected, output, status, expected_cwd, expected_stdin, files = self.commands.popleft()
        self.assertEqual(argv, expected)
        self.assertEqual(cwd, expected_cwd)
        self.assertEqual(timeout, 900)
        if expected_stdin is not None:
            path, contents = expected_stdin
            self.assertEqual(stdin.name, str(self.root / path))
            self.assertEqual(stdin.read(), contents)
            self.assertEqual(stderr, subprocess.STDOUT)
            self.repl_calls.append(argv)
        if output:
            stdout.flush()
            stdout.buffer.write(output)
            stdout.buffer.flush()
        for path, contents in files:
            self.write(path, contents)
        if isinstance(status, BaseException):
            raise status
        return subprocess.CompletedProcess(argv, status)

    def write(self, path, contents):
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)

    def command(self, argv, *, output=b"", status=0, cwd=None, stdin=None, files=()):
        self.commands.append((argv, output, status, cwd, stdin, files))

    def repl(self, inp, lines, output, *, status=0, qnt="q/fx.qnt", backend="rust"):
        path = Path(qnt)
        self.command(["quint", "repl", "--backend", backend, "-r", f"{path.name}::fx"],
                     output=output, status=status, cwd=str(path.parent),
                     stdin=(inp, "".join(line + "\n" for line in lines).encode()))

    def raw(self, count, output, status=0):
        lines = ["value"] * count
        self.h.wr("input", lines)
        self.repl("input", lines, output, status=status)
        return self.h.repl_raw("q/fx.qnt", "fx", "input", "rust", "got", phase="batch")

    def eval(self, expressions=("call",), expectations=("1",)):
        self.h.wr("expressions", expressions)
        self.h.wr("expectations", expectations)
        return self.h.repl_eval("q/fx.qnt", "fx", "expressions", "expectations", "rust", "got")

    def script_fixture(self, name, native=b"call\t1\n", *, d=None, base=None, documented=None):
        d = d or f"{self.h.FXDIR}/{name}"
        base = base or f"{self.h.TMP}/out/{name}"
        if d.startswith(self.h.FXDIR):
            self.write(f"{d}/case.odin", b"package fx\n// old marker\n")
            if native is not None:
                self.write(f"{d}/native.odin", b"package main\n")
            if documented is not None:
                self.write(f"{d}/documented.tsv", documented)
        self.command(["odin", "check", f"{d}/case.odin", "-file", "-no-entry-point", *self.h.FLAGS])
        if native is not None:
            self.command(["odin", "build", d, f"-out:{base}.bin", "-o:none", *self.h.FLAGS])
            self.command([base + ".bin"], output=native)
        qnt = f"{base}.q/fx.qnt"
        self.command([self.h.IR, "extract-quint", f"{d}/case.odin", "-o", qnt],
                     files=[(qnt, b"module fx { /* old */ }\n")])
        self.command(["quint", "typecheck", qnt])
        return base, qnt

    def script_sensitivity(self, count=44):
        base = f"{self.h.TMP}/out/c01_arith"
        self.write(f"{base}.q/fx.qnt", b"old\n")
        inp = f"{base}.rust.batch.in"
        self.h.wr(inp, ["(call, true)"] * count)
        self.h.wr(f"{base}.rust.batch.want", ["(1, true)"] * count)
        return base, inp

    def sens_repl(self, base, inp, ident, output, status=0):
        self.repl(inp, self.h.rdlines(inp), output, status=status, qnt=f"{base}.sens.{ident}.q/fx.qnt")

    def test_healthy_framing(self):  # U1
        self.h.wr("input", [E4_INPUT])
        self.repl("input", [E4_INPUT], E4_RAW)
        result = self.h.repl_raw("q/fx.qnt", "fx", "input", "rust", "got", phase="batch")
        self.assertEqual((result.status, result.submitted, result.prompts), (0, 1, 2))
        self.assertTrue(result.terminated)
        self.assertEqual(result.reasons, ())
        self.assertEqual(result.answers, (E4_ANSWER,))
        self.assertEqual(self.h.rdlines("got"), [E4_ANSWER])
        self.assertEqual(Path("got.raw").read_bytes(), E4_RAW)
        self.assertEqual(len(self.repl_calls), 1)

        # The full closing prompt is sufficient even without its newline.
        transcript = b"\x1b[31mbanner\x1b[0m\n>>> (1,\n 2)\n>>> {a:\n 3}\n>>> [4,\n 5]\n\x1b[32m>>> \x1b[0m"
        result = self.raw(3, transcript)
        self.assertEqual((result.status, result.prompts, result.terminated), (0, 4, True))
        self.assertEqual(result.reasons, ())
        self.assertEqual(result.answers, ("(1, 2)", "{a: 3}", "[4, 5]"))

    def test_batch_requires_complete_terminal_prompt_before_comparison(self):  # U2
        for tail in (b"(1, tru", b"(1, true)", b"(1, true)\n>>"):
            with self.subTest(tail=tail), patch.object(self.h, "_nows", side_effect=AssertionError("compared")):
                self.repl("got.batch.in", ["(call, true)"], b"banner\n>>> " + tail)
                failure = self.eval()
                self.assertEqual((failure.phase, failure.status, failure.prompts), ("batch", 0, 1))
                self.assertEqual(failure.reasons, ("no terminal prompt after the last answer",))
                self.assertFalse(Path("got").exists())
                self.assertFalse(Path("got.redo.in").exists())
        self.assertEqual(len(self.repl_calls), 3)

    def test_fixture_rejects_truncated_redo(self):  # U3 / N2
        base, qnt = self.script_fixture("q_redo")
        self.repl(f"{base}.rust.batch.in", ["(call, true)"], framed("(2, true)"), qnt=qnt)
        self.repl(f"{base}.rust.redo.in", ["call"], b"banner\n>>> (1, 2", qnt=qnt)
        with patch.object(self.h, "compare", side_effect=AssertionError("compared")):
            self.h.fixture("redo", "q_redo")
        self.assertEqual(self.h.BROKEN_IDS, {"redo"})
        self.assertFalse(self.h.PASS_IDS | self.h.DEFECT_IDS)
        self.assertEqual(len(self.repl_calls), 2)
        logged = self.console.getvalue()
        self.assertIn("phase=redo, status=0", logged)
        self.assertIn(f"raw={base}.rust.redo.got.raw", logged)
        self.assertEqual(self.h.P_DETAIL, f"{base}.rust.repl.fail")

    def test_sensitivity_rejects_truncated_last_answer(self):  # U4
        base, inp = self.script_sensitivity()
        truncated = framed(*(["(1, true)"] * 43)) + b"(1, 2"
        self.sens_repl(base, inp, "cut", truncated)
        with patch.object(self.h, "_nows", side_effect=AssertionError("scored")):
            self.h.sensitivity("cut", "c01_arith", EDIT)
        self.sens_repl(base, inp, "whole", framed(*(["(1, true)"] * 43), "(2, true)"))
        self.h.sensitivity("whole", "c01_arith", EDIT)
        self.assertEqual(self.h.BROKEN_IDS, {"cut"})
        self.assertEqual(self.h.PASS_IDS, {"whole"})
        self.assertIn("1 of 44 call tuples differ", self.console.getvalue())
        self.assertIn("submitted=44, prompts=44, answers=44, terminal prompt=no", self.console.getvalue())
        self.assertIn(f"raw={base}.sens.cut.got.raw", self.console.getvalue())

    def test_status_fails_even_with_complete_matching_answers(self):  # U5
        statuses = (1, -9, subprocess.TimeoutExpired("quint", 900), OSError("bad launch"))
        for index, (status, text) in enumerate(zip(statuses, ("1", "-9", "124 (harness timeout value",
                                                             "127 (harness launch failure value"))):
            with self.subTest(status=status):
                batch = framed("(1, true)")
                redo = framed("1")
                self.repl("got.batch.in", ["(call, true)"], batch, status=status)
                failure = self.eval()
                self.check_status(failure, "batch", batch, text)

                self.repl("got.batch.in", ["(call, true)"], framed("(2, true)"))
                self.repl("got.redo.in", ["call"], redo, status=status)
                failure = self.eval()
                self.check_status(failure, "redo", redo, text)

                ident = f"status-{index}"
                base, inp = self.script_sensitivity(2)
                sens = framed("(1, true)", "(1, true)")
                self.sens_repl(base, inp, ident, sens, status=status)
                with patch.object(self.h, "_nows", side_effect=AssertionError("scored")):
                    self.h.sensitivity(ident, "c01_arith", EDIT)
                self.assertIn(ident, self.h.BROKEN_IDS)
                detail = Path(f"{base}.sens.{ident}.repl.fail").read_text(encoding="utf-8")
                self.assertIn(f"phase=sensitivity, status={text}", detail)
                if isinstance(status, OSError):
                    self.assertIn("cannot run quint: bad launch", detail)
                else:
                    self.assertIn(ascii(sens.decode()), detail)
                self.assertTrue(Path(f"{base}.sens.{ident}.got.raw").read_bytes().startswith(sens))

        for output in (b"", b"banner\n>>> (1, 2"):
            with self.subTest(output=output):
                failure = self.raw(1, output, 1)
                self.assertIn("REPL returned nonzero status", failure.reasons)
                self.assertIn("no terminal prompt after the last answer", failure.reasons)
                self.assertEqual(Path(failure.raw).read_bytes(), output)

    def check_status(self, result, phase, raw, status):
        self.assertEqual(result.phase, phase)
        detail = self.h.repl_failure_detail("case", result, "detail")
        self.assertIn(f"status={status}", detail[0])
        self.assertTrue(Path(result.raw).read_bytes().startswith(raw))
        self.assertIn("REPL returned nonzero status", result.reasons)
        if result.status == 127:
            self.assertIn("cannot run quint: bad launch", detail[2])
        else:
            self.assertEqual(result.reasons, ("REPL returned nonzero status",))
            self.assertTrue(result.terminated)

    def test_counts_and_blank_answers(self):  # U6
        cases = (
            (b"", 0, (), "no prompt"),
            (b"just a banner\n", 0, (), "no prompt"),
            (framed("1"), 2, ("1",), "too few answers"),
            (framed("1", "2", "3"), 4, ("1", "2", "3"), "too many answers"),
            (framed(" \t", "2"), 3, ("", "2"), "blank answer at index 1"),
            (framed("1", " \t"), 3, ("1", ""), "blank answer at index 2"),
        )
        for output, prompts, answers, reason in cases:
            with self.subTest(output=output):
                failure = self.raw(2, output)
                self.assertEqual((failure.prompts, failure.answers), (prompts, answers))
                self.assertIn(reason, failure.reasons)
                self.assertEqual(self.h.rdlines("got"), list(answers))

    def test_cannot_read_current_raw_output(self):  # U6
        def remove_raw_after_launch(*args, **kwargs):
            status = run(*args, **kwargs)
            Path(kwargs["out"]).unlink()
            return status

        run = self.h.run
        with patch.object(self.h, "run", remove_raw_after_launch):
            missing = self.raw(1, framed("1"))

        def deny_raw_read(path):
            if path == Path("got.raw"):
                raise PermissionError("unreadable raw")
            return read_bytes(path)

        read_bytes = Path.read_bytes
        with patch.object(Path, "read_bytes", deny_raw_read):
            unreadable = self.raw(1, framed("1"))

        for failure in (missing, unreadable):
            self.assertEqual(failure.status, 0)
            self.assertIsNone(failure.prompts)
            self.assertIsNone(failure.terminated)
            self.assertIn("cannot read raw transcript", failure.reasons[0])
            self.assertIsNone(failure.raw_text)
        self.assertFalse(Path("got").exists())

    def test_redo_submits_only_ordered_differing_batches(self):  # U7
        for count, differing in ((41, {1}), (121, {0, 2}), (41, set())):
            with self.subTest(count=count, differing=differing):
                expressions = [f"call({i})" for i in range(count)]
                expected = [str(i) for i in range(count)]
                inputs, answers = [], []
                redo_in, redo_out = [], []
                for j, i in enumerate(range(0, count, 40)):
                    inputs.append("(" + ", ".join(expressions[i:i + 40]) + ", true)")
                    if j in differing:
                        redo_in.extend(expressions[i:i + 40])
                        redo_out.extend(expected[i:i + 40])
                        answers.append("different")
                    else:
                        answers.append("(" + ", ".join(expected[i:i + 40]) + ", true)")
                self.repl("got.batch.in", inputs, framed(*answers))
                if differing:
                    self.repl("got.redo.in", redo_in, framed(*redo_out))
                before = len(self.repl_calls)
                self.assertIsNone(self.eval(expressions, expected))
                self.assertEqual(len(self.repl_calls) - before, 2 if differing else 1)
                self.assertEqual(self.h.rdlines("got.redo.batches"), [str(j + 1) for j in sorted(differing)])
                self.assertEqual(self.h.rdlines("got"), expected)
                self.assertEqual(self.h.rdlines("got.redo.got.x"), redo_out)

    def test_zero_inputs_and_mismatched_expectations_never_launch(self):  # U7
        self.assertIn("no submitted lines", self.eval([], []).reasons)
        failure = self.eval(["one", "two"], ["1"])
        self.assertEqual(failure.phase, "batch")
        self.assertIsNone(failure.status)
        self.assertIn("2 expressions", failure.reasons[0])
        self.assertIn("1 expectations", failure.reasons[0])
        self.assertEqual(self.repl_calls, [])

    def test_stale_outputs_are_never_reused(self):  # U8
        suffixes = ("", ".batch.got", ".batch.got.raw", ".redo.in", ".redo.got",
                    ".redo.got.raw", ".redo.got.x", ".redo.batches", ".repl.fail", ".diff")
        for suffix in suffixes:
            self.write("got" + suffix, framed("STALE"))
        self.repl("got.batch.in", ["(call, true)"], b"current\n>>> (1, true)")
        failure = self.eval()
        self.assertIn("current", failure.raw_text)
        self.assertNotIn("STALE", failure.raw_text)
        for suffix in ("", ".redo.in", ".redo.got", ".redo.got.raw", ".redo.got.x", ".redo.batches"):
            self.assertFalse(Path("got" + suffix).exists(), suffix)

        # run() itself cannot set a status when setup raises before launch.
        for suffix in (".batch.got", ".batch.got.raw"):
            self.write("got" + suffix, framed("STALE"))
        with patch.object(self.h, "run", side_effect=PermissionError("setup denied")):
            failure = self.eval()
        self.assertIsNone(failure.status)
        detail = self.h.repl_failure_detail("case", failure, "got.repl.fail")
        self.assertIn("status=unavailable", detail[0])
        self.assertIn("setup denied", detail[0])
        self.assertNotIn("STALE", "\n".join(detail))
        self.assertFalse(Path("got.batch.got.raw").exists())

        self.repl("got.batch.in", ["(call, true)"], framed("(2, true)"))
        self.repl("got.redo.in", ["call"], b">>> stale redo")
        self.assertEqual(self.eval().phase, "redo")
        self.assertTrue(Path("got.redo.got.raw").exists())
        self.repl("got.batch.in", ["(call, true)"], framed("(1, true)"))
        self.assertIsNone(self.eval())
        self.assertEqual(self.h.rdlines("got"), ["1"])
        self.assertFalse(Path("got.redo.got.raw").exists())
        self.assertEqual(Path("got.redo.got.x").read_bytes(), b"")
        self.assertEqual(len(self.repl_calls), 4)

    def test_failure_reports_current_backend_and_fixture(self):  # U8 / N2
        base, qnt = self.script_fixture("q_previous")
        self.repl(f"{base}.rust.batch.in", ["(call, true)"], b">>> PREVIOUS", qnt=qnt)
        self.h.fixture("previous", "q_previous")
        offset = len(self.console.getvalue())

        self.h.BACKENDS = ["rust", "typescript"]
        base, qnt = self.script_fixture("q_second_backend")
        for backend in self.h.BACKENDS:
            for suffix in ("", ".diff", ".repl.fail", ".batch.got.raw", ".redo.got.raw"):
                self.write(f"{base}.{backend}{suffix}", framed("STALE"))
        self.repl(f"{base}.rust.batch.in", ["(call, true)"], framed("(1, true)"), qnt=qnt)
        self.repl(f"{base}.typescript.batch.in", ["(call, true)"], b">>> CURRENT", qnt=qnt, backend="typescript")
        with patch.object(self.h, "compare", side_effect=AssertionError("compared")):
            self.h.fixture("second", "q_second_backend")
        report = self.console.getvalue()[offset:]
        self.assertIn("backend=typescript, phase=batch, status=0", report)
        self.assertIn(f"raw={base}.typescript.batch.got.raw", report)
        self.assertIn("CURRENT", report)
        for old in ("STALE", "PREVIOUS", "q_previous", f"{base}.rust.batch.got.raw"):
            self.assertNotIn(old, report)
        self.assertEqual(self.h.P_DETAIL, f"{base}.typescript.repl.fail")
        self.assertNotIn("STALE", Path(self.h.P_DETAIL).read_text(encoding="utf-8"))

    def test_short_final_output_uses_last_transcript_for_diagnostics(self):  # U9
        real_write = self.h.wr

        def truncate(path, lines):
            real_write(path, [] if path == "got" else lines)

        for redo in (False, True):
            with self.subTest(redo=redo), patch.object(self.h, "wr", truncate):
                self.repl("got.batch.in", ["(call, true)"], framed("(2, true)" if redo else "(1, true)"))
                phase = "batch"
                if redo:
                    self.repl("got.redo.in", ["call"], framed("1"))
                    phase = "redo"
                failure = self.eval()
                self.assertEqual((failure.phase, failure.status), ("final", 0))
                self.assertEqual(failure.raw, f"got.{phase}.got.raw")
                self.assertIn("expected 1 final lines, got 0", failure.reasons[0])

    def test_fixture_mismatch_and_control_verdicts(self):  # U10 / N2
        for name, documented in (("q_mismatch", None), ("q_ctl", b"ctl_call\t3\tctl\n")):
            with self.subTest(name=name):
                base, qnt = self.script_fixture(name, documented=documented)
                calls = ["call"] if documented is None else ["call", "ctl_call"]
                self.repl(f"{base}.rust.batch.in", [f"({', '.join(calls)}, true)"], framed("different"), qnt=qnt)
                values = ["2"] if documented is None else ["1", "4"]
                self.repl(f"{base}.rust.redo.in", calls, framed(*values), qnt=qnt)
                self.h.fixture(name, name)
        self.assertEqual(self.h.DEFECT_IDS, {"q_mismatch"})
        self.assertEqual(self.h.BROKEN_IDS, {"q_ctl"})

    def test_documented_values_and_vectors_still_run_after_comparison(self):  # U10 / N2
        name = "c_control"
        base, qnt = self.script_fixture(name, documented=b"# documented fault\nbad_call\tFault\n")
        self.repl(f"{base}.rust.batch.in", ["(call, bad_call, true)"], framed("(1, Fault, true)"), qnt=qnt)
        vectors = f"{base}.q/fx_vectors.qnt"
        self.command([self.h.IR, "quint-vectors", "--seed", "7", "--count", "40",
                      f"{self.h.FXDIR}/{name}/case.odin", "-o", vectors],
                     files=[(vectors, b"  run vec_0 = true\n")])
        self.command(["quint", "test", "--match", "^vec_", "--main", "fx_vectors", vectors],
                     output=b"  1 passing\n")
        self.h.fixture("control", name)
        self.assertEqual(self.h.PASS_IDS, {"control", "control.vec"})
        self.assertIn("native Odin on 1 calls, documented faults on 1", self.console.getvalue())

    def test_unexpected_rejected_states_keep_their_verdicts(self):  # U10 / N2
        base, qnt = self.script_fixture("q_rejected")
        self.repl(f"{base}.rust.batch.in", ["(call, true)"], b">>> (1, true)", qnt=qnt)
        self.h.rejected("failed", "q_rejected", 1, "E_EXPECTED")
        self.script_fixture("q_noexprs", native=None)
        self.h.rejected("empty", "q_noexprs", 1, "E_EXPECTED")
        self.assertEqual(self.h.DEFECT_IDS, {"failed", "empty"})
        self.assertFalse(self.h.BROKEN_IDS)
        self.assertIn("expected a rejection (E_EXPECTED), got state 'repl-fail'", self.console.getvalue())
        self.assertIn(f"raw={base}.rust.batch.got.raw", self.console.getvalue())
        self.assertIn("expected a rejection (E_EXPECTED), got state 'noexprs'", self.console.getvalue())
        self.assertEqual(len(self.repl_calls), 1)

    def test_failed_mutant_earns_no_credit_and_next_mutant_runs(self):  # U10 / N2
        name = "c_mutants"
        fx = f"{self.h.FXDIR}/{name}"
        out = f"{self.h.TMP}/out/{name}"
        self.write(f"{fx}/case.odin", b"package fx\n// old marker\n")
        self.write(f"{fx}/native.odin", b"package main\n")
        self.write(f"{fx}/mutations.sed", b"s/old/failed/\ns/old/succeeded/\n")
        self.write(f"{out}.want", b"1\n")
        for index, value in ((1, "2"), (2, "1")):
            base, qnt = self.script_fixture(name, native=f"call\t{value}\n".encode(),
                                            d=f"{self.h.TMP}/mut/{name}.{index}", base=f"{out}.m{index}")
            self.repl(f"{base}.rust.batch.in", ["(call, true)"], framed(f"({value}, true)"),
                      status=1 if index == 1 else 0, qnt=qnt)
        backends = self.h.BACKENDS = ["rust", "typescript"]
        self.h.mutants("mut", name)
        self.assertIs(self.h.BACKENDS, backends)
        self.assertEqual(self.h.BROKEN_IDS, {"mut", "mut.1"})
        self.assertEqual(self.h.PASS_IDS, {"mut.2"})
        self.assertFalse(Path(f"{out}.m1.rust.diff").exists())
        report = self.console.getvalue()
        self.assertIn("mut.1: mutant 's/old/failed/': REPL failed", report)
        self.assertIn(f"raw={out}.m1.rust.batch.got.raw", report)
        self.assertIn(f"no mutant of {name} changes the native output", report)

    def test_sensitivity_threshold_and_preconditions(self):  # U10
        base, inp = self.script_sensitivity(2)
        for ident, answers in (("zero", ("(1, true)", "(1, true)")),
                               ("some", ("(7, true)", "(1, true)")),
                               ("all", ("(7, true)", "(7, true)"))):
            self.sens_repl(base, inp, ident, framed(*answers))
            self.h.sensitivity(ident, "c01_arith", EDIT)
        self.h.sensitivity("noedit", "c01_arith", "s/absent/new/")
        self.h.wr(inp, ["(call, true)"])
        self.h.sensitivity("unequal", "c01_arith", EDIT)
        self.h.wr(inp, [])
        self.h.wr(f"{base}.rust.batch.want", [])
        self.h.sensitivity("empty", "c01_arith", EDIT)
        Path(inp).unlink()
        self.h.sensitivity("missing", "c01_arith", EDIT)
        self.assertEqual(len(self.repl_calls), 3)
        self.assertEqual(self.h.PASS_IDS, {"some"})
        self.assertEqual(self.h.BROKEN_IDS, {"zero", "all", "noedit", "unequal", "empty", "missing"})
        self.assertIn(inp, self.console.getvalue())

    def test_finish_exit_precedence(self):  # U10
        self.h.pass_("pass", "agrees")
        self.assertEqual(self.h.finish(), 0)
        self.h.defect("defect", "differs")
        self.assertEqual(self.h.finish(), 1)
        self.h.broken("broken", "repl-fail")
        self.assertEqual(self.h.finish(), 2)

    def test_detail_is_visible_even_when_detail_file_cannot_be_written(self):  # U11 / N2
        base, qnt = self.script_fixture("q_visible")
        raw = b"a" * 400 + b"MIDDLE\n" + b"b" * 400
        self.repl(f"{base}.rust.batch.in", ["(call, true)"], raw, qnt=qnt)
        detail = f"{base}.rust.repl.fail"
        Path(detail).mkdir(parents=True)
        self.h.fixture("visible", "q_visible")
        stdout = self.console.getvalue()
        self.assertEqual(Path(self.h.LOG).read_text(encoding="utf-8"), stdout)
        self.assertIn("phase=batch, status=0", stdout)
        self.assertIn(f"raw={base}.rust.batch.got.raw", stdout)
        self.assertIn(f"cannot write REPL detail {detail}", stdout)
        self.assertIn(f"raw transcript start: {ascii('a' * 400)}", stdout)
        self.assertIn(f"raw transcript end: {ascii('b' * 400)}", stdout)
        self.assertIn("<7 characters omitted>", stdout)
        self.assertNotIn("MIDDLE", stdout)
        self.assertEqual(Path(f"{base}.rust.batch.got.raw").read_bytes(), raw)


if __name__ == "__main__":
    unittest.main()
