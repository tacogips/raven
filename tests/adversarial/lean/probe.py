"""Development aid for tests/adversarial/lean: extract one Odin file with a private
raven-ir and compile the result with real Lean. Not part of run.py.

  mise exec -- python tests/adversarial/lean/probe.py [-q] [-e "LEAN ;; LEAN"] FILE.odin [raven-ir options...]

-q hides the extraction, -e evaluates Lean commands (separated by ;;) against it
(the extraction is importable as module Extracted).
Prints the gate result, the extraction (or its diagnostics) and Lean's verdict.
Writes only under .raven/fable_lean_py.scratch.
"""
import importlib.util
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

_lean_path_spec = importlib.util.spec_from_file_location("raven_lean_path", ROOT / "tests" / "_lean_path.py")
_lean_path = importlib.util.module_from_spec(_lean_path_spec)
_lean_path_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    _lean_path_spec.loader.exec_module(_lean_path)
finally:
    sys.dont_write_bytecode = _lean_path_bytecode

os.chdir(ROOT)
FLAGS = ["-custom-attribute:raven_checked,raven_wrap"]
env = dict(os.environ)
w = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True)
if w.returncode == 0:
    _lean_path.pin_lean_path(env, w.stdout.strip(), ROOT)


def call(argv, **kw):
    return subprocess.run(argv, env=env, **kw).returncode


def main() -> int:
    s = Path(".raven/fable_lean_py.scratch")
    s.mkdir(parents=True, exist_ok=True)
    ir = s / "raven-ir"
    stale = not ir.exists() or any(p.stat().st_mtime > ir.stat().st_mtime for p in Path("ir").rglob("*.odin"))
    if stale and call(["odin", "build", "ir/cmd", f"-out:{ir}", "-o:minimal", *FLAGS]) != 0:
        return 2
    args = sys.argv[1:]
    evaluate = ""
    quiet = False
    while args and args[0] in ("-e", "-q"):
        if args[0] == "-q":
            quiet = True
            args = args[1:]
        else:
            evaluate = args[1]
            args = args[2:]
    if not args:
        sys.exit("usage: probe.py [-q] [-e LEAN] FILE.odin [raven-ir options...]")
    src, rest = args[0], args[1:]
    name = os.path.basename(os.path.dirname(src)) + "_" + re.sub(r"\.odin$", "", os.path.basename(src))
    if os.path.isdir(src):
        gate = call(["odin", "check", src, "-no-entry-point", *FLAGS])
    else:
        gate = call(["odin", "check", src, "-file", "-no-entry-point", *FLAGS])
    print(f"gate exit {gate}", flush=True)
    st = call([str(ir), "extract-lean", *rest, src, "-o", str(s / f"{name}.lean")])
    print(f"extract exit {st}", flush=True)
    if st != 0:
        return 0
    if not quiet:
        sys.stdout.write((s / f"{name}.lean").read_text(encoding="utf-8", errors="replace"))
        sys.stdout.flush()
    st = call(["lean", "-DwarningAsError=true", f"--root={s}", "-o", str(s / f"{name}.olean"), str(s / f"{name}.lean")])
    print(f"lean exit {st}", flush=True)
    if evaluate:
        dd = s / f"{name}.d"
        dd.mkdir(exist_ok=True)
        shutil.copy(s / f"{name}.olean", dd / "Extracted.olean")
        body = "import Extracted\n" + re.sub(r" *;; *", "\n", evaluate) + "\n"
        (s / f"{name}.eval.lean").write_text(body, encoding="utf-8")
        e2 = dict(env, LEAN_PATH=str(dd))
        st = subprocess.run(["lean", str(s / f"{name}.eval.lean")], env=e2).returncode
        print(f"eval exit {st}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
