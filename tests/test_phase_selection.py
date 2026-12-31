"""Regression checks for the standalone extraction and example test gates."""

from contextlib import redirect_stdout
from io import StringIO
from itertools import product
from pathlib import Path
import subprocess
import tempfile
import os
import sys
import unittest
from unittest.mock import patch

from _port_extract_common import ROOT, TestFailure, phases_from

sys.path.insert(0, str(ROOT / "scripts"))
from check_modes import CONTROLS_VARIABLE, VARIABLE, controls
from fault_controls import Anchor, AnchorError, gate


class PhaseSelectionTests(unittest.TestCase):
    def test_selection(self):
        cases = (
            ({}, [], {"unit", "check", "diff"}),
            ({"STAGE_PHASES": "check,unit"}, [], {"check", "unit"}),
            ({}, ["unit", "diff"], {"unit", "diff"}),
            ({"STAGE_PHASES": "check"}, ["unit"], {"unit"}),
        )
        for env, argv, expected in cases:
            with self.subTest(env=env, argv=argv), patch.dict(os.environ, env, clear=True):
                self.assertEqual(phases_from("STAGE_PHASES", "unit,check,diff", argv), expected)

    def test_invalid_selection(self):
        cases = (
            ({"STAGE_PHASES": ""}, [], "STAGE_PHASES", "''"),
            ({"STAGE_PHASES": "missing"}, [], "STAGE_PHASES", "'missing'"),
            ({"STAGE_PHASES": "unit,missing"}, [], "STAGE_PHASES", "'missing'"),
            ({"STAGE_PHASES": "unit,"}, [], "STAGE_PHASES", "''"),
            ({}, [""], "arguments", "''"),
            ({}, ["missing"], "arguments", "'missing'"),
            ({}, ["unit", "missing"], "arguments", "'missing'"),
            ({}, ["unit", ""], "arguments", "''"),
        )
        for env, argv, source, invalid in cases:
            with self.subTest(env=env, argv=argv), patch.dict(os.environ, env, clear=True):
                with self.assertRaises(TestFailure) as rejected:
                    phases_from("STAGE_PHASES", "unit,check,diff", argv)
                for detail in (source, invalid, "unit,check,diff"):
                    self.assertIn(detail, str(rejected.exception))

    def test_implicit_arguments(self):
        with patch.object(sys, "argv", ["stage7_extract_quint.py", "unit"]):
            self.assertEqual(phases_from("STAGE7_PHASES", "unit,check,diff,verify,replay"), {"unit"})


class ControlModeTests(unittest.TestCase):
    def test_combinations(self):
        for release, requested in product((None, "", "1", "yes"), repeat=2):
            with self.subTest(release=release, requested=requested):
                settings = {key: value for key, value in ((VARIABLE, release), (CONTROLS_VARIABLE, requested))
                            if value is not None}
                env = {key: value for key, value in os.environ.items() if key not in (VARIABLE, CONTROLS_VARIABLE)}
                result = subprocess.run([sys.executable, "-B", ROOT / "scripts/check_modes.py", "controls"],
                                        env=env | settings, capture_output=True, text=True, timeout=1800)
                if "yes" in (release, requested):
                    self.assertEqual(result.returncode, 2, result)
                    with self.assertRaises(ValueError):
                        controls(settings)
                else:
                    expected = "1" in (release, requested)
                    self.assertIs(controls(settings), expected)
                    self.assertEqual((result.returncode, result.stdout), (0, f"{int(expected)}\n"))

    def test_control_gate(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as directory:
            root = Path(directory)
            (root / "source").write_text("good duplicate duplicate")
            good = (Anchor("good", "source", "good"),)
            runs = []
            with redirect_stdout(StringIO()) as message:
                self.assertFalse(gate("test:case", 1, good, lambda: runs.append(1), root=root, env={}))
            self.assertEqual(runs, [])
            self.assertIn("1 source anchors checked", message.getvalue())
            self.assertTrue(gate("test:case", 1, good, lambda: runs.append(1), root=root, env={VARIABLE: "1"}))
            self.assertEqual(runs, [1])
            with self.assertRaises(AnchorError) as errors:
                gate("test:case", 1, (Anchor("a", "source", "missing"), Anchor("b", "source", "duplicate")),
                     lambda: self.fail("invalid anchors ran"), root=root, env={})
            self.assertIn("found 0", str(errors.exception))
            self.assertIn("found 2", str(errors.exception))
            for real, anchors in ((0, good), (1, ())):
                with self.assertRaises(AnchorError):
                    gate("test:case", real, anchors, lambda: self.fail("invalid gate ran"), root=root, env={})


if __name__ == "__main__":
    unittest.main()
