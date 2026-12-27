"""Fake quint, lean and replay runner programs for the differential test.

The driver installs one copy of this file per tool name; `install` writes the
shebang. Each copy takes its behaviour from `fake.json` in its working directory.
"""
import json
import os
from pathlib import Path
import signal
import sys


def config():
    path = Path("fake.json")
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}


def emit(settings):
    sys.stdout.buffer.write(settings.get("stdout", "").encode("utf-8", "surrogateescape"))
    sys.stderr.buffer.write(settings.get("stderr", "").encode("utf-8", "surrogateescape"))
    sys.stdout.flush()
    sys.stderr.flush()


def finish(settings):
    if settings.get("kill"):
        os.kill(os.getpid(), signal.SIGKILL)
    if settings.get("barrier"):
        Path("barrier.ready").write_text("ready")
        os.kill(os.getpid(), signal.SIGSTOP)
    sys.exit(settings.get("status", 0))


def quint(args):
    settings = config().get("quint", {})
    out = Path(args[args.index("--out") + 1])
    source = Path(settings.get("ir", "ir.json"))
    if settings.get("write", True) and source.exists():
        out.write_bytes(source.read_bytes())
    emit(settings)
    finish(settings)


def lean(args):
    settings = config().get("lean", {})
    step = settings.get("audit" if "--run" in args else "compile", {})
    if "--run" in args:
        result = Path(args[-1])
        if step.get("write", True):
            result.write_bytes(Path(settings.get("result", "result.json")).read_bytes())
    elif step.get("write", True):
        Path(args[args.index("-o") + 1]).write_bytes(b"olean")
    emit(step)
    finish(step)


def runner(args):
    settings = config().get("runner", {})
    case = args[0]
    with open(case, "rb") as stream:
        data = stream.read().decode("utf-8", "replace")
    try:
        count = len(json.loads(data, strict=False)["states"])
    except (ValueError, KeyError, TypeError) as error:
        # A fuzzed trace: fail without a traceback, whose frames name this file.
        sys.exit(f"runner cannot read the case: {type(error).__name__}")
    counter = Path("probes")
    probes = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(probes))
    if settings.get("kill"):
        os.kill(os.getpid(), signal.SIGKILL)
    if settings.get("barrier"):
        finish(settings)
    first = settings.get("first", 3)
    if count < first or settings.get("pass"):
        sys.exit(0)
    step = settings.get("step", first - 1)
    if settings.get("last"):
        step = count - 1
    if settings.get("random") and probes % 2 == 0:
        step += 1
    action = settings.get("action", "Tick")
    if settings.get("by_count") and count < settings["by_count"]:
        action = "Other"
    line = settings.get("line", "{case} step {step} action {action}{kind}")
    kind = f" kind {settings['kind']}" if "kind" in settings else ""
    text = settings.get("before", "") + line.format(case=case, step=step, action=action, kind=kind) + "\n"
    text += "x" * settings.get("noise", 0)
    sys.stderr.buffer.write(text.encode("utf-8", "surrogateescape"))
    sys.exit(settings.get("status", 1))


def record(name):
    """A program that must never run: it only leaves a trace."""
    with open(os.environ["RAVEN_PYTHON_RECORD"], "a", encoding="utf-8") as stream:
        stream.write(name + "\n")
    sys.exit(97)


def install(directory, python):
    """Write the tools below directory. The interpreter link has no space in its
    name, so the shebang finds it through env on the PATH of the test."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    link = directory / "fake-interpreter"
    if not link.exists():
        link.symlink_to(python)
    body = Path(__file__).read_text(encoding="utf-8")
    for name in ("quint", "lean", "runner"):
        path = directory / name
        path.write_text("#!/usr/bin/env fake-interpreter\n" + body, encoding="utf-8")
        path.chmod(0o755)
    forbidden = directory / "forbidden"
    forbidden.mkdir(exist_ok=True)
    for name in ("python", "python3", "python3.13"):
        path = forbidden / name
        path.write_text("#!/usr/bin/env fake-interpreter\n" + body, encoding="utf-8")
        path.chmod(0o755)


if __name__ == "__main__":
    name = Path(sys.argv[0]).name
    if name in ("quint", "lean", "runner"):
        {"quint": quint, "lean": lean, "runner": runner}[name](sys.argv[1:])
    else:
        record(name)
