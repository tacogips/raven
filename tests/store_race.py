"""Run nine owned workers against a private program store and reap every child."""

import argparse
from pathlib import Path
import signal
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "tests/store_race/worker"
LIMIT = 1024 * 1024


def until(deadline):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("program store stress deadline expired")
    return remaining


def run(argv, logfile, deadline):
    with logfile.open("w") as log:
        print([str(x) for x in argv], file=log, flush=True)
        try:
            result = subprocess.run(argv, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=until(deadline))
        except subprocess.TimeoutExpired:
            print("timed out", file=log)
            raise
        print(f"exit {result.returncode}", file=log)
    if result.returncode:
        raise RuntimeError(f"{logfile} exited {result.returncode}")


def race(binary, directory, deadline, *, control=False):
    store = directory / "store"
    stop = directory / "stop"
    active = {}

    def start(mode):
        path = directory / f"worker-{mode}.log"
        with path.open("a") as log:
            child = subprocess.Popen([binary, store, mode, stop], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        active[child] = path
        return child

    def finish(child, *, killed=False):
        if killed:
            child.kill()
        rc = child.wait(until(deadline))
        path = active.pop(child)
        output = path.read_text()
        with path.open("a") as log:
            print(f"exit {rc}", file=log)
        wanted = -signal.SIGKILL if killed else 0
        if rc != wanted:
            raise RuntimeError(f"{path} exited {rc}\n{output}")
        return output

    killed = 0
    try:
        workers = [start(str(i)) for i in range(8)]
        crash = start("crash")
        now = time.monotonic()
        end = min(deadline, now + (38 if control else 20))
        restart = now + 0.5
        while time.monotonic() < end:
            for child in [*workers, crash]:
                if child.poll() is not None:
                    finish(child)
                    raise RuntimeError("worker stopped before the stop signal")
            now = time.monotonic()
            if now >= restart:
                finish(crash, killed=True)
                killed += 1
                crash = start("crash")
                restart = now + 0.5
            time.sleep(min(0.025, until(deadline)))
        stop.touch()
        finish(crash, killed=True)
        killed += 1
        counts = [tuple(map(int, finish(child).split())) for child in workers]
        published, discarded = map(sum, zip(*counts, strict=True))
    finally:
        for child in active:
            child.kill()
        for child, path in active.items():
            rc = child.wait()
            with path.open("a") as log:
                print(f"exit {rc}", file=log)

    run([binary, store, "clean", stop], directory / "cleanup.log", deadline)
    used = sum(path.stat().st_size for path in (store / "objects").rglob("*") if path.is_file())
    if published < 200 or discarded == 0 or killed == 0 or used > LIMIT:
        raise AssertionError((published, discarded, killed, used))
    return published, discarded, killed, used


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--control-worker", type=Path)
    args = parser.parse_args()
    begin = time.monotonic()
    control = args.control_worker is not None
    deadline = begin + (40 if control else 60)
    directory = Path(tempfile.mkdtemp(prefix="store-race.", dir=ROOT / ".raven"))
    print(f"Complete logs under {directory}", flush=True)
    binary = args.control_worker
    if binary is None:
        binary = directory / "worker"
        run(["odin", "check", PACKAGE, "-vet"], directory / "check.log", deadline)
        run(["odin", "build", PACKAGE, "-vet", "-o:none", f"-out:{binary}"], directory / "build.log", deadline)
    published, discarded, killed, used = race(binary, directory, deadline, control=control)
    print(f"{published} published, {discarded} discarded, {killed} killed, {used} bytes retained "
          f"in {time.monotonic() - begin:.2f} s")


if __name__ == "__main__":
    main()
