"""Exercise trace lifetime on a prepared, externally linked checkout with real Quint and replay."""
import concurrent.futures
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".raven", prefix="retention-") as scratch:
        work = Path(scratch).resolve()
        checkout = work / "fresh project"
        checkout.mkdir()
        destination = work / "output root"
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(destination), RAVEN_RUNNER=str(ROOT / "replay"))
        env.pop("RAVEN_QUINT_KEEP_ALL", None)

        def invoke(*args, **extra):
            result = subprocess.run(
                [ROOT / "bin/raven", *args], cwd=checkout, env=dict(env, **extra),
                capture_output=True, text=True, timeout=180,
            )
            if result.returncode:
                raise RuntimeError(f"{args} failed: {result.stdout}\n{result.stderr}")
            return result.stdout

        invoke("builds", "prepare")
        home = checkout / ".raven"
        assert home.is_symlink() and home.resolve(strict=True).parent == destination
        legacy = home / "traces.legacy"
        legacy.mkdir()
        (legacy / "notes").write_text("legacy")
        (legacy / "0.itf.json").write_text("preexisting evidence")

        def sets():
            return set(home.glob("traces.*"))

        args = (ROOT / "specs/counter.qnt", "safe", "5", "10", "12345")
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            tests = [pool.submit(invoke, "quint", "test", *args) for _ in range(4)]
            for test in tests:
                assert "Replayed 5 traces" in test.result()
        assert sets() == {legacy}, f"successful tests left extra trace sets: {sets() - {legacy}}"

        invoke("quint", "test", *args, RAVEN_QUINT_KEEP_ALL="1")
        kept = sets() - {legacy}
        assert len(kept) == 1
        invoke("quint", "simulate", *args)
        simulated = sets() - kept - {legacy}
        assert len(simulated) == 1
        invoke("quint", "test", *args)
        assert sets() == kept | simulated | {legacy}
        for corpus in kept | simulated:
            assert len(list(corpus.glob("*.itf.json"))) == 5
        assert (legacy / "notes").read_text() == "legacy"
        assert (legacy / "0.itf.json").read_text() == "preexisting evidence"
        # Failed generation and replay retain their own traces and report their directory.
        def failed(*argv, **extra):
            result = subprocess.run(
                [ROOT / "bin/raven", "quint", "test", *argv], cwd=checkout,
                env=dict(env, **extra), capture_output=True, text=True, timeout=180,
            )
            assert result.returncode != 0, result.stdout + result.stderr
            assert "ITF directory .raven/traces." in result.stdout
            return result

        before = sets()
        failed(ROOT / "specs/counter.qnt", "missing_invariant", "2", "3", "42")
        assert len(sets() - before) == 1
        before = sets()
        bad_runner = work / "bad runner"
        bad_runner.mkdir()
        (bad_runner / "main.odin").write_text('package main\nimport "core:os"\nmain :: proc() { os.exit(17) }\n')
        result = failed(*args, RAVEN_RUNNER=str(bad_runner))
        assert result.returncode == 17
        failed_set = sets() - before
        assert len(failed_set) == 1 and len(list(next(iter(failed_set)).glob("*.itf.json"))) == 5

        assert not list(home.glob("runner.*"))
        print("Linked output cleaned after replay; kept, simulated and existing evidence preserved")


if __name__ == "__main__":
    main()
