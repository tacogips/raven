"""Regression checks for the standalone extraction and example test gates."""

import os
import sys
import unittest
from unittest.mock import patch

from _port_extract_common import TestFailure, phases_from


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


if __name__ == "__main__":
    unittest.main()
