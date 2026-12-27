"""Adversarial regression tests for the native raven CLI (cli/).

    mise exec -- python3 tests/adversarial/cli/run.py

Run from the repository root. The suite builds cli/ into a scratch directory (never bin/) and
checks it three ways:

  1. compare alias and subcommand behaviour against each other and the recorded
     compatibility suite in expected.json (exit code, tool arguments and environment);
  2. fixed expectations for worker freshness, wrong root, self-link and concurrency;
  3. a clean bootstrap of a copied tree through the real `mise run build:cli` / `build:ir`.

Nothing starts Apalache, TLC or the repository suite: quint, lean, python and cc are fakes
everywhere, and only `odin` is real in the bootstrap part.

Exit status: 0 no defect, 1 at least one defect, 2 a positive control failed (the harness is
broken; never counted as a defect). The complete log is <scratch>/run.log; it is retained on failure or opt-in.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import importlib.util as _scratch_import
_scratch_spec = _scratch_import.spec_from_file_location("raven_scratch", __import__("pathlib").Path(__file__).resolve().parents[2] / "scratch.py")
_scratch_module = _scratch_import.module_from_spec(_scratch_spec)
_scratch_sys = __import__("sys")
_scratch_bytecode = _scratch_sys.dont_write_bytecode
try:
    _scratch_sys.dont_write_bytecode = True
    _scratch_spec.loader.exec_module(_scratch_module)
finally:
    _scratch_sys.dont_write_bytecode = _scratch_bytecode
Scratch = _scratch_module.Scratch
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
TREE_NAME = "tr ee"  # every scratch repository root contains a space
BINDINGS = "package lean_odin\n// fake bindings\n"
TOOLS = ["odin", "quint", "python", "lean", "cc", "mise"]

counts = {"pass": 0, "defect": 0, "broken": 0, "documented": 0, "skipped": 0}
defects: list[str] = []
log_file = None


def say(text: str = "") -> None:
    print(text, flush=True)
    log_file.write(text + "\n")
    log_file.flush()


def record(status: str, ident: str, what: str, detail: str = "") -> None:
    counts[status] += 1
    if status == "defect":
        defects.append(ident)
    say(f"{status.upper():10} {ident:8} {what}")
    if detail and status != "pass":
        for line in detail.rstrip().splitlines():
            say(f"             {line}")


def control(ident: str, ok: bool, what: str, detail: str = "") -> bool:
    record("pass" if ok else "broken", ident, f"[control] {what}", detail)
    return ok


def expect(ident: str, ok: bool, what: str, detail: str = "") -> bool:
    record("pass" if ok else "defect", ident, what, detail)
    return ok


# ---------------------------------------------------------------- processes


class Result:
    def __init__(self, rc: int, out: str, err: str, log: list, files: dict):
        self.rc, self.out, self.err, self.log, self.files = rc, out, err, log, files

    def tools(self, name: str) -> list:
        return [e for e in self.log if e["tool"] == name]


def spawn(argv: list, cwd: Path, env: dict, timeout: int = 600):
    try:
        p = subprocess.run(
            [str(a) for a in argv],
            cwd=str(cwd),
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    rc = p.returncode if p.returncode >= 0 else 128 - p.returncode
    return rc, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")


def normalize(text: str, tree: Path) -> str:
    text = text.replace(str(tree), "<T>")
    text = re.sub(r'/verify\.[0-9]+(?=/|:|")', "", text)
    text = re.sub(r"\.raven/raven-ir\.new\.\d+", ".raven/raven-ir", text)
    text = re.sub(r"traces\.[A-Za-z0-9]+", "traces.X", text)
    # A custom runner owns a random scratch directory; only its suffix is volatile.
    text = re.sub(r"\.raven/runner\.[A-Za-z0-9]+/runner_", ".raven/runner.X/runner_", text)
    text = re.sub(r"\t\d{4}-\d\d-\d\d \d\d:\d\d:\d\d[^\n]*", "\t<time>", text)  # diff -u headers
    return text.replace("/./", "/")


def read_log(path: Path, tree: Path) -> list:
    if not path.exists():
        return []
    entries = []
    for line in path.read_text().splitlines():
        entry = json.loads(normalize(line, tree))
        args = entry["args"]
        generated_endpoint_prefixes = [
            ["verify", "specs/counter.qnt", "--backend", "tlc", "--invariant", "safe", "--server-endpoint"],
            ["verify", "sp ace/gen.qnt", "--backend", "tlc", "--invariant", "a b", "--server-endpoint"],
            ["verify", "", "--x", "--server-endpoint"],
        ]
        if entry["tool"] == "quint" and args[:-1] in generated_endpoint_prefixes:
            match = re.fullmatch(r"localhost:([1-9][0-9]{0,4})", args[-1])
            if match and int(match[1]) <= 65535 and int(match[1]) != 8822:
                args[-1] = "localhost:<port>"
        if entry["tool"] == "mise" or (entry["tool"] == "odin" and entry["args"] == ["version"]):
            continue  # the native CLI asks for the compiler version to fingerprint the worker
        entries.append(entry)
    return entries


def snapshot(tree: Path) -> dict:
    files = {}
    for path in sorted(tree.rglob("*")):
        rel = normalize(str(path.relative_to(tree)), tree)
        if rel == ".raven/raven-ir.stamp":
            continue  # native only, by design
        if path.is_symlink():
            files[rel] = "link:" + os.readlink(path)
        elif path.is_file():
            data = normalize(path.read_bytes().decode(errors="replace"), tree)
            files[rel] = hashlib.sha1(data.encode()).hexdigest()[:12]
    return files


class Lab:
    """Scratch area: the binary under test, the aliases and the fake tools."""

    def __init__(self, scratch: Path):
        self.scratch = scratch
        self.bin = scratch / "bin"
        self.fakes = scratch / "fakes"
        self.mise_lean = scratch / "fake mise" / "lean"
        self.serial = 0

    def install_fakes(self, directory: Path, names: list) -> None:
        directory.mkdir(parents=True, exist_ok=True)
        body = (HERE / "fake_tool.py").read_text()
        for name in names:
            target = directory / name
            target.write_text(f"#!{sys.executable} -I\n{body}")
            target.chmod(0o755)

    def new_tree(self, label: str) -> Path:
        self.serial += 1
        tree = self.scratch / "trees" / f"{self.serial:03d}-{label}" / TREE_NAME
        make_tree(tree)
        return tree.resolve()

    def env(self, tree: Path, extra: dict | None, cfg: dict | None, path: list | None) -> dict:
        dirs = [str(p) for p in (path if path is not None else [self.fakes])]
        env = {
            "PATH": ":".join(dirs + ["/usr/bin", "/bin"]),
            "HOME": str(self.scratch),
            "LC_ALL": "C",
            "FAKE_LOG": str(tree.parent / "log"),
            "FAKE_CFG": json.dumps(cfg or {}),
            "FAKE_MISE_DIR": str(self.mise_lean),
        }
        env.update(extra or {})
        return env

    def run(self, impl: str, tree: Path, tool: str, args: list, env=None, cfg=None, path=None, cwd=None) -> Result:
        name = "raven" if tool == "raven" else f"raven-{tool}"
        argv = [self.bin / name]
        if impl == "dispatch" and tool != "raven":
            argv = [self.bin / "raven", tool]
        rc, out, err = spawn(argv + list(args), cwd or tree, self.env(tree, env, cfg, path))
        return Result(rc, normalize(out, tree), normalize(err, tree), read_log(tree.parent / "log", tree), snapshot(tree))

    def native(self, tree: Path, tool: str, args: list, **kw) -> Result:
        return self.run("native", tree, tool, args, **kw)


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, newline="")


def make_tree(tree: Path) -> None:
    write(tree / "ir/cmd/main.odin", "package main\n")
    write(tree / "ir/a.odin", "package ir\nA :: 1\n")
    write(tree / "specs/counter.qnt", "module counter {}\n")
    write(tree / "proofs/Verified.lean", "import proofs.Dep\n-- root\n")
    write(tree / "proofs/Dep.lean", "-- dep\n")
    write(tree / "lean-odin/lean.odin", BINDINGS)
    # Support files present in the project, so that no embedded copy is used.
    for helper in ("quint-odin/codegen.py", "quint-odin/shrink.py", "lean-odin/audit_axioms.py",
                   "lean-odin/bindings.py", "lean-odin/runtime.c"):
        write(tree / helper, "")
    write(tree / "tests/parity_native/spec/spec.odin", "package spec\n")
    write(tree / "src/main.odin", "package main\n")
    write(tree / "my pkg/main.odin", "package main\n")
    write(tree / "pkg/p.odin", "package p\n")
    write(tree / "sp ace/pkg/p.odin", "package p\n")
    write(tree / "sp ace/gen.qnt", "module gen {}\n")
    write(tree / ".raven/Gen.lean", "-- generated\n")
    write(tree / "bad name.lean", "-- x\n")
    write(tree / "notlean.txt", "x\n")
    write(tree / "Outside.lean", "-- outside\n")
    src = tree / "sp ace"
    write(
        src / "A.lean",
        "import B\nimport Std.Data\nimport   sub.C -- c\n  import Indented\nimportX\nimport\tTabbed\n"
        "import B\nimport cyc.One\nimport .sub.C\nimport sub..C\nimport Self\n",
    )
    write(src / "B.lean", "import sub.C\r\nimport B\n")
    write(src / "sub/C.lean", "-- leaf\n")
    write(src / "Tabbed.lean", "-- tabbed\n")
    write(src / "Indented.lean", "-- valid indented import\n")
    write(src / "X.lean", "-- never built\n")
    write(src / "Self.lean", "import Self\n")
    write(src / "cyc/One.lean", "import cyc.Two\n")
    write(src / "cyc/Two.lean", "import cyc.One\n")


# ---------------------------------------------------------------- differential cases


def case(ident, tool, *args, env=None, cfg=None, doc=None, stdout="same", shadow=False, advanced=False):
    return dict(id=ident, tool=tool, args=list(args), env=env, cfg=cfg, doc=doc, stdout=stdout, shadow=shadow, advanced=advanced)


LEAN_SP = {"RAVEN_LEAN_SRC": "sp ace", "RAVEN_LEAN_OLEAN": "ole an"}
TWO_INIT = (
    "LEAN_EXPORT lean_object* initialize_A(uint8_t builtin) {\n"
    "LEAN_EXPORT lean_object* initialize_B(uint8_t builtin) {\n"
)

CASES = [
    # --- raven
    case("R01", "raven", stdout="superset"),
    case("R02", "raven", "help", stdout="superset"),
    case("R03", "raven", "--help", stdout="superset"),
    case("R04", "raven", "", stdout="superset"),
    case("R05", "raven", "bogus"),
    case("R06", "raven", "-h"),
    case("R07", "raven", "quint", "help"),
    case("R08", "raven", "ir", stdout="superset"),
    case("R09", "raven", "lean"),
    case("R10", "raven", "quint", "check", "sp ace/gen.qnt"),
    case("R11", "raven", "ir", "check", "sp ace/pkg"),
    case("R12", "raven", "lean", "audit"),
    case("R13", "raven", "verify"),
    case("R14", "raven", "verify", "ignored"),
    case("R15", "raven", "verify", cfg={"exit": {"quint typecheck": 5}}),
    case("R16", "raven", "verify", cfg={"exit": {"quint verify": 6}}),
    case("R17", "raven", "verify", cfg={"exit": {"quint run": 7}}),
    case("R18", "raven", "verify", cfg={"traces": 9}),
    case("R19", "raven", "verify", cfg={"exit": {"replay": 8}}),
    case("R20", "raven", "verify", cfg={"exit": {"app": 9}}),
    case("R21", "raven", "verify", cfg={"exit": {"cc": 3}}),
    case("R22", "raven", "verify", cfg={"signal": {"quint verify": 15}}),
    case("R23", "raven", "quint"),
    case("R24", "raven", "quint", "bogus"),
    # --- raven-quint
    case("Q01", "quint"),
    case("Q02", "quint", "help"),
    case("Q03", "quint", "--help"),
    case("Q04", "quint", ""),
    case("Q05", "quint", "bogus"),
    case("Q06", "quint", "check"),
    case("Q07", "quint", "check", "sp ace/gen.qnt", "extra"),
    case("Q08", "quint", "check", ""),
    case("Q09", "quint", "check", cfg={"exit": {"quint": 7}}),
    case("Q10", "quint", "check", cfg={"signal": {"quint": 9}}),
    case("Q11", "quint", "verify"),
    case("Q12", "quint", "verify", "sp ace/gen.qnt", "--backend", "tlc", "--invariant", "a b"),
    case("Q13", "quint", "verify", "", "--x"),
    case("Q14", "quint", "codegen"),
    case("Q15", "quint", "codegen", "m 1.json", "m2.json"),
    case("Q16", "quint", "check-codegen", "m 1.json", "m2.json", cfg={"exit": {"python": 4}}),
    case("Q17", "quint", "check-codegen"),
    case("Q18", "quint", "shrink"),
    case("Q19", "quint", "shrink", "one"),
    case("Q20", "quint", "shrink", "t 1.json", "o 2.json"),
    case("Q21", "quint", "shrink", "a", "b", "c"),
    case("Q22", "quint", "shrink", "t 1.json", "o 2.json", "--runner", "bin x/run"),
    case("Q23", "quint", "shrink", "--runner", "a"),
    case("Q24", "quint", "shrink", "a", "b", env={"RAVEN_RUNNER": "pk gs/my run/"}),
    case("Q25", "quint", "shrink", "a", "b", cfg={"exit": {"odin build": 3}}),
    case("Q26", "quint", "replay"),
    case("Q27", "quint", "replay", "tr 1.itf.json", "t2.itf.json"),
    case("Q28", "quint", "replay", "t", env={"RAVEN_RUNNER": ""}),
    case("Q29", "quint", "replay", "t", env={"RAVEN_RUNNER": "examples/x y"}, cfg={"exit": {"runner_x y": 4}}),
    case("Q30", "quint", "replay", "t", cfg={"exit": {"odin build": 2}}),
    case("Q31", "quint", "replay", "-x", "--", ""),
    case("Q32", "quint", "simulate"),
    case("Q33", "quint", "test"),
    case("Q34", "quint", "test", "sp ace/gen.qnt", "inv x", "3", "5", "7"),
    case("Q35", "quint", "test", "", "", "", "", ""),
    case("Q36", "quint", "simulate", "s", "i", "0"),
    case("Q37", "quint", "simulate", "s", "i", "01"),
    case("Q38", "quint", "simulate", "s", "i", "3", "x"),
    case("Q39", "quint", "simulate", "s", "i", " 3"),
    case("Q40", "quint", "simulate", "s", "i", "-3"),
    case("Q41", "quint", "simulate", "s", "i", "3", "5", "se ed"),
    case("Q42", "quint", "simulate", "s", "i", "3", "0"),
    case("Q43", "quint", "simulate", "s", "i", "3\n"),
    case("Q44", "quint", "test", "s", "i", "3", cfg={"traces": 2}),
    case("Q45", "quint", "test", "s", "i", "3", cfg={"traces": 4}),
    case("Q46", "quint", "test", "s", "i", "3", cfg={"exit": {"quint run": 1}}),
    case("Q47", "quint", "test", "s", "i", "3", cfg={"exit": {"replay": 4}}),
    case("Q48", "quint", "test", "s", "i", "12"),
    case("Q49", "quint", "test", "s", "i", "2", env={"RAVEN_RUNNER": "pk gs/my run"}),
    case("Q50", "quint", "simulate", "s", "i", "2", "3", "4", "extra"),
    case("Q51", "quint", "check", shadow=True),
    case("Q52", "quint", "codegen", "m.json", shadow=True),
    # --- raven-ir
    case("I01", "ir", stdout="superset"),
    case("I02", "ir", "help", stdout="superset"),
    case("I03", "ir", "--help", stdout="superset"),
    case("I04", "ir", "", stdout="superset"),
    case("I05", "ir", "bogus"),
    case("I06", "ir", "check", "pkg"),
    case("I07", "ir", "check", "sp ace/pkg", "sp ace/pkg/p.odin", "missing.odin"),
    case("I08", "ir", "check", "--checked", "pkg", "pkg/p.odin"),
    case("I09", "ir", "dump", "pkg", "-o"),
    case("I10", "ir", "extract-quint", "--module", "M x", "sp ace/pkg", "-o", "out f.qnt"),
    case("I11", "ir", "check-quint", "sp ace/pkg", "sp ace/gen.qnt"),
    case("I12", "ir", "check-quint", "pkg"),
    case("I13", "ir", "check-lean", "pkg", "--module", "X"),
    case("I14", "ir", "check-quint", "pkg", "sp ace/gen.qnt", "--checked"),
    case("I15", "ir", "lean-vectors", "--import", "M", "--seed", "1", "--count", "2", "pkg", "-o", "f.lean"),
    case("I16", "ir", "quint-vectors", "--seed", "--count", "pkg", "-o", "f.qnt"),
    case("I17", "ir", "check", "-x", "--", "pkg"),
    case("I18", "ir", "check", "pkg", "pkg", cfg={"exit": {"odin check": 3}}),
    case("I19", "ir", "obligations", "pkg", cfg={"exit": {"raven-ir": 6}}),
    case("I20", "ir", "dump", "pkg", cfg={"signal": {"raven-ir": 15}}),
    case("I21", "ir", "check", "pkg", env={"RAVEN_IR_NO_ODIN_CHECK": "1"}),
    case("I22", "ir", "check", "pkg", env={"RAVEN_IR_NO_ODIN_CHECK": "0"}),
    case("I23", "ir", "check", "pkg", env={"RAVEN_IR_NO_ODIN_CHECK": ""}),
    case("I24", "ir", "check", "pkg", cfg={"exit": {"odin build": 4}},
         doc="cli.md: a failed worker build publishes nothing (the legacy script leaves the compiler's partial output)"),
    case("I25", "ir", "bounds", "--fragment=advanced", "sp ace/pkg", advanced=True),
    case("I26", "ir", "bounds", "--fragment=advanced", "pkg", env={"RAVEN_SPEC_ROOT": "sp ec/root"}, advanced=True),
    case("I27", "ir", "check", "--fragment=advanced", "pkg", env={"RAVEN_SPEC_ROOT": ""}, advanced=True),
    case("I28", "ir", "check", "--fragment=core", "pkg", env={"RAVEN_SPEC_ROOT": "x"}, advanced=True),
    case("I29", "ir", "check", "pkg", env={"RAVEN_ODIN_FLAGS": "  -vet \t -strict-style  "}, advanced=True),
    case("I30", "ir", "check", "--fragment=advanced", "pkg", "pkg/p.odin", env={"RAVEN_ODIN_FLAGS": "-collection:x=y"}, advanced=True),
    case("I31", "ir", "check", "pkg", env={"RAVEN_ODIN_FLAGS": "-define:A=\"b c\""}, advanced=True,
         doc="cli.md: RAVEN_ODIN_FLAGS words honour quotes in the native CLI"),
    case("I32", "ir", "check", "--fragment=advanced", "--fragment=advanced", "pkg", advanced=True,
         doc="cli.md: the raven collection is added once however often the flag is repeated"),
    case("I33", "ir", "check", "--fragment", "advanced", "pkg", advanced=True),
    case("I34", "ir", "check",
         doc="legacy wrapper bug: under bash 3.2 an empty operand list trips `set -u` (args[@]: unbound variable)"),
    case("I35", "ir", "check", "pkg", shadow=True),
    # --- raven-lean
    case("L01", "lean"),
    case("L02", "lean", "help"),
    case("L03", "lean", "--help"),
    case("L04", "lean", ""),
    case("L05", "lean", "bogus"),
    case("L06", "lean", "prove"),
    case("L07", "lean", "prove", "no/such.lean"),
    case("L08", "lean", "prove", "sp ace"),
    case("L09", "lean", "prove", "sp ace/A.lean", env=LEAN_SP),
    case("L10", "lean", "audit", "sp ace/A.lean", env=LEAN_SP),
    case("L11", "lean", "prove", "sp ace/A.lean", env={**LEAN_SP, "LEAN_PATH": "/pre set"}),
    case("L12", "lean", "prove", "sp ace/A.lean", env={"RAVEN_LEAN_SRC": "sp ace/", "RAVEN_LEAN_OLEAN": "./ole an"},
         doc="cosmetic: a trailing slash in RAVEN_LEAN_SRC is not doubled in the source path (same file)"),
    case("L13", "lean", "prove", "sp ace/A.lean", env=LEAN_SP, cfg={"exit": {"lean -DwarningAsError=true --root=sp ace -o": 9}}),
    case("L14", "lean", "prove", "sp ace/A.lean", env=LEAN_SP, cfg={"exit": {"python lean-odin/audit_axioms.py defs": 4}}),
    case("L15", "lean", "prove", "", "extra"),
    case("L16", "lean", "prove", cfg={"exit": {"lean": 1}}),
    case("L17", "lean", "audit", cfg={"exit": {"python lean-odin/audit_axioms.py axioms": 3}}),
    case("L18", "lean", "olean"),
    case("L19", "lean", "olean", "./proofs/Verified.lean"),
    case("L20", "lean", "olean", "sp ace/A.lean", env=LEAN_SP),
    case("L21", "lean", "olean", "Outside.lean", env=LEAN_SP),
    case("L22", "lean", "olean", "sp ace/sub/C.lean", env={"RAVEN_LEAN_SRC": "sp ace/sub"}),
    case("L23", "lean", "build"),
    case("L24", "lean", "build", "./proofs/Verified.lean", "my pkg"),
    case("L25", "lean", "build", "notlean.txt"),
    case("L26", "lean", "build", "bad name.lean"),
    case("L27", "lean", "build", ".raven/Gen.lean"),
    case("L28", "lean", "build", "proofs//Verified.lean"),
    case("L29", "lean", "build", "../" + TREE_NAME + "/proofs/Verified.lean"),
    case("L30", "lean", "run"),
    case("L31", "lean", "run", "", ""),
    case("L32", "lean", "run", cfg={"exit": {"app": 5}}),
    case("L33", "lean", "run", cfg={"signal": {"app": 15}}),
    case("L34", "lean", "bindings"),
    case("L35", "lean", "bindings", cfg={"bindings": "package other\n"}),
    case("L36", "lean", "build", cfg={"bindings": "package other\n"}, stdout="always"),
    case("L37", "lean", "build", env={"RAVEN_LEAN_BINDINGS": "missing/dir/b.odin"}),
    case("L38", "lean", "bindings", env={"RAVEN_LEAN_BINDINGS": "missing/dir/b.odin"}),
    case("L39", "lean", "build", cfg={"lean_c": "// no initializer\n"}),
    case("L40", "lean", "build", cfg={"lean_c": TWO_INIT}),
    case("L41", "lean", "build", cfg={"lean_c": "  LEAN_EXPORT lean_object* initialize_X(uint8_t builtin) {\n"}),
    case("L42", "lean", "build", cfg={"lean_c": "LEAN_EXPORT lean_object* initialize_X(uint8_t builtin, lean_object* w) {\nint y;\n"}),
    case("L43", "lean", "build", cfg={"exit": {"lean -DwarningAsError=true -c": 2}}),
    case("L44", "lean", "build", cfg={"exit": {"python lean-odin/audit_axioms.py exports": 5}}),
    case("L45", "lean", "build", cfg={"exit": {"python lean-odin/bindings.py": 6}}),
    case("L46", "lean", "build", cfg={"exit": {"cc": 7}}),
    case("L47", "lean", "build", cfg={"exit": {"odin build": 8}}),
    case("L48", "lean", "build", cfg={"exit": {"lean --print-prefix": 1}}),
    case("L49", "lean", "run", env={
        "RAVEN_LEAN_OUT": "out dir", "RAVEN_LEAN_LIB": "my_lib", "RAVEN_LEAN_PACKAGE": "pk",
        "RAVEN_LEAN_BIN": "out dir/the app", "RAVEN_LEAN_BINDINGS": "lean-odin/lean.odin"}),
    case("L50", "lean", "build", env={"RAVEN_LEAN_OUT": "a/b/c"}),
    case("L51", "lean", "build", cfg={"mise_fail": True}),
    case("L52", "lean", "build", cfg={"lean_prefix": "/pre fix/with space"}),
    case("L53", "lean", "prove", shadow=True),
    # SIGINT (Ctrl-C) in a child must not look like the usage-error exit status 2.
    case("L54", "lean", "prove", cfg={"signal": {"lean": 2}}),
    case("Q53", "quint", "test", "s", "i", "2", cfg={"signal": {"replay": 2}}),
]


def describe(c: dict) -> str:
    extra = ""
    if c["env"]:
        extra += f" env={c['env']}"
    if c["cfg"]:
        extra += f" cfg={c['cfg']}"
    if c["shadow"]:
        extra += " [non-executable quint/python/lean files earlier on PATH]"
    return f"raven{'' if c['tool'] == 'raven' else '-' + c['tool']} {c['args']}{extra}"


def compare(c: dict, old: Result, new: Result) -> list:
    diffs = []
    if old.rc != new.rc:
        diffs.append(f"exit: dispatch {old.rc}, native {new.rc}")
        diffs.append(f"  dispatch stderr: {old.err.strip()[-300:]!r}")
        diffs.append(f"  native stderr: {new.err.strip()[-300:]!r}")
    if old.log != new.log:
        diffs.append(f"tool invocations differ (dispatch {len(old.log)}, native {len(new.log)})")
        for i in range(max(len(old.log), len(new.log))):
            a = old.log[i] if i < len(old.log) else None
            b = new.log[i] if i < len(new.log) else None
            if a != b:
                diffs.append(f"  first difference at #{i}:")
                diffs.append(f"    dispatch {json.dumps(a)}")
                diffs.append(f"    native {json.dumps(b)}")
                break
    if old.files != new.files:
        keys = sorted(k for k in set(old.files) | set(new.files) if old.files.get(k) != new.files.get(k))
        diffs.append(f"files differ: {[(k, old.files.get(k), new.files.get(k)) for k in keys[:6]]}")
    mode = c["stdout"]
    if mode == "superset":
        have = new.out.splitlines()
        missing = [line for line in old.out.splitlines() if line not in have]
        # The synopsis line may gain commands (bounds): every dispatch command must still be named.
        synopsis = " ".join(line for line in have if line.startswith("usage:"))
        missing = [
            line for line in missing
            if not (line.startswith("usage:") and all(word in synopsis for word in re.split(r"[ |]", line)))
        ]
        if missing:
            diffs.append(f"native stdout lacks dispatch lines: {missing[:3]}")
    elif mode == "always" or (old.rc == 0 and new.rc == 0):
        if old.out != new.out:
            diffs.append(f"stdout: dispatch {old.out[-300:]!r}, native {new.out[-300:]!r}")
    return diffs


def run_pair(lab: Lab, c: dict):
    results = []
    for impl in ("dispatch", "native"):
        tree = lab.new_tree(f"{c['id']}-{impl}")
        path = None
        if c["shadow"]:
            # A directory and non-executable files with tool names come first on PATH; a shell
            # skips both and finds the executable further along.
            shadow = tree.parent / "shadow"
            (shadow / "odin").mkdir(parents=True)
            for name in ("quint", "python", "lean"):
                (shadow / name).write_text("not a program\n")
                (shadow / name).chmod(0o644)
            path = [shadow, lab.fakes]
        results.append(lab.run(impl, tree, c["tool"], c["args"], env=c["env"], cfg=c["cfg"], path=path))
    return results


def differential(lab: Lab) -> None:
    say("\n== differential: aliases, dispatch and recorded tool calls ==")
    expected = json.loads((HERE / "expected.json").read_text())
    control("C06", set(expected) == {c["id"] for c in CASES}, "all CLI cases have recorded expectations")

    # Positive controls: the fakes record exact argv, exit rules apply to both sides, and the
    # comparison reports a real difference.
    probe = case("C00", "quint", "check", "sp ace/gen.qnt")
    old, new = run_pair(lab, probe)
    want = [{"tool": "quint", "args": ["typecheck", "sp ace/gen.qnt"]}]
    control("C01", old.log == want and new.log == want, "both sides record the exact quint argv", f"{old.log} / {new.log}")
    control("C02", old.rc == 0 and new.rc == 0, "both sides exit 0 on success", f"{old.rc} {old.err} / {new.rc} {new.err}")
    other = run_pair(lab, case("C00", "quint", "check", "pkg/other.qnt"))[1]
    control("C03", bool(compare(probe, old, other)), "comparison detects a different argv")
    old, new = run_pair(lab, case("C00", "quint", "check", cfg={"exit": {"quint typecheck": 7}}))
    control("C04", old.rc == 7 and new.rc == 7, "fake exit rules reach both sides", f"{old.rc} / {new.rc}")
    old, new = run_pair(lab, case("C00", "lean", "build"))
    control(
        "C05",
        old.rc == 0 and len(old.tools("cc")) == 1 and len(old.tools("odin")) == 1,
        "dispatch raven-lean build completes against the fakes (cc and odin build reached)",
        f"rc {old.rc} {old.err[-300:]}",
    )

    for c in CASES:
        old, new = run_pair(lab, c)
        diffs = compare(c, old, new)
        rc, calls = expected[c["id"]]
        if sys.platform != "darwin":
            for call in calls:
                if call["tool"] == "cc":
                    args = call["args"]
                    args.insert(args.index("-o"), "-Wl,-Bsymbolic")
                    args[-1] = args[-1].removesuffix(".dylib") + ".so"
        if (rc, calls) != (new.rc, new.log):
            diffs.append(f"expected {rc}, {calls!r}, got {new.rc}, {new.log!r}")
        if not diffs:
            record("pass", c["id"], f"{describe(c)} -> exit {new.rc}, {len(new.log)} tool calls")
        else:
            record("defect", c["id"], describe(c), "\n".join(diffs))


# ---------------------------------------------------------------- fixed expectations


def builds(result: Result) -> int:
    return len([e for e in result.tools("odin") if e["args"][:1] == ["build"]])


def worker_freshness(lab: Lab) -> None:
    say("\n== IR worker: stale, missing and damaged artifacts ==")
    tree = lab.new_tree("fresh")
    worker = tree / ".raven/raven-ir"
    stamp = tree / ".raven/raven-ir.stamp"
    r = lab.native(tree, "ir", ["build-worker"])
    ok = control("F01", r.rc == 0 and builds(r) == 1 and os.access(worker, os.X_OK) and stamp.is_file(), "build-worker builds the worker once", r.err)
    r = lab.native(tree, "ir", ["dump", "pkg"])
    ok &= control("F02", r.rc == 0 and builds(r) == 1 and len(r.tools("raven-ir")) == 1, "a fresh worker is reused and run", r.err)
    write(tree / "ir/a.odin", "package ir\nA :: 2\n")
    r = lab.native(tree, "ir", ["dump", "pkg"])
    ok &= control("F03", r.rc == 0 and builds(r) == 2, "an edited ir source rebuilds the worker", r.err)
    if not ok:
        return

    # The legacy guard is `[[ ! -x .raven/raven-ir ]]`: a worker that lost its execute bit
    # (archive extraction, copy through a filesystem without modes) is rebuilt.
    before = builds(r)
    worker.chmod(0o644)
    r = lab.native(tree, "ir", ["dump", "pkg"])
    expect(
        "F04",
        r.rc == 0 and builds(r) == before + 1,
        "a worker without the execute bit is rebuilt (legacy: `! -x` rebuilds)",
        f"exit {r.rc}, builds {builds(r) - before}, stderr {r.err.strip()!r}",
    )
    lab.native(tree, "ir", ["build-worker", "--force"])

    # The stamp vouches for the sources, not for the file it sits next to.
    r0 = lab.native(tree, "ir", ["build-worker"])
    good = worker.read_bytes()
    impostor = good + b"\n# built from other sources\n"
    worker.write_bytes(impostor)
    worker.chmod(0o755)
    r = lab.native(tree, "ir", ["dump", "pkg"])
    ran_impostor = r.rc == 0 and len(r.tools("raven-ir")) > len(r0.tools("raven-ir")) and worker.read_bytes() == impostor
    expect(
        "F05",
        not ran_impostor,
        "a worker replaced behind a matching stamp is not run as fresh",
        "the replaced binary ran with exit 0 and no rebuild (e.g. tests/stage6_ir.py builds .raven/raven-ir "
        "directly; after a source revert the stamp matches again)",
    )
    worker.write_bytes(b"")
    worker.chmod(0o755)
    before = builds(r)
    r = lab.native(tree, "ir", ["dump", "pkg"])
    expect(
        "F06",
        r.rc == 0 and builds(r) == before + 1,
        "a zero-byte worker behind a matching stamp is rebuilt",
        f"exit {r.rc}, builds {builds(r) - before}, stderr {r.err.strip()!r}",
    )
    r = lab.native(tree, "ir", ["build-worker", "--force"])
    control("F07", r.rc == 0 and worker.read_bytes() == good, "build-worker --force repairs the worker", r.err)

    # A fresh worker with the compiler gate disabled needs no compiler in the legacy script.
    no_odin = lab.scratch / "fakes-no-odin"
    lab.install_fakes(no_odin, [t for t in TOOLS if t != "odin"])
    env = {"RAVEN_IR_NO_ODIN_CHECK": "1"}
    r = lab.native(tree, "ir", ["dump", "pkg"], env=env)
    control("F08", r.rc == 0, "fresh worker, gate disabled, odin on PATH: runs", r.err)
    calls = len(r.tools("raven-ir"))
    r = lab.native(tree, "ir", ["dump", "pkg"], env=env, path=[no_odin])
    expect(
        "F09",
        r.rc == 0 and len(r.tools("raven-ir")) == calls + 1,
        "fresh worker, gate disabled, no odin on PATH: the worker still runs (legacy does)",
        f"exit {r.rc}, stderr {r.err.strip()!r}",
    )
    r = lab.native(tree, "ir", ["dump", "pkg"], path=[no_odin])
    expect("F10", r.rc == 127, "gate enabled and no odin on PATH exits 127 (as documented for a missing tool)", f"exit {r.rc}, stderr {r.err.strip()!r}")
    ltree = lab.new_tree("fresh-dispatch")
    lab.run("dispatch", ltree, "ir", ["dump", "pkg"])
    r = lab.run("dispatch", ltree, "ir", ["dump", "pkg"], env=env, path=[no_odin])
    control("F11", r.rc == 0 and len(r.tools("raven-ir")) == 2, "dispatch: fresh worker runs without odin on PATH", r.err)
    (ltree / ".raven/raven-ir").chmod(0o644)
    r = lab.run("dispatch", ltree, "ir", ["dump", "pkg"])
    control("F12", r.rc == 0 and builds(r) == 2, "dispatch: a non-executable worker is rebuilt", r.err)

    # Concurrent first builds: every process succeeds and a complete worker is published.
    tree = lab.new_tree("race")
    env = lab.env(tree, None, None, None)
    procs = [
        subprocess.Popen([str(lab.bin / "raven-ir"), "build-worker"], cwd=str(tree), env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        for _ in range(8)
    ]
    codes = [(p.wait(timeout=120), p.stderr.read().decode(errors="replace")) for p in procs]
    leftovers = [p.name for p in (tree / ".raven").iterdir() if ".new." in p.name]
    raced = len([e for e in read_log(tree.parent / "log", tree) if e["tool"] == "odin" and e["args"][:1] == ["build"]])
    r = lab.native(tree, "ir", ["dump", "pkg"])
    expect(
        "F13",
        all(c == 0 for c, _ in codes) and not leftovers and r.rc == 0 and len(r.tools("raven-ir")) == 1,
        "8 concurrent build-worker runs all succeed, leave no temporary file and a runnable worker",
        f"codes {[c for c, _ in codes]}, leftovers {leftovers}, stderr {[e for _, e in codes if e][:2]}",
    )
    expect("F14", 1 <= raced <= 8 and builds(r) == raced, "the worker is not rebuilt again after the race settles", f"odin builds: {raced} during the race, {builds(r)} after")


def wrong_root(lab: Lab) -> None:
    say("\n== wrong root, help, self-link ==")
    tree = lab.new_tree("root")
    empty = tree.parent / "not a repo"
    empty.mkdir()
    at_root = lab.native(tree, "ir", ["check", "pkg"])
    control("W01", at_root.rc == 0 and len(at_root.tools("raven-ir")) == 1, "raven-ir check works at the root", at_root.err)
    r = lab.native(tree, "ir", ["check", "pkg"], cwd=empty)
    expect(
        "W02",
        r.rc not in (0, 2) and "root" in r.err and not (empty / ".raven").exists() and r.log == at_root.log,
        "raven-ir outside a repository fails with a root diagnostic, builds nothing and creates no .raven",
        f"exit {r.rc}, stderr {r.err.strip()!r}, created {[p.name for p in empty.iterdir()]}",
    )
    r = lab.native(tree, "ir", ["check", "../pkg"], cwd=tree / "ir")
    expect("W03", r.rc != 0 and "root" in r.err and not (tree / "ir/.raven").exists(), "raven-ir from a subdirectory of the repository is refused the same way", f"exit {r.rc}, {r.err.strip()!r}")
    r = lab.native(tree, "lean", ["run"], cwd=empty)
    expect("W04", r.rc == 2 and "No such Lean file: proofs/Verified.lean" in r.err and not list(empty.iterdir()), "raven-lean outside a repository exits 2 before creating anything", f"exit {r.rc}, {r.err.strip()!r}")
    r = lab.native(tree, "ir", ["help"], cwd=empty)
    expect("W05", r.rc == 0 and "usage: raven-ir" in r.out and r.err == "" and not list(empty.iterdir()), "help works anywhere and has no side effect", f"exit {r.rc}")
    for tool, text in (("raven", "raven verify"), ("ir", "usage: raven-ir"), ("lean", "raven-lean prove"), ("quint", "raven-quint check")):
        a = lab.native(tree, tool, ["help"])
        b = lab.native(tree, tool, ["--help"])
        d = lab.native(tree, tool, [])
        bad = lab.native(tree, tool, ["--no-such-command"])
        expect(
            "W06",
            a.rc == b.rc == d.rc == 0 and a.out == b.out == d.out and text in a.out and a.err == "" and bad.rc == 2 and bad.out == "" and text in bad.err,
            f"{tool}: help, --help and no arguments print the same usage on stdout; a bad command prints it on stderr with exit 2",
            f"exits {a.rc} {b.rc} {d.rc} {bad.rc}",
        )
    made = sorted(p.name for p in (tree / ".raven").iterdir())
    expect("W07", made == ["Gen.lean", "raven-ir", "raven-ir.stamp"], "help and usage errors build nothing", f".raven: {made}")

    # self-link
    links = tree / "li nks/deep"
    (tree / "li nks").mkdir()
    r = lab.native(tree, "raven", ["self-link", "li nks/deep"])
    ok = r.rc == 0
    for name in ("raven-ir", "raven-lean", "raven-quint"):
        h = spawn([links / name, "help"], empty, lab.env(tree, None, None, None))
        ok &= h[0] == 0 and name in h[1]
    expect("S01", ok, "self-link DIR creates the directory and aliases that dispatch by name", r.err)
    os.remove(links / "raven-ir")
    (links / "raven-ir").write_text("stale file")
    os.remove(links / "raven-lean")
    os.symlink("/nonexistent/raven", links / "raven-lean")
    r = lab.native(tree, "raven", ["self-link", "li nks/deep"])
    h = spawn([links / "raven-ir", "help"], tree, lab.env(tree, None, None, None))
    g = spawn([links / "raven-lean", "help"], tree, lab.env(tree, None, None, None))
    expect("S02", r.rc == 0 and h[0] == 0 and g[0] == 0, "self-link replaces a stale regular file and a dangling symlink", f"{r.rc} {r.err} {h[0]} {g[0]}")
    r = lab.native(tree, "raven", ["self-link", "notlean.txt/sub"])
    expect("S03", r.rc == 1 and r.err.startswith("raven: "), "self-link below a regular file fails with a diagnostic", f"exit {r.rc}, {r.err.strip()!r}")
    targets = {n: os.readlink(lab.bin / n) for n in ("raven-ir", "raven-lean", "raven-quint")}
    expect("S04", set(targets.values()) == {"raven"}, "the default aliases are relative links, so bin/ can be moved", str(targets))
    moved = tree.parent / "moved bin"
    shutil.copytree(lab.bin, moved, symlinks=True)
    h = spawn([moved / "raven-quint", "help"], tree, lab.env(tree, None, None, None))
    expect("S05", h[0] == 0 and "raven-quint check" in h[1], "a moved bin/ keeps working", f"exit {h[0]} {h[2]}")
    # argv[0] decides: an alias that is asked for another tool's command must refuse it.
    r = lab.native(tree, "quint", ["self-link", "x"])
    expect("S06", r.rc == 2 and not (tree / "x").exists(), "raven-quint self-link is a usage error, not a link operation", f"exit {r.rc}")


def static_checks() -> None:
    say("\n== static: no shell in the CLI or its tasks ==")
    banned = re.compile(r'"(?:/bin/)?(?:ba|z|da)?sh"|"cmd(?:\.exe)?"|"-c",\s*"')
    hits = []
    for path in sorted((ROOT / "cli").glob("*.odin")):
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if banned.search(line):
                hits.append(f"{path.name}:{number}: {line.strip()}")
    expect("T01", not hits, "cli/*.odin starts no shell", "\n".join(hits))
    control("T02", bool(banned.search('run({"sh", "-c", "x"})')) and bool(banned.search('run({"/bin/bash"})')), "the shell pattern matches a seeded shell call")
    text = (ROOT / "mise.toml").read_text()
    blocks = dict(re.findall(r'^\[tasks\."?([a-z:]+)"?\]\n(.*?)(?=^\[|\Z)', text, re.S | re.M))
    shellish = re.compile(r'"(?:mkdir|rm|cp|ln|bash|sh|test)\b[^"]*"|&&|\|\||;|\$\(')
    for task in ("build:cli", "build:ir", "test:cli"):
        body = blocks.get(task)
        if body is None:
            record("broken", "T03", f"[control] mise.toml has no task {task}")
            continue
        runs = re.findall(r'^run\s*=\s*(\[.*?\]|".*?")\s*$', body, re.S | re.M)
        found = shellish.findall(" ".join(runs))
        expect("T03", not found, f"mise task {task} runs only odin and raven commands (no shell utilities)", f"found {found}")
    control("T04", bool(shellish.search('"mkdir -p bin"')) and not shellish.search('"odin build cli -out:bin/raven"'), "the task pattern separates a shell utility from an odin command")


# ---------------------------------------------------------------- real bootstrap


def bootstrap(lab: Lab) -> None:
    say("\n== clean bootstrap through the real mise tasks (real odin; no quint, lean or model checker) ==")
    mise = shutil.which("mise")
    if not mise:
        record("skipped", "B00", "mise not on PATH")
        return
    tree = lab.scratch / "bootstrap" / "clean tree"
    tree.mkdir(parents=True)
    # The binary embeds support, quint-odin, lean-odin and raven:spec.
    for name in ("cli", "ir", "support", "quint-odin", "lean-odin", "tests/parity_native/spec"):
        shutil.copytree(ROOT / name, tree / name)
    # ir/ir_test.odin imports the gate controller example.
    shutil.copytree(ROOT / "examples/gate_controller", tree / "examples/gate_controller")
    shutil.copyfile(ROOT / "mise.toml", tree / "mise.toml")
    write(tree / "probe/p.odin", "package probe\n\nadd :: proc(a, b: u8) -> u8 { return a + b }\n")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("RAVEN_", "FAKE_", "__MISE"))}
    env["RAVEN_BUILD_ROOT"] = str(lab.scratch / "build outputs")
    env["MISE_TRUSTED_CONFIG_PATHS"] = str(tree)
    env["MISE_YES"] = "1"

    def task(name: str):
        return spawn([mise, "run", name], tree, env, timeout=900)

    def tail(result) -> str:
        return f"exit {result[0]}\n{(result[1] + result[2])[-600:]}"

    # Informational: does the compiler create the output directory itself?
    probe = spawn([shutil.which("odin") or "odin", "build", "cli", "-out:fresh dir/raven"], tree, env)
    say(f"info: `odin build cli -out:<missing dir>/raven` exits {probe[0]} ({'creates the directory' if probe[0] == 0 else 'does not create the directory'})")
    shutil.rmtree(tree / "fresh dir", ignore_errors=True)

    r = task("build:cli")
    aliases = ("raven-ir", "raven-lean", "raven-quint")
    if not control("B01", r[0] == 0 and (tree / "bin/raven").is_file() and all((tree / "bin" / a).exists() for a in aliases), "mise run build:cli in a clean tree builds bin/raven and its aliases", tail(r)):
        return
    r = task("build:ir")
    expect("B02", r[0] == 0 and os.access(tree / ".raven/raven-ir", os.X_OK) and (tree / ".raven/raven-ir.stamp").is_file(), "mise run build:ir in a clean tree builds the real IR worker", tail(r))
    h = spawn([tree / "bin/raven-ir", "check", "probe"], tree, env)
    expect("B03", h[0] == 0 and "ok probe" in h[1], "the bootstrapped worker checks a real package", tail(h))
    h = spawn([tree / "bin/raven-ir", "check", "probe/missing.odin"], tree, env)
    expect("B04", h[0] != 0, "a missing source is rejected by the real compiler gate", tail(h))
    write(tree / "probe bad/p.odin", "package bad\nf :: proc() { x := }\n")
    h = spawn([tree / "bin/raven-ir", "check", "probe bad"], tree, env)
    expect("B05", h[0] != 0 and "ok probe" not in h[1], "invalid Odin under a spaced path is rejected", tail(h))

    # Missing artifacts behind an up-to-date bin/raven.
    os.remove(tree / ".raven/raven-ir")
    r = task("build:ir")
    expect("B06", r[0] == 0 and os.access(tree / ".raven/raven-ir", os.X_OK), "build:ir restores a deleted worker (stamp left behind)", tail(r))
    os.remove(tree / "bin/raven-ir")
    r = task("build:cli")
    expect(
        "B07",
        r[0] == 0 and (tree / "bin/raven-ir").exists(),
        "build:cli restores a deleted alias while bin/raven is up to date",
        "outputs = [\"bin/raven\"] makes mise skip the task, so `bin/raven self-link` never reruns\n" + tail(r),
    )
    r = task("build:ir")
    expect("B08", r[0] == 0, "build:ir works after an alias was deleted", tail(r))
    spawn([tree / "bin/raven", "self-link"], tree, env)
    r = task("build:ir")
    control("B09", r[0] == 0, "after `bin/raven self-link` build:ir works again", tail(r))

    # A stale binary: the task must notice an edited CLI source.
    source = tree / "cli/main.odin"
    source.write_text(source.read_text().replace('VERSION :: "raven-cli 1"', 'VERSION :: "raven-cli adversarial"'))
    r = task("build:cli")
    h = spawn([tree / "bin/raven", "version"], tree, env)
    expect("B10", r[0] == 0 and "raven-cli adversarial" in h[1], "build:cli rebuilds bin/raven after a cli/ source edit", tail(r) + "\n" + tail(h))


# ---------------------------------------------------------------- main


def main() -> int:
    global log_file, _scratch
    os.chdir(ROOT)
    (ROOT / ".raven").mkdir(exist_ok=True)
    scratch = Path((_scratch := Scratch(ROOT / ".raven", "fable-cli.")).path).resolve()
    log_path = scratch / "run.log"
    log_file = open(log_path, "w")
    lab = Lab(scratch)

    odin = shutil.which("odin")
    if not odin:
        say("odin not on PATH; run through `mise exec --`")
        log_file.close()
        return _scratch.finish(2)
    lab.bin.mkdir()
    rc, out, err = spawn([odin, "build", "cli", f"-out:{lab.bin / 'raven'}"], ROOT, dict(os.environ))
    if not control("A01", rc == 0 and (lab.bin / "raven").is_file(), "odin build cli (binary under test, built from the current sources)", out + err):
        return finish(log_path)
    rc, out, err = spawn([lab.bin / "raven", "self-link"], ROOT, dict(os.environ))
    if not control("A02", rc == 0 and all((lab.bin / f"raven-{t}").exists() for t in ("ir", "lean", "quint")), "raven self-link", out + err):
        return finish(log_path)
    lab.install_fakes(lab.fakes, TOOLS)
    lab.install_fakes(lab.mise_lean / "bin", ["lean"])

    differential(lab)
    worker_freshness(lab)
    wrong_root(lab)
    static_checks()
    if os.environ.get("RAVEN_ADV_SKIP_BOOTSTRAP") == "1":
        record("skipped", "B00", "bootstrap part skipped by RAVEN_ADV_SKIP_BOOTSTRAP=1")
    else:
        bootstrap(lab)
    return finish(log_path)


def finish(log_path: Path) -> int:
    code = 2 if counts["broken"] else 1 if counts["defect"] else 0
    say("")
    say(" ".join(f"{k}={v}" for k, v in counts.items()))
    if defects:
        say("defects: " + " ".join(defects))
    log_file.close()
    code = _scratch.finish(code)
    print(f"exit status {code}")
    return code


if __name__ == "__main__":
    sys.exit(main())
