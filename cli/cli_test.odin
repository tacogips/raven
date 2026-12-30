package main

import irargs "../ir/args"

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:testing"

@(test)
test_alias_dispatch :: proc(t: ^testing.T) {
	tool, ok := alias_tool("raven-ir")
	testing.expect(t, ok && tool == "ir")
	tool, ok = alias_tool("raven-lean.exe")
	testing.expect(t, ok && tool == "lean")
	tool, ok = alias_tool("raven-quint")
	testing.expect(t, ok && tool == "quint")
	_, ok = alias_tool("raven")
	testing.expect(t, !ok)
	_, ok = alias_tool("raven-ir-extra")
	testing.expect(t, !ok)
}

@(test)
test_basename_dirname :: proc(t: ^testing.T) {
	testing.expect_value(t, basename("a/b/c"), "c")
	testing.expect_value(t, basename("a/b/c/"), "c")
	testing.expect_value(t, basename("c"), "c")
	testing.expect_value(t, basename("my pkg/dir x"), "dir x")
	testing.expect_value(t, dirname("a/b/c"), "a/b")
	testing.expect_value(t, dirname("c"), ".")
	testing.expect_value(t, dirname("/c"), "/")
}

@(test)
test_split_flags :: proc(t: ^testing.T) {
	got := split_flags(`-collection:a=/x  "-collection:b=/with space"  'q r'`)
	testing.expect_value(t, len(got), 3)
	if len(got) == 3 {
		testing.expect_value(t, got[0], "-collection:a=/x")
		testing.expect_value(t, got[1], "-collection:b=/with space")
		testing.expect_value(t, got[2], "q r")
	}
	testing.expect_value(t, len(split_flags("   ")), 0)
	testing.expect_value(t, len(split_flags("")), 0)
}

@(test)
test_positive_int :: proc(t: ^testing.T) {
	testing.expect(t, is_positive_int("1"))
	testing.expect(t, is_positive_int("120"))
	testing.expect(t, !is_positive_int("0"))
	testing.expect(t, !is_positive_int("01"))
	testing.expect(t, !is_positive_int(""))
	testing.expect(t, !is_positive_int("-3"))
	testing.expect(t, !is_positive_int("1x"))
}

test_ir_operands :: proc(cmd: string, argv: []string) -> []string {
 parsed, diagnostic := irargs.parse(cmd, argv)
 if diagnostic != "" {return nil}
 return ir_check_operands(cmd, parsed)
}

@(test)
test_ir_check_operands :: proc(t: ^testing.T) {
	// Option values and options are not sources; the trailing operand of check-quint is not.
	got := test_ir_operands("extract-quint", {"--checked", "--module", "M", "pkg a", "-o", "out file.qnt"})
	testing.expect_value(t, len(got), 1)
	if len(got) == 1 {testing.expect_value(t, got[0], "pkg a")}

	got = test_ir_operands("check-quint", {"--fragment=advanced", "--quint-bound", "sum=8", "pkg", "spec.qnt", "--checked"})
	testing.expect_value(t, len(got), 1)
	if len(got) == 1 {testing.expect_value(t, got[0], "pkg")}

	got = test_ir_operands("check-lean", {"a", "out.lean"})
	testing.expect_value(t, len(got), 1)

	got = test_ir_operands("check", {"a", "b", "c.odin"})
	testing.expect_value(t, len(got), 3)

	got = test_ir_operands("lean-vectors", {"--import", "Mod", "--seed", "3", "--count", "9", "--native", "native out", "--native-import", "raven:packages/foo", "pkg", "-o", "x"})
	testing.expect_value(t, len(got), 1)
}

@(test)
test_ir_commands :: proc(t: ^testing.T) {
	for c in ([]string{"check", "dump", "obligations", "bounds", "extract-quint", "check-quint", "quint-vectors", "extract-lean", "check-lean", "lean-vectors"}) {
		testing.expect(t, ir_is_command(c), c)
	}
	testing.expect(t, !ir_is_command("bogus"))
	testing.expect(t, !ir_is_command("build-worker"))
}

@(test)
test_parse_import :: proc(t: ^testing.T) {
	m, ok := parse_import("import proofs.extracted.GateController")
	testing.expect(t, ok && m == "proofs.extracted.GateController")
	m, ok = parse_import("import\tStd.Data -- note")
	testing.expect(t, ok && m == "Std.Data")
	_, ok = parse_import("importFoo")
	testing.expect(t, !ok)
	// Lean accepts leading blanks; an unrecognised line used to leave a stale .olean in use (F6)
	m, ok = parse_import(" import proofs.extracted.GateController")
	testing.expect(t, ok && m == "proofs.extracted.GateController")
	m, ok = parse_import("\timport  Foo.Bar")
	testing.expect(t, ok && m == "Foo.Bar")
	m, ok = parse_import("public import all Foo")
	testing.expect(t, ok && m == "Foo")
	_, ok = parse_import("import ")
	testing.expect(t, !ok)
	_, ok = parse_import("-- import Foo")
	testing.expect(t, !ok)
}

@(test)
test_valid_module_path :: proc(t: ^testing.T) {
	testing.expect(t, valid_module_path("proofs/Verified"))
	testing.expect(t, valid_module_path(".raven/Gen/X1"))
	testing.expect(t, !valid_module_path("1abc"))
	testing.expect(t, !valid_module_path("a//b"))
	testing.expect(t, !valid_module_path("a/"))
	testing.expect(t, !valid_module_path("a b/c"))
	testing.expect(t, !valid_module_path("a-b"))
	testing.expect(t, !valid_module_path("../x"))
	testing.expect(t, !valid_module_path(""))
}

@(test)
test_tool_env_name :: proc(t: ^testing.T) {
	testing.expect_value(t, tool_env_name("quint"), "RAVEN_TOOL_QUINT")
	testing.expect_value(t, tool_env_name("raven-ir"), "RAVEN_TOOL_RAVEN_IR")
}

@(test)
test_fnv_separates_fields :: proc(t: ^testing.T) {
	a := fnv_new()
	fnv_string(&a, "ab")
	fnv_string(&a, "c")
	b := fnv_new()
	fnv_string(&b, "a")
	fnv_string(&b, "bc")
	testing.expect(t, a.h != b.h)
}

@(test)
test_trace_inventory_rejects_extra_and_link :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp(".raven", "inventory.", context.allocator)
	testing.expect(t, err == nil)
	if err != nil {return}
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/0.itf.json", dir)
	extra := fmt.aprintf("%s/notes", dir)
	testing.expect(t, os.write_entire_file(path, string("trace")) == nil)
	_, ok := trace_inventory(dir, {path})
	testing.expect(t, ok)
	// A complete-looking set with a gap is not the generated sequence.
	gap := fmt.aprintf("%s/1.itf.json", dir)
	testing.expect(t, os.rename(path, gap) == nil)
	_, ok = trace_inventory(dir, {gap})
	testing.expect(t, !ok)
	testing.expect(t, os.rename(gap, path) == nil)
	testing.expect(t, os.write_entire_file(extra, string("user data")) == nil)
	_, ok = trace_inventory(dir, {path})
	testing.expect(t, !ok)
	_ = os.remove(extra)
	_ = os.remove(path)
	testing.expect(t, os.symlink("missing", path) == nil)
	_, ok = trace_inventory(dir, {path})
	testing.expect(t, !ok)
}

endpoint_test_calls: int
endpoint_test_fail: bool
endpoint_test_allocate :: proc() -> (string, bool) {
	endpoint_test_calls += 1
	return "localhost:12345", !endpoint_test_fail
}

@(test)
test_quint_verify_args :: proc(t: ^testing.T) {
	Case :: struct { args: []string, allocate: bool }
	cases := []Case{
		{{}, false}, {{"--", "SPEC"}, false}, {{"help"}, false},
		{{"SPEC", "--help"}, false}, {{"--version"}, false},
		{{"SPEC"}, true}, {{"--backend=tlc"}, true}, {{"SPEC", "--backend", "apalache"}, true},
		{{"SPEC", "--backend=veil"}, false}, {{"SPEC", "--backend", "other"}, false},
		{{"SPEC", "--server-endpoint", "custom"}, false}, {{"SPEC", "--server-endpoint=x"}, false},
		{{"SPEC", "--serverEndpoint", "custom"}, false}, {{"SPEC", "--serverEndpoint=x"}, false},
		{{"SPEC", "--main", "help"}, true}, {{"SPEC", "help"}, true},
		{{"SPEC", "--backend"}, true}, {{"SPEC", "--backend", "--"}, true},
		{{"SPEC", "--backend="}, false},
		{{"SPEC", "--unknown", "value", "--", "tail"}, true},
		{{"SPEC", "", "--", "--server-endpoint=external", "--backend=veil"}, true},
		{{"SPEC", "--backend", "tlc", "--server-endpoint", "localhost:4567"}, false},
	}
	for c in cases {
		endpoint_test_calls = 0
		endpoint_test_fail = false
		got, ok := quint_verify_args(c.args, endpoint_test_allocate)
		defer delete(got)
		testing.expect(t, ok)
		testing.expect_value(t, endpoint_test_calls, 1 if c.allocate else 0)
		expected := make([dynamic]string)
		append(&expected, "quint", "verify")
		inserted := false
		for arg in c.args {
			if arg == "--" && c.allocate && !inserted {
				append(&expected, "--server-endpoint", "localhost:12345")
				inserted = true
			}
			append(&expected, arg)
		}
		if c.allocate && !inserted {append(&expected, "--server-endpoint", "localhost:12345")}
		testing.expect_value(t, len(got), len(expected))
		if len(got) == len(expected) {for i in 0..<len(got) {testing.expect_value(t, got[i], expected[i])}}
		delete(expected)
	}
	endpoint_test_calls = 0
	endpoint_test_fail = true
	got, ok := quint_verify_args({"SPEC", "--backend=tlc", "--unknown"}, endpoint_test_allocate)
	defer delete(got)
	testing.expect(t, !ok)
	testing.expect_value(t, endpoint_test_calls, 1)
	endpoint_test_fail = false
}

@(test)
test_hex_text :: proc(t: ^testing.T) {
	// The helper's builder is owned by the command arena.
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	testing.expect_value(t, hex_text({0x00, 0x0f, 0xa0, 0xff}), "000fa0ff")
}

@(test)
test_lean_initializer :: proc(t: ^testing.T) {
	first :: "LEAN_EXPORT lean_object* initialize_X(uint8_t builtin);"
	second :: "LEAN_EXPORT lean_object* initialize_Y(uint8_t builtin);"
	cases := []struct {text, name: string}{
		{"", ""},
		{first + "\n" + second, ""},
		{first, "initialize_X"},
		{"LEAN_EXPORT lean_object* initialize_X(int builtin);", ""},
		{"LEAN_EXPORT lean_object* initialize_X-Y(uint8_t builtin);", ""},
	}
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	for item in cases {
		name, ok := lean_initializer(item.text)
		testing.expect_value(t, ok, item.name != "")
		testing.expect_value(t, name, item.name)
	}
}
