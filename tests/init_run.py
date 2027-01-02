"""Acceptance tests of `raven init` (docs/migration/raven-init.md, section 8).

  python -B tests/init_run.py           cases I1-I16 and I18-I23, then the mutation controls M1-M7
  python -B tests/init_run.py replay    model trace replay, then its coverage (I17)
  python -B tests/init_run.py coverage  the consumer of `replay`; reads RAVEN_TRACE_DIR
  python -B tests/init_run.py cases I4 M2  only the named ones

Run from the repository root with bin/raven built. Expected values come from the repository
files, hashlib and literals, never from the output of `raven init`. Independent cases run in
at most two workers, each in its own directory below .raven with a space in its path.
"""

from __future__ import annotations

import concurrent.futures as futures
from contextlib import ExitStack, contextmanager
import errno
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import stat
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from fault_controls import Anchor, gate
import tempfile
import time
import traceback

from _port_base_common import veil_home

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / "bin/raven"
TIMEOUT = 1800
INIT_TIMEOUT = 15
WORKERS = 2
MODEL = "specs/init_publish.qnt"
STEP1 = "15dfed5a8bc4a1f932357a1de2b3c5ca445a7133"
IR_WORKER_ERROR = "the IR worker must be built but `odin version` failed"
UNUSED_LEAN = ["lean-odin/Audit.lean", "lean-odin/audit_axioms.py", "lean-odin/bindings.py"]
UNUSED_FILE = "raven does not read it; it may be removed"
UNUSED_TREE = "tool files of another raven version; it may be removed"

FRESH_OUTPUT = """created quint-odin/.gitignore
created quint-odin/contract.odin
created quint-odin/driver.odin
created quint-odin/itf.odin
created quint-odin/json_strict.odin
created quint-odin/replay.odin
raven init: 6 changes
"""
IMPORT_NAMES = [".gitignore", "contract.odin", "driver.odin", "itf.odin", "json_strict.odin", "replay.odin"]
NOTE = "note: vendor/raven/quint-odin is a second copy; one program must import only one of them\n"


class Failed(Exception):
    pass


def require(condition: bool, what: str) -> None:
    if not condition:
        raise Failed(what)


def real_tool(name: str) -> str:
    found = subprocess.run(["mise", "which", name], cwd=ROOT, capture_output=True, text=True, timeout=TIMEOUT)
    path = found.stdout.strip() if found.returncode == 0 else shutil.which(name)
    require(bool(path), f"cannot find {name}")
    return path


class Lab:
    def __init__(self, scratch: Path):
        self.scratch = scratch
        self.tools = {name: real_tool(name) for name in ("python", "odin", "quint", "lean")}
        self.quint_home = os.environ.get("QUINT_HOME") or str(Path.home() / ".quint")
        base = {k: v for k, v in os.environ.items() if not k.startswith("RAVEN_")}
        directories = list(dict.fromkeys(str(Path(p).parent) for p in self.tools.values()))
        base["PATH"] = os.pathsep.join(directories + [base.get("PATH", "")])
        home = scratch / "home"
        home.mkdir()
        base.update(
            HOME=str(home),
            XDG_CONFIG_HOME=str(home / "config"),
            RAVEN_BUILD_ROOT=str(scratch / "builds"),
            RAVEN_TOOL_LEAN=self.tools["lean"],
            QUINT_HOME=self.quint_home,
            RAVEN_VEIL_HOME=veil_home(),
        )
        self.env = base

    def project(self, name: str) -> Path:
        path = Path(tempfile.mkdtemp(prefix=f"{name} ", dir=self.scratch)) / "my project"
        path.mkdir()
        return path

    def run(self, args: list, cwd: Path, env: dict | None = None, raven: Path = RAVEN, *, timeout: int = TIMEOUT):
        return subprocess.run([str(raven), *map(str, args)], cwd=cwd, env=env or self.env, capture_output=True, text=True, errors="replace", timeout=timeout)

    def command(self, argv: list, cwd: Path, env: dict | None = None):
        return subprocess.run([str(a) for a in argv], cwd=cwd, env=env or self.env, capture_output=True, text=True, errors="replace", timeout=TIMEOUT)

    def ok(self, args: list, cwd: Path, env: dict | None = None, **kw):
        r = self.run(args, cwd, env, **kw)
        require(r.returncode == 0, f"raven {' '.join(map(str, args))} exit {r.returncode}\n{r.stdout}\n{r.stderr}")
        return r


def shown(r) -> str:
    return f"exit {r.returncode}\nstdout:\n{r.stdout}\nstderr:\n{r.stderr}"


def snapshot(root: Path, identity: bool = False, skip: tuple = ()) -> dict:
    """Every entry below root without following links; identity adds inode and time."""
    out = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            path = Path(directory) / name
            rel = str(path.relative_to(root))
            if rel.split(os.sep)[0] in skip:
                continue
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                value = ("link", os.readlink(path))
            elif stat.S_ISREG(info.st_mode):
                value = ("file", hashlib.sha256(path.read_bytes()).hexdigest())
            else:
                value = ("other", stat.S_IFMT(info.st_mode))
            out[rel] = value + ((info.st_ino, info.st_mtime_ns) if identity else ())
    return out


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def import_source(name: str) -> bytes:
    return b"*\n" if name == ".gitignore" else (ROOT / "quint-odin" / name).read_bytes()


def computed_output(project: Path, root: Path | str) -> Path:
    resolved = project.resolve()
    slug = re.sub(r"[^A-Za-z0-9_.-]+", "-", resolved.name)[:64].strip(".-") or "project"
    return Path(root).resolve() / f"{slug}-{hashlib.sha256(os.fsencode(resolved)).hexdigest()[:16]}"


def manifest_of(entries: dict, state: str = "ready") -> str:
    lines = sorted((name, digest) for name, digests in entries.items() for digest in digests)
    return f"raven-support 1\nstate {state}\n" + "".join(f"{digest} {name}\n" for name, digest in lines)


def shipped_entries() -> dict:
    return {name: [hashlib.sha256(import_source(name)).hexdigest()] for name in IMPORT_NAMES}


# ------------------------------------------------------------------ cases

def i1(lab: Lab) -> None:
    project = lab.project("i1")
    r = lab.ok(["init"], project)
    require(r.stdout == FRESH_OUTPUT and r.stderr == "", shown(r))
    for name in IMPORT_NAMES:
        require((project / "quint-odin" / name).read_bytes() == import_source(name), f"{name} differs from the repository")
    require(sorted(os.listdir(project / "quint-odin")) == sorted(IMPORT_NAMES + [".raven-support"]), "unexpected entries")
    require((project / "quint-odin/.raven-support").read_text() == manifest_of(shipped_entries()), "manifest differs from hashlib")
    before = snapshot(project, identity=True)
    r = lab.ok(["init"], project)
    require(r.stdout == "raven init: up to date\n", shown(r))
    require(snapshot(project, identity=True) == before, "the second init wrote something")
    r = lab.ok(["init", "--check"], project)
    require(r.stdout == "raven init: up to date\n" and r.stderr == "", shown(r))
    (project / "quint-odin/driver.odin").write_text("old driver\n")
    entries = shipped_entries()
    entries["driver.odin"] = [hashlib.sha256(b"old driver\n").hexdigest()]
    (project / "quint-odin/.raven-support").write_text(manifest_of(entries))
    r = lab.run(["init", "--check"], project)
    require(r.returncode == 1 and r.stderr == "stale quint-odin/driver.odin\nraven: project setup is not current; run raven init\n", shown(r))


def i2(lab: Lab) -> None:
    project = lab.project("i2")
    builds = lab.scratch / "builds-i2"
    builds.mkdir()
    empty = lab.scratch / "no tools"
    empty.mkdir(exist_ok=True)
    for path in (None, str(empty)):
        env = dict(lab.env, RAVEN_BUILD_ROOT=str(builds))
        if path:
            env["PATH"] = path
        r = lab.run(["init", "--check"], project, env)
        lines = [f"missing quint-odin/{n}" for n in IMPORT_NAMES]
        require(r.returncode == 1 and r.stdout == "" and r.stderr == "\n".join(lines) + "\nraven: project setup is not current; run raven init\n", shown(r))
        require(snapshot(project) == {} and snapshot(builds) == {}, "--check created something")


def tool_list() -> list:
    """The tool tree by the rules of section 5."""
    paths = []
    for directory in ("ir", "ir/args", "ir/cmd", "ir/kernel"):
        paths += [f"{directory}/{p.name}" for p in (ROOT / directory).glob("*.odin") if not p.name.endswith("_test.odin")]
    paths += ["lean-odin/runtime.c", "tests/parity_native/spec/spec.odin"]
    return sorted(paths)


def tool_digest(paths: list) -> str:
    h = hashlib.sha256()
    for path in paths:
        data = (ROOT / path).read_bytes()
        h.update(path.encode() + b"\0" + str(len(data)).encode() + b"\0" + data)
    return h.hexdigest()[:16]


def publish(lab: Lab, project: Path, env: dict | None = None, **kw):
    """The first build of the IR worker publishes the tool tree; without odin it then fails."""
    env = dict(env or lab.env, RAVEN_TOOL_ODIN=str(lab.scratch / "no such odin"))
    r = lab.run(["ir", "build-worker"], project, env, **kw)
    require(r.returncode == 1 and IR_WORKER_ERROR in r.stderr or "was changed" in r.stderr, shown(r))
    return r


def i3(lab: Lab) -> None:
    project = lab.project("i3")
    r = lab.ok(["init"], project)
    text = r.stdout + r.stderr
    require(str(ROOT) not in text and str(lab.scratch) not in text, "init output names a path outside the project")
    publish(lab, project)
    paths = tool_list()
    support = computed_output(project, lab.env["RAVEN_BUILD_ROOT"]) / "support"
    require(os.listdir(support) == [tool_digest(paths)], f"tool tree names {os.listdir(support)}")
    tree = support / tool_digest(paths)
    found = sorted(str(p.relative_to(tree)) for p in tree.rglob("*") if p.is_file())
    require(found == paths, f"tool tree differs: {set(found) ^ set(paths)}")
    for path in paths:
        require((tree / path).read_bytes() == (ROOT / path).read_bytes(), f"{path} differs")
    embedded = paths + [f"quint-odin/{n}" for n in IMPORT_NAMES[1:]]
    require(sum(len((ROOT / p).read_bytes()) for p in embedded) <= 2 * 1024 * 1024, "embedded data is above 2 MiB")


FAKE_PYTHON = """#!{python}
import json, os, sys
with open(os.environ["FAKE_LOG"], "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\\n")
sys.exit(97)
"""


def fake_python(lab: Lab, directory: Path, env: dict | None = None) -> dict:
    """An environment whose PATH starts with a python that records its arguments and fails."""
    directory.mkdir(parents=True)
    for name in ("python", "python3", "python3.13"):
        write(directory / name, FAKE_PYTHON.format(python=lab.tools["python"]))
        (directory / name).chmod(0o755)
    env = dict(env or lab.env)
    env["PATH"] = str(directory) + os.pathsep + env["PATH"]
    env["FAKE_LOG"] = str(directory / "log")
    return env


def python_log(env: dict) -> list:
    log = Path(env["FAKE_LOG"])
    return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []


RUNNER = """#!{python}
import json, sys
states = json.load(open(sys.argv[1]))["states"]
if len(states) >= 2:
    print(f"{{sys.argv[1]}} step 1 action Tick", file=sys.stderr)
    sys.exit(1)
"""


def shrink_inputs(lab: Lab, directory: Path) -> None:
    """A trace of three states and a runner (absolute interpreter) that fails from the second."""
    write(directory / "t.json", '{"vars":["i"],"states":[{"i":0},{"i":1},{"i":2}]}\n')
    write(directory / "r", RUNNER.format(python=lab.tools["python"]))
    (directory / "r").chmod(0o755)


def kv_lease(directory: Path) -> None:
    """The inputs of check-codegen: the example and the spec its manifest names."""
    shutil.copytree(ROOT / "examples/kv_lease", directory / "examples/kv_lease", ignore=shutil.ignore_patterns(".raven"))
    write(directory / "specs/kv_lease.qnt", (ROOT / "specs/kv_lease.qnt").read_text())


def layout(lab: Lab, kind: str) -> Path:
    project = lab.project("layout-" + kind)
    (project / "vendor").mkdir()
    os.symlink(ROOT, project / "vendor/raven")
    if kind == "A":
        os.symlink("vendor/raven/quint-odin", project / "quint-odin")
        os.symlink("vendor/raven/ir", project / "ir")
        # ir/ir_test.odin, which the worker build parses through the link, imports this example.
        shutil.copytree(ROOT / "examples/gate_controller", project / "examples/gate_controller", ignore=shutil.ignore_patterns(".raven"))
        write(project / "lean-odin/lean.odin", "package lean_odin\n")
        for name in ("Audit.lean", "audit_axioms.py", "bindings.py", "runtime.c"):
            os.symlink(f"../vendor/raven/lean-odin/{name}", project / "lean-odin" / name)
    elif kind == "B":
        os.symlink("vendor/raven/lean-odin", project / "lean-odin")
        os.symlink("vendor/raven/quint-odin", project / "quint-odin")
    write(project / "proofs/V.lean", "theorem v : True := trivial\n")
    kv_lease(project)
    shrink_inputs(lab, project)
    return project


def layout_case(lab: Lab, kind: str, raven: Path = RAVEN) -> None:
    project = layout(lab, kind)
    lab.ok(["builds", "prepare"], project, raven=raven)
    before = snapshot(project, skip=(".raven", "_apalache-out"))
    r = lab.ok(["init"], project, raven=raven)
    after = snapshot(project, skip=(".raven", "_apalache-out"))
    if kind == "C":
        added = {k for k in after if k not in before}
        require(added == {"quint-odin"} | {f"quint-odin/{n}" for n in IMPORT_NAMES + [".raven-support"]}, f"C added {added}")
        require({k: v for k, v in after.items() if k in before} == before and NOTE in r.stdout, shown(r))
    else:
        require(after == before, f"layout {kind} changed: {set(after.items()) ^ set(before.items())}")
        require("kept quint-odin (link)\n" in r.stdout, shown(r))
    lines = [f"unused {name}: {UNUSED_FILE}\n" for name in UNUSED_LEAN]
    if kind == "A":
        check = lab.ok(["init", "--check"], project, raven=raven)
        for result in (r, check):
            require("".join(lines) in result.stdout, shown(result))
            for name in ("ir", "lean-odin/runtime.c", "quint-odin"):
                require(f"kept {name} (link)\n" in result.stdout, shown(result))
    else:
        require("unused " not in r.stdout, shown(r))
    env = fake_python(lab, project.parent / "fakes")
    lab.ok(["quint", "check-codegen", "examples/kv_lease/raven.model.json"], project, env, raven=raven)
    lab.ok(["quint", "shrink", "t.json", "o.json", "--runner", "./r"], project, env, raven=raven)
    lab.ok(["lean", "prove", "proofs/V.lean"], project, env, raven=raven)
    if kind == "A":
        lab.ok(["ir", "build-worker"], project, env, raven=raven)
    require(python_log(env) == [], f"layout {kind} ran python: {python_log(env)}")
    require(not (project / ".raven/support").exists(), "a linked layout published the tool tree")


def i4(lab: Lab) -> None:
    repository = {d: snapshot(ROOT / d) for d in ("quint-odin", "ir", "lean-odin")}
    for kind in "ABC":
        layout_case(lab, kind)
    for d, state in repository.items():
        require(snapshot(ROOT / d) == state, f"init wrote into the repository {d}")


def refused(lab: Lab, project: Path, names: list, args: list = ["init"]) -> str:
    before = snapshot(project)
    r = lab.run(args, project)
    require(r.returncode == 1, shown(r))
    for name in names:
        require(f"refused {name}: " in r.stderr, f"{name} is not refused\n{shown(r)}")
    require("raven: nothing was changed\n" in r.stderr, shown(r))
    require(snapshot(project) == before, "a refused init wrote something")
    require(not os.path.lexists(project / ".raven") and not os.path.lexists(project / "_apalache-out"), "storage was made")
    return r.stderr


def i5(lab: Lab) -> None:
    project = lab.project("i5")
    for name in ("quint-odin", "ir", "lean-odin"):
        os.symlink("vendor/raven/" + name, project / name)
    text = refused(lab, project, ["quint-odin", "ir", "lean-odin"])
    require("initialise the Raven submodule" in text, text)
    refused(lab, project, ["quint-odin", "ir", "lean-odin"], ["init", "--check"])
    single = lab.project("i5-runtime")
    (single / "lean-odin").mkdir()
    os.symlink("../vendor/raven/lean-odin/runtime.c", single / "lean-odin/runtime.c")
    text = refused(lab, single, ["lean-odin/runtime.c"])
    require("initialise the Raven submodule" in text, text)


def i6(lab: Lab) -> None:
    project = lab.project("i6")
    write(project / "ir/cmd/main.odin", "package main\n")
    write(project / "cli/build_paths.py", "\n")
    for name in ("Audit.lean", "audit_axioms.py", "bindings.py", "runtime.c", "lean.odin"):
        write(project / "lean-odin" / name, "\n")
    write(project / "quint-odin/itf.odin", "package quint_odin\n")
    text = refused(lab, project, ["ir", "cli", "lean-odin/runtime.c", "quint-odin"])
    require("lean.odin" not in text, text)
    require(not any(name in text for name in UNUSED_LEAN), text)
    require("refused quint-odin: not written by raven init; move the directory out of the project\n" in text, text)
    for kind, name in (("ir/cmd/main.odin", "ir"), ("cli/build_paths.py", "cli"), ("cli/raven-builds.md", "cli"), ("lean-odin/runtime.c", "lean-odin/runtime.c")):
        single = lab.project("i6-single")
        write(single / kind, "\n")
        refused(lab, single, [name])
    project = lab.project("i6-unused")
    for name in UNUSED_LEAN:
        write(project / name, "old\n")
    before = snapshot(project)
    r = lab.ok(["init"], project)
    require("".join(f"unused {name}: {UNUSED_FILE}\n" for name in UNUSED_LEAN) in r.stdout, shown(r))
    after = snapshot(project)
    require({k: v for k, v in after.items() if k in before} == before, "an unused file changed")
    r = lab.ok(["init", "--check"], project)
    require(r.stdout.count("unused ") == 3 and r.stdout.endswith("raven init: up to date\n") and r.stderr == "", shown(r))


def i7(lab: Lab) -> None:
    project = lab.project("i7")
    lab.ok(["init"], project)
    entries = shipped_entries()
    (project / "quint-odin/driver.odin").write_text("old driver\n")
    entries["driver.odin"] = [hashlib.sha256(b"old driver\n").hexdigest()]
    (project / "quint-odin/.raven-support").write_text(manifest_of(entries))
    (project / "quint-odin/itf.odin").write_text("edited\n")
    before = snapshot(project, identity=True)
    r = lab.run(["init"], project)
    require(r.returncode == 1 and "refused quint-odin/itf.odin: " in r.stderr and r.stdout == "", shown(r))
    require(snapshot(project, identity=True) == before, "something was written")


def older_release(project: Path, lab: Lab) -> None:
    lab.ok(["init"], project)
    entries = shipped_entries()
    for name in ("contract.odin", "replay.odin"):
        text = f"older {name}\n".encode()
        (project / "quint-odin" / name).write_bytes(text)
        entries[name] = [hashlib.sha256(text).hexdigest()]
    (project / "quint-odin/gone.odin").write_bytes(b"package quint_odin\n")
    entries["gone.odin"] = [hashlib.sha256(b"package quint_odin\n").hexdigest()]
    (project / "quint-odin/.raven-support").write_text(manifest_of(entries))


def i8(lab: Lab) -> None:
    project = lab.project("i8")
    older_release(project, lab)
    r = lab.run(["init", "--check"], project)
    require(r.returncode == 1 and r.stderr == "stale quint-odin/contract.odin\nobsolete quint-odin/gone.odin\nstale quint-odin/replay.odin\nraven: project setup is not current; run raven init\n", shown(r))
    r = lab.ok(["init"], project)
    require(r.stdout == "updated quint-odin/contract.odin\nremoved quint-odin/gone.odin\nupdated quint-odin/replay.odin\nraven init: 3 changes\n", shown(r))
    require(not (project / "quint-odin/gone.odin").exists(), "obsolete file stays")
    require((project / "quint-odin/.raven-support").read_text() == manifest_of(shipped_entries()), "manifest")


def i9(lab: Lab) -> None:
    project = lab.project("i9")
    lab.ok(["init"], project)
    (project / "quint-odin/.raven-support").write_text(manifest_of(shipped_entries(), "writing"))
    (project / "quint-odin/replay.odin").unlink()
    (project / "quint-odin/.raven-new.0123456789abcdef").write_text("partial")
    r = lab.run(["init", "--check"], project)
    require(r.returncode == 1 and "unfinished quint-odin\nmissing quint-odin/replay.odin\n" in r.stderr, shown(r))
    r = lab.ok(["init"], project)
    require(r.stdout == "created quint-odin/replay.odin\nraven init: 1 change\n", shown(r))
    require((project / "quint-odin/.raven-new.0123456789abcdef").exists(), "a foreign temporary file was removed")
    lab.ok(["init", "--check"], project)


def i10(lab: Lab) -> None:
    project = lab.project("i10")
    project.chmod(0o555)
    try:
        r = lab.run(["init"], project)
        require(r.returncode == 1 and r.stderr.strip() != "" and snapshot(project) == {}, shown(r))
    finally:
        project.chmod(0o755)
    project = lab.project("i10-import")
    lab.ok(["init"], project)
    (project / "quint-odin/driver.odin").unlink()
    (project / "quint-odin").chmod(0o555)
    try:
        r = lab.run(["init"], project)
        require(r.returncode == 1 and "raven: cannot write quint-odin/.raven-support:" in r.stderr, shown(r))
    finally:
        (project / "quint-odin").chmod(0o755)
    lab.ok(["init"], project)


def i11(lab: Lab) -> None:
    project = lab.project("i11")
    installation = project.parent / "read only"
    installation.mkdir()
    raven = installation / "raven"
    shutil.copy2(RAVEN, raven)
    raven.chmod(0o555)
    installation.chmod(0o555)
    try:
        r = lab.ok(["init"], project, raven=raven)
        require(r.stdout == FRESH_OUTPUT, shown(r))
        r = publish(lab, project, raven=raven)
        output = computed_output(project, lab.env["RAVEN_BUILD_ROOT"])
        require(IR_WORKER_ERROR in r.stderr and (output / "support").is_dir(), shown(r))

        fresh = lab.project("i11-bootstrap")
        env = fake_python(lab, fresh.parent / "fakes")
        script = fresh / "scripts/build_raven.py"
        prefix = b"# Written by raven init; raven init updates it. sha256 "
        body = (ROOT / "support/build_raven.py").read_bytes()
        expected = prefix + hashlib.sha256(body).hexdigest().encode() + b"\n" + body
        lab.ok(["init", "--build-script"], fresh, env, raven=raven, timeout=INIT_TIMEOUT)
        require(script.read_bytes() == expected, "copied raven installed different bootstrap bytes")
        lab.ok(["init", "--check"], fresh, env, raven=raven, timeout=INIT_TIMEOUT)

        older = b"# older bootstrap\n"
        managed = prefix + hashlib.sha256(older).hexdigest().encode() + b"\n" + older
        script.write_bytes(managed)
        r = lab.run(["init", "--check"], fresh, env, raven=raven, timeout=INIT_TIMEOUT)
        require(r.returncode == 1 and "stale scripts/build_raven.py" in r.stderr, shown(r))
        require(script.read_bytes() == managed, "init --check changed the older managed script")
        lab.ok(["init"], fresh, env, raven=raven, timeout=INIT_TIMEOUT)
        require(script.read_bytes() == expected, "copied raven did not restore the exact bootstrap bytes")
        lab.ok(["init", "--check"], fresh, env, raven=raven, timeout=INIT_TIMEOUT)
        invocations = python_log(env)
        require(invocations == [], f"copied raven started python: {invocations}")
    finally:
        installation.chmod(0o755)


def i12(lab: Lab) -> None:
    project = lab.project("i12")
    storage = project.parent / "other storage"
    storage.mkdir()
    os.symlink(storage, project / ".raven")
    env = dict(lab.env)
    del env["RAVEN_BUILD_ROOT"]
    r = lab.ok(["init"], project, env)
    require("created .raven\n" not in r.stdout and "created _apalache-out\n" in r.stdout, shown(r))
    require(os.readlink(project / ".raven") == str(storage), "the link was replaced")
    publish(lab, project, env=env)
    require((storage / "support").is_dir(), "the tool tree is not in the linked storage")
    lab.ok(["init", "--check"], project, env)


def i13(lab: Lab) -> None:
    project = lab.project("i13")
    children = [subprocess.Popen([str(RAVEN), "init"], cwd=project, env=lab.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for _ in range(8)]
    results = [(child.communicate(timeout=TIMEOUT), child.returncode) for child in children]
    require(all(code == 0 for _, code in results), f"{[(code, err) for (_, err), code in results]}")
    lab.ok(["init", "--check"], project)
    require((project / "quint-odin/.raven-support").read_text() == manifest_of(shipped_entries()), "manifest")


def i14(lab: Lab) -> None:
    project = lab.project("i14")
    lab.ok(["init"], project)
    lab.ok(["builds", "prepare"], project)
    publish(lab, project)
    digest = tool_digest(tool_list())
    changed = project / ".raven/support" / digest / "lean-odin/runtime.c"
    changed.write_text(changed.read_text() + "/* edit */\n")
    r = publish(lab, project)
    require(r.returncode == 1 and f".raven/support/{digest}/lean-odin/runtime.c was changed; remove .raven/support/{digest} and run the command again" in r.stderr, shown(r))


def i15(lab: Lab) -> None:
    project = lab.project("i15")
    for args in (["init", "--chek"], ["init", "--check", "x"], ["init", "x"]):
        r = lab.run(args, project)
        require(r.returncode == 2 and "raven init [--check]" in r.stderr and r.stdout == "" and snapshot(project) == {}, shown(r))
    r = lab.ok(["init", "--help"], project)
    require("raven init [--check]" in r.stdout and snapshot(project) == {}, shown(r))
    require("raven init [--check]" in lab.ok(["--help"], project).stdout, "help does not list raven init")


def acceptance_project(lab: Lab, project: Path) -> None:
    """A project of the shapes the commands read, without Raven sources."""
    ignore = shutil.ignore_patterns(".raven")
    for directory in ("examples/kv_lease", "examples/gate_controller", "counter", "src", "specs", "proofs"):
        shutil.copytree(ROOT / directory, project / directory, ignore=ignore)
    (project / "lean-odin").mkdir()
    shutil.copy(ROOT / "lean-odin/lean.odin", project / "lean-odin/lean.odin")
    shutil.copytree(ROOT / "tests/parity_native/packages/01_fixed_arrays", project / "advanced")


def i16(lab: Lab) -> None:
    project = lab.project("i16")
    acceptance_project(lab, project)
    lab.ok(["init"], project)
    for manifest in ("examples/kv_lease/raven.model.json", "examples/gate_controller/replay/raven.model.json"):
        lab.ok(["quint", "check-codegen", manifest], project)
    lab.ok(["quint", "test", "specs/kv_lease.qnt", "safe", "10", "30", "42"], project, dict(lab.env, RAVEN_RUNNER="examples/kv_lease"))
    lab.ok(["ir", "check-quint", "examples/gate_controller", "specs/extracted/gate_controller.qnt"], project)
    lab.ok(["ir", "check-lean", "examples/gate_controller", "proofs/extracted/GateController.lean"], project)
    lab.ok(["ir", "check", "--fragment=advanced", "advanced"], project)
    lab.ok(["lean", "prove", "proofs/GateControllerProofs.lean"], project)
    lab.ok(["lean", "run"], project)
    require(not (project / "ir").exists() and not (project / "vendor").exists(), "the project has Raven sources")


def i18(lab: Lab) -> None:
    project = lab.project("i18")
    lab.ok(["init"], project)
    empty = lab.project("i18-empty")
    sub = project / "sub"
    for directory in (empty, sub):
        write(directory / "pkg/p.odin", "package p\n")
        write(directory / "f.lean", "-- f\n")
        before = snapshot(directory)
        for args in (["ir", "check", "pkg"], ["ir", "extract-quint", "pkg", "-o", "out.qnt"], ["ir", "build-worker"],
                     ["lean", "build", "f.lean"], ["lean", "run", "f.lean"]):
            r = lab.run(args, directory)
            require(r.returncode == 1 and "project root" in r.stderr, f"{args} in {directory.name}: {shown(r)}")
            require(snapshot(directory) == before, f"{args} created something in {directory.name}")


def i19(lab: Lab) -> None:
    """Commands without a support file work in any directory that holds their inputs."""
    directory = lab.project("i19")
    kv_lease(directory)
    shrink_inputs(lab, directory)
    write(directory / "v.lean", "theorem v : True := trivial\n")
    lab.ok(["quint", "check-codegen", "examples/kv_lease/raven.model.json"], directory)
    lab.ok(["quint", "shrink", "t.json", "o.json", "--runner", "./r"], directory)
    lab.ok(["lean", "prove", "v.lean"], directory)
    empty = lab.project("i19-missing")
    for args in (["quint", "codegen", "m.json"], ["quint", "check-codegen", "m.json"], ["quint", "shrink", "t.json", "o.json", "--runner", "r"]):
        r = lab.run(args, empty)
        require(r.returncode == 1 and snapshot(empty) == {}, f"{args}: {shown(r)}")


def command_labels() -> list:
    """The command words of dispatch, cmd_quint, cmd_lean and ir_commands, from the sources."""
    def body(file: str, name: str) -> str:
        text = (ROOT / file).read_text()
        start = text.index(f"\n{name} :: proc") + 1
        return text[start:text.index("\n}\n", start)]

    def cases(text: str, indent: str = "\t") -> list:
        # Only read cases in the command switch, not cases in its option parsers.
        pattern = rf'^{indent}case ((?:"[^"]*"(?:, )?)+):'
        return [label for line in re.findall(pattern, text, re.M) for label in re.findall(r'"([^"]*)"', line)]

    dispatch = body("cli/main.odin", "dispatch")
    nested = dispatch[dispatch.index("switch args[1] {"):]
    nested = nested[:nested.index("return fail")]
    labels = [(word,) for word in cases(dispatch)]
    labels += [("builds", word) for word in cases(nested, "\t\t")] + [("builds", "run")]
    labels += [("quint", word) for word in cases(body("cli/quint.odin", "cmd_quint"))]
    labels += [("lean", word) for word in cases(body("cli/lean.odin", "cmd_lean"))]
    ir = (ROOT / "cli/ir.odin").read_text()
    ir = ir[ir.index("ir_commands := [?]string {"):]
    labels += [("ir", word) for word in re.findall(r'"([^"]*)"', ir[:ir.index("}")])] + [("ir", "build-worker")]
    require(len(labels) > 40, f"the command lists were not found: {labels}")
    return labels


def corrupted_trace(lab: Lab, project: Path) -> None:
    """A trace of the counter model, and a copy whose last value the replay runner rejects."""
    r = lab.command([lab.tools["quint"], "run", "specs/counter.qnt", "--backend", "rust", "--max-samples", "1", "--max-steps", "5",
                     "--seed", "7", "--out-itf", "trace.json"], project)
    require(r.returncode == 0, shown(r))
    trace = json.loads((project / "trace.json").read_text())
    trace["states"][-1]["value"] = {"#bigint": "999"}
    write(project / "bad.json", json.dumps(trace))


def python_rows(lab: Lab, project: Path) -> list:
    """(argv, expected exit) of every command, in an order in which the inputs exist."""
    ir = "examples/gate_controller"
    rows = [(["init"], 0), (["init", "--check"], 0), ([""], 0), (["help"], 0), (["--help"], 0), (["version"], 0), (["--version"], 0),
            (["ir", "build-worker"], 0), (["skill"], 0), (["skill", "prompt"], 0), (["home"], 0), (["home", "--create", "--project", "."], 0),
            (["builds", "path"], 0), (["builds", "prepare"], 0), (["builds", "migrate"], 0), (["builds", "home"], 0),
            (["builds", "run", "--", "true"], 0), (["builds", "--help"], 0),
            (["builds", "tests", "--help"], 0), (["formal", "--help"], 0), (["formal", "places"], 0), (["formal", "places", "--json"], 0),
            (["install", "tools"], 0), (["self-link", "tools"], 0), (["verify"], 0),
            (["exec-limited", "5", "true"], 0),
            (["ir", "check", ir], 0), (["ir", "dump", ir], 0), (["ir", "obligations", ir], 0), (["ir", "bounds", ir], 0),
            (["ir", "extract-quint", ir, "-o", "v.qnt"], 0), (["ir", "check-quint", ir, "specs/extracted/gate_controller.qnt"], 0),
            (["ir", "quint-vectors", ir, "-o", "vectors.qnt"], 0), (["ir", "extract-lean", ir, "-o", "v.lean"], 0),
            (["ir", "check-lean", ir, "proofs/extracted/GateController.lean"], 0),
            (["ir", "lean-vectors", ir, "-o", "vectors.lean"], 0),
            (["quint"], 0), (["quint", ""], 0), (["quint", "help"], 0), (["quint", "--help"], 0),
            (["quint", "check", "specs/counter.qnt"], 0), (["quint", "simulate", "specs/counter.qnt", "safe", "5", "10", "42"], 0),
            (["quint", "test"], 0), (["quint", "replay", "trace.json"], 0),
            (["quint", "shrink", "bad.json", "small.json"], 0), (["quint", "shrink", "t.json", "o.json", "--runner", "./r"], 0),
            (["quint", "verify", "specs/counter.qnt", "--invariant", "safe"], 0),
            (["veil", "install", "--check"], 0),
            (["quint", "refute", "specs/counter.qnt", "safe"], 1),
            (["quint", "codegen", "examples/kv_lease/raven.model.json"], 0),
            (["quint", "check-codegen", "examples/kv_lease/raven.model.json"], 0),
            (["lean"], 0), (["lean", ""], 0), (["lean", "help"], 0), (["lean", "--help"], 0),
            (["lean", "prove", "proofs/GateControllerProofs.lean"], 0), (["lean", "audit", "proofs/Verified.lean"], 0),
            (["lean", "bindings", "proofs/Verified.lean"], 0), (["lean", "build", "proofs/Verified.lean"], 0),
            (["lean", "run"], 0), (["lean", "olean", "proofs/Verified.lean"], 0),
            (["lean", "audit-file", "defs", "v.lean"], 0), (["lean", "audit-file", "axioms", "proofs/Verified.lean"], 0),
            (["lean", "audit-file", "exports", "proofs/Verified.lean", "exports.json"], 0),
            (["lean", "bindings-file", ".raven/raven.c", ".raven/raven.exports.json", "lean_odin", "raven"], 0),
            (["builds", "unlink"], 0)]
    return rows


def no_python(lab: Lab, raven: Path = RAVEN, only: tuple = ()) -> None:
    """Every command runs with a failing python first on PATH; none of them may start it."""
    project = lab.project("i20")
    acceptance_project(lab, project)
    shutil.copytree(ROOT / "replay", project / "replay")
    shrink_inputs(lab, project)
    write(project / "v.lean", "def one : Nat := 1\n")
    env = fake_python(lab, project.parent / "fakes")
    rows = python_rows(lab, project)
    if only:
        rows = [(args, code) for args, code in rows if tuple(args[:len(only)]) == only]
        require(bool(rows), f"no row {only}")
        lab.ok(["init"], project, env, raven=raven)
    else:
        missing = [label for label in command_labels() if not any(tuple(args[:len(label)]) == label for args, _ in rows)]
        require(not missing, f"commands without a row: {missing}")
        corrupted_trace(lab, project)
    failed = []
    for args, expected in rows:
        r = lab.run(args, project, env, raven=raven)
        if r.returncode != expected:
            failed.append(f"raven {' '.join(args)}: expected {expected}, {shown(r)[:1500]}")
        require(python_log(env) == [], f"raven {' '.join(args)} started python: {python_log(env)}")
    require(not failed, "\n".join(failed))


def i20(lab: Lab) -> None:
    no_python(lab)
    project = lab.project("i20-control")
    env = fake_python(lab, project.parent / "fakes")
    r = lab.run(["builds", "run", "--", "python3", "-c", "pass"], project, env)
    require(r.returncode == 97 and python_log(env) == [["-c", "pass"]], f"{python_log(env)}: {shown(r)}")


def step1_binary(lab: Lab) -> Path | None:
    """raven of the commit that brought `raven init`; None in a shallow clone."""
    if lab.command(["git", "cat-file", "-e", STEP1 + "^{commit}"], ROOT).returncode != 0:
        return None
    directory = lab.scratch / "step1"
    directory.mkdir()
    archive = lab.scratch / "step1.tar"
    r = lab.command(["git", "archive", "-o", archive, STEP1], ROOT)
    require(r.returncode == 0, shown(r))
    shutil.unpack_archive(archive, directory, filter="data")
    (directory / "mise.toml").unlink()  # an untrusted copy would stop the mise tool shims
    binary = directory / "raven"
    r = lab.command([lab.tools["odin"], "build", "cli", "-o:none", f"-out:{binary}"], directory)
    require(r.returncode == 0, shown(r))
    return binary


def upgraded(lab: Lab, project: Path, old_tree: str) -> None:
    """The new init updates the changed import file and reports, but keeps, the old tool tree."""
    tree = project / ".raven/support" / old_tree
    before = snapshot(tree)
    r = lab.ok(["init"], project)
    require("updated quint-odin/driver.odin\n" in r.stdout, shown(r))
    require(f"unused .raven/support/{old_tree}: {UNUSED_TREE}\n" in r.stdout, shown(r))
    require(snapshot(tree) == before, "the old tool tree changed")


def i21(lab: Lab) -> None:
    project = lab.project("i21-fabricated")
    lab.ok(["init"], project)
    lab.ok(["builds", "prepare"], project)
    (project / "quint-odin/driver.odin").write_text("old driver\n")
    entries = shipped_entries()
    entries["driver.odin"] = [hashlib.sha256(b"old driver\n").hexdigest()]
    (project / "quint-odin/.raven-support").write_text(manifest_of(entries))
    write(project / ".raven/support/0123456789abcdef/lean-odin/runtime.c", "old\n")
    upgraded(lab, project, "0123456789abcdef")
    old = step1_binary(lab)
    if old is None:
        print("I21 prepared by step 1: not run (shallow clone)", flush=True)
        return
    project = lab.project("i21")
    lab.ok(["init"], project, raven=old)
    lab.run(["quint", "codegen", "absent.json"], project, raven=old)
    trees = os.listdir(project / ".raven/support")
    require(len(trees) == 1 and trees != [tool_digest(tool_list())], f"step 1 published {trees}")
    upgraded(lab, project, trees[0])


@contextmanager
def init_child(lab: Lab, project: Path, raven: Path = RAVEN, *, paused: bool = False):
    with subprocess.Popen(
        [str(raven), "init"], cwd=project, env=lab.env,
        stdin=subprocess.PIPE if paused else subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                child.kill()
            if not child.stderr.closed:
                child.communicate(timeout=INIT_TIMEOUT)


def finish_init(child, timeout: float = INIT_TIMEOUT):
    out, err = child.communicate(timeout=timeout)
    return subprocess.CompletedProcess(child.args, child.returncode, out.decode(), err.decode())


def await_init_marker(child, marker: str) -> None:
    # Read only the marker. Leave both streams available to communicate after release.
    expected = (marker + "\n").encode()
    received = b""
    deadline = time.monotonic() + INIT_TIMEOUT
    while len(received) < len(expected):
        ready, _, _ = select.select([child.stderr], [], [], max(0, deadline - time.monotonic()))
        require(bool(ready), f"timed out waiting for {marker}: {received!r}")
        data = os.read(child.stderr.fileno(), len(expected) - len(received))
        require(bool(data), f"child exited before {marker}: {received!r}")
        received += data
        require(expected.startswith(received), f"expected {marker}, received {received!r}")


def resume_init(child) -> None:
    child.stdin.write(b"x")
    child.stdin.flush()


@contextmanager
def project_descriptor(project: Path):
    fd = os.open(project, os.O_RDONLY | os.O_DIRECTORY)
    try:
        yield fd
    finally:
        os.close(fd)


def probe_init_lock(project: Path, marker: str, *, locked: bool) -> None:
    import fcntl

    with project_descriptor(project) as fd:
        contended = False
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            if error.errno not in (errno.EAGAIN, errno.EWOULDBLOCK):
                raise
            contended = True
        require(contended == locked, f"{marker}: competing directory lock {'contended' if contended else 'acquired'}")
        print(f"I22 {marker}: competing directory lock {'contended' if contended else 'acquired'}", flush=True)


def ready_init_tree(lab: Lab, project: Path) -> None:
    require(os.listdir(project) == ["quint-odin"], "unexpected project entries")
    storage = computed_output(project, lab.env["RAVEN_BUILD_ROOT"])
    require(not storage.exists() or not os.listdir(storage), "unexpected storage entries")
    imports = project / "quint-odin"
    require(set(os.listdir(imports)) == {*IMPORT_NAMES, ".raven-support"}, "unexpected import entries")
    for name in IMPORT_NAMES:
        require((imports / name).read_bytes() == import_source(name), f"{name} differs from the repository")
    require((imports / ".raven-support").read_bytes() == manifest_of(shipped_entries()).encode(), "manifest differs from hashlib")
    before = snapshot(project, identity=True)
    storage_before = snapshot(storage, identity=True)
    r = lab.run(["init", "--check"], project, timeout=INIT_TIMEOUT)
    require((r.returncode, r.stdout, r.stderr) == (0, "raven init: up to date\n", ""), shown(r))
    require(snapshot(project, identity=True) == before, "--check changed the project")
    require(snapshot(storage, identity=True) == storage_before, "--check changed storage")


def init_pause_edits() -> list:
    before_plan = '\t\tplanned, plan_err := support.plan_directory'
    after_intent = '\t\tswitch {\n\t\tcase step.kind == .Write:'
    # The scratch copy exits if the driver closes its pipe instead of resuming.
    pause = '''
		fmt.eprintln("%s")
		token: [1]byte
		if n, _ := os.read(os.stdin, token[:]); n != 1 {return EXIT_FAILURE}
'''
    return [
        ("cli/init.odin", before_plan, (pause % "before plan").lstrip("\n") + before_plan),
        ("cli/init.odin", after_intent,
         '\t\tif step.kind == .Record_Intent {' + (pause % "after intent") + '\t\t}\n' + after_intent),
    ]


def paused_init_at_intent(child, project: Path, *, locked: bool) -> None:
    await_init_marker(child, "before plan")
    probe_init_lock(project, "before plan", locked=locked)
    resume_init(child)
    await_init_marker(child, "after intent")
    probe_init_lock(project, "after intent", locked=locked)
    manifest = (project / "quint-odin/.raven-support").read_bytes()
    require(manifest == manifest_of(shipped_entries(), "writing").encode(), "writing manifest differs from hashlib")


def init_exclusion(lab: Lab, paused: Path) -> None:
    project = lab.project("i22-exclusive")
    probe_init_lock(project, "before launch", locked=False)
    with init_child(lab, project, paused, paused=True) as owner:
        paused_init_at_intent(owner, project, locked=True)
        with init_child(lab, project) as waiter:
            other = lab.project("i22-independent")
            r = lab.run(["init"], other, timeout=INIT_TIMEOUT)
            require((r.returncode, r.stdout, r.stderr) == (0, FRESH_OUTPUT, ""), shown(r))
            ready_init_tree(lab, other)
            resume_init(owner)
            r = finish_init(owner)
            require((r.returncode, r.stdout, r.stderr) == (0, FRESH_OUTPUT, ""), shown(r))
            r = finish_init(waiter)
            require((r.returncode, r.stdout, r.stderr) == (0, "raven init: up to date\n", ""), shown(r))
    probe_init_lock(project, "after exit", locked=False)
    ready_init_tree(lab, project)


def init_owner_death(lab: Lab, paused: Path) -> None:
    project = lab.project("i22-owner-death")
    with init_child(lab, project, paused, paused=True) as owner:
        paused_init_at_intent(owner, project, locked=True)
        owner.kill()
        r = finish_init(owner)
        require(r.returncode == -signal.SIGKILL, shown(r))
    r = lab.run(["init"], project, timeout=INIT_TIMEOUT)
    require(r.returncode == 0 and r.stderr == "", shown(r))
    ready_init_tree(lab, project)


def init_external_replacement(lab: Lab, paused: Path, kind: str) -> None:
    project = lab.project(f"i22-replace-{kind}")
    driver = project / "quint-odin/driver.odin"
    sentinel = project.parent / "sentinel"
    sentinel.write_bytes(b"keep me\n")
    with init_child(lab, project, paused, paused=True) as owner:
        paused_init_at_intent(owner, project, locked=True)
        if kind == "file":
            driver.write_bytes(b"user\n")
        elif kind == "symlink":
            driver.symlink_to(sentinel)
        elif kind == "fifo":
            os.mkfifo(driver)
        else:
            driver.mkdir()
        entry = snapshot(driver.parent, identity=True)[driver.name]
        manifest = project / "quint-odin/.raven-support"
        intent = (manifest.read_bytes(), manifest.stat().st_ino, manifest.stat().st_mtime_ns)
        resume_init(owner)
        r = finish_init(owner)
        require(r.returncode == 1 and r.stderr ==
                "raven: quint-odin/driver.odin was changed while raven init was running; nothing was overwritten\n", shown(r))
    before = snapshot(project, identity=True)
    require(before["quint-odin/driver.odin"] == entry, f"changed {kind} at driver.odin")
    require((manifest.read_bytes(), manifest.stat().st_ino, manifest.stat().st_mtime_ns) == intent, "changed the writing manifest")
    r = lab.run(["init"], project, timeout=INIT_TIMEOUT)
    require(r.returncode == 1 and r.stdout == "" and r.stderr.startswith("refused quint-odin/driver.odin: ")
            and r.stderr.endswith("raven: nothing was changed\n"), shown(r))
    require(snapshot(project, identity=True) == before, "refusal changed the project")
    require(sentinel.read_bytes() == b"keep me\n", "changed the symlink target")


def init_without_guard(lab: Lab) -> None:
    import fcntl

    project = lab.project("i22-read-only")
    before = snapshot(project, identity=True)
    with project_descriptor(project) as fd:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        help_result = lab.run(["init", "--help"], project, timeout=INIT_TIMEOUT)
        require(help_result.returncode == 0 and help_result.stderr == "" and
                help_result.stdout.startswith("raven init [--check]\n"), shown(help_result))
        r = lab.run(["init", "--check"], project, timeout=INIT_TIMEOUT)
        missing = [f"quint-odin/{name}" for name in IMPORT_NAMES]
        expected = "".join(f"missing {name}\n" for name in missing)
        expected += "raven: project setup is not current; run raven init\n"
        require((r.returncode, r.stdout, r.stderr) == (1, "", expected), shown(r))
        r = lab.run(["init", "--check", "--verify"], project, timeout=INIT_TIMEOUT)
        require((r.returncode, r.stdout, r.stderr) == (2, "", help_result.stdout), shown(r))
        require(snapshot(project, identity=True) == before, "help, check or usage changed the project")

    project = lab.project("i22-verify")
    with project_descriptor(project) as fd:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        r = lab.run(["init", "--verify"], project, timeout=INIT_TIMEOUT)
        require((r.returncode, r.stdout, r.stderr) == (0, "created raven.json\n", ""), shown(r))
        before = snapshot(project, identity=True)
        require(set(before) == {"raven.json"}, "init --verify created more than raven.json")
        require((project / "raven.json").read_bytes() == b'{\n  "version": 1,\n  "time": {}\n}\n', "unexpected raven.json")
        r = lab.run(["init", "--verify"], project, timeout=INIT_TIMEOUT)
        require((r.returncode, r.stdout, r.stderr) == (0, "kept raven.json\n", ""), shown(r))
        require(snapshot(project, identity=True) == before, "init --verify changed existing raven.json")


def init_lock_failures(lab: Lab) -> None:
    open_directory = '\tfd := posix.open(".", {.DIRECTORY, .CLOEXEC})'
    binary = cli_mutant(lab, "i22-lock-failure", "cli/init_posix.odin", open_directory,
                        '\tif posix.getpid() > 0 {return -1, "injected lock failure"}\n' + open_directory)
    builds = lab.scratch / "i22-failure-builds"
    env = dict(lab.env, RAVEN_BUILD_ROOT=str(builds))
    project = lab.project("i22-lock-failure")
    r = lab.run(["init"], project, env=env, raven=binary, timeout=INIT_TIMEOUT)
    require((r.returncode, r.stdout, r.stderr) == (1, "", "raven: cannot lock project: injected lock failure\n"), shown(r))
    require(snapshot(project, identity=True) == {}, "lock failure changed the project")

    project = lab.project("i22-unreadable-root")
    mode = stat.S_IMODE(project.stat().st_mode)
    project.chmod(0o300)
    try:
        r = lab.run(["init"], project, env=env, timeout=INIT_TIMEOUT)
    finally:
        project.chmod(mode)
    require(r.returncode == 1 and r.stdout == "" and r.stderr.startswith("raven: cannot lock project: "), shown(r))
    require(snapshot(project, identity=True) == {}, "unreadable project root was changed")
    print("I22 write/search-only project root refused before mutation", flush=True)

    project = lab.project("i22-unreadable-import")
    driver = project / "quint-odin/driver.odin"
    write(driver, "user\n")
    before = snapshot(project, identity=True)
    mode = stat.S_IMODE(driver.parent.stat().st_mode)
    driver.parent.chmod(0)
    try:
        r = lab.run(["init"], project, env=env, timeout=INIT_TIMEOUT)
    finally:
        driver.parent.chmod(mode)
    require((r.returncode, r.stdout, r.stderr) == (1, "", "raven: cannot read quint-odin\n"), shown(r))
    require(snapshot(project, identity=True) == before, "unreadable import was changed or storage created")
    require(not builds.exists(), "failed init created a build root")


def i22(lab: Lab) -> None:
    # Cross-target typechecking accepts either spelling of the Win32 namespace.
    source = (ROOT / "cli/init_windows.odin").read_text()
    format_literal = re.search(r'\bname := fmt\.aprintf\(("(?:\\.|[^"\\])*")', source)
    require(format_literal is not None, "Windows init mutex name format was not found")
    name = json.loads(format_literal[1]) % (1, 2, 3)
    require(name == r"Local\RavenInit-0000000000000001-00000000000000020000000000000003",
            f"invalid Windows init mutex name {name!r}")
    paused = cli_with_edits(lab, "i22-paused", init_pause_edits())
    init_exclusion(lab, paused)
    control = cli_with_edits(lab, "i22-unlocked", [
        *init_pause_edits(),
        ("cli/init.odin", '\tguard, lock_error := lock_init_project()\n'
         '\tif lock_error != "" {return fail(EXIT_FAILURE, "cannot lock project: %s", lock_error)}\n'
         '\tdefer unlock_init_project(guard)\n', ""),
    ])
    project = lab.project("i22-negative-control")
    with init_child(lab, project, control, paused=True) as owner:
        paused_init_at_intent(owner, project, locked=False)
        resume_init(owner)
        r = finish_init(owner)
        require((r.returncode, r.stdout, r.stderr) == (0, FRESH_OUTPUT, ""), shown(r))
    print("I22 rejected unlocked control: competing acquisition succeeded at both markers", flush=True)
    init_owner_death(lab, paused)
    for kind in ("file", "symlink", "fifo", "directory"):
        init_external_replacement(lab, paused, kind)
    init_without_guard(lab)
    init_lock_failures(lab)


def i23(lab: Lab) -> None:
    for round_number in range(1, 51):
        project = lab.project(f"i23-{round_number}")
        with ExitStack() as stack:
            children = [stack.enter_context(init_child(lab, project)) for _ in range(8)]
            deadline = time.monotonic() + INIT_TIMEOUT
            results = [finish_init(child, max(0, deadline - time.monotonic())) for child in children]
        print(f"I23 round {round_number:02d} " + json.dumps([
            {"child": index, "exit": r.returncode, "stdout": r.stdout, "stderr": r.stderr}
            for index, r in enumerate(results, 1)
        ]), flush=True)
        require(all(r.returncode == 0 and r.stderr == "" for r in results), f"round {round_number} child failure")
        require(sorted(r.stdout for r in results) == sorted([FRESH_OUTPUT] + ["raven init: up to date\n"] * 7),
                f"round {round_number} unexpected output")
        ready_init_tree(lab, project)


# ------------------------------------------------------------------ mutation controls

def replace_once(path: Path, old: str, new: str) -> None:
    r = subprocess.run([sys.executable, "-B", str(ROOT / "tests/replace_once.py"), str(path), str(path), old, new], capture_output=True, text=True, timeout=TIMEOUT)
    require(r.returncode == 0, r.stderr)


def support_tree(lab: Lab, name: str) -> Path:
    """support/, its replay and quint-odin, with the files support/files.odin embeds."""
    tree = lab.scratch / "mutants" / name
    for directory in ("support", "quint-odin", "ir", "ir/args", "ir/cmd", "ir/kernel"):
        (tree / directory).mkdir(parents=True, exist_ok=True)
        for source in (ROOT / directory).iterdir():
            if source.is_file():
                shutil.copy(source, tree / directory / source.name)
    for relative in ("tests/init/replay/main.odin", "lean-odin/runtime.c", "tests/parity_native/spec/spec.odin"):
        (tree / relative).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / relative, tree / relative)
    (tree / ".raven").mkdir()
    return tree


def replay_binary(lab: Lab, tree: Path) -> Path:
    binary = tree / "replay.bin"
    r = lab.command([lab.tools["odin"], "build", "tests/init/replay", "-o:none", f"-out:{binary}"], tree)
    require(r.returncode == 0, shown(r))
    return binary


def unit_tests(lab: Lab, tree: Path):
    return lab.command([lab.tools["odin"], "test", "support", "-o:none", f"-out:{tree / 'unit'}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"], tree)


def traces(lab: Lab) -> list:
    directory = lab.scratch / "traces"
    if not directory.exists():
        directory.mkdir()
        r = lab.command([lab.tools["quint"], "run", ROOT / MODEL, "--backend", "rust", "--invariant", "safe", "--max-samples", "200",
                         "--n-traces", "200", "--max-steps", "100", "--seed", "42", "--out-itf", f"{directory}/{{seq}}.itf.json", "--verbosity", "1"], lab.scratch)
        require(r.returncode == 0, shown(r))
    return sorted(directory.glob("*.itf.json"))


def control(lab: Lab) -> None:
    """The unchanged copy passes both checks."""
    tree = support_tree(lab, "unchanged")
    binary = replay_binary(lab, tree)
    r = lab.command([binary, *traces(lab)], tree)
    require(r.returncode == 0, shown(r))
    r = unit_tests(lab, tree)
    require(r.returncode == 0, shown(r))


def code_mutant(lab: Lab, name: str, old: str, new: str, tests: list, replay: bool = True) -> None:
    tree = support_tree(lab, name)
    replace_once(tree / "support/publish.odin", old, new)
    if replay:
        r = lab.command([replay_binary(lab, tree), *traces(lab)], tree)
        require(r.returncode != 0 and ("step " in r.stderr), f"{name} survived the replay: {shown(r)}")
    r = unit_tests(lab, tree)
    require(r.returncode != 0 and all(test in r.stdout + r.stderr for test in tests), f"{name} survived the unit tests: {shown(r)}")


SOURCE_EDITS = {
    'M1': ('support/publish.odin', 'if _, e := append(&steps, Step{kind = .Record_Intent, name = MANIFEST, data = intent_text}); e != nil {return {}, .Out_Of_Memory}', '_ = intent_text'),
    'M2': ('support/publish.odin', '\t\tif seen.kind != step.expected.kind || (seen.kind == .Regular && seen.hash != step.expected.hash) {\n\t\t\treturn .Changed, nil\n\t\t}\n', ''),
    'M3': ('support/publish.odin', '\t\treturn .Refuse\n\tcase .Other:', '\t\treturn .Update\n\tcase .Other:'),
    'M4_1': ('specs/init_publish.qnt', "    r1' = if (target == 1) 1 else r1, r2' = if (target == 2) 1 else r2,\n    r3' = if (target == 3) 1 else r3, ready' = 0 }", "    r1' = r1, r2' = r2, r3' = r3, ready' = ready }"),
    'M5_1': ('specs/init_publish.qnt', 'if (a == ta or a == target) all', 'if (true) all'),
    'M5_2': ('specs/init_publish.qnt', 'if (b == tb or b == wantB(target)) all', 'if (true) all'),
    'M6': ('cli/run_dir_posix.odin', '\tcode := run(args, extra_env', '\t_ = run({"python3", "-c", "pass"})\n\tcode := run(args, extra_env'),
    'M7': ('cli/init.odin', '"lean-odin", "lean-odin/runtime.c"}', '"lean-odin", "lean-odin/runtime.c", "lean-odin/audit_axioms.py"}'),
}


def m1(lab: Lab) -> None:
    code_mutant(lab, "m1", *SOURCE_EDITS["M1"][1:], ["test_u3_every_crash"])


def m2(lab: Lab) -> None:
    code_mutant(lab, "m2", *SOURCE_EDITS["M2"][1:], ["test_u4_user_content"])


def m3(lab: Lab) -> None:
    code_mutant(lab, "m3", *SOURCE_EDITS["M3"][1:],
                ["test_u1_decide", "test_u4_user_content"], replay=False)


def violated(lab: Lab, name: str, edits: list, invariant: str) -> None:
    directory = lab.scratch / "models" / name
    directory.mkdir(parents=True)
    shutil.copy(ROOT / MODEL, directory / "init_publish.qnt")
    for old, new in edits:
        replace_once(directory / "init_publish.qnt", old, new)
    r = lab.run(["quint", "refute", "init_publish.qnt", invariant], directory)
    require(r.returncode == 0 and f"violated {invariant}:" in r.stdout, f"{name}: {shown(r)}")
    if edits:
        r = lab.run(["quint", "verify", "init_publish.qnt", "--invariant", invariant], directory)
        require(r.returncode == 1 and f"violated {invariant}: veil," in r.stdout, f"{name}: {shown(r)}")


def m4(lab: Lab) -> None:
    violated(lab, "m4", [SOURCE_EDITS["M4_1"][1:]], "safe")


def m5(lab: Lab) -> None:
    violated(lab, "m5", [SOURCE_EDITS["M5_1"][1:], SOURCE_EDITS["M5_2"][1:]], "safe")


def cli_mutant(lab: Lab, name: str, file: str, old: str, new: str) -> Path:
    return cli_with_edits(lab, name, [(file, old, new)])


def cli_with_edits(lab: Lab, name: str, edits: list) -> Path:
    """raven built from a scratch copy with exactly-once edits."""
    tree = support_tree(lab, name)
    shutil.copytree(ROOT / "cli", tree / "cli", ignore=shutil.ignore_patterns("raven-boot"))
    shutil.copytree(ROOT / "formal", tree / "formal")
    shutil.copytree(ROOT / "reuse", tree / "reuse")
    shutil.copytree(ROOT / "ir/args", tree / "ir/args", dirs_exist_ok=True)
    shutil.copy(ROOT / "lean-odin/Audit.lean", tree / "lean-odin/Audit.lean")
    for file, old, new in edits:
        replace_once(tree / file, old, new)
    checked = lab.command([lab.tools["odin"], "check", "cli", "-vet"], tree)
    require(checked.returncode == 0, shown(checked))
    binary = tree / "raven"
    r = lab.command([lab.tools["odin"], "build", "cli", "-o:none", f"-out:{binary}"], tree)
    require(r.returncode == 0, shown(r))
    return binary


def rejected(name: str, check, expected: str) -> None:
    try:
        check()
    except Failed as failure:
        require(expected in str(failure), f"{name} failed for another reason: {failure}")
        return
    raise Failed(f"{name} survived")


def m6(lab: Lab) -> None:
    binary = cli_mutant(lab, "m6", *SOURCE_EDITS["M6"])
    rejected("M6", lambda: no_python(lab, binary, only=("builds", "run")), "started python")


def m7(lab: Lab) -> None:
    binary = cli_mutant(lab, "m7", *SOURCE_EDITS["M7"])
    rejected("M7", lambda: layout_case(lab, "A", binary), "refused lean-odin/audit_axioms.py")


def reachable(lab: Lab) -> None:
    violated(lab, "never-ready", [], "neverReady")
    violated(lab, "never-refused", [], "neverRefused")


CASES = {f.__name__.upper(): f for f in (
    i1, i2, i3, i4, i5, i6, i7, i8, i9, i10, i11, i12, i13, i14, i15, i16, i18, i19, i20, i21, i22, i23,
)}
MUTANTS = {"M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5, "M6": m6, "M7": m7, "REACHABLE": reachable}


def restore_modes(scratch: Path) -> None:
    for directory, dirs, _ in os.walk(scratch, followlinks=False):
        for name in dirs:
            path = Path(directory) / name
            if not path.is_symlink():
                path.chmod(path.stat().st_mode | 0o700)


def run_cases(names: list) -> int:
    (ROOT / ".raven").exists() or sys.exit("run bin/raven builds prepare first")
    scratch = Path(tempfile.mkdtemp(prefix="init run.", dir=ROOT / ".raven")).resolve()
    failures = []

    def attempt(name, function):
        try:
            function(lab)
            print(f"ok    {name}", flush=True)
        except Exception as error:  # a broken case must not hide the others
            failures.append(name)
            detail = str(error) if isinstance(error, Failed) else traceback.format_exc()
            print(f"FAIL  {name}\n{detail}", flush=True)

    try:
        lab = Lab(scratch)
        selected = [n for n in {**CASES, **MUTANTS} if not names or n in names]
        unknown = set(names) - set(CASES) - set(MUTANTS)
        require(not unknown, f"unknown cases {unknown}")
        real = [n for n in selected if n in CASES or n == "REACHABLE"]
        mutations = [n for n in selected if n not in real]

        def exercise(names):
            with futures.ThreadPoolExecutor(WORKERS) as pool:
                for future in [pool.submit(attempt, n, {**CASES, **MUTANTS}[n]) for n in names]:
                    future.result()

        def source_controls():
            if any(n in ("M1", "M2", "M3") for n in mutations):
                attempt("control: unchanged support passes", control)
            exercise(mutations)

        exercise(real)
        if names:
            source_controls()
        elif not failures:
            if not gate("verify:init", len(real),
                        [Anchor(name, path, old) for name, (path, old, _) in SOURCE_EDITS.items()],
                        source_controls, root=ROOT):
                selected = real
        print(f"init: {len(selected) - len(set(failures) & set(selected))}/{len(selected)} passed")
    finally:
        restore_modes(scratch)
        shutil.rmtree(scratch, ignore_errors=False)
    return 1 if failures else 0


# ------------------------------------------------------------------ replay and coverage

def number(value) -> int:
    return int(value["#bigint"]) if isinstance(value, dict) else int(value)


def coverage() -> int:
    counts = dict.fromkeys(("refused start", "abort", "crash between files", "completed run", "obsolete removal"), 0)
    for path in sorted(Path(os.environ["RAVEN_TRACE_DIR"]).glob("*.itf.json")):
        states = json.loads(path.read_text())["states"]
        for before, state in zip(states, states[1:]):
            op = state["op"]
            phase, refused_now = number(before["phase"]), number(state["refused"])
            counts["refused start"] += op == "start" and refused_now == 1
            counts["abort"] += op == "step" and refused_now == 1
            counts["crash between files"] += op == "crash" and phase == 2
            counts["completed run"] += op == "step" and phase in (2, 3) and number(state["ready"]) == 1 and number(before["ready"]) == 0
            counts["obsolete removal"] += op == "step" and number(before["b"]) != 0 and number(state["b"]) == 0 and number(state["target"]) == 3
    print("coverage: " + ", ".join(f"{k} {v}" for k, v in counts.items()))
    missing = [k for k, v in counts.items() if v == 0]
    if missing:
        print(f"never reached: {missing}", file=sys.stderr)
    return 1 if missing else 0


def replay() -> int:
    env = dict(os.environ, RAVEN_RUNNER="tests/init/replay")
    return subprocess.run([str(RAVEN), "quint", "test", MODEL, "safe", "200", "100", "42", "--after-replay",
                           sys.executable, "-B", str(Path(__file__).resolve()), "coverage"], cwd=ROOT, env=env, timeout=TIMEOUT).returncode


def main(argv: list) -> int:
    if argv == ["replay"]:
        return replay()
    if argv == ["coverage"]:
        return coverage()
    if argv and argv[0] != "cases":
        print(__doc__, file=sys.stderr)
        return 2
    return run_cases([a.upper() for a in argv[1:]])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
