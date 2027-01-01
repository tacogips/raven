"""Recording stand-in for odin, quint, lean, cc and mise.

run.py installs copies of this file (with an absolute interpreter shebang) under the tool
names. Each invocation appends one JSON line to $FAKE_LOG and then behaves as $FAKE_CFG says:

  exit    {"<prefix of 'name arg arg ...'>": code}   longest matching prefix wins
  signal  {"<prefix>": signal number}                the process kills itself
  traces  number of ITF files `quint run` writes (default: --n-traces)
  lean_c  text `lean -c FILE` writes (default: one module initializer); one scalar
          prototype, or "prototype", follows it
  c_exit  exit status for Lean C generation
  exports the export table of the audit program; problems: its findings
  audit_exit  {"<mode>": code} the audit program fails for that mode
  odin_version / lean_prefix / mise_dir / mise_fail

`odin build ... -out:P` publishes a copy of this file at P, so the "built" IR worker, replay
runner and Lean app are recording fakes too (logged under the basename they are run as).
Probed with a shrink case file, a runner reports a failure at the first state.
"""

import json
import os
import shutil
import signal
import sys
from pathlib import Path

DEFAULT_C = "LEAN_EXPORT lean_object* initialize_Verified(uint8_t builtin) {\n"
PROTOTYPE = "LEAN_EXPORT uint8_t raven_f(uint8_t);\n"
EXPORTS = [{"export": "raven_f", "lean": "f", "params": ["UInt8"], "result": "UInt8"}]
# The typechecked IR of every spec.
IR = {"modules": [{"name": "m", "declarations": [
    {"kind": "typedef", "name": "Act", "type": {"kind": "sum", "fields": {"kind": "row", "other": {"kind": "empty"}, "fields": [
        {"fieldName": "Inc", "fieldType": {"kind": "tup", "fields": {"kind": "row", "fields": [], "other": {"kind": "empty"}}}}]}}},
    {"kind": "var", "name": "last", "typeAnnotation": {"kind": "const", "name": "Act"}},
    {"kind": "var", "name": "count", "typeAnnotation": {"kind": "int"}}]}]}


def rule(table: dict, line: str):
    best = None
    for key, value in table.items():
        if line == key or line.startswith(key + " "):
            if best is None or len(key) > len(best[0]):
                best = (key, value)
    return None if best is None else best[1]


def main() -> int:
    name = os.path.basename(sys.argv[0])
    args = sys.argv[1:]
    internal_path = Path(os.environ["QUINT_HOME"]) / "fake.json" if "QUINT_HOME" in os.environ else None
    internal = json.loads(internal_path.read_text()) if internal_path and internal_path.is_file() else {}
    cfg = json.loads(os.environ.get("FAKE_CFG") or internal.get("FAKE_CFG", "{}"))
    entry = {"tool": name, "args": args}
    env = {k: os.environ[k] for k in ("RAVEN_RUNNER_BIN", "LEAN_PATH", "RAVEN_AUDIT_LEAN_PATH") if k in os.environ}
    if env:
        entry["env"] = env
    mise_dir = cfg.get("mise_dir", os.environ.get("FAKE_MISE_DIR", "/fake mise/lean"))
    mise_bin = os.path.join(mise_dir, "bin")
    mise_lean = os.path.join(mise_bin, "lean")
    path_parts = os.environ.get("PATH", "").split(os.pathsep)
    if name == "lean":
        entry["mise_first"] = (
            os.path.abspath(sys.argv[0]) == os.path.abspath(mise_lean)
            and os.environ.get("RAVEN_TOOL_LEAN") == mise_lean
            and mise_bin not in path_parts
        )
    elif name in ("cc", "odin") and mise_bin in path_parts:
        entry["mise_on_path"] = True
    log = os.environ.get("FAKE_LOG") or internal.get("FAKE_LOG")
    if log:
        fd = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
        os.write(fd, (json.dumps(entry) + "\n").encode())
        os.close(fd)

    line = " ".join([name, *args])
    code = rule(cfg.get("exit", {}), line) or 0
    if name == "lean" and "-c" in args and "c_exit" in cfg:
        code = cfg["c_exit"]
    sig = rule(cfg.get("signal", {}), line)
    if sig:
        os.kill(os.getpid(), int(sig))
        signal.pause()

    if name == "odin" and args[:1] == ["version"]:
        print(cfg.get("odin_version", "fake-odin 1"))
        return 0
    if name == "odin" and args[:1] == ["build"]:
        for a in args:
            if a.startswith("-out:"):
                out = a[len("-out:"):]
                if code:
                    with open(out, "w") as f:
                        f.write("partial")
                    return code
                shutil.copyfile(os.path.abspath(__file__), out)
                os.chmod(out, 0o755)
        return code
    if name == "quint" and args[:1] == ["run"] and not code:
        pattern = args[args.index("--out-itf") + 1]
        count = int(cfg.get("traces", args[args.index("--n-traces") + 1]))
        for i in range(count):
            with open(pattern.replace("{seq}", str(i)), "w") as f:
                f.write(str(i))
    if name == "lean" and args == ["--print-prefix"]:
        print(cfg.get("lean_prefix", "/fake lean/prefix"))
        return code
    if name == "quint" and args == ["--version"]:
        print("0.35.1")
    if name == "quint" and internal and "--out" in args and not code:
        out = Path(args[args.index("--out") + 1])
        if args[:1] == ["compile"]:
            out.write_text(Path(internal["compiled"]).read_text())
        if args[:1] == ["verify"]:
            out.write_text('{"status":"ok","exploredStates":4}')
    if name == "quint" and args[:1] == ["typecheck"] and "--out" in args and not code:
        out = Path(args[args.index("--out") + 1])
        if internal and out.name == "typechecked.json":
            data = json.loads(Path(internal["compiled"]).read_text())
            for module in data["modules"]:
                module["declarations"] = [d for d in module["declarations"] if not d["name"].startswith("q::")]
            out.write_text(json.dumps(data))
        else:
            out.write_text(json.dumps(IR))
    if len(args) == 1 and args[0].endswith("/case.json") and not code:
        print(f"{args[0]} step 0 action Inc", file=sys.stderr)
        return 1
    if name == "lean" and args[:1] == ["--run"] and not code:
        mode = args[2]
        status = cfg.get("audit_exit", {}).get(mode, 0)
        if not status:
            with open(args[-1], "w") as f:
                json.dump({"mode": mode, "declarations": 1, "theorems": 1, "problems": cfg.get("problems", []),
                           "exports": cfg.get("exports", EXPORTS)}, f)
        return status
    if name == "lean" and not code:
        if "-c" in args:
            with open(args[args.index("-c") + 1], "w") as f:
                f.write(cfg.get("lean_c", DEFAULT_C) + cfg.get("prototype", PROTOTYPE))
        if "-o" in args:
            with open(args[args.index("-o") + 1], "w") as f:
                f.write("olean")
    if name == "mise":
        if cfg.get("mise_fail"):
            return 1
        print(mise_dir)
        return 0
    return code


if __name__ == "__main__":
    sys.exit(main())
