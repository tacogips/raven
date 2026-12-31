"""Exercise the input classifications against fake verification and the pinned tools."""
from __future__ import annotations

import argparse
import json
import os
import shutil
from concurrent.futures import ThreadPoolExecutor
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from fault_controls import Anchor, gate
import tempfile

from init_run import Failed
from reuse_identity import reuse_across_builds, source_edits
from verify_reuse import (ALL, BOTH, BUILD_REPLAYS, Q, RAVEN, REPLAYS, ROOT, Lab, command,
                          expect, mutation_tree, real_tool, replace, require, shown, write)

LEAN_PAIR = {"definitions proofs/L.lean", "proof proofs/P.lean"}
REPLAY = 'package main\nimport q "../quint-odin"\nimport "../dep"\nmain :: proc() {}\n'
DEP = "package dep\nN :: 1\n"
DORMANT = '''package dep
import "core:testing"
import "core:sys/posix"
import "../only"
@(test) t_one :: proc(t: ^testing.T) {}
@(private="file") local :: 2
data :: #load("words.txt", string)
'''
ONLY = '''package only
import "core:os"
open :: proc() {_, _ = os.open("runtime", os.O_RDONLY)}
'''
MAX = 'max :: proc "contextless"(n: int) -> int {return n}\n'
F = 'f :: proc "contextless"() -> int {return 1}\n'
SOURCE = {
    "r/main.odin": REPLAY, "dep/dep.odin": DEP, "dep/dep_test.odin": DORMANT,
    "dep/words.txt": "words", "only/only.odin": ONLY,
}
COMPILED = 'def message := s!"{1}"\ndef main : IO Unit := IO.println message\n'
IMPORT = "import proofs.L\ntheorem p : True := trivial\n#print axioms p\n"


def seed(directory, binary=None):
    lab = Lab(directory, binary) if binary else Lab(directory)
    lab.setup()
    lab.config(lambda cfg: cfg["replays"]["r"].pop("inputs"))
    edit(lab.project, SOURCE)
    return lab


def edit(project, changes):
    for name, content in changes.items():
        write(project / name, content)


def success(lab, ran):
    expect(lab.run(), ran, ALL-ran)
    expect(lab.run(), set(), ALL)


def exceptions(lab, first, later, pieces):
    for ran in (first, later):
        result = lab.run()
        expect(result, ran, ALL-ran)
        for piece in pieces:
            require(piece in result.stdout, f"{piece}\n{shown(result)}")


def integration(directory):
    lab = seed(directory)
    success(lab, ALL)  # T1
    for index, (name, content) in enumerate((
        ("dep/dep_test.odin", DORMANT + "// edit\n"),
        ("only/only.odin", ONLY + "// edit\n"),
        ("only/more.odin", "package only\nB :: 2\n"),
        ("dep/words.txt", "new words"),
    )):
        edit(lab.project, {name: content})
        success(lab, BOTH if index == 0 else BUILD_REPLAYS)  # T2
    edit(lab.project, {
        "dep/dep.odin": DEP + '@(private="file") ' + MAX + "value :: proc() {local := 1; _ = local}\n",
        "dep/dep_test.odin": DORMANT + "table := [2]u64{1, max(u64)}\nx := transmute(f32)u32(1)\n",
    })
    success(lab, BUILD_REPLAYS)  # T3

    q = 'def f (x : String) := x\ndef n := 1\ntheorem q : s!"{f "q"} \\{ {n}" = "q { 1" := rfl\n'
    edit(lab.project, {"proofs/Q.lean": q})
    success(lab, Q)
    edit(lab.project, {"proofs/Q.lean": q.replace("{n}", "{n + 0}")})
    success(lab, Q)  # L1
    edit(lab.project, {"proofs/L.lean": COMPILED, "proofs/P.lean": IMPORT})
    success(lab, LEAN_PAIR)
    edit(lab.project, {"proofs/L.lean": COMPILED.replace("{1}", "{2}")})
    success(lab, LEAN_PAIR)  # L2

    edit(lab.project, {"dep/dep_test.odin": DORMANT + "@(init) start :: proc() {}\n"})
    exceptions(lab, BUILD_REPLAYS, REPLAYS, ["dep/dep_test.odin uses @(init)"])  # X1
    edit(lab.project, {"dep/dep_test.odin": DORMANT + "helper :: proc() {}\n",
                       "dep/dep.odin": DEP + "caller :: proc() { helper() }\n"})
    exceptions(lab, BUILD_REPLAYS, REPLAYS, ["dep/dep_test.odin declares helper, which dep/dep.odin names"])  # X6
    lab.config(lambda cfg: cfg["replays"]["r"].update(inputs=[]))
    success(lab, REPLAYS)
    edit(lab.project, {"proofs/Q.lean": 'theorem q : True := trivial\ndef x := s!"{IO.getStdin}"\n#eval x\n'})
    exceptions(lab, Q, Q, ["Lean uses IO", "runs #eval"])  # Y1


def probe_run(binary, directory, project, args, wanted=()):
    result = command([binary, *args], project, None, directory)
    lines = result.stdout.splitlines()
    require(len(lines) == 2 and lines[1].startswith("reason"), shown(result))
    if wanted:
        require(lines[0] == "unknown" and all(piece in lines[1] for piece in wanted), shown(result))
    else:
        require(lines[0].startswith("known ") and lines[1] == "reason", shown(result))
    return tuple(lines)


def odin_cases(binary, directory):
    directory.mkdir()
    for name, source, reason in [
        ("X1-init", {"dep/dep_test.odin": DORMANT + "@(init) start :: proc() {}"}, "dep/dep_test.odin uses @(init)"),
        ("X1-bare", {"dep/dep_test.odin": DORMANT + "@init start :: proc() {}"}, "dep/dep_test.odin uses @(init)"),
        ("X1-fini", {"dep/dep_test.odin": DORMANT + "@(fini) stop :: proc() {}"}, "dep/dep_test.odin uses @(fini)"),
        ("X1-when", {"dep/dep_test.odin": DORMANT + "when true { @(init) start :: proc() {} }"}, "uses when at file scope"),
        ("X2", {"dep/dep_test.odin": DORMANT + '@(export, link_name="getpid") f :: proc "c"() -> i32 {return 0}'}, "uses @(export)"),
        *[(f"X3-{word}", {"dep/dep_test.odin": DORMANT + F + line}, f"global initialiser for {word}")
          for line, word in [("g := f()", "g"), ("a, b := 1, f()", "b"), ("h: int = f()", "h"), ("k := (f)()", "k")]],
        ("X3", {"dep/dep_test.odin": DORMANT + "m := max(1)", "dep/dep.odin": DEP + MAX}, "global initialiser for m"),
        ("X3a", {"dep/dep_test.odin": DORMANT + "m := max(1)\n" + '@(private="file") ' + MAX}, "dep/dep_test.odin uses a global initialiser for m"),
        ("X3b", {"only/a.odin": "package only\nm := max(1)", "only/b.odin": "package only\n" + MAX}, "only/a.odin uses a global initialiser for m"),
        ("X3c-when", {"dep/dep_test.odin": DORMANT + "m := max(1)", "dep/dep.odin": DEP + f"when true {{ {MAX} }}"}, "dep/dep_test.odin uses a global initialiser for m"),
        ("X3c-foreign", {"dep/dep_test.odin": DORMANT + "m := max(1)", "dep/dep.odin": DEP + 'foreign import c "system:c"\nforeign c {max :: proc "c"(n: int) -> int ---}'}, "dep/dep.odin uses foreign"),
        ("X4-foreign", {"dep/dep_test.odin": DORMANT + 'foreign import c "system:c"'}, "dep/dep_test.odin uses foreign"),
        ("X4-vendor", {"dep/dep_test.odin": DORMANT + 'import "vendor:x"'}, "dep/dep_test.odin uses vendor:x"),
        ("X4-shared", {"dep/dep_test.odin": DORMANT + 'import "shared:x"'}, "dep/dep_test.odin uses shared:x"),
        ("X5", {"r/main.odin": REPLAY.replace("main :: proc() {}", ""), "r/x_test.odin": "package main\nmain :: proc() {}"}, "r/x_test.odin uses main"),
        ("X6", {"dep/dep_test.odin": DORMANT + "helper :: proc() {}", "dep/dep.odin": DEP + "f :: proc() {helper()}"}, "dep/dep_test.odin declares helper, which dep/dep.odin names"),
        ("X7", {"dep/dep_test.odin": DORMANT + "helper :: proc() {}", "r/main.odin": REPLAY.replace("{}", "{dep.helper()}")}, "dep/dep_test.odin declares helper, which r/main.odin names"),
        ("X7-alias", {"dep/dep_test.odin": DORMANT + "helper :: proc() {}", "r/main.odin": REPLAY.replace("{}", "{q.helper()}"), "r/b.odin": 'package main\nimport "../dep"\nq :: dep\n'}, "r/b.odin gives package dep a second name"),
        ("X7-alias-list", {"dep/dep_test.odin": DORMANT + "helper :: proc() {}", "r/main.odin": REPLAY.replace("{}", "{q.helper()}"), "r/b.odin": 'package main\nimport "../dep"\nx, q :: 1, ((dep))\n'}, "r/b.odin gives package dep a second name"),
        ("X7-using", {"r/main.odin": "#+feature dynamic-literals using-stmt\n" + REPLAY}, "r/main.odin uses using-stmt"),
        ("X8", {"only/only.odin": ONLY + "@(init) start :: proc() {}"}, "only/only.odin uses @(init)"),
        ("X9", {"dep/dep.odin": DEP + 'import "core:sys/posix"'}, "dep/dep.odin uses core:sys/posix"),
        ("X10", {"dep/dep_test.odin": DORMANT + "é := 1"}, "dep/dep_test.odin uses a declaration Raven cannot read"),
        ("X10-suffix", {"dep/dep_test.odin": DORMANT + "été, x := 1, 2"}, "dep/dep_test.odin uses a declaration Raven cannot read"),
    ]:
        project = directory / name
        edit(project, SOURCE | {"quint-odin/q.odin": "package quint_odin\n"} | source)
        for _ in range(2):
            probe_run(binary, directory, project, ["odin", "r"], [reason])


Y2 = 'def x := s!"{include_str "f"}"\n'
Y3 = "import Child\n" + COMPILED


def lean_cases(binary, directory):
    directory.mkdir()
    for name, source, extra, pieces in [
        *[(f"Y1-{i}", f'def x := s!"{{{term}}}"\n#eval x', {}, ["Lean uses IO", "runs #eval"])
          for i, term in enumerate(("IO.x", "←IO.x", 's!"{IO.x}"'))],
        ("Y2", Y2, {}, ["Lean uses include_str"]),
        *[(f"Y3-{i}", line + "\n" + COMPILED, {}, ["Lean uses IO", f"runs {reason}"])
          for i, (line, reason) in enumerate((("run_cmd pure ()", "run_cmd"), ("import Lean", "Lean"),
                                            ("macro", "macro"), ("@[init a]", "init"), ("decide +native", "native")))],
        ("Y3-import", Y3, {"Child.lean": "#eval 1"}, ["Lean uses IO", "Child.lean runs #eval"]),
        *[(f"Y4-{i}", f"def x := {source}", {}, ["string interpolation"])
          for i, source in enumerate(('println! "{x}"', 'throwError "{x}"', 's!"{x'))],
        ("Y4-raw", r'def x := r"\"' + "\n" + COMPILED, {}, ["raw string"]),
        ("Y5", COMPILED, {}, ["Lean uses IO"]),
    ]:
        project = directory / name
        edit(project, {"Main.lean": source} | extra)
        args = ["lean", ".", "Main.lean", *(["strict"] if name == "Y5" else [])]
        for _ in range(2):
            probe_run(binary, directory, project, args, pieces)


def tools_witness(directory):
    directory.mkdir()
    odin = real_tool("odin")
    lean = real_tool("lean")
    require(odin and lean, "Odin and Lean must be available")
    import_c = 'foreign import libc "system:c"\nforeign libc { puts :: proc "c"(s: cstring) -> i32 --- }\n'
    max_print = 'max :: proc "contextless"(n: int) -> int {puts("shadowed"); return n}\n'
    for name, sources, expected, missing in [
        ("startup", {
            "r/main.odin": 'package main\nimport "../dep"\nmain :: proc() {}',
            "dep/dep.odin": DEP,
            "dep/x_test.odin": 'package dep\nimport "../only"\nimport "core:testing"\n' + import_c +
                '@(init) start :: proc "contextless"() {puts("test init")}\n@(fini) stop :: proc "contextless"() {puts("test fini")}\n'
                '@(test) skipped :: proc(t: ^testing.T) {puts("unexpected test")}\n',
            "only/only.odin": "package only\n" + import_c + '@(init) start :: proc "contextless"() {puts("only init")}\n',
        }, ["test init", "test fini", "only init"], ["unexpected test"]),
        ("main", {"r/x_test.odin": "package main\n" + import_c + 'main :: proc() {puts("test main")}'}, ["test main"], []),
        ("same-package", {"r/main.odin": "package main\n" + import_c + max_print + "main :: proc() {}",
                          "r/x_test.odin": "package main\n@(require) m := max(1)"}, ["shadowed"], []),
        ("file-private", {"r/main.odin": "package main\nmain :: proc() {}",
                          "r/x_test.odin": "package main\n" + import_c + '@(private="file") '+max_print+
                          "@(require) m := max(1)"}, ["shadowed"], []),
        ("dormant-package", {"r/main.odin": "package main\nmain :: proc() {}",
                             "r/x_test.odin": 'package main\nimport "../dep"',
                             "dep/a.odin": "package dep\n@(require) m := max(1)",
                             "dep/b.odin": "package dep\n" + import_c + max_print}, ["shadowed"], []),
        ("when", {"r/main.odin": "package main\n" + import_c + f"when true {{ {max_print} }}\nmain :: proc() {{}}",
                  "r/x_test.odin": "package main\n@(require) m := max(1)"}, ["shadowed"], []),
    ]:
        project = directory / name
        edit(project, sources)
        argv = [odin, "build", "r", "-o:none", "-out:runner"]
        command(argv, project, None, directory)
        result = command([project / "runner"], project, None, directory)
        require(all(word in result.stdout for word in expected) and all(word not in result.stdout for word in missing),
                shown(result))
        if name == "startup":
            edit(project, {"dep/bad_test.odin": 'package dep\nbad: int = "wrong_type"\n'})
            result = command(argv, project, None, directory, expected=1)
            require("bad_test.odin" in result.stderr and "wrong_type" in result.stderr, shown(result))

    lean_source = 'def main : IO Unit := IO.FS.writeFile "effect" "ran"\n'
    project = directory / "lean"
    edit(project, {"Main.lean": lean_source})
    command([lean, "-o", "Main.olean", "Main.lean"], project, None, directory)
    require(not (project / "effect").exists(), "Lean executed main while only compiling")
    edit(project, {"Main.lean": lean_source + "#eval main\n"})
    command([lean, "-o", "Main.olean", "Main.lean"], project, None, directory)
    require((project / "effect").read_text() == "ran", "Lean #eval did not execute main")


SCOPE_CASES = (
    ("local", "ev := 1; assert(ev == 1)", False),
    ("multi", "ev, second := 1, 2; assert(ev+second == 3)", False),
    ("parameter", "f := proc(ev: int) { assert(ev == 1) }; f(1)", False),
    ("loop", "for ev in 0..<2 { assert(ev < 2) }", False),
    ("field", "S :: struct {ev: int}; s := S{1}; assert(s.ev == 1)", False),
    ("direct", "_ = ev(1)", True),
    ("initializer", "ev := ev(1); _ = ev", True),
    ("multiline", "ev := 1 +\n ev(1); _ = ev", True),
    ("before", "_ = ev(1); ev := 1; _ = ev", True),
    ("after", "{ ev := 1; _ = ev }; _ = ev(1)", True),
    ("if", "if ev := 1; ev == 1 {}; _ = ev(1)", True),
    ("nested-local", "ev := 1; f := proc() { _ = ev(1) }; _ = ev; f()", True),
    ("nested-param", "f := proc(ev: int) { g := proc() { _ = ev(1) }; g(); _ = ev }; f(1)", True),
    ("nested-loop", "for ev in 0..<1 { f := proc() { _ = ev(1) }; f(); _ = ev }", True),
    ("after-nested", "ev := 1; f := proc() {}; f(); assert(ev == 1)", False),
    ("own-param", "ev := 1; f := proc(ev: int) { assert(ev == 2) }; f(2); assert(ev == 1)", False),
    ("next-case", "switch 1 { case 1: ev := 2; _ = ev; case 2: _ = ev(1) }", True),
    ("case-expression", "switch 1 { case 1: ev := 2; _ = ev; case ev(2): }", True),
    ("type-next-case", "x: any = 1; switch v in x { case int: ev := 2; _ = ev; case i32: _ = ev(1); case: }; _ = x", True),
    ("after-switch", "switch 1 { case 1: ev := 2; _ = ev }; _ = ev(1)", True),
    ("before-switch", "ev := 2; switch 2 { case 1: break; case 2: assert(ev == 2) }", False),
    ("nested-switch", "switch 1 { case 1: ev := 2; switch 2 { case 2: break }; assert(ev == 2) }", False),
    ("for-do", "for ev in 0..<2 do _ = ev; _ = ev(1)", True),
    ("proc-param-type", "f := proc(cb: proc(ev: int)) { _ = ev(1); _ = cb }; _ = f", True),
    ("proc-result-type", "f := proc() -> proc(ev: int) { _ = ev(1); return nil }; _ = f", True),
    ("array-proc", "f := []proc(ev: int) -> int{ev}; _ = f", True),
)


def scope_cases(binary, directory, odin, compiler=True, selected=None):
    directory.mkdir()
    test = "package dep\nev :: proc(n: int) -> int {return n}\n"
    entries = [
        (name, SOURCE | {"dep/dep.odin": f"package dep\nvalue :: proc() {{ {body} }}",
                        "dep/dep_test.odin": test,
                        "r/main.odin": REPLAY.replace("{}", "{dep.value()}")},
         blocks, "ev")
        for name, body, blocks in SCOPE_CASES
    ]
    entries.extend((
        ("other-alias", SOURCE | {"r/main.odin": REPLAY.replace("main ::", 'import unrelated "../other"\nmain ::').replace("{}", "{_ = unrelated.Trace; _ = dep.N}"),
                                  "other/other.odin": "package other\nTrace :: 3",
                                  "dep/dep_test.odin": "package dep\nTrace :: 1"}, False, "Trace"),
        ("same-alias", SOURCE | {"r/main.odin": REPLAY.replace('import "../dep"', 'import alias "../dep"').replace("{}", "{_ = alias.Trace}"),
                                 "dep/dep_test.odin": "package dep\nTrace :: 1"}, True, "Trace"),
        ("type-case-expression", SOURCE | {"dep/dep.odin": "package dep\nvalue :: proc() { x: any = 1; switch v in x { case int: ev := 2; _ = ev; case ev: break; case: }; _ = x }",
                                           "dep/dep_test.odin": "package dep\nev :: i32",
                                           "r/main.odin": REPLAY.replace("{}", "{dep.value()}")}, True, "ev"),
    ))
    for name, sources, blocks, word in entries:
        if selected is not None and name != selected:
            continue
        project = directory / name
        app = sources["r/main.odin"].replace("main :: proc() {", "main :: proc() { _ = q.Token;")
        edit(project, sources | {"r/main.odin": app, "quint-odin/q.odin": "package quint_odin\nToken :: 1\n"})
        if compiler:
            command([odin, "check", "r", "-vet"], project, None, directory)
        probe_run(binary, directory, project, ["odin", "r"], [f"declares {word}"] if blocks else [])
        if compiler:
            def native(suffix):
                target = project / f"runner-{suffix}"
                command([odin, "build", "r", "-vet", "-o:none", f"-out:{target}"], project, None, directory)
                return command([target], project, None, directory).stdout

            with_test = native("present") if not blocks else ""
            (project / "dep/dep_test.odin").unlink()
            removed = command([odin, "check", "r", "-vet"], project, None, directory, 1 if blocks else 0)
            if blocks:
                require(word in removed.stderr, shown(removed))
            else:
                require(with_test == native("absent"), f"{name}: removing the test file changed the program")
        print(f"{name}: {'blocked' if blocks else 'reusable'}", flush=True)


def scope_reuse(directory):
    lab = seed(directory)
    edit(lab.project, {"dep/dep.odin": DEP + "f :: proc() {ev := 1; _ = ev}",
                       "dep/dep_test.odin": "package dep\nev :: 3",
                       "r/main.odin": REPLAY.replace("{}", "{dep.f()}")})
    success(lab, ALL)
    edit(lab.project, {"dep/dep_test.odin": "package dep\nev :: 4"})
    success(lab, BOTH)
    edit(lab.project, {"dep/dep.odin": DEP + "f :: proc() {ev := 2; _ = ev}"})
    success(lab, BUILD_REPLAYS)


def replay_advice(directory):
    lab = seed(directory)
    path = 'quoted"replay'
    (lab.project / "r").rename(lab.project / path)
    source = REPLAY.replace("package main", 'package main\nimport "core:sys/posix"')
    edit(lab.project, {f"{path}/main.odin": source})
    flags = ["-define:LIMIT=4"]
    lab.config(lambda cfg: cfg["replays"].update({path: cfg["replays"].pop("r") | {"flags": flags}}))
    def snippet(result):
        lines = [line.strip() for line in result.stdout.splitlines() if line.strip().startswith('{"version"')]
        require(len(lines) == 1, shown(result))
        return json.loads(lines[0])

    config = snippet(lab.run("--list"))
    require(config == snippet(lab.run()), "run and list produced different input hints")
    require(config["replays"][path] == {"models": ["specs/m.qnt"], "flags": flags, "inputs": []}, str(config))
    edit(lab.project, {"raven.json": json.dumps(config)})
    lab.run()
    require(f"would reuse  replay {path}" in lab.run("--list").stdout, "pasted declaration did not permit reuse")
    edit(lab.project, {"fixture.txt": "first"})
    lab.config(lambda cfg: cfg["replays"][path].update(inputs=["fixture.txt"]))
    lab.run()
    edit(lab.project, {"fixture.txt": "second"})
    result = lab.run()
    require(f"ok      replay {path}" in result.stdout, shown(result))


def system_bindings(directory, probe):
    lab = Lab(directory)
    lean, binding = "proofs/Verified.lean", "lean-odin/lean.odin"
    source = "import Extra\n" + (ROOT / lean).read_text()
    edit(lab.project, {lean: source, binding: (ROOT / binding).read_text(),
                       "proofs/Extra.lean": "def extra : Nat := 1\n"})
    # The compiled and strict input probes exercise the exact selection made for
    # bindings and vectors, respectively.
    probe_run(probe, directory, lab.project, ["lean", "proofs", lean])
    probe_run(probe, directory, lab.project, ["lean", "proofs", lean, "strict"], ["Lean uses System"])
    env = {"RAVEN_TOOL_LEAN": real_tool("lean")}
    label = f"bindings {binding}"
    def verify(pattern, code=0):
        result = lab.run(binding, env=env, code=code)
        require(pattern in result.stdout, shown(result))
        return result

    verify(f"ok      {label}")
    verify(f"reused  {label}")
    for path in (lean, "proofs/Extra.lean"):
        text = (lab.project / path).read_text()
        edit(lab.project, {path: text + "\n-- changed\n"})
        verify(f"ok      {label}")
        verify(f"reused  {label}")
    original = (lab.project / binding).read_text()
    edit(lab.project, {binding: original + "\n// changed\n"})
    result = lab.run(binding, env=env, code=None)
    require(f"reused  {label}" not in result.stdout and label in result.stdout, shown(result))
    edit(lab.project, {binding: original, lean: source + "\n#eval 1\n"})
    listed = lab.run("--list", binding, env=env)
    require("runs #eval" in listed.stdout and "cannot be reused" in listed.stdout, shown(listed))


def strict_vectors(directory, binary=None):
    lab = Lab(directory, binary) if binary else Lab(directory)
    model = "proofs/extracted/GateController.lean"
    shutil.copytree(ROOT / "examples/gate_controller", lab.project / "examples/gate_controller")
    source = (ROOT / model).read_text()
    edit(lab.project, {model: source + "\ndef bits := System.Platform.numBits\n"})
    result = lab.run("--list", model, env={"RAVEN_TOOL_LEAN": real_tool("lean")})
    row = next((line for line in result.stdout.splitlines() if f"would run    vectors {model}:" in line), "")
    require("cannot be reused" in row and "Lean uses System" in row, shown(result))


SCOPE_MUTATIONS = {
    "N-bind-early": ("initializer", (
        ("formal/program_scope.odin", "scope_names(s, first, colon-1, after) or_return",
         "scope_names(s, first, colon-1, after - (after - i)) or_return"),)),
    "N-forget-block": ("after", (
        ("formal/program_scope.odin", "defer resize(&s.bindings, base)",
         "defer if !statements {resize(&s.bindings, base)}"),
        ("formal/program_scope.odin", "resize(&s.bindings, inside)\n\t\t\ti = end_group",
         "if !scoped {resize(&s.bindings, inside)}\n\t\t\ti = end_group"),)),
    "N-capture": ("nested-local", (
        ("formal/program_scope.odin", "if proc_body.isolated {\n\t\t\t\tinherited = inside",
         "if proc_body.isolated {"),)),
    "N-leak-case": ("next-case", (
        ("formal/program_scope.odin", 'if statements && is_word(t, "case") {\n\t\t\tresize(&s.bindings, base)',
         'if statements && is_word(t, "case") {'),)),
    "N-drop-selected": ("same-alias", (
        ("formal/program.odin", "copy(result.selected, selected[:])", "_ = result.selected"),)),
    "N-compile-vectors": ("vectors", (
        ("cli/verify_reuse.odin", "if part.lean {lean_part_inputs(state, &c, dirname(part.path), part.path)}",
         "if part.lean {lean_part_inputs(state, &c, dirname(part.path), part.path, compiled_only = true)}"),)),
}


def scope_mutant(directory, name, odin):
    fixture, edits = SCOPE_MUTATIONS[name]
    directory.mkdir()
    packages = ("formal", "reuse", "tests/reuse_inputs/probe")
    if fixture == "vectors":
        packages = ("formal", "reuse", "cli", "support", "ir", "lean-odin", "quint-odin", "tests/parity_native/spec")
    tree = mutation_tree(directory, "source", packages)
    for file, old, new in edits:
        replace(tree / file, old, new)
    if fixture == "vectors":
        binary = directory / "raven"
        command([odin, "check", "cli", "-vet"], tree, None, directory)
        command([odin, "build", "cli", "-vet", "-o:none", f"-out:{binary}"], tree, None, directory)
        try:
            strict_vectors(directory / "case", binary)
        except Failed as error:
            require("would run    vectors proofs/extracted/GateController.lean: no stored pass" in str(error), str(error))
        else:
            raise AssertionError(f"{name} survived")
    else:
        probe = build_probe(odin, tree, directory, "probe")
        try:
            scope_cases(probe, directory / "case", odin, compiler=False, selected=fixture)
        except Failed as error:
            require("known " in str(error) and "reason" in str(error), str(error))
        else:
            raise AssertionError(f"{name} survived")
    print(f"{name}: rejected by {fixture}", flush=True)


MUTATIONS = {
    "M1": ("reuse/odin_walk.odin", "odin_source(c, test, next, &walk, 0)", "continue"),
    "M2": ("formal/program.odin", '{"test", "private", "require_results"', '{"test", "init", "private", "require_results"'),
    "M3": ("reuse/odin_walk.odin", "test_info := odin_program(c, test)", "if dir != formal.path_dir(test) {continue}\n\t\t\ttest_info := odin_program(c, test)"),
    "M4": ("reuse/odin_walk.odin", "if walk.program && walk.dormant && walk.use.runtime", "dormant := walk.dormant && formal.is_test_file(operand)\n\t\tif walk.program && dormant && walk.use.runtime"),
    "M5": ("formal/scan.odin", ''' && text[i] != '{' ''', " "),
    "M6": ("reuse/capture.odin", 'c.lean_effect != "" && c.lean_runs != ""', 'c.lean_effect != "" && false'),
    "M7": ("reuse/odin_walk.odin", "([2][]string{walk.tests[:], walk.rest[:]})", "([1][]string{walk.tests[:]})"),
    "M8": ("formal/program.odin", "contains(all_names[:], prev.text)", "contains(names[:], prev.text)"),
    "M9": ("formal/program.odin", "&& nested_declarations && depth > 0", "&& nested_declarations && depth > 0 && false"),
}


def build_probe(odin, root, logs, name):
    probe = logs / name
    package = "tests/reuse_inputs/probe"
    command([odin, "check", package, "-vet"], root, None, logs)
    command([odin, "build", package, "-vet", "-o:none", f"-out:{probe}"], root, None, logs)
    return probe


def mutant(directory, name, odin, probe):
    directory.mkdir()
    path, old, new = MUTATIONS[name]
    tree = mutation_tree(directory, "source", ("formal", "reuse", "tests/reuse_inputs/probe"))
    replace(tree / path, old, new)
    changed = build_probe(odin, tree, directory, "changed")
    project = directory / "project"
    edit(project, SOURCE | {"quint-odin/q.odin": "package quint_odin\n"})
    args = ["odin", "r"]
    if name == "M1":
        before = probe_run(probe, directory, project, args)
        before_mutant = probe_run(changed, directory, project, args)
        edit(project, {"dep/dep_test.odin": DORMANT + "// edit"})
        require(probe_run(probe, directory, project, args) != before, "T2 baseline key did not change")
        require(probe_run(changed, directory, project, args) == before_mutant, "M1 changed the key")
    elif name == "M4":
        probe_run(probe, directory, project, args)
        probe_run(changed, directory, project, args, ["only/only.odin uses core:os"])
    else:
        reason = ""
        if name == "M2":
            edit(project, {"dep/dep_test.odin": DORMANT + "@(init) start :: proc() {}"})
            reason = "dep/dep_test.odin uses @(init)"
        elif name == "M3":
            edit(project, {"dep/dep_test.odin": DORMANT + "helper :: proc() {}",
                           "r/main.odin": REPLAY.replace("{}", "{dep.helper()}")})
            reason = "dep/dep_test.odin declares helper, which r/main.odin names"
        elif name in ("M5", "M6"):
            args = ["lean", ".", "Main.lean"]
            edit(project, {"Main.lean": Y2 if name == "M5" else Y3, "Child.lean": "#eval 1"})
            reason = "Lean uses include_str" if name == "M5" else "Child.lean runs #eval"
        elif name == "M7":
            edit(project, {"only/a.odin": "package only\nm := max(1)", "only/b.odin": "package only\n" + MAX})
            reason = "only/a.odin uses a global initialiser for m"
        elif name == "M8":
            edit(project, {"dep/dep_test.odin": DORMANT + "m := max(1)\n" + '@(private="file") ' + MAX})
            reason = "dep/dep_test.odin uses a global initialiser for m"
        elif name == "M9":
            edit(project, {"dep/dep.odin": DEP + f"when true {{ {MAX} }}",
                           "dep/dep_test.odin": DORMANT + "m := max(1)"})
            reason = "dep/dep_test.odin uses a global initialiser for m"
        probe_run(probe, directory, project, args, [reason])
        probe_run(changed, directory, project, args)
    print(f"{name}: expected mutation detected", flush=True)


def real_environment(directory):
    directory.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("RAVEN_", "LEAN_"))}
    env["RAVEN_BUILD_ROOT"] = str(directory / "builds")
    write(directory / "Q.lean", "theorem q : 340282366920938463463374607431768211456 + 1 = "
          "340282366920938463463374607431768211457 := by decide\n")
    write(directory / "raven.json", '{"version":1}')
    args = [RAVEN, "verify"]
    label = {"proof Q.lean"}
    expect(command(args, directory, env, directory), label, set())
    expect(command(args, directory, dict(env, NODE_OPTIONS="--no-warnings", SDKROOT="/nope", LANG="ja_JP.UTF-8"),
                   directory), set(), label)
    result = command(args, directory, dict(env, LEAN_NAT_MAX_SIZE="1"), directory, 1)
    expect(result, set(), set(), label)
    require(any("kernel refused" in path.read_text() for path in directory.glob("builds/**/log.txt")), shown(result))
    expect(command(args, directory, env, directory), set(), label)


def baseline(directory, binary):
    lab = seed(directory, binary)
    edit(lab.project, {"proofs/L.lean": COMPILED, "proofs/P.lean": IMPORT})
    expect(lab.run(), ALL, set())
    result = lab.run()
    expect(result, BOTH | LEAN_PAIR, ALL-(BOTH | LEAN_PAIR))
    require("uses core:testing" in result.stdout and "string interpolation" in result.stdout, shown(result))
    print("Base fails T1 and L2 with the expected reasons", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mutants", nargs="*")
    parser.add_argument("--scope-only", action="store_true")
    parser.add_argument("--base-binary", type=lambda value: Path(value).resolve())
    args = parser.parse_args()
    parent = ROOT / ".raven"
    directory = Path(tempfile.mkdtemp(prefix="reuse-inputs.", dir=parent)).resolve()
    print(f"Reuse-input verification logs: {directory}", flush=True)
    if args.base_binary:
        baseline(directory / "base", args.base_binary)
        return
    odin = real_tool("odin")
    require(odin, "Odin must be available")
    probe = build_probe(odin, ROOT, directory, "probe")
    if args.scope_only:
        scope_cases(probe, directory / "scopes", odin)
        return
    work = [
        (reuse_across_builds, (directory / "identity-reuse", odin)),
        (source_edits, (directory / "identity-edits", odin)),
        (integration, (directory / "verify",)),
        (real_environment, (directory / "real-environment",)),
        (odin_cases, (probe, directory / "odin")),
        (lean_cases, (probe, directory / "lean")),
        (tools_witness, (directory / "witness",)),
        (scope_cases, (probe, directory / "scopes", odin)),
        (scope_reuse, (directory / "scope-reuse",)),
        (replay_advice, (directory / "replay-advice",)),
        (system_bindings, (directory / "system-bindings", probe)),
        (strict_vectors, (directory / "strict-vectors",)),
    ]
    def exercise(specs):
        with ThreadPoolExecutor(max_workers=3) as pool:
            pending = [pool.submit(fn, *params) for fn, params in specs]
            errors = [error for result in pending if (error := result.exception()) is not None]
        if errors:
            raise ExceptionGroup("Reuse input checks failed", errors)

    def source_controls(names):
        exercise([(mutant, (directory / name, name, odin, probe)) if name in MUTATIONS else
                  (scope_mutant, (directory / name, name, odin)) for name in names])

    names = [*MUTATIONS, *SCOPE_MUTATIONS]
    if args.mutants:
        require(set(args.mutants) <= set(names), "unknown reuse-input mutation")
        source_controls(args.mutants)
    else:
        exercise(work)
        anchors = [Anchor(name, path, old) for name, (path, old, _) in MUTATIONS.items()]
        anchors += [Anchor(name, path, old) for name, (_, edits) in SCOPE_MUTATIONS.items()
                    for path, old, _ in edits]
        gate("test:reuse-inputs", len(work), anchors, lambda: source_controls(names), root=ROOT)
    print("Reuse input checks passed", flush=True)


if __name__ == "__main__":
    main()
