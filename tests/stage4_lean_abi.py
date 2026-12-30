"""Lean ABI generation, axiom audit, edge values, negative gates."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from _port_base_common import ROOT, Harness, TestFailure, main, raven, read_text

LEAN = raven("raven-lean")

THEOREMS = ["clamp_spec", "satAddI32_toInt", "satSubU64_spec", "inRangeI16_spec", "absDiffU8_spec", "alignUp_spec"]

UNSUPPORTED = [
    ("unsupported Lean type 'Nat'", "Nat.lean"),
    ("unsupported Lean type 'Int'", "IntArg.lean"),
    ("unsupported Lean type 'String'", "Str.lean"),
    ("non-scalar type 'Array", "Arr.lean"),
    ("non-scalar type 'IO", "Eff.lean"),
    ("unsupported Lean type 'Pair'", "Rec.lean"),
    ("non-scalar type", "Poly.lean"),
    ("unsupported Lean type 'Float'", "Flt.lean"),
    ("unsupported Lean type 'Unit'", "Unit0.lean"),
    ("duplicate export name 'raven_dup'", "Dup.lean"),
    (r"no @\[export\] declarations", "NoExport.lean"),
]


def malformed_invocations(directory: Path) -> None:
    directory.mkdir()
    (directory / "Entry.lean").write_text("theorem valid : True := trivial\n")
    bindings = directory / "checked.odin"
    bindings.write_text("// preserved\n")
    marker = directory / "launched"
    recorder = directory / "record_tool"
    recorder.write_text(f"#!{sys.executable}\nfrom pathlib import Path\nPath({str(marker)!r}).touch()\n")
    recorder.chmod(0o755)
    (directory / "appsrc").mkdir()
    env = {
        **os.environ,
        "RAVEN_TOOL_LEAN": str(recorder),
        "RAVEN_TOOL_MISE": str(recorder),
        "RAVEN_BUILD_ROOT": str(directory / "storage"),
        "RAVEN_LEAN_BINDINGS": str(bindings),
        "RAVEN_LEAN_OUT": str(directory / "out"),
    }
    before = {p: p.read_bytes() if p.is_file() else None for p in directory.rglob("*")}
    for args in (
        ("bindings", "Entry.lean", "--check"),
        ("bindings", "Entry.lean", "extra"),
        ("bindings", "Entry.lean", "appsrc"),
        ("bindings", "--check", "Entry.lean", "extra"),
        ("bindings", "--all", "--check"),
        ("build", "Entry.lean", "app", "extra"),
        ("run", "Entry.lean", "--check"),
        ("audit-file", "exports", "Entry.lean", "exports.json", "extra"),
        ("bindings-file", "file.c", "exports.json", "pkg", "lib", "extra"),
    ):
        result = subprocess.run([LEAN, *args], cwd=directory, env=env, capture_output=True, text=True)
        if result.returncode != 2 or marker.exists() or set(directory.rglob("*")) != set(before):
            raise TestFailure(f"expected exit 2 before tools or writes for {args}: "
                              f"exit {result.returncode}, tool launched={marker.exists()}\n{result.stderr}")
        if any(content is not None and p.read_bytes() != content for p, content in before.items()):
            raise TestFailure(f"malformed invocation changed a file: {args}")
        if args == ("bindings", "Entry.lean", "appsrc") and not all(
            instruction in result.stderr for instruction in
            ("raven lean bindings FILE", "Odin package directory", "raven lean build", "raven lean run")
        ):
            raise TestFailure(f"missing migration diagnostic for {args}: {result.stderr}")


def frozen_source(directory: Path, lean: Path) -> None:
    directory.mkdir()
    (directory / "source").mkdir()
    (directory / "appsrc").mkdir()
    (directory / "pkg").mkdir()
    relative_source = "source/Entry.lean"
    source = directory / relative_source
    original = (
        "@[export raven_snapshot] def frozen (x : UInt32) : UInt32 := x + 7\n"
        "theorem frozen_correct : frozen 4 = 11 := rfl\n"
    )
    edited = original.replace("x + 7", "x + 99").replace("= 11", "= 103")
    source.write_text(original)
    shim = directory / "lean"
    launches = directory / "launches.jsonl"
    shim.write_text(f"""#!{sys.executable}
import json
import os
from pathlib import Path
import subprocess
import sys

args = sys.argv[1:]
with Path({str(launches)!r}).open("a") as log:
    print(json.dumps(args), file=log)
result = subprocess.run([{str(lean)!r}, *args])
if result.returncode == 0 and args[:1] == ["--run"] and Path(args[1]).name == "Audit.lean":
    Path({str(source)!r}).write_text({edited!r})
if result.returncode == 0 and "-c" in args and os.environ.get("RAVEN_TEST_TAMPER_C") == "1":
    c = Path(args[args.index("-c") + 1])
    text = c.read_text()
    c.write_text(text.replace("LEAN_EXPORT uint32_t raven_snapshot(uint32_t);",
                              "LEAN_EXPORT uint64_t raven_snapshot(uint32_t);"))
sys.exit(result.returncode)
""")
    shim.chmod(0o755)
    (directory / "appsrc" / "main.odin").write_text("""package main
import "core:fmt"
import "../pkg"
main :: proc() {
    assert(pkg.raven_initialize() == 1)
    fmt.println(pkg.raven_snapshot(4))
}
""")
    bindings = directory / "pkg" / "bindings.odin"
    env = {
        **os.environ,
        "RAVEN_BUILD_ROOT": str(directory / "storage"),
        "RAVEN_LEAN_OUT": str(directory / "out"),
        "RAVEN_LEAN_OLEAN": str(directory / "imports"),
        "RAVEN_LEAN_BINDINGS": str(bindings),
        "RAVEN_LEAN_PACKAGE": "pkg",
        "RAVEN_LEAN_LIB": "raven",
        "RAVEN_TOOL_LEAN": str(shim),
    }
    commands = [
        ("bindings",),
        ("build",),
        ("run",),
        ("bindings", "--check"),
    ]
    for command in commands:
        source.write_text(original)
        launches.unlink(missing_ok=True)
        package = ["appsrc"] if command[0] in ("build", "run") else []
        result = subprocess.run([LEAN, *command, relative_source, *package],
                                cwd=directory, env=env, capture_output=True, text=True)
        if result.returncode != 0 or source.read_text() != edited:
            raise TestFailure(f"expected source interposition and success for {command}: "
                              f"exit {result.returncode}\n{result.stdout}{result.stderr}")
        if command == ("run",) and result.stdout.splitlines()[-1:] != ["11"]:
            raise TestFailure(f"runtime did not match the audited source:\n{result.stdout}")
        recorded = [json.loads(line) for line in launches.read_text().splitlines()]
        audits = [args for args in recorded if args[:1] == ["--run"] and Path(args[1]).name == "Audit.lean"]
        olean_inputs = [args[-1] for args in recorded if "-o" in args]
        c_inputs = [args[-1] for args in recorded if "-c" in args]
        if len(audits) != 1 or len(olean_inputs) != 1 or olean_inputs != c_inputs:
            raise TestFailure(f"expected one audit and the same staged input for {command}: {recorded}")
        c_text = (directory / "out" / "raven.c").read_text()
        if "initialize_source_Entry(" not in c_text:
            raise TestFailure(f"module initializer name changed for {command}")

    # Check the original module identity and keep imports in its package visible.
    helper = source.with_name("Helper.lean")
    helper.write_text("def moduleIdentityWitness : Nat := 42\n")
    helper_olean = directory / "imports" / "source" / "Helper.olean"
    helper_olean.parent.mkdir(parents=True)
    subprocess.run([str(lean), f"--root={directory}", "-o", str(helper_olean), str(helper)], check=True)
    source.write_text("""import Lean
import source.Helper
open Lean Elab Command in
run_cmd unless (← getEnv).mainModule == `source.Entry do
  throwError "the module identity changed"
theorem seesHelper : moduleIdentityWitness = 42 := rfl
""" + original)
    result = subprocess.run([LEAN, "bindings", "--check", relative_source], cwd=directory,
                            env={**env, "RAVEN_TOOL_LEAN": str(lean)}, capture_output=True, text=True)
    if result.returncode != 0:
        raise TestFailure(f"module-sensitive bindings did not check:\n{result.stdout}{result.stderr}")
    source.write_text(original)
    stale = bindings.read_text() + "// stale\n"
    bindings.write_text(stale)
    result = subprocess.run([LEAN, "bindings", "--check", relative_source], cwd=directory, env=env,
                            capture_output=True, text=True)
    if result.returncode != 1 or "stale:" not in result.stderr or bindings.read_text() != stale:
        raise TestFailure(f"expected stale detection without renewal:\n{result.stdout}{result.stderr}")

    source.write_text(original)
    published = [bindings, *(directory / "out").glob("raven.*")]
    previous = {p: p.read_bytes() for p in published}
    result = subprocess.run([LEAN, "bindings", relative_source], cwd=directory,
                            env={**env, "RAVEN_TEST_TAMPER_C": "1"}, capture_output=True, text=True)
    if result.returncode != 1 or "C prototype says uint64_t" not in result.stderr:
        raise TestFailure(f"expected ABI disagreement from the combined audit path:\n{result.stdout}{result.stderr}")
    if any(p.read_bytes() != content for p, content in previous.items()):
        raise TestFailure("ABI disagreement changed published files")


def run() -> None:
    with Harness("stage4", dotless=True) as h:
        d = h.dir
        # Build products live in a per-run directory instead of the shared .raven.
        build = h.path("build")
        build_env = {"RAVEN_LEAN_OUT": build}
        neg_env = {"RAVEN_LEAN_OUT": d}  # failing fixtures must not clobber the good build products

        print("== malformed Lean invocations stop before tools or writes ==", flush=True)
        malformed_invocations(Path(h.path("malformed")).resolve())

        print("== olean resolves the input before checking the source root ==", flush=True)
        source = Path(h.path("src root"))
        output = Path(h.path("compiled"))
        module = source / "sub" / "Entry.lean"
        module.parent.mkdir(parents=True)
        module.write_text("def localNumber : Nat := 7\n")
        env = {"RAVEN_LEAN_SRC": str(source.resolve()), "RAVEN_LEAN_OLEAN": str(output)}
        h.run([LEAN, "olean", str(module)], env=env)
        if not (output / "sub" / "Entry.olean").is_file():
            raise TestFailure("missing nested olean for relative input and absolute root")
        outside = Path(h.path("src root sibling/Other.lean"))
        outside.parent.mkdir()
        outside.write_text("def outsideNumber : Nat := 1\n")
        # An unrelated valid file at root / relative_argument must not authorize it.
        shadow = source / outside
        shadow.parent.mkdir(parents=True)
        shadow.write_text("def shadowNumber : Nat := 2\n")
        if h.run_to_log([LEAN, "olean", str(outside)], env=env) != 2:
            raise TestFailure("accepted a sibling as a local module")

        print("== proofs: warnings as errors + axiom audit ==", flush=True)
        h.run([LEAN, "prove", "proofs/Verified.lean"])
        verified = read_text("proofs/Verified.lean")
        for theorem in THEOREMS:
            if f"theorem {theorem}" not in verified:
                raise TestFailure(f"missing theorem {theorem}")

        print("== bindings are current; build and run exhaustive edge values ==", flush=True)
        h.run([LEAN, "build", "proofs/Verified.lean", "src"], env=build_env)
        h.run([f"{build}/app"])

        print("== bindings, build and run share one audited source snapshot ==", flush=True)
        lean_bin = Path(subprocess.check_output(["mise", "where", "github:leanprover/lean4"], text=True).strip()) / "bin/lean"
        frozen_source(Path(h.path("snapshot")).resolve(), lean_bin)

        print("== unsupported signatures fail closed ==", flush=True)
        for pattern, fixture in UNSUPPORTED:
            h.expect_failure(pattern, [LEAN, "bindings", f"tests/lean_negative/{fixture}"], env=neg_env)

        print("== unfinished, axiom-backed and false proofs fail closed ==", flush=True)
        h.expect_failure("declaration uses .sorry.", [LEAN, "prove", "tests/lean_negative/Unfinished.lean"])
        h.expect_failure(
            "declaration uses .sorry.", [LEAN, "bindings", "tests/lean_negative/Unfinished.lean"], env=neg_env
        )
        h.expect_failure("evil is unsafe", [LEAN, "bindings", "tests/lean_negative/UnsafeExport.lean"], env=neg_env)
        h.expect_failure("trustMe is a custom axiom", [LEAN, "bindings", "tests/lean_negative/CustomAxiom.lean"], env=neg_env)
        h.expect_failure("declares no theorems", [LEAN, "bindings", "tests/lean_negative/NoProof.lean"], env=neg_env)
        print("== kernel replay covers direct and transitive project imports ==", flush=True)
        project = Path(h.path("project"))
        project.mkdir()
        helper = project / "Helper.lean"
        middle = project / "Middle.lean"
        entry = project / "Entry.lean"
        helper.write_text("theorem helper : True := True.intro\n")
        middle.write_text("import Helper\ntheorem middle : True := helper\n")
        entry.write_text("import Middle\n@[export raven_test] def test (x : UInt32) : UInt32 := x\ntheorem valid : True := middle\n")
        project_out = Path(h.path("project_out"))
        project_env = {**neg_env, "RAVEN_LEAN_OUT": str(project_out), "LEAN_PATH": str(project.resolve()), "RAVEN_LEAN_BINDINGS": h.path("project_bindings.odin")}
        def compile_module(name):
            h.run([str(lean_bin), f"--root={project}", "-o", str(project / f"{name}.olean"), str(project / f"{name}.lean")], env=project_env)
        compile_module("Helper")
        compile_module("Middle")
        transitive = entry.read_text()
        direct = transitive.replace("import Middle", "import Helper").replace(":= middle", ":= helper")
        for source in (direct, transitive):
            entry.write_text(source)
            for action in ("prove", "bindings"):
                h.run([LEAN, action, str(entry)], env=project_env)
        helper.write_text(read_text("tests/adversarial/bridge/fixtures/SkipKernel.lean") + "\ntheorem helper : True := True.intro\n")
        compile_module("Helper")
        for source in (direct, transitive):
            entry.write_text(source.replace(":= helper", ":= True.intro"))
            for action in ("prove", "bindings"):
                bindings = Path(project_env["RAVEN_LEAN_BINDINGS"])
                before = bindings.read_bytes()
                outputs = {p: p.read_bytes() for p in project_out.rglob("*") if p.is_file() and p.suffix in (".c", ".json", ".odin")}
                code = h.run_to_log([LEAN, action, str(entry)], env=project_env)
                diagnostic = h.log_text()
                if code != 1 or not re.search(
                    r"kernel rejected the module Helper:.*skFalse.*\(kernel\) declaration type mismatch",
                    diagnostic, re.DOTALL,
                ):
                    raise TestFailure(f"expected kernel type mismatch for Helper.skFalse (exit {code}):\n{diagnostic}")
                if bindings.read_bytes() != before:
                    raise TestFailure("failed audit changed published bindings")
                after = {p: p.read_bytes() for p in project_out.rglob("*") if p.is_file() and p.suffix in (".c", ".json", ".odin")}
                if after != outputs:
                    raise TestFailure("failed audit changed generated ABI outputs")
        print("== split private bodies and compatible duplicate bodies are replayed ==", flush=True)
        # The public entry sees only the exported surface; the audit must inspect
        # the separately stored private body as well.
        split_valid = "module\npublic theorem helper : True := True.intro\n@[export raven_helper] public def helperExport (x : UInt32) : UInt32 := x\nprivate theorem hidden : True := True.intro\n"
        split_bad = """module
import Lean
open Lean Elab Command
public theorem helper : True := True.intro
set_option debug.skipKernelTC true in
run_cmd liftCoreM <| addDecl <| .thmDecl {
  name := `skFalse, levelParams := [], type := mkConst ``False, value := mkConst ``True.intro }
"""
        entry.write_text(direct)
        for source, valid in ((split_valid, True), (split_bad, False)):
            helper.write_text(source)
            compile_module("Helper")
            for action in ("prove", "bindings"):
                code = h.run_to_log([LEAN, action, str(entry)], env=project_env)
                diagnostic = h.log_text()
                if valid and code != 0:
                    raise TestFailure(f"valid split module rejected (exit {code}):\n{diagnostic}")
                if valid and action == "prove" and "(2 declarations, 1 theorems," not in diagnostic:
                    raise TestFailure(f"split import changed entry declaration counts:\n{diagnostic}")
                if valid and action == "bindings":
                    generated = Path(project_env["RAVEN_LEAN_BINDINGS"]).read_text()
                    if "raven_test" not in generated or "raven_helper" in generated:
                        raise TestFailure("split import changed entry exports")
                if not valid and (code != 1 or not re.search(
                    r"kernel rejected the module Helper:.*skFalse.*\(kernel\) declaration type mismatch",
                    diagnostic, re.DOTALL,
                )):
                    raise TestFailure(f"expected split private body rejection (exit {code}):\n{diagnostic}")

        # A private transitive import puts the first theorem in Helper's replay
        # base without making its name visible to Helper's elaborator.
        first = project / "First.lean"
        first.write_text("module\npublic theorem collision : True := True.intro\n")
        compile_module("First")
        (project / "Bridge.lean").write_text("module\nimport First\n")
        compile_module("Bridge")
        entry.write_text(direct)
        duplicate_prefix = """module
import Bridge
import Lean
open Lean Elab Command
"""
        duplicate_body = """set_option debug.skipKernelTC true in
run_cmd liftCoreM <| addDecl <| .thmDecl {
  name := `collision, levelParams := [], type := mkConst ``True, value := %s }
public theorem helper : True := True.intro
"""
        for value, valid in (("mkApp (mkLambda `x .default (mkConst ``True) (mkBVar 0)) (mkConst ``True.intro)", True), ("mkConst ``False", False)):
            helper.write_text(duplicate_prefix + duplicate_body % value)
            compile_module("Helper")
            for action in ("prove", "bindings"):
                code = h.run_to_log([LEAN, action, str(entry)], env=project_env)
                diagnostic = h.log_text()
                if valid and code != 0:
                    raise TestFailure(f"valid duplicate body rejected (exit {code}):\n{diagnostic}")
                if not valid and (code != 1 or not re.search(
                    r"kernel rejected the module Helper:.*collision.*\(kernel\) declaration type mismatch",
                    diagnostic, re.DOTALL,
                )):
                    raise TestFailure(f"expected duplicate body rejection (exit {code}):\n{diagnostic}")
        imported = "tests/lean_negative/imported"
        h.run([str(lean_bin), f"--root={imported}", "-o", h.path("Helper.olean"), f"{imported}/Helper.lean"])
        h.expect_failure(r"spec_fn is marked @\[implemented_by evil\]",
                         [LEAN, "bindings", f"{imported}/Main.lean"],
                         env={**neg_env, "LEAN_PATH": str(Path(d).resolve())})
        h.expect_failure("trustMe is a custom axiom", [LEAN, "prove", "tests/lean_negative/CustomAxiom.lean"])
        h.expect_failure("reduce_fact depends on .*native_decide", [LEAN, "prove", "tests/lean_negative/Reduce.lean"])
        h.expect_failure("error", [LEAN, "prove", "tests/lean_negative/FalseTheorem.lean"])
        h.expect_failure("declares no theorems", [LEAN, "prove", "tests/lean_negative/NoProof.lean"])

        print("== dual-source ABI check catches disagreement ==", flush=True)
        c_file = f"{build}/raven.c"
        exports_file = f"{build}/raven.exports.json"
        tampered_c = h.path("tampered.c")
        text = read_text(c_file)
        text = re.sub(
            r"^LEAN_EXPORT uint32_t raven_clamp\(uint32_t, uint32_t\);",
            "LEAN_EXPORT uint64_t raven_clamp(uint32_t, uint32_t);",
            text,
            flags=re.MULTILINE,
        )
        Path(tampered_c).write_text(text, encoding="utf-8")
        if "uint64_t raven_clamp" not in text:
            raise TestFailure("tampering the C prototype had no effect")
        h.expect_failure(
            "result is Lean UInt32 .C uint32_t. but the C prototype says uint64_t",
            [LEAN, "bindings-file", tampered_c, exports_file],
        )
        exports = json.loads(read_text(exports_file))
        next(e for e in exports if e["export"] == "raven_clamp")["params"][0] = "UInt64"
        Path(h.path("tampered.json")).write_text(json.dumps(exports, separators=(",", ":")), encoding="utf-8")
        h.expect_failure(
            "parameter 0 is Lean UInt64", [LEAN, "bindings-file", c_file, h.path("tampered.json")]
        )
        exports = json.loads(read_text(exports_file))
        exports.pop()
        Path(h.path("missing.json")).write_text(json.dumps(exports, separators=(",", ":")), encoding="utf-8")
        h.expect_failure(
            r"has no @\[export\]|Lean reports no such",
            [LEAN, "bindings-file", c_file, h.path("missing.json")],
        )

        print("== stale checked-in bindings are rejected ==", flush=True)
        stale = h.path("stale.odin")
        shutil.copyfile("lean-odin/lean.odin", stale)
        with open(stale, "a", encoding="utf-8") as fh:
            fh.write("// stale\n")
        h.expect_failure(
            "Review ABI changes",
            [LEAN, "build", "proofs/Verified.lean", "src"],
            env={"RAVEN_LEAN_BINDINGS": stale, "RAVEN_LEAN_OUT": d},
        )

        print("== invalid module paths are rejected ==", flush=True)
        h.expect_failure("relative module path", [LEAN, "build", "proofs/../proofs/Verified.lean"])
        invalid = Path(h.path("invalid.path"))
        invalid.mkdir()
        shutil.copyfile("proofs/Verified.lean", invalid / "Verified.lean")
        h.expect_failure("relative module path", [LEAN, "build", str(invalid / "Verified.lean")])
        # any existing non-.lean file works; README.md in the main tree, mise.toml in trimmed copies
        non_lean = "README.md" if Path("README.md").is_file() else "mise.toml"
        h.expect_failure("must end in .lean", [LEAN, "build", non_lean])
        h.expect_failure("No such Lean file", [LEAN, "build", "proofs/Missing.lean"])

        print("== configurable library, package and output names ==", flush=True)
        alt = h.path("alt.odin")
        h.run(
            [LEAN, "bindings", "proofs/Verified.lean"],
            env={
                "RAVEN_LEAN_OUT": d,
                "RAVEN_LEAN_LIB": "raven_alt",
                "RAVEN_LEAN_PACKAGE": "alt_pkg",
                "RAVEN_LEAN_BINDINGS": alt,
            },
        )
        alt_text = read_text(alt)
        if not re.search(r"^package alt_pkg", alt_text, re.MULTILINE):
            raise TestFailure("alt bindings lack package alt_pkg")
        if 'foreign import verified "system:raven_alt"' not in alt_text:
            raise TestFailure("alt bindings lack the raven_alt foreign import")

        h.expect_failure(r"c_raven_clamp.*not exported", ["odin", "check", "tests/lean_negative/private_raw"])
        h.expect_failure(r"c_raven_in_closed_range_i16.*not exported", ["odin", "check", "tests/lean_negative/private_raw_bool"])

        print("== exports refuse to run before raven_initialize() ==", flush=True)
        uninit = h.path("uninit")
        abs_build = str((ROOT / build).resolve())
        h.run(
            [
                "odin", "build", "tests/lean_negative/uninit", f"-out:{uninit}",
                f'-extra-linker-flags:-L"{abs_build}" -Wl,-rpath,"{abs_build}"',
            ]
        )  # fmt: skip
        h.expect_failure("called before a successful raven_initialize", [uninit])
        if h.log_matches("^result"):
            raise TestFailure("export ran before initialization")


if __name__ == "__main__":
    main(run, "stage4_lean_abi")
