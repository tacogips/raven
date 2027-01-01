// Generated from support/build_raven.py. DO NOT EDIT.
// Regenerate: mise exec -- python scripts/generate_build_script_body.py
package support

BUILD_SCRIPT_BODY :: `"""Build Raven with only Python and Odin, and install a private copy in bin/."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager, nullcontext
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import stat
import subprocess
import sys
import tempfile

try:
    import fcntl
except ImportError:
    fcntl = None

SOURCES = ("cli", "formal", "ir", "lean-odin", "quint-odin", "reuse", "support",
           "tests/parity_native/spec")
ENV_NAMES = """ODIN_ROOT ODIN_CLANG_PATH ODIN_LLD_PATH ODIN_NASM_PATH SDKROOT
DEVELOPER_DIR TOOLCHAINS MACOSX_DEPLOYMENT_TARGET CPATH C_INCLUDE_PATH LIBRARY_PATH
COMPILER_PATH GCC_EXEC_PREFIX CCC_OVERRIDE_OPTIONS SOURCE_DATE_EPOCH ZERO_AR_DATE""".split()
FLAGS = ["-o:size", "-path-prefix-map"]
PROGRAM = "raven.exe" if os.name == "nt" else "raven"
ALIASES = ("raven-ir", "raven-lean", "raven-quint")
OPEN_FLAGS = getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NONBLOCK", 0)
STAMP = ".raven-build.json"
TIMEOUT = 1800
def say(text):
    print("build_raven: " + text, file=sys.stderr, flush=True)
def digest(data):
    return hashlib.sha256(data).hexdigest()
def files(root):
    def fail(error): raise error
    for directory, subdirs, names in os.walk(root, onerror=fail):
        subdirs[:] = sorted(name for name in subdirs if name != "__pycache__")
        for name in subdirs:
            if (Path(directory) / name).is_symlink():
                raise ValueError("directory link in inputs: " + str(Path(directory) / name))
        for name in sorted(names):
            path = Path(directory) / name
            if path.name != "__pycache__" and not (path.parent.name == "cli" and name == "raven-boot"):
                yield path
def source_files(source):
    return sorted(path for folder in SOURCES for path in files(source / folder))
def identity(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns
def query(*args):
    return subprocess.check_output(args, timeout=TIMEOUT).decode().strip()
def tool_inputs(odin):
    clang = shutil.which(os.environ.get("ODIN_CLANG_PATH") or "clang")
    if clang is None:
        raise ValueError("cannot find clang")
    with ThreadPoolExecutor(max_workers=3) as pool:
        version = pool.submit(query, odin, "version")
        root_query = pool.submit(query, odin, "root")
        clang_version = pool.submit(query, clang, "--version")
        sdk = None
        if platform.system() == "Darwin":
            sdk = pool.submit(query, "xcrun", "--show-sdk-path")
        root = Path(root_query.result()).resolve(strict=True)
        real = Path(odin).resolve(strict=True)
        compiler = [str(real), digest(real.read_bytes()), version.result(), str(root)]
        inner = root / "odin"
        if inner.exists():
            inner = inner.resolve(strict=True)
            compiler.append([str(inner), digest(inner.read_bytes())])
        for directory in ("base", "core"):
            for path in files(root / directory):
                info = path.stat()
                compiler.append([path.relative_to(root).as_posix(), info.st_size, info.st_mtime_ns])
        clang_path = Path(clang).resolve(strict=True)
        info = clang_path.stat()
        linker = [str(clang_path), info.st_size, info.st_mtime_ns, clang_version.result()]
        if sdk is not None:
            sdk_path = Path(sdk.result()).resolve(strict=True)
            linker.append([str(sdk_path), digest((sdk_path / "SDKSettings.json").read_bytes())])
    return root, compiler, linker

def snapshot(source, odin):
    try:
        root, compiler, linker = tool_inputs(odin) if fcntl else (None, None, None)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        root, compiler, linker = None, None, None
        problem = str(error)
    else:
        problem = ""
    environment = sorted((name, value) for name, value in os.environ.items()
                         if name in ENV_NAMES or name.startswith(("CLANG_", "LLVM_", "DYLD_", "LD_")))
    try:
        source = source.resolve(strict=True)
        before = [(path, identity(path.stat())) for path in source_files(source)]
        paths = [path for path, _ in before]
        content = [[path.relative_to(source).as_posix(), digest(path.read_bytes())] for path in paths] if root else []
        wire = ["raven-binary 1", platform.system(), platform.machine(), FLAGS, compiler, linker, environment, content]
        key = digest(json.dumps(wire).encode()) if root else None
        after = [(path, identity(path.stat())) for path in source_files(source)]
    except FileNotFoundError:
        return (None, [], source), root, problem, False
    return (key, after, source), root, problem, before == after
def private_directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise ValueError(f"{path} is not a private directory")
def store_directory():
    override = os.environ.get("RAVEN_BUILD_ROOT")
    home = Path.home()
    config = Path(os.environ.get("XDG_CONFIG_HOME") or home / ".config") / "raven/config.toml"
    root = Path(override).expanduser() if override else home / ".builds/raven"
    if not override and config.is_file():
        import tomllib  # Python 3.9 and 3.10 use a local build when there is a config.
        with config.open("rb") as stream:
            build = tomllib.load(stream).get("build", {})
        if not isinstance(build, dict):
            raise ValueError("expected a [build] table")
        if "build-dir" in build:
            value = build["build-dir"]
            if not isinstance(value, str) or not value.startswith(("/", "~/")) or ".." in Path(value).parts:
                raise ValueError("build-dir must be absolute or start with ~/")
            root = Path(value).expanduser()
            if "{" in value or "}" in value:
                leaf = root.name.replace("{workspace-name}", "").replace("{workspace-path-hash}", "")
                if "{workspace-path-hash}" not in root.name or any(c in str(root.parent / leaf) for c in "{}"):
                    raise ValueError("invalid workspace template")
                root = root.parent
    root.mkdir(parents=True, exist_ok=True)
    store = root.resolve()
    for component in ("shared", "raven", "v1", "locks"):
        store /= component
        private_directory(store)
    return store.parent
@contextmanager
def locked(path, waiting=None):
    fd = os.open(path, os.O_CREAT | os.O_RDWR | OPEN_FLAGS, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError(f"{path} is not a regular lock file")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if waiting: say(waiting)
            fcntl.flock(fd, fcntl.LOCK_EX)
            yield True
        else:
            yield False
    finally:
        os.close(fd)
def record_object(store, key):
    fd = os.open(store / key, os.O_RDONLY | OPEN_FLAGS)
    with os.fdopen(fd, "rb") as stream:
        data = stream.read(4097) if stat.S_ISREG(os.fstat(fd).st_mode) else b""
    body, checksum = data[:-69], data[-69:]
    header = f"raven-verify-record 1\nresult passed\nkey {key}\n".encode()
    if len(data) > 4096 or not body.startswith(header) or checksum != b"sum " + digest(body).encode() + b"\n":
        return None
    match = re.search(rb"\nprogram ([0-9a-f]{64}) ([1-9][0-9]*)\n\Z", body)
    if match:
        expected = match[1].decode()
        return store / "objects" / expected / PROGRAM, expected, int(match[2])
    return None

@contextmanager
def stored(store, key):
    with ExitStack() as stack:
        data = None
        try:
            record = record_object(store, key) if store else None
            if record:
                path, expected, size = record
                fd = os.open(path, os.O_RDONLY | OPEN_FLAGS)
                stack.callback(os.close, fd)
                info = os.fstat(fd)
                if stat.S_ISREG(info.st_mode) and info.st_mode & 0o111 and info.st_size == size:
                    fcntl.flock(fd, fcntl.LOCK_SH)
                    if identity(os.fstat(fd)) == identity(path.lstat()):
                        with os.fdopen(fd, "rb", closefd=False) as stream:
                            content = stream.read(size + 1)
                        if len(content) == size and digest(b"raven\0" + content) == expected:
                            os.utime(fd)
                            data = content
        except (OSError, ValueError, OverflowError):
            pass
        yield data

def stamp(key, exe):
    info = exe.lstat()
    return [key, info.st_ino, info.st_size, info.st_mtime_ns, list(ALIASES)]
def current(bin_dir, key):
    exe = bin_dir / PROGRAM
    try:
        if not key or (bin_dir / STAMP).read_bytes() != json.dumps(stamp(key, exe)).encode():
            return False
    except OSError:
        return False
    for name in ALIASES:
        alias = bin_dir / name
        if not alias.exists() and not alias.is_symlink():
            try:
                alias.symlink_to(PROGRAM)
            except OSError:
                shutil.copy2(exe, alias)
    return True

def witness(deps, selected, root):
    try:
        report = json.loads(deps.read_text())
        known = {path.resolve(strict=True) for path, _ in selected[1]}
        core = {(root / sub).resolve() for sub in ("base", "core")}
        for path in report["source_files"] + report["load_files"]:
            resolved = Path(path).resolve(strict=True)
            if resolved not in known and core.isdisjoint(resolved.parents):
                return f"the compiler read {path}"
    except (OSError, RuntimeError, ValueError, KeyError, TypeError) as error:
        return f"cannot read compiler dependencies: {error}"
    return ""

def prepare(source, odin, private, selected, root, store, hit):
    key, _, real_source = selected
    exe, deps = private / PROGRAM, private / "deps.json"
    if not hit:
        command = [odin, "build", real_source / "cli", FLAGS[0], f"{FLAGS[1]}:{real_source}=raven",
                   f"-out:{exe}", "-export-dependencies:json", f"-export-dependencies-file:{deps}"]
        subprocess.run(command, check=True, timeout=TIMEOUT)
        after, _, _, stable = snapshot(source, odin)
        if not stable or after != selected:
            return None
    problem = witness(deps, selected, root) if key and not hit else ""
    if problem: say("not shared: " + problem)
    exe.chmod(0o755)
    subprocess.run([exe, "self-link"], check=True, timeout=TIMEOUT)
    if store and not hit and not problem:
        try:
            subprocess.run([exe, "builds", "keep-self", key], check=True, timeout=TIMEOUT, capture_output=True)
        except (OSError, subprocess.SubprocessError) as error:
            reason = (getattr(error, "stderr", None) or b"").decode(errors="replace").strip()
            say("not shared: " + (" ".join(reason.splitlines()) or str(error)))
    if key and not problem:
        (private / STAMP).write_text(json.dumps(stamp(key, exe)))
    return hit
def install(bin_dir, private):
    (bin_dir / STAMP).unlink(missing_ok=True)
    for name in ALIASES:
        os.replace(private / name, bin_dir / name)
    os.replace(private / PROGRAM, bin_dir / PROGRAM)
    if (private / STAMP).exists():
        try:
            os.replace(private / STAMP, bin_dir / STAMP)
        except OSError as error:
            say(f"cannot record the installation: {error}")
def stage_hit(store, key, private):
    with stored(store, key) as data:
        if data is None:
            return False
        (private / PROGRAM).write_bytes(data)
        return True
def stage(source, odin, private, selected, root, problem):
    key = selected[0]
    store, hit = None, False
    with ExitStack() as locks:
        try:
            store = store_directory() if key else None
        except (ImportError, OSError, RuntimeError, ValueError) as error:
            problem = str(error)
        if store:
            hit = stage_hit(store, key, private)
            if not hit:
                try:
                    waited = locks.enter_context(locked(store / "locks" / key[:3],
                        "waiting for another checkout that builds this Raven"))
                except (OSError, ValueError) as error:
                    problem, store = str(error), None
                else:
                    if waited:
                        selected, root, _, stable = snapshot(source, odin)
                        if not stable or selected[0] != key:
                            return None, selected
                    hit = stage_hit(store, key, private)
        if problem: say("not shared: " + problem)
        return prepare(source, odin, private, selected, root, store, hit), selected

def build(source, bin_dir, odin):
    bin_dir.mkdir(parents=True, exist_ok=True)
    with locked(bin_dir / ".raven-build.lock") if fcntl else nullcontext():
        for old in bin_dir.glob(".raven-build-*") if fcntl else ():
            if old.is_dir() and not old.is_symlink():
                shutil.rmtree(old)
        for attempt in range(3):
            selected, root, problem, stable = snapshot(source, odin)
            key = selected[0]
            if stable and current(bin_dir, key):
                return
            if stable:
                with tempfile.TemporaryDirectory(prefix=".raven-build-", dir=bin_dir) as directory:
                    private = Path(directory)
                    hit, selected = stage(source, odin, private, selected, root, problem)
                    if hit is not None:
                        after, _, _, stable = snapshot(source, odin)
                        if stable and after == selected:
                            install(bin_dir, private)
                            if hit: say("reused " + key[:12])
                            return
            if attempt < 2: say("inputs changed, starting again")
        raise ValueError("inputs keep changing")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", default="vendor/raven", type=Path)
    parser.add_argument("--bin", default="bin", type=Path)
    args = parser.parse_args()
    compiler = shutil.which(os.environ.get("RAVEN_TOOL_ODIN") or "odin")
    if not compiler:
        say("cannot find odin on PATH")
        return 127
    try:
        build(args.source.absolute(), args.bin.resolve(), os.path.abspath(compiler))
    except subprocess.CalledProcessError as error:
        return error.returncode if error.returncode >= 0 else 128 - error.returncode
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        say(str(error))
        return 1
    return 0
if __name__ == "__main__":
    sys.exit(main())
`
