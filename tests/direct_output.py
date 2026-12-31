"""Exercise direct Raven output in private checkouts, then reject source mutants."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from fault_controls import Anchor, gate
import tarfile
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from init_run import Lab, ROOT, RAVEN, TIMEOUT, cli_mutant, computed_output, kv_lease, real_tool, write

BASE = "ff5530a7fd868751232e5f431c874d7caa3e8465"
COUNTER = ["specs/counter.qnt", "safe", "1", "3", "42"]
PROBE = "import os; print(os.environ.get('RAVEN_OUTPUT_DIR', 'unset'))"


class Rejected(Exception):
    """A behavioral mismatch that a specific mutant is expected to produce."""


def expect(condition, message):
    if not condition:
        raise Rejected(message)


def snapshot(root):
    result = {}
    for path in [root, *root.rglob("*")]:
        info = path.lstat()
        content = None
        if stat.S_ISLNK(info.st_mode):
            content = os.readlink(path)
        if stat.S_ISREG(info.st_mode):
            content = sha256(path.read_bytes()).hexdigest()
        result[str(path.relative_to(root))] = (info.st_mode, content)
    return result


class DirectLab(Lab):
    def __init__(self, scratch, binary):
        scratch.mkdir()
        super().__init__(scratch)
        self.binary = binary
        target = scratch / "physical build root"
        target.mkdir()
        root = scratch / "alias build root"
        root.symlink_to(target, target_is_directory=True)
        self.env.update(RAVEN_BUILD_ROOT=str(root), GIT_CONFIG_GLOBAL=os.devnull)
        java = Path(real_tool("java")).resolve()
        self.env["JAVA_HOME"] = str(java.parent.parent)
        self.env["PATH"] = str(java.parent) + os.pathsep + self.env["PATH"]

    def project(self, name):
        parent = self.scratch / (name + " real parent")
        parent.mkdir()
        alias = self.scratch / (name + " alias parent")
        alias.symlink_to(parent, target_is_directory=True)
        project = alias / "my project"
        project.mkdir()
        return project

    def output(self, project, root=None):
        return computed_output(project, root or self.env["RAVEN_BUILD_ROOT"])

    def run(self, args, cwd, env=None, raven=None):
        return super().run(args, cwd, env, raven or self.binary)

    def tool(self, name, code):
        path = self.scratch / name
        path.write_text(f"#!/usr/bin/env python3\n{code}\n")
        path.chmod(0o755)
        return str(path)


def add_counter(project):
    write(project / COUNTER[0], (ROOT / COUNTER[0]).read_text())
    write(project / "replay/main.odin", "package main\nmain :: proc() {}\n")
    write(project / "pkg/counter.odin", "package fixture\nzero :: proc() -> u8 { return 0 }\n")


def assert_unchanged(before, project, added=()):
    after = snapshot(project)
    expect(after.keys() - before.keys() == set(added), f"added entries: {sorted(after.keys() - before.keys())}")
    expect({k: v for k, v in after.items() if k not in added} == before, "project snapshot changed")


def d1_d2(lab, read_only):
    project = lab.project("D1" if read_only else "D2")
    lab.ok(["init"], project)
    expect(not (project / ".raven").exists(), "init created .raven")
    add_counter(project)
    kv_lease(project)
    write(project / "lean-odin/lean.odin", (ROOT / "lean-odin/lean.odin").read_text())
    write(project / "proofs/Verified.lean", (ROOT / "proofs/Verified.lean").read_text())
    write(project / "src/main.odin", "package main\nmain :: proc() {}\n")
    extracted = lab.ok(["ir", "extract-quint", "pkg"], project).stdout
    write(project / "Expected.qnt", extracted)
    # Give verify an independent proof and explicit dispositions for the other fixtures.
    write(project / "Proof.lean", "theorem p : True := trivial\n")
    write(project / "raven.json", json.dumps({
        "version": 1,
        "skip": {path: "Exercised by a dedicated command in this test" for path in (
            "Expected.qnt", "examples", "lean-odin", "proofs", "specs", "replay", "src", "pkg"
        )},
    }))
    paths = [*project.rglob("*"), project]
    modes = [(p, p.stat().st_mode & 0o777) for p in paths]
    if read_only:
        for p, mode in modes:
            p.chmod(mode & ~0o222)
    before = snapshot(project)
    try:
        for args in (
            ["quint", "check", COUNTER[0]],
            ["quint", "simulate", *COUNTER],
            ["quint", "test", *COUNTER],
            ["quint", "check-codegen", "examples/kv_lease/raven.model.json"],
            ["ir", "check", "pkg"],
            ["ir", "check-quint", "pkg", "Expected.qnt"],
            ["lean", "prove"],
            ["lean", "audit"],
            ["lean", "olean"],
            ["lean", "run"],
            ["verify", "--jobs", "1", "."],
            ["builds", "run", "--", sys.executable, "-c", PROBE],
        ):
            lab.ok(args, project)
        retained = next(lab.output(project).glob("traces.*"))
        lab.ok(["quint", "replay", retained / "0.itf.json"], project)
        env = dict(lab.env, OUT_DIR="/nowhere")
        env.pop("TMPDIR", None)
        lab.ok(["quint", "verify", COUNTER[0], "--backend", "tlc", "--invariant", "safe"], project, env)
        expect((lab.output(project) / "_apalache-out/server").is_dir(), "Apalache server output missing")
        if not read_only:
            lab.ok(["ir", "extract-quint", "pkg", "-o", "new.qnt"], project)
        assert_unchanged(before, project, () if read_only else ("new.qnt",))
        for name in ("raven-ir", "olean", "audit"):
            expect((lab.output(project) / name).exists(), f"missing output {name}")
    finally:
        if read_only:
            for p, mode in reversed(modes):
                p.chmod(mode)


def d2_mutation(lab):
    project = lab.project("D2 mutation")
    add_counter(project)
    before = snapshot(project)
    lab.ok(["quint", "simulate", *COUNTER], project)
    assert_unchanged(before, project)


def d3(lab):
    project = lab.project("D3")
    report = lab.scratch / "quint env"
    tool = lab.tool("quint", """
import json, os, pathlib
out = pathlib.Path(os.environ.get('OUT_DIR', '_apalache-out'))
if out == pathlib.Path('/nowhere'):
    out = pathlib.Path('_apalache-out')
out.mkdir(parents=True, exist_ok=True)
pathlib.Path(os.environ.get('TMPDIR') or 'tmp').mkdir(parents=True, exist_ok=True)
pathlib.Path(os.environ['REPORT']).write_text(json.dumps(dict(os.environ)))
""")
    env = dict(lab.env, RAVEN_TOOL_QUINT=tool, OUT_DIR="/nowhere", REPORT=str(report))
    env.pop("TMPDIR", None)
    before = snapshot(project)
    for tool_env in (env, dict(env, TMPDIR="")):
        lab.ok(["quint", "verify", COUNTER[0], "--backend", "tlc"], project, tool_env)
        assert_unchanged(before, project)
        seen = json.loads(report.read_text())
        expect(seen["OUT_DIR"] == str(lab.output(project) / "_apalache-out"), "wrong OUT_DIR")
        expect(Path(seen["TMPDIR"]).is_absolute(), "wrong TMPDIR")
    odin = lab.tool("odin", "import os; print(os.environ['OUT_DIR']); raise SystemExit(23)")
    r = lab.run(["quint", "replay", "missing.itf.json"], project, dict(env, RAVEN_TOOL_ODIN=odin))
    expect(r.returncode == 23 and r.stdout == "/nowhere\n", "Odin OUT_DIR was changed")


def d4(lab):
    project = lab.project("D4")
    add_counter(project)
    foreign = lab.scratch / "foreign output"
    foreign.mkdir()
    env = dict(lab.env, RAVEN_OUTPUT_DIR=str(foreign))
    child = ["--", sys.executable, "-c", PROBE]
    durable = ("from pathlib import Path; import os; "
               "Path(os.environ['RAVEN_OUTPUT_DIR'], 'witness').touch(); " + PROBE)
    response = lab.ok(["builds", "run", "--", sys.executable, "-c", durable], project, env)
    expect(not list(foreign.iterdir()), "foreign output was used")
    want = str(lab.output(project))
    expect(response.stdout.strip() == want, "builds run variable")
    write(project / "replay/main.odin", 'package main\nimport "core:fmt"\nimport "core:os"\nmain :: proc() { fmt.println(os.get_env_alloc("RAVEN_OUTPUT_DIR", context.allocator)) }\n')
    r = lab.ok(["quint", "test", *COUNTER, "--after-replay", *child[1:]], project, env)
    expect(r.stdout.splitlines().count(want) == 2, "runner and consumer output variable")
    env["RAVEN_TOOL_QUINT"] = lab.tool("quint", PROBE)
    expect(lab.ok(["quint", "check"], project, env).stdout.strip() == want, "check variable")
    (project / ".raven").symlink_to(lab.scratch / "missing")
    expect(lab.ok(["quint", "check"], project, env).stdout.strip() == "unset", "stale variable")


def d5(lab):
    first, second = lab.project("D5 first"), lab.project("D5 second")
    child = ["--", sys.executable, "-c", PROBE]
    a = lab.ok(["builds", "run", *child], first).stdout.strip()
    launch = "import subprocess, sys; subprocess.run(sys.argv[2:], cwd=sys.argv[1], check=True)"
    b = lab.ok(["builds", "run", "--", sys.executable, "-c", launch, second,
                lab.binary, "builds", "run", *child], first).stdout.strip()
    expect(a != b, "same directory")
    expect(Path(a) == lab.output(first) and Path(b) == lab.output(second), "wrong checkout paths")
    (Path(a) / "first").touch()
    (Path(b) / "second").touch()
    expect(sorted(p.name for p in Path(a).iterdir()) == ["first"], "first output crossed checkouts")
    expect(sorted(p.name for p in Path(b).iterdir()) == ["second"], "second output crossed checkouts")
    objects = lab.command(["git", "rev-parse", "--path-format=absolute", "--git-path", "objects"], ROOT)
    expect(objects.returncode == 0, objects.stderr)
    commit = lab.command(["git", "rev-parse", "HEAD"], ROOT)
    expect(commit.returncode == 0, commit.stderr)
    git_env = dict(lab.env, GIT_ALTERNATE_OBJECT_DIRECTORIES=objects.stdout.strip())
    initialized = lab.command(["git", "init", "-q"], first, git_env)
    expect(initialized.returncode == 0, initialized.stderr)
    worktrees = []
    for name in ("left worktrees", "right worktrees"):
        parent = lab.scratch / name
        parent.mkdir()
        worktree = parent / "same worktree"
        r = lab.command(["git", "worktree", "add", "--detach", "--no-checkout", worktree, commit.stdout.strip()],
                        first, git_env)
        expect(r.returncode == 0, r.stderr)
        output = Path(lab.ok(["home", "--create"], worktree).stdout.strip())
        expect(output == lab.output(worktree), "wrong git worktree output")
        worktrees.append(output)
    expect(len({Path(a), Path(b), *worktrees}) == 4, "linked git worktrees share output")


def d6(lab):
    project = lab.project("D6")
    out = lab.output(project)
    expect(lab.ok(["home"], project).stdout.strip() == str(out) and not out.exists(), "home wrote output")
    for args in (["--create", "--project", project], ["--project", project, "--create"]):
        expect(lab.ok(["home", *args], project).stdout.strip() == str(out) and out.is_dir(), "home --create")
    for args in (["--create", "--create"], ["--project"], ["--create", "garbage"],
                 ["--project", project, "--project", project]):
        expect(lab.run(["home", *args], project).returncode == 2, "invalid home accepted")
    local = project / ".raven"
    local.symlink_to(out)
    expect(lab.ok(["home", "--create"], project).stdout == lab.ok(["home"], project).stdout, "linked home")
    local.unlink()
    for setup, cleanup in (
        (lambda: local.mkdir(), lambda: local.rmdir()),
        (lambda: local.touch(), lambda: local.unlink()),
        (lambda: local.symlink_to(lab.scratch), lambda: local.unlink()),
        (lambda: local.symlink_to(lab.scratch / "missing"), lambda: local.unlink()),
    ):
        setup()
        expect(lab.run(["home", "--create"], project).returncode == 1, "conflict accepted")
        cleanup()
    local.mkdir()
    env = {k: v for k, v in lab.env.items() if k != "RAVEN_BUILD_ROOT"}
    expect(lab.ok(["home", "--create"], project, env).stdout == lab.ok(["home"], project, env).stdout, "local home")


def d7(lab):
    r = lab.command(["git", "cat-file", "-e", BASE + "^{commit}"], ROOT)
    if r.returncode:
        expect(lab.command(["git", "rev-parse", "--is-shallow-repository"], ROOT).stdout.strip() == "true",
               "base missing from complete checkout")
        return "skipped in shallow checkout"
    tree = lab.scratch / "base source"
    tree.mkdir()
    archive = subprocess.run(["git", "archive", BASE], cwd=ROOT, capture_output=True, check=True, timeout=TIMEOUT)
    with tarfile.open(fileobj=BytesIO(archive.stdout)) as entries:
        entries.extractall(tree, filter="data")
    (tree / "mise.toml").unlink()  # an untrusted copy would stop the mise tool shims
    old = lab.scratch / "old-raven"
    checked = lab.command([lab.tools["odin"], "check", "cli", "-vet"], tree)
    expect(checked.returncode == 0, checked.stderr)
    built = lab.command([lab.tools["odin"], "build", "cli", "-o:none", f"-out:{old}"], tree)
    expect(built.returncode == 0, built.stderr)
    project = lab.project("D7")
    add_counter(project)
    lab.ok(["init"], project, raven=old)
    env = dict(lab.env, RAVEN_QUINT_KEEP_ALL="1")
    lab.ok(["quint", "test", *COUNTER], project, env, raven=old)
    lab.ok(["ir", "build-worker"], project, raven=old)
    out = lab.output(project)
    worker = out / "raven-ir"
    old_sources, = (out / "support").glob("*/ir")

    def worker_identity():
        info = worker.stat()
        return info.st_ino, info.st_mtime_ns

    before = worker_identity()
    slots = {name: os.readlink(project / name) for name in (".raven", "_apalache-out")}
    expect(lab.ok(["quint", "test", *COUNTER], project).stdout.startswith("ITF directory .raven/traces."), "old display")

    # Pin the project to the exact archived worker sources to check reuse across CLI versions.
    local_sources = project / "ir"
    local_sources.symlink_to(old_sources, target_is_directory=True)
    try:
        lab.ok(["ir", "extract-lean", "pkg", "-o", ".raven/G.lean"], project)
        expect(worker_identity() == before, "worker rebuilt with unchanged sources")
    finally:
        local_sources.unlink()

    # The new embedded worker has different sources and emits a relative label for an absolute operand.
    lab.ok(["ir", "extract-lean", project / "pkg", "-o", ".raven/G.lean"], project)
    updated = worker_identity()
    expect(updated != before, "worker was reused after its sources changed")
    expect("-- source: pkg" in (out / "G.lean").read_text().splitlines(), "extraction did not use the updated worker")
    lab.ok(["ir", "check-lean", "pkg", ".raven/G.lean"], project)
    expect(worker_identity() == updated, "updated worker rebuilt")
    lab.ok(["lean", "olean", ".raven/G.lean"], project)
    expect((out / "G.lean").is_file() and (out / "olean/G.olean").is_file(), "old output location")
    expect({name: os.readlink(project / name) for name in slots} == slots, "old slots changed")


def d8(lab):
    project = lab.project("D8")
    local, paired = project / ".raven", project / "_apalache-out"
    local.mkdir()
    paired.mkdir()
    env = {k: v for k, v in lab.env.items() if k != "RAVEN_BUILD_ROOT"}
    tool = lab.tool("quint", "import os; from pathlib import Path; Path(os.environ['OUT_DIR'], 'marker').touch()")
    env["RAVEN_TOOL_QUINT"] = tool
    lab.ok(["quint", "verify", "spec.qnt", "--backend", "apalache"], project, env)
    expect((paired / "marker").exists() and not list(local.iterdir()), "old paired directory ignored")
    lab.ok(["builds", "migrate"], project, env)
    expect(local.is_symlink() and paired.is_symlink() and (paired / "marker").exists(), "migration failed")


def d9(lab):
    project = lab.project("D9")
    add_counter(project)
    lab.ok(["init"], project)
    lab.ok(["ir", "extract-lean", "pkg", "-o", ".raven/G.lean"], project)
    out = lab.output(project)
    expect((project / ".raven").is_symlink() and (project / "_apalache-out").is_symlink(), "operand did not link")
    lab.ok(["lean", "olean", out / "G.lean"], project)
    other = lab.project("D9 lean environment")
    lab.ok(["home", "--create"], other)
    new_out = lab.output(other)
    write(new_out / "Gen.lean",
          "@[export raven_gen] def gen (x : UInt8) : UInt8 := x\n"
          "theorem gen_ok (x : UInt8) : gen x = x := rfl\n")
    env = dict(lab.env, RAVEN_LEAN_OUT=".raven/x", RAVEN_LEAN_BINDINGS=".raven/lean.odin")
    lab.ok(["lean", "bindings", new_out / "Gen.lean"], other, env)
    expect((other / ".raven").is_symlink() and (other / "_apalache-out").is_symlink(), "Lean setting did not link")
    expect((new_out / "x/raven.c").is_file() and (new_out / "lean.odin").is_file(), "Lean output missing")
    shrink_project = lab.project("D9 shrink")
    write(shrink_project / "t.json", '{"vars":["i"],"states":[{"i":0},{"i":1},{"i":2}]}\n')
    runner = lab.tool("shrink probe", """
import json, sys
if len(json.load(open(sys.argv[1]))["states"]) > 1:
    print(f"{sys.argv[1]} step 1 action Tick", file=sys.stderr)
    raise SystemExit(1)
""")
    lab.ok(["quint", "shrink", "t.json", ".raven/short.json", "--runner", runner], shrink_project)
    short = lab.output(shrink_project) / "short.json"
    expect(len(json.loads(short.read_text())["states"]) == 2, "shrink output missing or incorrect")


def d10(lab):
    forms = ("", ".raven", "/.raven/", "**/.raven", "#.raven", "!.raven", ".ravenous")
    for i, form in enumerate(forms):
        project = lab.project(f"D10 pattern {i}")
        if form:
            write(project / ".gitignore", form + "\n")
        lab.ok(["init"], project)
        for name in (".raven", "_apalache-out"):
            want = i in (1, 2, 3)
            expect((project / name).is_symlink() == want and os.path.lexists(project / name) == want,
                   f"unexpected slot for pattern {form!r}")
        lab.ok(["init", "--check"], project)
    project = lab.project("D10 prepare")
    lab.ok(["builds", "prepare"], project)
    expect(all((project / name).is_symlink() for name in (".raven", "_apalache-out")), "prepare did not link")


def d11(lab):
    project = lab.project("D11")
    add_counter(project)
    lab.ok(["builds", "prepare"], project)
    local, paired = project / ".raven", project / "_apalache-out"
    out = lab.output(project)
    write(out / "kept", "sentinel")
    before = snapshot(out)
    lab.ok(["builds", "unlink"], project)
    expect(snapshot(out) == before and not local.is_symlink() and not paired.is_symlink(), "unlink changed output")
    expect(lab.ok(["home"], project).stdout.strip() == str(out), "unlink changed home")
    expect(lab.ok(["builds", "unlink"], project).stdout == "", "empty unlink wrote text")
    lab.ok(["quint", "test", *COUNTER], project)
    local.mkdir()
    r = lab.run(["builds", "unlink"], project)
    expect(r.returncode == 1 and local.is_dir(), "removed a real directory")
    local.rmdir()
    local.symlink_to(lab.scratch)
    r = lab.run(["builds", "unlink"], project)
    expect(r.returncode == 1 and local.is_symlink(), "foreign link removed")
    local.unlink()
    local.symlink_to(out)
    paired.symlink_to(lab.scratch)
    r = lab.run(["builds", "unlink"], project)
    expect(r.returncode == 1 and local.is_symlink() and paired.is_symlink(), "partial unlink")
    paired.unlink()
    lab.ok(["builds", "unlink"], project)
    expect(not local.is_symlink(), "interrupted unlink could not resume")
    shutil.rmtree(out)
    local.symlink_to(out)
    lab.ok(["builds", "unlink"], project)
    expect(not local.is_symlink(), "dangling managed link left behind")


def d12(lab):
    project = lab.project("D12")
    add_counter(project)
    env = dict(lab.env, RAVEN_RUNNER="./replay")
    code = "import os; print(os.environ['RAVEN_RUN_DIR'])"
    commands = [["builds", "run", "--", sys.executable, "-c", code]] * 8
    commands += [["quint", "test", *COUNTER]] * 2
    with ExitStack() as owned:
        children = [owned.enter_context(subprocess.Popen(
            [lab.binary, *args], cwd=project, env=env, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )) for args in commands]
        try:
            lines = []
            for child in children:
                log, _ = child.communicate(timeout=TIMEOUT)
                expect(child.returncode == 0, log)
                lines.append(log.strip())
        finally:
            for child in children:
                if child.poll() is None:
                    child.kill()
    dirs = lines[:8] + [re.search(r"ITF directory (.+) \(seed", line)[1] for line in lines[8:]]
    expect(len(set(dirs)) == 10 and all(not Path(d).exists() for d in dirs), "run output shared or left behind")
    expect(not (project / ".raven").exists(), "concurrent command created a slot")


def d13(lab):
    project = lab.project("D13")
    kv_lease(project)
    manifest = "examples/kv_lease/raven.model.json"
    second = "examples/second/raven.model.json"
    write(project / second, (project / manifest).read_text())
    lab.ok(["quint", "codegen", second], project)
    report = lab.scratch / "typecheck args"
    fake = lab.tool("quint", """
import os, subprocess, sys
with open(os.environ['REPORT'], 'a') as log:
    print(sys.argv[-1], file=log)
raise SystemExit(subprocess.call([os.environ['REAL_QUINT'], *sys.argv[1:]]))
""")
    env = dict(lab.env, PATH=str(Path(fake).parent) + os.pathsep + lab.env["PATH"],
               REPORT=str(report), REAL_QUINT=lab.tools["quint"])
    lab.ok(["quint", "check-codegen", manifest, second], project, env)
    paths = [Path(line) for line in report.read_text().splitlines()]
    expect(len(paths) == 2 and all(p.parent.parent == lab.output(project) for p in paths), "manifest scratch location")


def d14(lab):
    project = lab.project("D14")
    lab.ok(["init"], project)
    add_counter(project)
    unrelated = lab.project("D14 other")
    before = snapshot(Path(lab.env["RAVEN_BUILD_ROOT"]).resolve())
    for path in (project / "pkg", unrelated):
        original = snapshot(path)
        r = lab.run(["ir", "check", "."], path)
        expect(r.returncode == 1 and "project root" in r.stderr, r.stderr)
        assert_unchanged(original, path)
    expect(snapshot(Path(lab.env["RAVEN_BUILD_ROOT"]).resolve()) == before, "wrong-root command created output")


def d15(lab):
    project = lab.project("D15")
    add_counter(project)
    write(project / "_apalache-out/stale", "old")
    before = snapshot(project)
    lab.ok(["quint", "test", *COUNTER], project)
    assert_unchanged(before, project)


MUTANTS = {
    "X1": ("output", 'return Output{dir, apalache, slot.kind != .Missing, slot}, true',
           'if slot.kind == .Missing {return Output{path_join(project, ".raven"), apalache, false, slot}, true}\n'
           '\treturn Output{dir, apalache, slot.kind != .Missing, slot}, true',
           d2_mutation, ".raven"),
    "X2": ("check", 'append(&extra, strings.concatenate({"OUT_DIR=", out.apalache}))',
           '_ = out.apalache', d3, "_apalache-out"),
    "X3": ("check", 'append(&extra, strings.concatenate({"TMPDIR=", temp if temp != "" else "/tmp"}))',
           '_ = temp', d3, "'tmp'"),
    "X4": ("output", 'if !ok || !create_output(&x, system_fs_ops(), chosen) {return {}, output_setup_failed(x.err)}',
           'if inherited := os.get_env_alloc(OUTPUT_ENV, context.allocator); inherited != "" {chosen.dir = inherited}\n\tif !ok || !create_output(&x, system_fs_ops(), chosen) {return {}, output_setup_failed(x.err)}',
           d4, "foreign output was used"),
    "X5": ("build_paths", 'sha2.update(&hasher, transmute([]byte)resolved)',
           'sha2.update(&hasher, transmute([]byte)name)', d5, "same directory"),
    "X6": ("output", 'if !matches {', 'if !matches && actual == expected {', d11, "foreign link removed"),
    "X7": ("init", 'if existed[0] || states_link(ignored) {', 'if existed[0] || states_link(ignored) || len(ignored) >= 0 {',
           d10, "unexpected slot for pattern ''"),
}


def run_mutants(scratch):
    build_lab = DirectLab(scratch / "build", RAVEN)
    baseline = cli_mutant(build_lab, "unchanged", "cli/output.odin", 'OUTPUT_ENV :: "RAVEN_OUTPUT_DIR"',
                          'OUTPUT_ENV :: "RAVEN_OUTPUT_DIR"')
    for name, (_, _, _, case, _) in MUTANTS.items():
        case(DirectLab(scratch / f"{name} baseline", baseline))
    for name, (file, old, new, case, reason) in MUTANTS.items():
        mutant = cli_mutant(build_lab, name, f"cli/{file}.odin", old, new)
        try:
            case(DirectLab(scratch / name, mutant))
        except Rejected as error:
            expect(reason in str(error), f"{name} failed for another reason: {error}")
        else:
            raise Rejected(f"{name} survived")
        print(f"{name}: rejected ({reason})", flush=True)


def main():
    home = subprocess.run([RAVEN, "home", "--create"], cwd=ROOT, capture_output=True, text=True,
                          check=True, timeout=TIMEOUT).stdout.strip()
    with tempfile.TemporaryDirectory(prefix="direct output ", dir=home) as directory:
        scratch = Path(directory)
        started = time.monotonic()
        if sys.argv[1:] == ["--mutants"]:
            run_mutants(scratch)
        else:
            cases = {"D1": lambda lab: d1_d2(lab, True), "D2": lambda lab: d1_d2(lab, False)}
            cases.update({f"D{i}": globals()[f"d{i}"] for i in range(3, 16)})
            requested = sys.argv[1:] or list(cases)
            failures = []

            def exercise(name):
                try:
                    result = cases[name](DirectLab(scratch / name, RAVEN))
                except Exception as error:
                    return name, error
                return name, result or "passed"

            def report(result):
                name, outcome = result
                if isinstance(outcome, Exception):
                    failures.append(name)
                    print(f"{name}: FAIL {outcome}", flush=True)
                else:
                    print(f"{name}: {outcome}", flush=True)

            real = [name for name in requested if name in ("D1", "D2")]
            with ThreadPoolExecutor(max_workers=2) as pool:
                for result in pool.map(exercise, real):
                    report(result)
            for name in requested:
                if name not in real:
                    report(exercise(name))
            if failures:
                return 1
            if not sys.argv[1:]:
                gate("test:direct-output", len(requested),
                     [Anchor(name, f"cli/{file}.odin", old) for name, (file, old, *_) in MUTANTS.items()],
                     lambda: run_mutants(scratch), root=ROOT)
        print(f"direct output: passed in {time.monotonic() - started:.1f}s", flush=True)
        return 0


if __name__ == "__main__":
    sys.exit(main())
