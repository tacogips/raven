#+test
package formal

import "core:mem/virtual"
import "core:testing"

@(test)
one_owner_flags :: proc(t: ^testing.T) {
	program := Test_Program{flags = {"-vet", "-o:none", "-define:MODE=1"}}
	testing.expect(t, test_program_takes(program, {"-define:MODE=1", "-o:none"}))
	testing.expect(t, test_program_takes(program, {"-o:none", "-vet-packages:pa", "-define:MODE=1", "-thread-count:4", "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_LOG_LEVEL=info"}))
	rows := [][]string{
		{"-define:MODE=1"},
		{"-o:none", "-define:MODE=2"},
		{"-o:none", "-define:MODE=1", "-file"},
		{"-o:none", "-define:MODE=1", "-all-packages"},
		{"-o:none", "-define:MODE=1", "-vet-unused"},
		{"-o:none", "-define:MODE=1", "-define:MODE=2"},
	}
	for flags in rows {testing.expect(t, !test_program_takes(program, flags))}
	testing.expect(t, !test_program_takes({flags = {"-debug"}}, {"-debug", "-define:ODIN_TEST_LOG_LEVEL=info"}))
	for flag in ([]string{"-define:ODIN_TEST_NAMES=abc", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_RANDOM_SEED=7"}) {
		testing.expect(t, !test_program_flag_allowed(flag))
	}
	for row in ([]struct {args: []string, ok, selected: bool}{
		{nil, true, false}, {{"-threads:1"}, true, false}, {{"-tests:pa.one,pa.two"}, true, true},
		{{"-tests:pa.*"}, true, true}, {{"-tests:one"}, false, true}, {{"-tests:pb.one"}, false, true},
		{{"-help"}, false, false}, {{"-tests:pa.one,"}, false, true},
	}) {
		ok, selected := test_selection("pa", row.args)
		testing.expect(t, ok == row.ok && selected == row.selected)
	}
}

@(test)
one_owner_packages :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	sources := []Source{
		{path = "odin/pb/t.odin", text = "package pb\n@test\nf :: proc() {}"},
		{path = "odin/pa/t.odin", text = "package pa\n@( test )\nf :: proc() {}"},
		{path = "odin/main1/t.odin", text = "package main\n@(test)"},
		{path = "odin/main2/t.odin", text = "package main\n@(test)"},
		{path = "odin/same1/t.odin", text = "package same\n@(test)"},
		{path = "odin/same2/t.odin", text = "package same\n@(test)"},
		{path = "odin/no/t.odin", text = "package no\n// @(test)\n\"@test\"\n/* @(test) */"},
		{path = "odins/out/t.odin", text = "package out\n@(test)"},
	}
	program := Test_Program{name = "inline", main = "odin/main2"}
	config := Tests_Config{set = true, roots = {"odin"}, programs = {program}, apart = {{"odin/same2", "duplicate"}}}
	packages, problems, err := test_packages(sources, config, a)
	testing.expect(t, err == nil && len(problems) == 0 && len(packages) == 6)
	code, source_err := test_program_source(program, packages, config, a)
	testing.expect_value(t, source_err, nil)
	testing.expect_value(t, code, `package raven_shared_tests
@(require) import p1 "raven_tests:odin/main2"
@(require) import p2 "raven_tests:odin/pa"
@(require) import p3 "raven_tests:odin/pb"
@(require) import p4 "raven_tests:odin/same1"
`)
	config.apart = {{"odin/no", "stale"}}
	_, invalid, invalid_err := test_packages(sources, config, a)
	testing.expect(t, invalid_err == nil && len(invalid) == 2)
}

@(test)
one_owner_places :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	D :: "def check():\n    lean = subprocess.check_output([\"mise\", \"which\", \"lean\"], text=True).strip()\n"
	INV :: "    def invoke(log, *cmd):\n        return subprocess.run(cmd)\n"
	A :: "    audit(invoke(log, lean, report))\n"
	B :: "    compare(\"Lean\", invoke(log, lean, \"--run\", SRC / \"Vectors.lean\"))\n"
	T :: "[tasks.\"t\"]\nrun = \"\"\"\n"
	L :: "tool=$(mise which lean)\n"
	O :: "RAVEN_TOOL_LEAN=\"$tool\" bin/raven lean olean a/P.lean\n"
	G :: "LEAN_PATH=\"$w\" \"$tool\" -DwarningAsError=true --run \"$p/V.lean\" >\"$w/out\"\n"
	rows := []struct {path, source: string, count: int}{
		{"a.py", D+INV+A+B, 2}, {"a.py", D+INV+A, 1}, {"a.py", D+INV+B, 1},
		{"a.py", D+INV+A+A+B, 3}, {"a.py", D+INV+A+B+B, 3}, {"a.py", D+INV, 0},
		{"a.py", D+"    compare(\"lean\", [lean, driver])\n", 1},
		{"a.py", D+"    compare(\"lean\", rows)\n", 0},
		{"a.py", D+"    run(lean, eval_file, label=name)\n", 1},
		{"a.py", D+"    subprocess.run([str(lean), str(probe)])\n", 1},
		{"a.py", D+"    subprocess.run([\"mise\", \"exec\", \"--\", lean, probe])\n", 1},
		{"a.py", "run(\"lean\", proof)\n", 1},
		{"a.py", "re.search(rx, lean, re.M)\n", 0},
		{"a.py", D+"    run(lean, env=env)\n", 0},
		{"a.py", D+INV+"    def run(lean, *rest):\n        pass\n", 0},
		{"a.py", D+"    lean = text\n    invoke(log, lean, x)\n"+INV, 1},
		{"a.py", "tool = shutil.which(\"lean\")\n"+D+INV+"    invoke(log, tool, x)\n", 1},
		{"a.py", "tool = shutil.which(\"odin\")\n"+D+INV+"    invoke(log, tool, x)\n", 0},
		{"a.py", D+"    run([x, \"-B\"], c.log(\"lean\"), c.env)\n", 0},
		{"a.py", "class Harness:\n    def check(self):\n        run([c.lean, \"--run\", proof])\n", 1},
		{"a.py", D+"    run(tool(\"lean\"), audit, env=env)\n", 1},
		{"a.py", D+"    argv = [env[\"RAVEN_TOOL_LEAN\"], \"-D\", f]\n    run(\"x\", argv, T, env)\n", 1},
		{"a.py", D+"    def show(a, b, c):\n        pass\n    show(log, lean, x)\n", 0},
		{"a.py", D+INV+"    invoke(log, lean, \"--version\")\n", 0},
		{"a.py", "def f():\n    tool = run([\"mise\", \"which\", \"lean\"]).strip()\n    run([tool, \"--run\", x])\n", 1},
		{"a.py", "def f():\n    tool = shutil.which(\"lean\")\n\ndef g(tool):\n    run([tool, \"--run\", x])\n", 0},
		{"a.py", "run([shutil.which(\"lean\"), \"--run\", x])\n", 1},
		{"a.py", "run([tools[\"lean\"], \"--version\"])\n", 0},
		{"a.py", "which(\"quint\")\n# quint check\n\"\"\"quint run\"\"\"\nquint\ncheck\n", 0},
		{"a.py", "def f():\n    \"\"\"docs\n\"\"\"\n    run([\"quint\", \"run\"])\n", 1},
		{"mise.toml", T+L+O+G, 2}, {"mise.toml", T+L+O, 1},
		{"mise.toml", T+L+O+G+G, 3},
		{"mise.toml", T+L+"tool=$(mise which odin)\n"+G, 0},
		{"mise.toml", T+L+"\"$tool\" --version\n", 0},
		{"mise.toml", T+L+"echo \"$tool\"\n", 0},
		{"mise.toml", T+L+"\"\"\"\n[tasks.\"u\"]\nrun = \"\"\"\n"+G, 0},
		{"mise.toml", T+"\"$RAVEN_TOOL_LEAN\" --run a.lean\n", 1},
		{"mise.toml", T+"export PATH=\"$(dirname \"$RAVEN_TOOL_LEAN\"):$PATH\"\n", 0},
		{"run.sh", "quint --version\nraven verify m.qnt\nraven quint check m.qnt\nquint typecheck m.qnt\nquint check-codegen m.qnt\n./tools/w.py\napalache-mc\njava tlc2.TLC\nlake env lean foo.lean\n", 8},
	}
	for row in rows {
		places, err := scan_places(row.path, row.source, {"tools/w.py"}, a)
		testing.expectf(t, err == nil && len(places) == row.count, "wanted %d, got %d in %q", row.count, len(places), row.source)
		if row.source[:min(13, len(row.source))] == "class Harness" && len(places) == 1 {
			testing.expect_value(t, places[0].key, "a.py::Harness")
		}
		if row.source == D+INV+A+B && len(places) == 2 {
			testing.expect_value(t, places[0].key, "a.py::check")
			testing.expect_value(t, places[0].line, 5)
			testing.expect_value(t, places[1].line, 6)
		}
	}
	found := []Place{{key = "a.py::f"}, {key = "a.py::g"}, {key = "b.py::f"}}
	declared := []Declared_Place{{key = "a.py", count = 1}, {key = "a.py::f", count = 2}, {key = "z.py", count = 1}}
	result, err := compare_places(found, declared, a)
	testing.expect(t, err == nil && len(result) == 4)
	if len(result) == 4 {
		testing.expect_value(t, result[0].state, .Declared)
		testing.expect_value(t, result[1].state, .Changed)
		testing.expect_value(t, result[2].state, .New)
		testing.expect_value(t, result[3].state, .Stale)
	}
}

@(test)
one_owner_coverage :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	parts := []Part{
		{kind = .Model, path = "m.qnt", simulate = true, traces = true, config = complete({samples = 2000, steps = 59, traces = 11})},
		{kind = .Model, path = "m.qnt", simulate = true, config = complete({samples = 999, steps = 100, seed = 7})},
		{kind = .Replay, path = "replay", source = "m.qnt", after = {0}},
		{kind = .Model, path = "quiet.qnt", config = complete({})},
	}
	for row in ([]struct {need: Requirement, ok: bool}{
		{{path = "m.qnt", samples = 1000, steps = 60}, false},
		{{path = "m.qnt", samples = 1000, steps = 59, seeds = {0}, replay = "replay", traces = 11}, true},
		{{path = "m.qnt", samples = 999, steps = 60, seeds = {7}}, true},
		{{path = "m.qnt", samples = 1000, steps = 100, seeds = {7}}, false},
		{{path = "m.qnt", samples = 999, steps = 60, seeds = {7}, replay = "replay"}, false},
		{{path = "quiet.qnt"}, true},
		{{path = "quiet.qnt", steps = 1}, false},
		{{path = "quiet.qnt", seeds = {12345}}, false},
		{{path = "quiet.qnt", traces = 1}, false},
	}) {
		_, problem, err := covered({parts = parts}, "", row.need, a)
		testing.expectf(t, err == nil && (problem == "") == row.ok, "coverage %v: %s", row.need, problem)
	}
	head :: "module m { val w_late: bool = not(w.late)\n action A = all{x'=1}\n run r = "
	for row in ([]struct {body: string, ok: bool}{
		{"init.then(A).expect(w.late and safe)", true}, {"init.expect(not(w_late) and safe)", true},
		{"init.expect(safe and not( w_late ))", true}, {"init.expect(w.late).then(A)", true},
		{"init.expect(not(w.late))", false}, {"init.expect(not(not(w.late)))", false},
		{"init.expect(w_late)", false}, {"init.expect(w.late == false)", false},
		{"init.expect(safe or w.late)", false}, {"init.expect(safe implies safe and w.late)", false},
		{"init.expect(safe).then(A.expect(w.late))", false}, {"init.expect(w.late).fail()", false},
		{"init.expect(w.later)", false}, {"init.expect(x.w.late)", false}, {"init // .expect(w.late)\n", false},
		{"any { init.expect(w.late), A }", false}, {"if (x) init.expect(w.late) else A", false},
		{"init.expect(and(safe, w.late))", false},
	}) {
		text := cat(a, head, row.body, "\n run other = init.expect(w.late) }") or_else ""
		ok, err := asserts(text, "m", "r", "w_late", a)
		testing.expectf(t, err == nil && ok == row.ok, "witness %q: wanted %v, got %v", row.body, row.ok, ok)
	}
}
