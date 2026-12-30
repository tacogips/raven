"""Check extraction provenance, argument agreement and output failures."""

import os
from pathlib import Path
import resource
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
GATE = ROOT / "examples/gate_controller/gate_controller.odin"
NATIVE = ROOT / "tests/parity_native"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
ADVANCED = "--fragment=advanced"
BOUND = "--quint-bound"
BACKENDS = (("quint", "//", "generated.qnt"), ("lean", "--", "Generated.lean"))


class ExtractionIO(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        parent = Path(os.environ.get("RAVEN_RUN_DIR", ROOT / ".raven"))
        parent.mkdir(exist_ok=True)
        scratch = tempfile.TemporaryDirectory(prefix="ir-extraction-io.", dir=parent)
        cls.addClassCleanup(scratch.cleanup)
        cls.scratch = Path(scratch.name).resolve()
        cls.project = cls.scratch / "project"
        cls.project.mkdir()
        (cls.project / ".raven").mkdir()
        cls.env = {
            **{k: v for k, v in os.environ.items() if not k.startswith("RAVEN_")},
            "XDG_CONFIG_HOME": str(cls.scratch / "config"),
            "RAVEN_SPEC_ROOT": str(NATIVE),
        }
        cls.mode = subprocess.check_output(
            [sys.executable, "-B", "scripts/check_modes.py", "binary"], cwd=ROOT, text=True
        ).strip()
        if binary := os.environ.get("RAVEN_TEST_BINARY"):
            cls.cli = Path(binary).resolve()
        else:
            cls.cli = cls.scratch / "raven"
            subprocess.run(["odin", "build", "cli", f"-o:{cls.mode}", f"-out:{cls.cli}"],
                           cwd=ROOT, check=True, timeout=120)
        subprocess.run([cls.cli, "ir", "build-worker"], cwd=cls.project, env=cls.env,
                       check=True, timeout=120)
        cls.worker = cls.project / ".raven/raven-ir"
        cls.entries = ([cls.cli, "ir"], [cls.worker])
        shutil.copyfile(GATE, cls.project / "gate.odin")
        shutil.copytree(NATIVE / "packages/01_fixed_arrays", cls.project / "fixed_arrays")

    def invoke(self, entry, *args, code=0, cwd=None, stdout=subprocess.PIPE, preexec_fn=None):
        result = subprocess.run([*entry, *args], cwd=cwd or self.project, env=self.env,
                                stdout=stdout, stderr=subprocess.PIPE, preexec_fn=preexec_fn,
                                timeout=120)
        self.assertEqual(result.returncode, code, (args, (result.stdout or b"")[:256], result.stderr))
        return result

    def test_bounds(self):
        source = NATIVE / "packages/06_recursion_unbounded"
        args = ["extract-quint", ADVANCED, source, BOUND, "gcd_unbounded=8"]
        once = []
        for entry in self.entries:
            with self.subTest(entry=entry):
                single = self.invoke(entry, *args).stdout
                doubled = self.invoke(entry, *args, BOUND, "gcd_unbounded=8").stdout
                once.append(single)
                self.assertIn(b"// cli-bounds: gcd_unbounded=8\n", single)
                self.assertEqual(doubled, single)
            for first, second in [(8, 13), (13, 8)]:
                with self.subTest(entry=entry, first=first, second=second):
                    error = self.invoke(entry, "extract-quint", ADVANCED, source,
                                        BOUND, f"gcd_unbounded={first}",
                                        BOUND, f"gcd_unbounded={second}", code=2)
                    self.assertEqual(error.stdout, b"")
                    self.assertIn(f"conflicting limits for gcd_unbounded: {first} and {second}".encode(),
                                  error.stderr)
        self.assertEqual(once[0], once[1])

    def test_provenance_and_renewal(self):
        checkout = self.scratch / "before move"
        checkout.mkdir()
        (checkout / ".raven").mkdir()
        (checkout / "src").mkdir()
        (checkout / "pkg").mkdir()
        source = checkout / "src" / GATE.name
        shutil.copyfile(GATE, source)
        # A sibling with the same path prefix is still external.
        external = checkout.with_name(checkout.name + "-external")
        external.mkdir()
        shutil.copyfile(GATE, external / GATE.name)
        (checkout / "external-link").symlink_to(external, target_is_directory=True)
        for backend, comment, model in BACKENDS:
            command = f"extract-{backend}"
            for entry in self.entries:
                with self.subTest(backend=backend, entry=entry):
                    absolute = self.invoke(entry, command, str(source.parent) + "/", cwd=checkout).stdout
                    relative = self.invoke(entry, command, "./src/", cwd=checkout).stdout
                    self.invoke(entry, command, source.parent, "-o", model, cwd=checkout)
                    self.invoke(entry, f"check-{backend}", "src", model, cwd=checkout)
                    self.assertEqual(absolute.splitlines()[2], f"{comment} source: src".encode())
                    self.assertEqual(absolute, relative)
                    traversals = ["pkg/../src", str(checkout / "pkg/../src"),
                                  f"../{checkout.name}/src", str(checkout / ".." / checkout.name / "src")]
                    if (checkout / "SRC").is_dir():
                        traversals += ["SRC", str(checkout / "SRC"), f"../{checkout.name.upper()}/SRC"]
                    for traversal in traversals:
                        self.invoke(entry, command, traversal, "-o", model, cwd=checkout)
                        self.assertEqual((checkout / model).read_bytes(), absolute)
                        self.invoke(entry, f"check-{backend}", traversal, model, cwd=checkout)
                        listed = self.invoke([self.cli], "verify", "--list", model, cwd=checkout)
                        self.assertIn(f"extraction   {model} (from src)".encode(), listed.stdout)
                        renewed = self.invoke(self.entries[0], command, "--all", model, cwd=checkout)
                        self.assertIn(f"current {model}".encode(), renewed.stdout)
                    single = self.invoke(entry, command, source, cwd=checkout).stdout
                    self.assertEqual(single.splitlines()[2], f"{comment} source: src/{GATE.name}".encode())
                    upper = checkout / "SRC" / (GATE.stem.upper() + GATE.suffix)
                    if upper.is_file():
                        self.assertEqual(self.invoke(entry, command, upper, cwd=checkout).stdout, single)
                    external_model = self.invoke(entry, command, f"../{external.name}", cwd=checkout)
                    self.assertEqual(external_model.stdout.splitlines()[2], f"{comment} source: {external}".encode())
                    through_link = self.invoke(entry, command, "external-link", cwd=checkout)
                    self.assertEqual(through_link.stdout, external_model.stdout)

        moved = checkout.with_name("after move")
        checkout.rename(moved)
        moved_source = moved / source.relative_to(checkout)
        with moved_source.open("a") as output:
            output.write("\n// Source mutation changes the recorded source hash.\n")
        for backend, _, model in BACKENDS:
            for entry in self.entries:
                stale = self.invoke(entry, f"check-{backend}", moved_source.parent, model, cwd=moved, code=1)
                self.assertIn(b"stale", stale.stderr)
        for backend, _, model in BACKENDS:
            first = self.invoke(self.entries[0], f"extract-{backend}", "--all", model, cwd=moved)
            self.assertIn(f"updated {model}".encode(), first.stdout)
            generated = (moved / model).read_bytes()
            second = self.invoke(self.entries[0], f"extract-{backend}", "--all", model, cwd=moved)
            self.assertIn(f"current {model}".encode(), second.stdout)
            self.assertEqual((moved / model).read_bytes(), generated)
            for entry in self.entries:
                self.invoke(entry, f"check-{backend}", moved_source.parent, model, cwd=moved)

    def test_symlink_alias_renewal(self):
        checkout = self.scratch / "alias checkout"
        checkout.mkdir()
        (checkout / ".raven").mkdir()
        shutil.copyfile(GATE, checkout / GATE.name)
        alias = checkout / "alias.odin"
        alias.symlink_to(GATE.name)
        checkout_link = self.scratch / "linked checkout"
        checkout_link.symlink_to(checkout, target_is_directory=True)
        for backend, comment, model in BACKENDS:
            for entry in self.entries:
                with self.subTest(backend=backend, entry=entry):
                    self.invoke(entry, f"extract-{backend}", alias, "-o", model, cwd=checkout)
                    generated = (checkout / model).read_bytes()
                    linked = self.invoke(entry, f"extract-{backend}", checkout_link / alias.name, cwd=checkout)
                    self.assertEqual(linked.stdout, generated)
                    self.invoke(entry, f"check-{backend}", "./alias.odin", model, cwd=checkout)
                    for _ in range(2):
                        renewal = self.invoke(self.entries[0], f"extract-{backend}", "--all", model,
                                              cwd=checkout)
                        self.assertIn(f"current {model}".encode(), renewal.stdout)
                        self.assertEqual((checkout / model).read_bytes(), generated)
                    self.assertEqual(generated.splitlines()[2], f"{comment} source: alias.odin".encode())

    def test_symlink_retargeting(self):
        checkout = self.scratch / "retarget checkout"
        checkout.mkdir()
        (checkout / ".raven").mkdir()
        for directory, increment in (("one", 1), ("two", 2)):
            target = checkout / directory / "f.odin"
            target.parent.mkdir()
            target.write_text(f"package fixture\nf :: proc(x: i32) -> i32 {{ return x + {increment} }}\n")
        alias = checkout / "f.odin"
        for backend, comment, model in BACKENDS:
            for entry in self.entries:
                with self.subTest(backend=backend, entry=entry):
                    alias.unlink(missing_ok=True)
                    alias.symlink_to("one/f.odin")
                    self.invoke(entry, f"extract-{backend}", "./f.odin", "-o", model, cwd=checkout)
                    header = (checkout / model).read_text().splitlines()[2]
                    key = f"{comment} source: "
                    self.assertTrue(header.startswith(key), header)
                    recorded_source = header[len(key):]
                    self.invoke(entry, f"check-{backend}", recorded_source, model, cwd=checkout)
                    alias.unlink()
                    alias.symlink_to("two/f.odin")
                    stale = self.invoke(entry, f"check-{backend}", recorded_source, model, cwd=checkout, code=1)
                    self.assertIn(b"stale", stale.stderr)
                    self.assertEqual(recorded_source, "f.odin")

    def test_directory_symlink_renewal_and_retargeting(self):
        checkout = self.scratch / "directory alias checkout"
        checkout.mkdir()
        (checkout / ".raven").mkdir()
        targets = ("source folder", "other folder")
        for increment, name in enumerate(targets, start=1):
            directory = checkout / name
            directory.mkdir()
            (directory / "f.odin").write_text(
                f"package fixture\nf :: proc(x: i32) -> i32 {{ return x + {increment} }}\n"
            )
        alias = checkout / "active"
        for backend, comment, model in BACKENDS:
            for entry in self.entries:
                for operand in ("active", "active/f.odin"):
                    with self.subTest(backend=backend, entry=entry, operand=operand):
                        alias.unlink(missing_ok=True)
                        alias.symlink_to(targets[0], target_is_directory=True)
                        self.invoke(entry, f"extract-{backend}", checkout / operand, "-o", model,
                                    cwd=checkout)
                        generated = (checkout / model).read_bytes()
                        header = generated.decode().splitlines()[2]
                        key = f"{comment} source: "
                        self.assertTrue(header.startswith(key), header)
                        recorded_source = header[len(key):]
                        self.invoke(entry, f"check-{backend}", recorded_source, model, cwd=checkout)

                        alias.unlink()
                        alias.symlink_to(targets[1], target_is_directory=True)
                        stale = self.invoke(entry, f"check-{backend}", recorded_source, model,
                                            cwd=checkout, code=1)
                        self.assertIn(b"stale", stale.stderr)
                        self.assertEqual(recorded_source, operand)
                        missing = f"its source is missing: {operand}".encode()
                        listed = self.invoke([self.cli], "verify", "--list", model, cwd=checkout,
                                             code=1)
                        self.assertIn(missing, listed.stdout)
                        renewed = self.invoke(self.entries[0], f"extract-{backend}", "--all", model,
                                              cwd=checkout, code=1)
                        self.assertIn(missing, renewed.stderr)
                        self.assertEqual((checkout / model).read_bytes(), generated)

    def test_failing_stdout_and_file_sink(self):
        outputs = self.project / "file-sinks"
        outputs.mkdir()
        real = outputs / "real"
        link = outputs / "link"
        link.symlink_to(real.name)

        def limit_file_size():
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_FSIZE, (512, 512))

        for entry in self.entries:
            for command in ("dump", "extract-quint", "extract-lean"):
                with self.subTest(entry=entry, command=command):
                    with (self.project / "gate.odin").open("rb") as readonly:
                        error = self.invoke(entry, command, "gate.odin", stdout=readonly, code=1)
                    self.assertIn(b"cannot write stdout", error.stderr)
            for command in ("extract-quint", "extract-lean"):
                with self.subTest(entry=entry, command=command):
                    real.write_bytes(b"previous extraction\n")
                    real.chmod(0o640)
                    error = self.invoke(entry, command, "gate.odin", "-o", "file-sinks/link",
                                        preexec_fn=limit_file_size, code=1)
                    self.assertIn(b"cannot write file-sinks/link", error.stderr)
                    self.assertEqual(real.read_bytes(), b"previous extraction\n")
                    self.assertEqual(set(outputs.iterdir()), {real, link})
                    self.assertEqual(link.readlink(), Path(real.name))
                    want = self.invoke(entry, command, "gate.odin").stdout
                    self.invoke(entry, command, "gate.odin", "-o", "file-sinks/link")
                    self.assertEqual(real.read_bytes(), want)
                    self.assertEqual(real.stat().st_mode & 0o777, 0o640)
                    self.assertEqual(link.readlink(), Path(real.name))
                    self.invoke(entry, command, "gate.odin", "-o", os.devnull)
                    if Path("/dev/full").exists():
                        error = self.invoke(entry, command, "gate.odin", "-o", "/dev/full", code=1)
                        self.assertIn(b"cannot write /dev/full", error.stderr)

    def test_parent_traversal_after_symlink(self):
        checkout = self.scratch / "parent traversal checkout"
        checkout.mkdir()
        (checkout / ".raven").mkdir()
        for increment, directory in enumerate((checkout, checkout / "one", checkout / "two")):
            (directory / "src").mkdir(parents=True)
            (directory / "src/f.odin").write_text(
                f"package fixture\nf :: proc(x: i32) -> i32 {{ return x + {increment} }}\n"
            )
            if directory != checkout:
                (directory / "child").mkdir()
        alias = checkout / "active"
        operand = "active/../src"
        for backend, comment, model in BACKENDS:
            for entry in self.entries:
                with self.subTest(backend=backend, entry=entry):
                    alias.unlink(missing_ok=True)
                    alias.symlink_to("one/child", target_is_directory=True)
                    self.invoke(entry, f"extract-{backend}", operand, "-o", model, cwd=checkout)
                    header = (checkout / model).read_text().splitlines()[2]
                    self.assertEqual(header, f"{comment} source: {operand}")
                    self.invoke(entry, f"check-{backend}", operand, model, cwd=checkout)
                    alias.unlink()
                    alias.symlink_to("two/child", target_is_directory=True)
                    stale = self.invoke(entry, f"check-{backend}", operand, model, cwd=checkout, code=1)
                    self.assertIn(b"stale", stale.stderr)

    def test_native_output_collisions(self):
        outputs = self.project / "overlapping-native"
        outputs.mkdir()
        driver = outputs / "driver.odin"
        expected = outputs / "driver.expected"
        link = outputs / "vectors"
        link.symlink_to(expected.name)
        directory_alias = self.project / "output-alias"
        directory_alias.symlink_to(outputs, target_is_directory=True)
        for backend, _, _ in BACKENDS:
            for entry in self.entries:
                for existing in (False, True):
                    for path in (driver, expected):
                        path.unlink(missing_ok=True)
                        if existing:
                            path.write_bytes(b"previous output\n")
                    targets = [driver, expected, link, directory_alias / expected.name]
                    if outputs.with_name(outputs.name.upper()).is_dir():
                        targets.append(outputs / expected.name.upper())
                    for target in targets:
                        with self.subTest(backend=backend, entry=entry, existing=existing, target=target):
                            error = self.invoke(entry, f"{backend}-vectors", ADVANCED, "fixed_arrays",
                                                "--count", "2", "--native", outputs / "driver",
                                                "--native-import", "fixture:fixed_arrays", "-o", target, code=1)
                            self.assertIn(b"overlapping output destinations", error.stderr)
                            self.assertEqual(link.readlink(), Path(expected.name))
                            if existing:
                                self.assertEqual(driver.read_bytes(), b"previous output\n")
                                self.assertEqual(expected.read_bytes(), b"previous output\n")
                            self.assertEqual(set(outputs.iterdir()), {link, driver, expected} if existing else {link})

    def test_second_native_output_failure(self):
        outputs = self.project / "failed-native"
        outputs.mkdir()
        driver = outputs / "driver.odin"
        expected = outputs / "driver.expected"
        vectors = outputs / "vectors"
        driver.write_bytes(b"previous driver\n")
        vectors.write_bytes(b"previous vectors\n")
        expected.mkdir()
        marker = expected / "keep"
        marker.write_bytes(b"existing entry\n")
        for backend in ("quint", "lean"):
            for entry in self.entries:
                with self.subTest(backend=backend, entry=entry):
                    error = self.invoke(entry, f"{backend}-vectors", ADVANCED, "fixed_arrays",
                                        "--count", "2", "--native", "failed-native/driver",
                                        "--native-import", "fixture:fixed_arrays",
                                        "-o", "failed-native/vectors", code=1)
                    self.assertIn(b"failed-native/driver.expected", error.stderr)
                    self.assertEqual(driver.read_bytes(), b"previous driver\n")
                    self.assertEqual(vectors.read_bytes(), b"previous vectors\n")
                    self.assertEqual(marker.read_bytes(), b"existing entry\n")
                    self.assertEqual(set(outputs.iterdir()), {driver, expected, vectors})

    def test_native_unicode_destinations(self):
        outputs = self.project / "unicode-native"
        outputs.mkdir()
        prefix = outputs / "caf\u00e9"
        driver = prefix.with_suffix(".odin")
        expected = prefix.with_suffix(".expected")
        equivalent = outputs / "cafe\u0301.expected"
        distinct = outputs / "caf\u00e8.expected"
        expected.touch()
        equivalent_names = equivalent.exists()
        expected.unlink()
        for backend, _, _ in BACKENDS:
            for entry in self.entries:
                for target in (equivalent, distinct):
                    overlaps = equivalent_names and target == equivalent
                    with self.subTest(backend=backend, entry=entry, target=target, overlaps=overlaps):
                        result = self.invoke(entry, f"{backend}-vectors", ADVANCED, "fixed_arrays",
                                             "--count", "2", "--native", prefix,
                                             "--native-import", "fixture:fixed_arrays", "-o", target,
                                             code=int(overlaps))
                        if overlaps:
                            self.assertIn(b"overlapping output destinations", result.stderr)
                            self.assertEqual(list(outputs.iterdir()), [])
                        else:
                            self.assertEqual(len(list(outputs.iterdir())), 3)
                            self.assertNotEqual(expected.read_bytes(), target.read_bytes())
                            for file in (driver, expected, target):
                                file.unlink()

    def test_native_parity_and_source_mutant(self):
        source = self.project / "fixed_arrays/fixed_arrays.odin"
        original = source.read_text()
        old = "return g.cells[r][c]"
        self.assertEqual(original.count(old), 1)
        self.addCleanup(source.write_text, original)
        results = []
        for version, code in [("original", original), ("mutant", original.replace(old, old + " ~ i16(1)"))]:
            source.write_text(code)
            outputs = self.project / version
            outputs.mkdir()
            prefix = f"{version}/driver"
            artifacts = []
            for entry in self.entries:
                self.invoke(entry, "quint-vectors", ADVANCED, "fixed_arrays", "--seed", "3",
                            "--count", "2", "--native", prefix, "--native-import", "fixture:fixed_arrays",
                            "-o", f"{version}/vectors.qnt")
                artifacts.append(tuple((outputs / name).read_bytes()
                                       for name in ("driver.odin", "driver.expected", "vectors.qnt")))
            self.assertEqual(artifacts[0], artifacts[1])
            native = self.scratch / f"native-{version}"
            subprocess.run(["odin", "build", outputs / "driver.odin", "-file", f"-o:{self.mode}",
                            ATTR, f"-collection:fixture={self.project}", f"-out:{native}"],
                           cwd=self.project, check=True, timeout=120)
            actual = subprocess.check_output([native, "all"], cwd=self.project, timeout=120)
            expected = [line for line in artifacts[0][1].splitlines() if b" F:" not in line]
            self.assertEqual(actual.splitlines(), expected)
            results.append(actual.splitlines()[0])
        self.assertEqual(results, [b"0 R:256", b"0 R:257"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
