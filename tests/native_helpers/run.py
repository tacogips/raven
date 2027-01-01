"""Differential test of the Odin helpers against the former Python programs.

  python run.py             golden cases, live comparison, injected faults
  python run.py --record    rewrite golden/ from the programs of BASE
  python run.py --record-live  record the fixed live comparisons after both sides agree
  python run.py --shared-binary  use the CLI supplied by the mise dependency
  python run.py --mutants   source mutants that named cases must reject
  python run.py --tables    print cli/compat_printable.gen.odin

The expectations are recorded from the Python files of commit BASE, never from the
Odin code. An allowed difference (N1..N9 of docs/migration/raven-native.md) is named
in the case table; a case that differs without a rule fails, and so does a rule that
a case does not need. Everything runs in scratch directories.
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
import base64
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parents[1] / "scripts"))
from check_modes import controls  # noqa: E402
from fault_controls import Anchor, gate  # noqa: E402

import cases  # noqa: E402
import fakes  # noqa: E402

ROOT = HERE.parents[1]
BASE = "32b596f656173dc72175adc26c713a25de70b11a"
GOLDEN = HERE / "golden"
RECORDED = ["quint-odin/codegen.py", "quint-odin/shrink.py", "lean-odin/bindings.py",
            "lean-odin/audit_axioms.py", "cli/build_paths.py", "lean-odin/Audit.lean"]
TIMEOUT = 1800
WORKERS = max(1, min(2, int(os.environ.get("MISE_JOBS", "2"))))
LARGE = 16 * 1024
LIVE_GOLDEN = GOLDEN / "live.json"
SEED = 20261227
MISSING = re.compile(r"Lean ABI error: Lean exports raven_\w+ but .* has no LEAN_EXPORT prototype for it\n")
RANDOM_NAME = re.compile(r"(typecheck\.|run\.|shrink\.|\.move-|\.copy-)[a-z0-9_]{8}(?![a-z0-9_])")
OBSERVATION_ENV = "RAVEN_TEST_HELPER_OBSERVATION_V1"
OBSERVATION_FILE = "observation-v1.json"


def physical_directory(path: Path) -> int:
    """Open each component relative to a held parent without following links."""
    if not path.is_absolute() or path.anchor != "/" or ".." in path.parts:
        raise ValueError("expected a physical absolute directory")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(path.anchor, flags)
    try:
        for component in path.parts[1:]:
            child = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = child
    except BaseException:
        os.close(fd)
        raise
    return fd


def binary_identity(path: Path) -> dict:
    def identity(fd: int) -> dict:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("expected the staged regular CLI")
        return {"device": info.st_dev, "inode": info.st_ino, "mode": info.st_mode,
                "links": info.st_nlink, "length": info.st_size,
                "mtime_ns": info.st_mtime_ns, "ctime_ns": info.st_ctime_ns}

    parent = physical_directory(path.parent)
    try:
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        try:
            before = identity(fd)
            os.set_blocking(fd, True)
            with os.fdopen(fd, "rb", closefd=False) as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            if before != identity(fd):
                raise ValueError("staged CLI changed while hashing")
            return {"path": str(path), **before, "sha256": digest}
        finally:
            os.close(fd)
    finally:
        os.close(parent)


def observation_json(value) -> bytes:
    def encode_bytes(data):
        if isinstance(data, bytes):
            return {"base64": base64.b64encode(data).decode("ascii"), "length": len(data)}
        raise TypeError(type(data).__name__)

    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True,
                      allow_nan=False, default=encode_bytes).encode("ascii")


def input_identity(entry: dict) -> dict:
    if "data" not in entry:
        return dict(entry)
    data = entry["data"]
    return {"mode": entry["mode"], "length": len(data), "sha256": hashlib.sha256(data).hexdigest()}


class ObservationRow:
    def __init__(self, slots: list, index: int, ordinal: int, item: dict):
        self.slots = slots
        self.index = index
        self.ordinal = ordinal
        self.case_id = item["id"]
        self.input_digest = object_digest(item)
        self.complete = True
        self.metadata = None
        self.result = None

    def capture(self, before, after, context, item, cwd, work, marks, env):
        try:
            if not self.complete:
                return
            changes = {name: {"before": deepcopy(before.get(name)), "after": deepcopy(after.get(name))}
                       for name in before.keys() | after.keys() if before.get(name) != after.get(name)}
            self.metadata = {
                "cwd": str(cwd), "work": str(work),
                "base": str(context.base) if context.base is not None else None,
                "projects": list(zip(item["projects"], marks, strict=True)),
                "tool_paths": {"PATH": env["PATH"], "RAVEN_TOOL_LEAN": env.get("RAVEN_TOOL_LEAN"),
                               "quint_lookup": context.real.get("quint") if item["tools"] == "quint" else None},
                "inputs": {name: input_identity(entry) for name, entry in before.items()},
                "raw_files": changes,
            }
        except Exception:
            pass

    def finish(self, argv: list, process: tuple, result: dict) -> None:
        if self.metadata is not None and argv[0] == str(ROOT / "bin/raven"):
            try:
                self.result = deepcopy(result)
                self.observe(self.case_id, self.input_digest, tuple(argv), *process, self.result["files"])
            except Exception:
                pass

    def observe(self, case_id: str, input_digest: str, argv: tuple[str, ...],
                exit_code: int, stdout: bytes, stderr: bytes, files: dict) -> None:
        self.slots[self.index] = observation_json({
            "case_id": case_id, "input_digest": input_digest, "ordinal": self.ordinal,
            **self.metadata, "argv": argv, "exit": exit_code, "stdout": stdout, "stderr": stderr,
            "result": {**self.result, "files": files},
        })


class Observation:
    """Single owner for one invocation. The coordinator excludes other writers.

    V1 seals canonical JSON of payload with SHA-256. Read only after helper exit
    and require the final file to be the directory's sole entry. The basename of
    the private directory is the launch token the coordinator supplies.
    """

    def __init__(self, directory: Path, fd: int):
        self.directory = directory
        self.fd = fd
        self.first = 0
        self.names = ()
        self.slots = []
        self.binary = None

    def prepare(self, first: int, repository: list) -> None:
        try:
            names = tuple(item["id"] for item in repository)
            if names and len(set(names)) == len(names):
                slots = [None] * len(names)
                self.first, self.names, self.slots = first, names, slots
        except Exception:
            pass

    def start(self, path: Path) -> None:
        try:
            if self.names and path == ROOT / "bin/raven":
                self.binary = binary_identity(path)
        except Exception:
            pass

    def bind(self, ordinal: int, item: dict) -> ObservationRow | None:
        index = ordinal - self.first
        try:
            if self.binary is not None and 0 <= index < len(self.names) and item["id"] == self.names[index]:
                return ObservationRow(self.slots, index, ordinal, item)
        except Exception:
            pass
        return None

    def publish(self, path: Path) -> None:
        try:
            if self.binary is None or None in self.slots or binary_identity(path) != self.binary:
                return
            payload = {"token": self.directory.name, "binary": self.binary,
                       "row_count": len(self.slots), "rows": [json.loads(row) for row in self.slots]}
            document = observation_json({
                "version": 1, "payload": payload,
                "sha256": hashlib.sha256(observation_json(payload)).hexdigest(),
            }) + b"\n"
            self.write(document)
        except Exception:
            pass

    def write(self, document: bytes) -> None:
        # Check the visible directory still refers to the private directory held at startup.
        current = physical_directory(self.directory)
        try:
            if not os.path.samestat(os.fstat(current), os.fstat(self.fd)):
                raise ValueError("observation directory changed")
            require_private_directory(current)
        finally:
            os.close(current)

        pending = ".observation-v1.pending"
        fd = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=self.fd)
        linked = False
        try:
            with os.fdopen(fd, "wb") as stream:
                if stream.write(document) != len(document):
                    raise OSError("short observation write")
                stream.flush()
                os.fsync(stream.fileno())
            fd = os.open(pending, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=self.fd)
            with os.fdopen(fd, "rb") as stream:
                # Exact bytes through EOF also verify the constructed schema, row count and digest.
                if stream.read(len(document) + 1) != document:
                    raise OSError("observation readback differs")
            os.link(pending, OBSERVATION_FILE, src_dir_fd=self.fd, dst_dir_fd=self.fd, follow_symlinks=False)
            linked = True
            os.unlink(pending, dir_fd=self.fd)
        except BaseException:
            try:
                os.unlink(OBSERVATION_FILE if linked else pending, dir_fd=self.fd)
            except OSError:
                pass
            raise


def require_private_directory(fd: int) -> None:
    info = os.fstat(fd)
    if info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o700 or os.listdir(fd):
        raise ValueError("expected a fresh, private observation directory")


@contextmanager
def observation_sink(request: str | None, scratch: Path):
    # The caller supplies a physical directory with a unique basename recorded as
    # the launch token. It must exclude other writers to the sink, checkout and CLI.
    fd = None
    observation = None
    try:
        if request is not None:
            try:
                directory = Path(request)
                if request != str(directory) or any(
                    directory.is_relative_to(tree) or tree.is_relative_to(directory) for tree in (ROOT, scratch)
                ):
                    raise ValueError("observation directory overlaps helper paths")
                fd = physical_directory(directory)
                require_private_directory(fd)
                observation = Observation(directory, fd)
            except Exception:
                pass
        yield observation
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass


class Context:
    """Directories shared by the runs: fake tools, the BASE programs, the binary."""

    def __init__(self, scratch: Path, raven: Path | None, base: Path | None = None):
        self.scratch = scratch
        self.raven = raven
        self.base = base
        self.tools = scratch / "tools"
        fakes.install(self.tools, sys.executable)
        self.record = scratch / "python-was-started"
        self.record.write_text("")
        self.real = {}

    def real_tool(self, name: str) -> str:
        if name not in self.real:
            found = subprocess.run(["mise", "which", name], capture_output=True, text=True, cwd=ROOT, timeout=TIMEOUT)
            path = found.stdout.strip() if found.returncode == 0 else shutil.which(name)
            if not path:
                raise SystemExit(f"{name} is required")
            self.real[name] = str(Path(path).resolve()) if name == "lean" else path
        return self.real[name]


def git(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["git", *args], capture_output=True, cwd=ROOT, timeout=TIMEOUT)


def extract_base(directory: Path) -> Path | None:
    """The programs of BASE, or None when the commit is not in a shallow clone."""
    if git("cat-file", "-e", BASE + "^{commit}").returncode != 0:
        if git("rev-parse", "--is-shallow-repository").stdout.strip() == b"true":
            return None
        raise SystemExit(f"base commit {BASE} is missing from a complete clone")
    for relative in RECORDED:
        shown = git("show", f"{BASE}:{relative}")
        if shown.returncode != 0:
            raise SystemExit(f"cannot read {relative} of {BASE}")
        target = directory / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(shown.stdout)
    return directory


def digest(path: Path) -> str:
    return hashlib.sha256(os.fsencode(os.path.realpath(path))).hexdigest()[:16]


def materialize(item: dict, work: Path) -> None:
    mark = digest(work / "p")
    modes = []
    for entry in item["setup"]:
        kind, relative = entry[0], entry[1].replace("<D>", mark)
        path = work / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        if kind == "file":
            path.write_bytes(entry[2])
            modes.append((path, entry[3]))
        elif kind == "dir":
            path.mkdir(parents=True, exist_ok=True)
            if len(entry) > 2:
                modes.append((path, entry[2]))
        elif kind == "link":
            path.symlink_to(entry[2].replace("<W>", str(work)).replace("<D>", mark))
        else:
            os.mkfifo(path)
    if item["fake"] is not None:
        (work / item["cwd"]).mkdir(parents=True, exist_ok=True)
        (work / item["cwd"] / "fake.json").write_text(json.dumps(item["fake"]), encoding="utf-8")
    for path, mode in modes:
        path.chmod(mode)


def snapshot(work: Path, recorder: ObservationRow | None = None) -> dict:
    out = {}

    def visit(directory: Path) -> None:
        try:
            entries = sorted(os.scandir(os.fsencode(directory)), key=lambda e: e.name)
        except PermissionError:
            if recorder is not None:
                recorder.complete = False
            return
        for entry in entries:
            path = Path(os.fsdecode(entry.path))
            relative = path.relative_to(work).as_posix()
            info = entry.stat(follow_symlinks=False)
            mode = oct(stat.S_IMODE(info.st_mode))
            if stat.S_ISLNK(info.st_mode):
                out[relative] = {"link": os.readlink(path)}
            elif stat.S_ISDIR(info.st_mode):
                out[relative] = {"dir": mode}
                visit(path)
            elif stat.S_ISFIFO(info.st_mode):
                out[relative] = {"fifo": mode}
            else:
                try:
                    out[relative] = {"mode": mode, "data": path.read_bytes()}
                except PermissionError:
                    if recorder is not None:
                        recorder.complete = False
                    out[relative] = {"mode": mode, "data": b"<unreadable>"}

    visit(work)
    return out


def traceback_line(stderr: str) -> str:
    """N1: an uncaught exception printed a traceback; the last line remains."""
    marker = "Traceback (most recent call last):\n"
    if marker not in stderr:
        return stderr
    lines = stderr.rstrip("\n").split("\n")
    return stderr[:stderr.index(marker)] + lines[-1] + "\n"


def environment(context: Context, item: dict, work: Path, native: bool) -> dict:
    path = [str(context.tools), "/usr/bin", "/bin"]
    if native:
        path.insert(0, str(context.tools / "forbidden"))
    env = {"HOME": str(work / "home"), "LC_ALL": "en_US.UTF-8", "RAVEN_PYTHON_RECORD": str(context.record)}
    if item["tools"] == "quint":
        path.insert(len(path) - 3 if native else 0, os.path.dirname(context.real_tool("quint")))
        path.remove(str(context.tools))
        env["HOME"] = os.environ.get("HOME", env["HOME"])
        if item["cwd"] != "<ROOT>":
            # The caller's storage policy must not reach a generated project.
            env["XDG_CONFIG_HOME"] = str(work / "xdg")
    elif item["tools"] == "lean":
        env["RAVEN_TOOL_LEAN"] = context.real_tool("lean")
        env["HOME"] = os.environ.get("HOME", env["HOME"])
    env["PATH"] = os.pathsep.join(path)
    for key, value in item["env"].items():
        env[key] = value.replace("<W>", str(work))
    return env


def execute(context: Context, item: dict, native: bool, work: Path,
            recorder: ObservationRow | None = None) -> dict:
    """One run of one side; the result with placeholders."""
    if not native:
        recorder = None
    materialize(item, work)
    repository = item["cwd"] == "<ROOT>"
    directory = ROOT if repository else work / item["cwd"]
    directory.mkdir(parents=True, exist_ok=True)
    before = snapshot(work, recorder)
    if native:
        argv = [str(context.raven), *item["raven"]]
    else:
        argv = [sys.executable, "-I", "-B", str(context.base / item["script"]), *item["py"]]
    argv = [value.replace("<W>", str(work)) for value in argv]
    env = environment(context, item, work, native)
    ran = subprocess.run(argv, cwd=directory, env=env,
                         capture_output=True, stdin=subprocess.DEVNULL, timeout=TIMEOUT)
    if recorder is not None:
        raw_process = ran.returncode, ran.stdout, ran.stderr
    after = snapshot(work, recorder)

    marks = [digest(work / name) for name in item["projects"]]
    if recorder is not None:
        recorder.capture(before, after, context, item, directory, work, marks, env)

    def text(value: str) -> str:
        for mark in marks:
            value = value.replace(mark, "<D>")
        for spelling in (str(work), str(context.base or "\0")):
            value = value.replace(spelling, "<W>")
        return RANDOM_NAME.sub(r"\1<R>", value)

    def decode(data: bytes) -> str:
        return data.decode("utf-8", "backslashreplace")

    files = {}
    for relative in sorted(set(before) | set(after)):
        old, new = before.get(relative), after.get(relative)
        if old == new:
            continue
        if new is not None and "data" in new:
            data = text(decode(new["data"])).encode("utf-8")
            entry = {"mode": new["mode"]}
            if len(data) > LARGE:
                entry.update(length=len(data), sha256=hashlib.sha256(data).hexdigest())
            else:
                entry["text"] = data.decode("utf-8")
        elif new is not None:
            entry = {key: text(value) for key, value in new.items()}
        else:
            entry = None
        files[text(relative)] = entry
    stderr = text(decode(ran.stderr))
    if not native:
        stderr = traceback_line(stderr)
    stdout = text(decode(ran.stdout))
    if len(stdout) > LARGE:
        stdout = f"<{len(stdout)} characters, sha256 {hashlib.sha256(stdout.encode('utf-8')).hexdigest()}>"
    if len(stderr) > LARGE:
        stderr = f"<{len(stderr)} characters, sha256 {hashlib.sha256(stderr.encode('utf-8')).hexdigest()}>"
    result = {"exit": ran.returncode, "stdout": stdout, "stderr": stderr, "files": files}
    if recorder is not None:
        recorder.finish(argv, raw_process, result)
    return result


def restore_modes(work: Path) -> None:
    for directory, names, files in os.walk(work):
        for name in names + files:
            path = os.path.join(directory, name)
            if not os.path.islink(path):
                try:
                    os.chmod(path, 0o700)
                except OSError:
                    pass


def run_one(context: Context, item: dict, native: bool, recorder: ObservationRow | None = None) -> dict:
    # Both sides use directory names of one shape, so that lengths agree.
    work = Path(os.path.realpath(tempfile.mkdtemp(prefix="w.", dir=context.scratch)))
    try:
        return execute(context, item, native, work, recorder)
    finally:
        restore_modes(work)
        shutil.rmtree(work, ignore_errors=True)


def parallel(function, items):
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        return list(pool.map(function, items))


COUNTS = re.compile(r"\((\d+) declarations(?:, (\d+) theorems)?")


def compare(item: dict, reference: dict, actual: dict) -> str | None:
    expected = reference
    if item["expect"] is not None:
        expected = {**reference, **item["expect"]}
        # N4: Python named one of the missing prototypes in an order that varies by run.
        if expected == reference and item["rules"] != ["N4"]:
            return f"rule {item['rules']} is not needed"
        if not item["rules"]:
            return "an override needs a rule"
    elif item["rules"] and item["rules"] != ["N1"]:
        return f"rule {item['rules']} has no expectation"
    if item["id"].startswith("shrink/") and ".raven/shrink.<R>/" in expected["stderr"]:
        # N9: the same probe fails with the decided directory in its diagnostic.
        expected = {**expected, "stderr": expected["stderr"].replace(
            ".raven/shrink.<R>/", "<W>/p/.raven/shrink.<R>/")}
    if item["id"].startswith("real-lean/") and COUNTS.search(expected["stdout"]):
        # These are Raven's own proof files, which grow. The counting itself is compared exactly on the fixed files of
        # the other cases, so here the two numbers may change and everything else must match.
        found = COUNTS.search(actual["stdout"])
        if found is None or int(found[1]) < max(1, int(found[2] or 0)):
            return f"  no plausible counts: {actual['stdout'][:300]!r}"
        expected, actual = ({**side, "stdout": COUNTS.sub("(<counts>", side["stdout"])} for side in (expected, actual))
    if actual == expected:
        return None
    lines = [f"  {key}:\n    expected {json.dumps(expected[key])[:1500]}\n    actual   {json.dumps(actual[key])[:1500]}"
             for key in ("exit", "stdout", "stderr", "files") if expected[key] != actual[key]]
    return "\n".join(lines)


def area(item: dict) -> str:
    return item["id"].split("/")[0]


def load_golden() -> dict:
    golden = {}
    for path in sorted(GOLDEN.glob("*.json")):
        if path == LIVE_GOLDEN:
            continue
        golden.update(json.loads(path.read_text(encoding="utf-8")))
    return golden


def all_golden_cases(observation: Observation | None = None) -> list:
    fixtures = cases.golden_cases()
    repository = cases.repository_cases()
    table = fixtures + repository
    names = [item["id"] for item in table]
    repeated = sorted({name for name in names if names.count(name) > 1})
    if repeated:
        raise SystemExit(f"repeated case ids: {repeated}")
    if observation is not None:
        observation.prepare(len(fixtures), repository)
    return table


def check_golden(context: Context, table: list, golden: dict, observation: Observation | None = None) -> list:
    failures = []

    def one(item, recorder=None):
        if item["id"] not in golden:
            return item["id"], "no golden result; run --record"
        return item["id"], compare(item, golden[item["id"]], run_one(context, item, True, recorder))

    if observation is None:
        outcomes = parallel(one, table)
    else:
        observation.start(context.raven)
        outcomes = parallel(lambda pair: one(pair[1], observation.bind(*pair)), enumerate(table))
        observation.publish(context.raven)
    for name, problem in outcomes:
        if problem:
            failures.append(f"{name}\n{problem}")
    return failures


def record(context: Context) -> int:
    table = all_golden_cases()
    results = parallel(lambda item: (item, run_one(context, item, False)), table)
    GOLDEN.mkdir(exist_ok=True)
    areas = {}
    for item, result in results:
        areas.setdefault(area(item), {})[item["id"]] = result
    for stale in GOLDEN.glob("*.json"):
        if stale != LIVE_GOLDEN and stale.stem not in areas:
            stale.unlink()
    for name, group in areas.items():
        body = ",\n".join(f"{json.dumps(key)}: {json.dumps(group[key], sort_keys=True)}" for key in sorted(group))
        (GOLDEN / f"{name}.json").write_text("{\n" + body + "\n}\n", encoding="utf-8")
        print(f"recorded {len(group)} {name} cases")
    return 0


def tables() -> str:
    ranges, start = [], None
    for code in range(0x110000):
        hidden = not chr(code).isprintable()
        if hidden and start is None:
            start = code
        if not hidden and start is not None:
            ranges.append((start, code - 1))
            start = None
    if start is not None:
        ranges.append((start, 0x10FFFF))
    lines = ["// Code generated by tests/native_helpers/run.py --tables. DO NOT EDIT.",
             f"// Ranges that Python's str.isprintable rejects (Unicode {unicodedata.unidata_version}).",
             "package main", "", "@(rodata)", f"NONPRINTABLE_RANGES := [{len(ranges)}][2]rune{{"]
    lines += ["\t{0x%x, 0x%x}," % pair for pair in ranges]
    lines.append("}")
    return "\n".join(lines) + "\n"


def static_checks() -> list:
    problems = []
    if (ROOT / "cli/compat_printable.gen.odin").read_text(encoding="utf-8") != tables():
        problems.append("cli/compat_printable.gen.odin is stale; run run.py --tables")
    for path in sorted((ROOT / "cli").glob("*.odin")) + sorted((ROOT / "support").glob("*.odin")):
        source = path.read_text(encoding="utf-8")
        if '"python' in source or re.search(r'#load\("[^"]*\.py"', source):
            problems.append(f"{path.name} names a Python program")
    return problems


def build_raven(context_dir: Path, *flags: str, source: Path = ROOT, name: str = "raven") -> Path:
    out = context_dir / name
    check = subprocess.run(["odin", "check", str(source / "cli"), "-vet", *flags],
                           capture_output=True, text=True, timeout=TIMEOUT, cwd=source)
    if check.returncode != 0:
        raise SystemExit("cannot check raven:\n" + check.stdout + check.stderr)
    built = subprocess.run(["odin", "build", str(source / "cli"), f"-out:{out}", "-o:none", *flags],
                           capture_output=True, text=True, timeout=TIMEOUT, cwd=source)
    if built.returncode != 0:
        raise SystemExit("cannot build raven:\n" + built.stdout + built.stderr)
    return out


# ------------------------------------------------------------ injected faults
def fault_cases() -> list:
    """One successful case each of codegen, bindings and shrink, over old files."""
    table = {item["id"]: item for item in cases.golden_cases()}
    codegen = dict(table["codegen/check-stale"])
    codegen["raven"] = ["quint", "codegen", "model/raven.model.json"]
    bindings = dict(table["bindings/many"])
    shrink = dict(table["shrink/minimal"])
    return [codegen, bindings, shrink]


def prepared(context: Context, item: dict) -> Path:
    work = Path(os.path.realpath(tempfile.mkdtemp(prefix="w.", dir=context.scratch)))
    materialize(item, work)
    return work


def leftovers(work: Path) -> list:
    return [relative for relative in snapshot(work) if ".raven-" in relative]


def published(before: dict, after: dict) -> dict:
    """The entries outside scratch directories that changed."""
    ignored = re.compile(r"(^|/)(\.raven/|probes$|\.raven$)")
    return {key: after.get(key) for key in set(before) | set(after)
            if before.get(key) != after.get(key) and not ignored.search(key)}


def check_allocation_faults(context: Context, faulty: Path) -> list:
    failures = []
    for item in fault_cases():
        count, previous = 1, 0
        while True:
            work = prepared(context, item)
            before = snapshot(work)
            env = environment(context, item, work, True)
            env["RAVEN_TEST_FAIL_ALLOC"] = str(count)
            ran = subprocess.run([str(faulty), *item["raven"]], cwd=work / item["cwd"], env=env,
                                 capture_output=True, timeout=TIMEOUT)
            after = snapshot(work)
            left = leftovers(work)
            shutil.rmtree(work, ignore_errors=True)
            if ran.returncode == 0:
                break
            # A child or a later step can report its own failure when an allocation of
            # its argument list fails; the contract is that nothing is published.
            if ran.returncode != 1 or b"raven: out of memory\n" not in ran.stderr:
                failures.append(f"{item['id']}: allocation {count}: exit {ran.returncode} {ran.stderr[-300:]!r}")
                break
            if published(before, after) or left:
                failures.append(f"{item['id']}: allocation {count} left {sorted(published(before, after))} {left}")
                break
            previous, count = count, max(count + 1, count + previous)
            if count > 10_000_000:
                failures.append(f"{item['id']}: never succeeded")
                break
        print(f"allocation faults: {item['id']} succeeds from allocation {count}")
    # The variable has no effect on a normal build.
    item = fault_cases()[0]
    work = prepared(context, item)
    env = environment(context, item, work, True)
    env["RAVEN_TEST_FAIL_ALLOC"] = "1"
    ran = subprocess.run([str(context.raven), *item["raven"]], cwd=work / item["cwd"], env=env, capture_output=True, timeout=TIMEOUT)
    if ran.returncode != 0:
        failures.append(f"a normal build obeyed RAVEN_TEST_FAIL_ALLOC: {ran.stderr!r}")
    shutil.rmtree(work, ignore_errors=True)
    return failures


def check_setup_faults(context: Context, faulty: Path) -> list:
    """Every allocation of `init` and of the first publication of the tool tree fails once."""
    failures = []
    for args, success in ((["init"], 0), (["ir", "build-worker"], 1)):
        count = 1
        while True:
            work = Path(os.path.realpath(tempfile.mkdtemp(prefix="p.", dir=context.scratch)))
            project = work / "project"
            project.mkdir()
            env = {key: value for key, value in os.environ.items() if not key.startswith("RAVEN_")}
            env["RAVEN_BUILD_ROOT"] = str(work / "builds")
            env["RAVEN_TOOL_ODIN"] = str(work / "no such odin")

            def run(binary: Path, arguments: list, extra: dict = {}):
                return subprocess.run([str(binary), *arguments], cwd=project, env=dict(env, **extra), capture_output=True, timeout=TIMEOUT)

            if args != ["init"] and run(context.raven, ["init"]).returncode != 0:
                failures.append(f"{args}: the project cannot be prepared")
                break
            ran = run(faulty, args, {"RAVEN_TEST_FAIL_ALLOC": str(count)})
            done = ran.returncode == success and b"raven: out of memory" not in ran.stderr
            if done and args != ["init"]:
                done = b"the IR worker must be built" in ran.stderr
            if not done and (ran.returncode != 1 or b"raven: out of memory\n" not in ran.stderr):
                failures.append(f"{args}: allocation {count}: exit {ran.returncode} {ran.stderr[-300:]!r}")
                break
            left = [str(found) for found in (project / ".raven").resolve().glob("support/**/.new.*")]
            if left:
                failures.append(f"{args}: allocation {count} left {left}")
                break
            after = run(context.raven, ["init"])
            if after.returncode != 0:
                failures.append(f"{args}: allocation {count}: the next init failed {after.stderr[-300:]!r}")
                break
            shutil.rmtree(work, ignore_errors=True)
            if done:
                break
            count += 1
            if count > 100_000:
                failures.append(f"{args}: never succeeded")
                break
        print(f"allocation faults: {' '.join(args)} succeeds from allocation {count}")
    return failures


def small_files(limit: int):
    def apply() -> None:
        import resource

        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit))

    return apply


def check_partial_writes(context: Context) -> list:
    """A file size limit that the fake tools stay below and a published file exceeds."""
    failures = []
    # The typechecked IR has 1099 bytes, the adapter about 4000.
    stale = fault_cases()[0]
    # The audit result has about 500 bytes, the indented export table about 1000.
    exports = dict(cases.audit_case("exports-large", "exports", dict(cases.CLEAN, exports=[{"a": 1}] * 50),
                                    extra=[cases.file("p/out.json", "old", 0o600)]))
    for item, limit in ((stale, 2000), (exports, 700)):
        work = prepared(context, item)
        before = snapshot(work)
        ran = subprocess.run([str(context.raven), *item["raven"]], cwd=work / item["cwd"],
                             env=environment(context, item, work, True), capture_output=True,
                             timeout=TIMEOUT, preexec_fn=small_files(limit), restore_signals=False)
        after = snapshot(work)
        if ran.returncode != 1 or b"File too large" not in ran.stderr:
            failures.append(f"{item['id']}: under a file size limit: exit {ran.returncode} {ran.stderr[-300:]!r}")
        changed = published(before, after)
        if changed or leftovers(work):
            failures.append(f"{item['id']}: partial write left {sorted(changed)} {leftovers(work)}")
        shutil.rmtree(work, ignore_errors=True)
    return failures


def check_killed(context: Context) -> list:
    """raven is signalled while a child waits; the output is absent or unchanged."""
    failures = []
    table = {item["id"]: item for item in cases.golden_cases()}
    for name, fake in [("codegen/check-stale", {"quint": {"barrier": True}}), ("shrink/minimal", {"runner": {"barrier": True}}),
                       ("audit/exports-existing", {"lean": {"compile": {"barrier": True}}})]:
        for number in (signal.SIGKILL, signal.SIGTERM, signal.SIGINT):
            item = dict(table[name], fake=fake)
            if name.startswith("codegen"):
                item["raven"] = ["quint", "codegen", "model/raven.model.json"]
            work = prepared(context, item)
            before = snapshot(work)
            directory = work / item["cwd"]
            process = subprocess.Popen([str(context.raven), *item["raven"]], cwd=directory, env=environment(context, item, work, True),
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            ready = directory / "barrier.ready"
            deadline = time.monotonic() + TIMEOUT
            while not ready.exists() and process.poll() is None and time.monotonic() < deadline:
                os.sched_yield() if hasattr(os, "sched_yield") else time.sleep(0.001)
            if not ready.exists():
                failures.append(f"{name}: the child never reached the barrier")
            else:
                os.kill(process.pid, number)
            status = process.wait(timeout=TIMEOUT)
            # The stopped child is still in the group of the test.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            if status != -number:
                failures.append(f"{name}: signal {number} ended raven with {status}")
            after = snapshot(work)
            changed = {key: value for key, value in published(before, after).items() if not key.endswith("barrier.ready")}
            if changed or leftovers(work):
                failures.append(f"{name}: signal {number} left {sorted(changed)} {leftovers(work)}")
            shutil.rmtree(work, ignore_errors=True)
    return failures


def object_digest(value):
    def encode_bytes(data):
        if isinstance(data, bytes):
            return {"bytes": data.hex()}
        raise TypeError(type(data).__name__)

    return hashlib.sha256(json.dumps(value, sort_keys=True, default=encode_bytes).encode("utf-8")).hexdigest()


def read_live_golden(path=LIVE_GOLDEN):
    if path.exists():
        data = json.loads(path.read_text(encoding="utf-8"))
        if data["base"] == BASE and data["seed"] == SEED:
            return data["cases"]
    return {}


def live_comparison(context, table, recorded, full):
    def one(item):
        name = item["id"]
        actual = run_one(context, item, True)
        incoming, outgoing = object_digest(item), object_digest(actual)
        previous = recorded.get(name)
        known = previous is not None and previous[0] == incoming
        mismatch = known and previous[1] != outgoing
        if not full and known and not mismatch:
            return name, [incoming, outgoing], None, False
        if context.base is None:
            return name, None, "recorded result differs or is missing and reference commit is unavailable", False
        reference = run_one(context, item, False)
        # N4: Python can choose a different missing prototype from the same set.
        if all(MISSING.fullmatch(side["stderr"]) for side in (reference, actual)):
            reference = dict(reference, stderr=actual["stderr"])
        problem = compare(item, reference, actual)
        if mismatch and not problem:
            problem = "recorded result digest differs, although the reference agrees"
        return name, [incoming, outgoing], problem, True

    failures, results, reference_runs = [], {}, set()
    for name, digests, problem, ran in parallel(one, table):
        if ran:
            reference_runs.add(name)
        if problem:
            failures.append(f"{name}\n{problem}")
        else:
            results[name] = digests
    return failures, results, reference_runs


def check_live(context: Context, *, record_live=False, recorded_path=LIVE_GOLDEN) -> list:
    table = cases.live_cases(SEED)
    print(f"live comparison: {len(table)} generated cases, seed {SEED}", flush=True)
    recorded = {} if record_live else read_live_golden(recorded_path)
    failures, results, references = live_comparison(context, table, recorded, record_live or controls())
    print(f"live comparison: ran Python for {len(references)} of {len(table)} cases", flush=True)
    if record_live and not failures:
        rows = ",\n".join(f"{json.dumps(name)}: {json.dumps(results[name])}" for name in sorted(results))
        recorded_path.write_text(
            f'{{"base": "{BASE}", "seed": {SEED}, "cases": {{\n{rows}\n}}}}\n', encoding="utf-8")
    return failures


LIVE_PROBE = "codegen/live-schema-0"


def live_probe_cases():
    table = cases.live_cases(SEED)
    first = next(item for item in table if item["id"] == LIVE_PROBE)
    unaffected = next(item for item in table if item["id"].startswith("paths/live-toml-"))
    return first, unaffected


def check_live_digests(context):
    table = live_probe_cases()
    recorded = read_live_golden()
    if LIVE_PROBE not in recorded:
        return ["live comparison: missing the digest of the reference control case"]
    input_digest, _ = recorded[LIVE_PROBE]
    failures, _, references = live_comparison(context, table, recorded | {LIVE_PROBE: [input_digest, "0" * 64]}, False)
    if len(failures) != 1 or not failures[0].startswith(LIVE_PROBE + "\n") or references != {LIVE_PROBE}:
        return [f"H1: changed result digest did not reject only {LIVE_PROBE}: {failures}, {references}"]
    first, unaffected = table
    edited = first | {"env": first["env"] | {"RAVEN_LIVE_CONTROL": "changed input"}}
    failures, _, references = live_comparison(context, (edited, unaffected), recorded, False)
    if failures or references != {LIVE_PROBE}:
        return [f"H3: changed input did not run only its own Python case: {failures}, {references}"]
    print("H1 and H3 passed", flush=True)
    return []


def main(argv: list) -> int:
    request = os.environ.pop(OBSERVATION_ENV, None)
    shared = argv == ["--shared-binary"]
    if argv == ["--tables"]:
        sys.stdout.write(tables())
        return 0
    with tempfile.TemporaryDirectory(prefix="native helpers ", dir=ROOT / ".raven") as temporary, ExitStack() as stack:
        scratch = Path(os.path.realpath(temporary))
        observation = stack.enter_context(observation_sink(request, scratch)) if shared and request is not None else None
        base = extract_base(scratch / "base")
        if argv == ["--record"]:
            if base is None:
                raise SystemExit("--record needs the base commit")
            return record(Context(scratch, None, base))
        if argv == ["--mutants"]:
            import mutants

            return mutants.run(sys.modules[__name__], scratch, base)
        if argv == ["--record-live"]:
            if base is None:
                raise SystemExit("--record-live needs the base commit")
            failures = check_live(Context(scratch, build_raven(scratch), base), record_live=True)
            for failure in failures:
                print("FAIL " + failure)
            return int(bool(failures))
        only = None
        if len(argv) == 2 and argv[0] == "--only":
            only = re.compile(argv[1])
        elif argv and not shared:
            raise SystemExit(__doc__)
        if shutil.which("odin") is None:
            raise SystemExit("odin is required")
        binary = ROOT / "bin/raven" if shared else build_raven(scratch)
        if not binary.is_file():
            raise SystemExit("shared CLI is missing")
        context = Context(scratch, binary, base)
        table = all_golden_cases(observation)
        if only:
            table = [item for item in table if only.search(item["id"])]
        failures = [] if only else static_checks()
        failures += check_golden(context, table, load_golden(), observation)
        rules = {}
        for item in table:
            for rule in item["rules"]:
                rules[rule] = rules.get(rule, 0) + 1
        print(f"golden: {len(table)} cases, rules {rules}")
        if not only:
            if base is None and not LIVE_GOLDEN.exists():
                print("live comparison: not run (shallow clone without recorded results)")
            else:
                failures += check_live(context)
                if base is not None and not failures:
                    failures += check_live_digests(context)
            faulty = build_raven(scratch, "-define:RAVEN_TEST_FAULTS=true", name="raven-faults")
            failures += check_allocation_faults(context, faulty)
            failures += check_setup_faults(context, faulty)
            failures += check_partial_writes(context)
            failures += check_killed(context)
            if not failures:
                import mutants

                verdict = []
                anchors = [Anchor(name, path, old)
                           for name, _, edits, _ in mutants.MUTANTS for path, old, _ in edits]
                gate("test:native-helpers", len(table), anchors,
                     lambda: verdict.append(mutants.run(sys.modules[__name__], scratch, base)), root=ROOT)
                if any(verdict):
                    failures.append("native helper source controls failed")
        if context.record.read_text():
            failures.append(f"Python was started: {context.record.read_text()[:300]}")
    for failure in failures[:40]:
        print("FAIL " + failure)
    print(f"native helpers: {len(failures)} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    # Fixture creation and child processes share the recording mask. Set it
    # once at startup, before any fixture or worker thread is created.
    os.umask(0o022)
    sys.exit(main(sys.argv[1:]))
