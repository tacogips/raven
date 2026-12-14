"""Check the public vector CLI against real native calls and invalid options."""
from pathlib import Path
import subprocess
import tempfile


def main():
    name = "04_loop_while_decreases"
    source = f"tests/parity_native/packages/{name}"
    with tempfile.TemporaryDirectory(dir=".raven", prefix="native flags ") as tmp:
        directory = Path(tmp)
        prefix = directory / "generated driver"
        native = ["--native", str(prefix), "--native-import", f"raven:packages/{name}"]
        for command, options in [
            ("check", native),
            ("lean-vectors", native[:2]),
            ("quint-vectors", native[2:]),
            ("lean-vectors", native[:3] + ['invalid"path']),
        ]:
            proc = subprocess.run(
                ["bin/raven-ir", command, "--fragment=advanced", source, *options],
                capture_output=True, text=True,
            )
            if proc.returncode != 2 or "native" not in proc.stderr or any(directory.iterdir()):
                raise RuntimeError(f"invalid native options were not rejected cleanly: {proc}")

        for backend in ("quint", "lean"):
            subprocess.run([
                "bin/raven-ir", f"{backend}-vectors", "--fragment=advanced", "--count", "8",
                "--seed", "7", *native, source, "-o", directory / backend,
            ], check=True)
            driver = prefix.with_suffix(".odin")
            reference = prefix.with_suffix(".expected")
            rows = reference.read_text().splitlines()
            executable = directory / f"run-{backend}"
            subprocess.run([
                "odin", "build", driver, "-file", f"-out:{executable}",
                "-collection:raven=tests/parity_native", "-custom-attribute:raven_checked,raven_wrap",
            ], check=True)
            actual = subprocess.check_output([executable, "all"], text=True, timeout=60)
            expected = [row for row in rows if " F:" not in row]
            if not expected or actual.splitlines() != expected:
                raise RuntimeError(f"{backend} driver output differs from IR expectations")
            print(f"{backend} driver passed {len(expected)} in-domain calls out of {len(rows)} vectors")
            driver.unlink()
            reference.unlink()


if __name__ == "__main__":
    main()
