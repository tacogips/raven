#!/usr/bin/python3 -I
"""Print the review areas and record the projects that use Raven.

The list of projects goes to an ignored file: names of private projects must not
reach tracked files or reports.
"""
import json
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]


def git(path, *args):
    return subprocess.run(["git", "-C", str(path), *args], capture_output=True, text=True).stdout.strip()


def consumers():
    # Raven's main checkout and the projects lie side by side.
    main = Path(git(ROOT, "worktree", "list", "--porcelain").splitlines()[0].removeprefix("worktree "))
    seen = {}
    for project in sorted(main.parent.iterdir()):
        modules = project / ".gitmodules"
        if not modules.is_file() or "raven" not in modules.read_text(errors="replace"):
            continue
        common = git(project, "rev-parse", "--path-format=absolute", "--git-common-dir")
        if common and git(project, "rev-parse", "-q", "--verify", "HEAD"):
            seen.setdefault(common, project)
    template = main.parent / "ign-template"
    return sorted({*seen.values(), *([template] if template.is_dir() else [])})


AREAS = [
    ("callers", "Work the projects do that belongs in Raven",
     "Read the mise tasks, scripts, checks, workflows and agent rules of every project in the list. Find what several "
     "of them build around Raven: setup and bootstrap scripts, output paths, environment and HOME isolation, tool "
     "lookup, Veil setup, witness and mutant runs, ITF replay, result reuse, time limits, parallel limits, freshness "
     "gates, logs. For each, say which projects have it, how the copies differ, and the smallest Raven feature that "
     "replaces them."),
    ("quality", "Implementation quality",
     "Read cli, formal, support, ir and the runtime packages. Find duplicated logic, dead code, overlong procedures, "
     "wrong or lost errors, unclear ownership of memory, processes and temporary files, races, leftovers of the old "
     "`.raven` layout and of the Java engines, options that are documented but ignored, and tests that cannot fail."),
    ("hardcode", "Hardcoded values and paths",
     "Find absolute paths, machine or user specific values, fixed ports, time limits, versions and platform "
     "assumptions that should come from one constant, an option, the configuration or the tool lookup. Include tests, "
     "documents, skills and generated files. A value that is right as a constant is not a finding."),
    ("performance", "Speed and unnecessary work",
     "Measure first: time, processes started, memory and files written of the usual commands (home, builds, verify, "
     "quint verify and refute with a cold and a warm cache, lean, ir, codegen) and of the test suites. Find repeated "
     "builds, repeated hashing or scanning, work that could run in parallel or be skipped because nothing changed, "
     "and copies that are not needed. Give numbers for every finding."),
]


def main():
    out = ROOT / ".raven/self-review"
    out.mkdir(parents=True, exist_ok=True)
    (out / "projects.txt").write_text("".join(f"{p}\n" for p in consumers()))
    print(json.dumps({"when": {}, "payload": {"areas": [{"id": i, "title": t, "brief": b} for i, t, b in AREAS]}}))


if __name__ == "__main__":
    os.umask(0o077)
    main()
