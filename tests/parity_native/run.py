"""Compare compiled Odin with independent reference results, faults and mutations."""
import os
import difflib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from check import ATTR, HERE, check

ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from fault_controls import Anchor, gate

SLICE_PACKAGE = "02_slices"
SLICE_SOURCE = f"packages/{SLICE_PACKAGE}/slices.odin"
SLICE_CONTROLS = (
    ("off-by-one", "slice_clamp_mut(b.data[lo:hi], cap)", "slice_clamp_mut(b.data[lo:hi-1], cap)"),
    ("wrong-clamp", "xs[i] = cap", "xs[i] = 0"),
)


class ParityMismatch(RuntimeError):
    pass


def compare(name: str, actual: bytes, expected: bytes) -> None:
    if not expected or actual != expected:
        delta = difflib.unified_diff(expected.decode().splitlines(True), actual.decode().splitlines(True))
        raise ParityMismatch(f"{name} differs from reference\n{''.join(delta)}")


def build(root: Path, name: str, binary: Path) -> None:
    package = root / "runners" / name
    flags = [f"-collection:raven={root}", ATTR, "-define:RAVEN_RUNTIME_CHECKS=true"]
    subprocess.run(["odin", "check", package, "-vet", *flags], cwd=HERE, check=True, timeout=1800)
    subprocess.run(["odin", "build", package, f"-out:{binary}", "-o:none", *flags],
                   cwd=HERE, check=True, timeout=1800)


def reference(name: str, *args: str) -> bytes:
    return subprocess.check_output([sys.executable, "-I", HERE / "reference.py",
                                    name.split("_")[0], *args], cwd=HERE)


def verify(out: Path) -> None:
    check()
    names = sorted(p.name for p in (HERE / "packages").iterdir() if p.is_dir())
    if names != sorted(p.name for p in (HERE / "runners").iterdir() if p.is_dir()):
        raise RuntimeError("runner and package lists differ")
    for name in names:
        binary = out / name
        build(HERE, name, binary)
        actual = subprocess.check_output([binary], cwd=out)
        (out / f"{name}.actual").write_bytes(actual)
        expected = reference(name)
        compare(name, actual, expected)
        print(name, len(actual.splitlines()), "lines agree", flush=True)
        for line in reference(name, "--faults").decode().splitlines():
            _, ident, kind, trap = line.split()
            if trap == "yes":
                result = subprocess.run([binary, f"fault:{ident}"], cwd=out, capture_output=True)
                if result.returncode in (0, 64):
                    raise RuntimeError(f"{name} {ident} {kind} did not trap")
            elif trap != "no":
                raise ValueError(line)
            print(name, ident, kind, "native trap" if trap == "yes" else "model only")

    name = "01_fixed_arrays"
    original = reference(name)
    tampered = original.replace(b"get00 1\n", b"get00 2\n", 1)
    if tampered == original:
        raise RuntimeError("tamper control did not change the expectation")
    try:
        compare(name, (out / f"{name}.actual").read_bytes(), tampered)
    except ParityMismatch:
        print(f"{name}: tampered independent expectation rejected", flush=True)
    else:
        raise RuntimeError("native comparison accepted the tampered expectation")

    gate("test:native", len(names),
         [Anchor(label, SLICE_SOURCE, old) for label, old, _ in SLICE_CONTROLS],
         lambda: slice_controls(out), root=HERE)
    print("PARITY NATIVE: PASS")


def slice_controls(out: Path) -> None:
    name = SLICE_PACKAGE
    mutant = out / "mutant"
    for path in ("spec", f"packages/{name}", f"runners/{name}"):
        shutil.copytree(HERE / path, mutant / path)
    source = mutant / SLICE_SOURCE
    text = source.read_text()
    for label, old, new in SLICE_CONTROLS:
        source.write_text(text.replace(old, new))
        build(mutant, name, mutant / "app")
        result = subprocess.run([mutant / "app"], cwd=out, capture_output=True, timeout=1800)
        if label == "off-by-one":
            if not result.returncode or b"Invalid slice indices" not in result.stderr:
                raise RuntimeError("off-by-one mutant did not trap on the empty window")
        else:
            if result.returncode:
                raise RuntimeError("wrong-clamp mutant failed before the comparison")
            try:
                compare(name, result.stdout, reference(name))
            except ParityMismatch:
                continue
            raise RuntimeError("wrong clamp value survived")


if __name__ == "__main__":
    scratch = HERE.parents[1] / ".raven"
    scratch.mkdir(exist_ok=True)
    if output := os.environ.get("PARITY_NATIVE_OUT"):
        directory = Path(output).resolve()
        directory.mkdir(parents=True, exist_ok=False)
        verify(directory)
    else:
        with tempfile.TemporaryDirectory(prefix="native.", dir=scratch) as directory:
            verify(Path(directory))
