import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("self_harness", Path(__file__).with_name("run.py"))
harness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(harness)


class PlacementTest(unittest.TestCase):
    def test_shadow_placement(self):
        harness.SHADOWS.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="placement space ", dir=harness.SHADOWS) as tmp:
            base = Path(tmp).resolve()
            # The launcher recognizes direct children of SHADOWS.
            with patch.object(harness, "SHADOWS", base):
                config = base / "parent config" / "raven" / "config.toml"
                config.parent.mkdir(parents=True)
                configured = base / "configured output"
                override = base / "override output"
                contents = f'[build]\nbuild-dir = "{configured}"\n'
                config.write_text(contents)
                cli = str(harness.ROOT / "bin" / "raven")
                shadows = [base / "shadow one", base / "shadow two"]
                for shadow in shadows:
                    (shadow / ".raven").mkdir(parents=True)
                    (shadow / ".raven" / "marker").write_text("staged")
                    (shadow / ".shadow-config").mkdir()
                env = {"XDG_CONFIG_HOME": str(config.parent.parent), "RAVEN_RUN_DIR": "inherited", "LEAN_PATH": "retained"}
                with patch.dict(os.environ, env):
                    for root in (None, str(override)):
                        if root is None:
                            os.environ.pop("RAVEN_BUILD_ROOT", None)
                        else:
                            os.environ["RAVEN_BUILD_ROOT"] = root
                        rc, out = harness.run("placement_parent", [cli, "builds", "path"])
                        self.assertEqual(rc, 0, out)
                        self.assertIn(str(override if root else configured), out)
                        for i, shadow in enumerate(shadows):
                            code = 'import os,json,subprocess,sys; print(subprocess.check_output([sys.executable,"-c","import os,json; print(json.dumps(dict(os.environ)))"],text=True))'
                            rc, out = harness.run(f"placement_env_{i}", [sys.executable, "-c", code], cwd=shadow, env_extra={"RAVEN_BUILD_ROOT": "extra", "RAVEN_RUN_DIR": "extra"})
                            self.assertEqual(rc, 0, out)
                            child = json.loads(out)
                            self.assertNotIn("RAVEN_BUILD_ROOT", child)
                            self.assertNotIn("RAVEN_RUN_DIR", child)
                            self.assertEqual(child["LEAN_PATH"], "retained")
                            self.assertEqual(child["HOME"], os.environ["HOME"])
                            self.assertTrue(child["PATH"].endswith(os.environ["PATH"]))
                            self.assertEqual(child["XDG_CONFIG_HOME"], str(shadow / ".shadow-config"))
                            before = (shadow / ".raven").stat().st_ino
                            for args in (["builds", "prepare"], ["home"]):
                                rc, out = harness.run(f"placement_native_{i}_{args[-1]}", [cli, *args], cwd=shadow)
                                self.assertEqual(rc, 0, out)
                            self.assertIn(str(shadow / ".raven"), out)
                            self.assertFalse((shadow / ".raven").is_symlink())
                            self.assertEqual((shadow / ".raven").stat().st_ino, before)
                            self.assertEqual((shadow / ".raven" / "marker").read_text(), "staged")
                    (shadows[0] / ".shadow-config" / "private").touch()
                    self.assertFalse((shadows[1] / ".shadow-config" / "private").exists())
                    self.assertEqual(config.read_text(), contents)
                    self.assertFalse(configured.exists())
                    self.assertFalse(override.exists())


if __name__ == "__main__":
    unittest.main()
