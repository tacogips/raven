"""Compare compiled Odin with independent reference results, faults and mutations."""
import os
import difflib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from check import ATTR, HERE, check


def build(root: Path, name: str, binary: Path) -> None:
    subprocess.run(["odin", "build", root / "runners" / name, f"-out:{binary}",
                    f"-collection:raven={root}", ATTR, "-define:RAVEN_RUNTIME_CHECKS=true"],
                   cwd=HERE, check=True)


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
        if not expected or actual != expected:
            delta = difflib.unified_diff(expected.decode().splitlines(True), actual.decode().splitlines(True))
            raise RuntimeError(f"{name} differs from reference\n{''.join(delta)}")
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

    original = reference("01_fixed_arrays")
    if original.replace(b"get00 1\n", b"get00 2\n", 1) == original:
        raise RuntimeError("tamper control did not change the expectation")

    name = "02_slices"
    mutant = out / "mutant"
    for path in ["spec", f"packages/{name}", f"runners/{name}"]:
        shutil.copytree(HERE / path, mutant / path)
    source = mutant / "packages" / name / "slices.odin"
    text = source.read_text()
    target = "slice_clamp_mut(b.data[lo:hi], cap)"
    if text.count(target) != 1:
        raise RuntimeError("slice mutation needs a unique target")
    source.write_text(text.replace(target, target.replace("lo:hi", "lo:hi-1")))
    build(mutant, name, mutant / "app")
    result = subprocess.run([mutant / "app"], cwd=out, capture_output=True)
    if not result.returncode or b"Invalid slice indices" not in result.stderr:
        raise RuntimeError("off-by-one mutant did not trap on the empty window")
    # Also kill a non-trapping mutant by comparing observable output.
    source.write_text(text.replace("xs[i] = cap", "xs[i] = 0"))
    build(mutant, name, mutant / "app")
    if subprocess.check_output([mutant / "app"], cwd=out) == reference(name):
        raise RuntimeError("wrong clamp value survived")
    print("PARITY NATIVE: PASS")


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
