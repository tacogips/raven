package main

// The languages of the hand-written parsers at their borders, and the Python
// behaviour that the compatibility helpers copy.

import "core:os"
import "core:strings"
import "core:testing"

// Puts every byte at the first and then the last position of a member of a language.
@(private = "file")
expect_borders :: proc(
	t: ^testing.T,
	member: string,
	accepts: proc(s: string) -> bool,
	first, last: proc(c: u8) -> bool,
	loc := #caller_location,
) {
	testing.expect(t, accepts(member), loc = loc)
	testing.expect(t, !accepts(""), loc = loc)
	buf := make([]byte, len(member), context.temp_allocator)
	for value in 0 ..< 256 {
		c := u8(value)
		copy(buf, member)
		buf[0] = c
		testing.expectf(t, accepts(string(buf)) == first(c), "first byte %d of %q", value, member, loc = loc)
		copy(buf, member)
		buf[len(buf) - 1] = c
		testing.expectf(t, accepts(string(buf)) == last(c), "last byte %d of %q", value, member, loc = loc)
	}
}

@(private = "file")
lower_digit_underscore :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
}

@(private = "file")
word :: proc(c: u8) -> bool {
	return lower_digit_underscore(c) || (c >= 'A' && c <= 'Z')
}

@(private = "file")
digit :: proc(c: u8) -> bool {return c >= '0' && c <= '9'}

@(test)
test_name_language_borders :: proc(t: ^testing.T) {
	expect_borders(t, "ab", is_package_name, proc(c: u8) -> bool {return c >= 'a' && c <= 'z'}, lower_digit_underscore)
	expect_borders(t, "ab", is_library_name, proc(c: u8) -> bool {
		return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
	}, word)
	expect_borders(t, "raven_ab", is_export_name, proc(c: u8) -> bool {return c == 'r'}, lower_digit_underscore)
	testing.expect(t, !is_export_name("raven_"))
	expect_borders(t, "run.0123456789abcdef", is_run_name, proc(c: u8) -> bool {return c == 'r'}, proc(c: u8) -> bool {
		return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
	})
	testing.expect(t, !is_run_name("run.0123456789abcde"))
	testing.expect(t, !is_run_name("run.0123456789abcdef0"))
	// -?[0-9]+
	expect_borders(t, "12", is_decimal, proc(c: u8) -> bool {return c == '-' || (c >= '0' && c <= '9')}, digit)
	testing.expect(t, !is_decimal("-"))
	testing.expect(t, !is_decimal("--1"))
}

@(test)
test_reserved_exports :: proc(t: ^testing.T) {
	testing.expect(t, is_reserved_export("raven_initialize"))
	testing.expect(t, is_reserved_export("raven_initialize_x"))
	testing.expect(t, is_reserved_export("raven_is_initialized"))
	testing.expect(t, !is_reserved_export("raven_initialized"))
	testing.expect(t, !is_reserved_export("raven_is_initialize"))
}

@(test)
test_prototype_borders :: proc(t: ^testing.T) {
	proto, _, ok := next_prototype("x\nLEAN_EXPORT uint8_t raven_f(uint8_t x);\n", 0)
	testing.expect(t, ok && proto.result == "uint8_t" && proto.name == "raven_f" && proto.params == "uint8_t x")
	_, _, ok = next_prototype("LEAN_EXPORT uint8_t raven_f(uint8_t,\nuint8_t);", 0)
	testing.expect(t, ok, "a parameter list may span lines")
	for text in ([]string{
		" LEAN_EXPORT uint8_t raven_f(void);\n",
		"LEAN_EXPORT  uint8_t raven_f(void);\n",
		"LEAN_EXPORT uint8_t raven_(void);\n",
		"LEAN_EXPORT uint8_t raven_f (void);\n",
		"LEAN_EXPORT uint8_t raven_f(void) ;\n",
		"LEAN_EXPORT uint8_t raven_f(void);\r\n",
		"LEAN_EXPORT uint8_t raven_f(void); \n",
		"/*\nLEAN_EXPORT uint8_t raven_f(uint8_t);\n*/\n",
		"const char *s = \"\nLEAN_EXPORT uint8_t raven_f(uint8_t);\n\";\n",
	}) {
		_, _, found := next_prototype(text, 0)
		testing.expectf(t, !found, "%q", text)
	}
	proto, _, ok = next_prototype("/*\nLEAN_EXPORT uint8_t raven_skip(uint8_t);\n*/\nLEAN_EXPORT uint8_t raven_ok(uint8_t);\n", 0)
	testing.expect(t, ok && proto.name == "raven_ok", "prototype after block comment is found")
}

@(test)
test_path_join_root :: proc(t: ^testing.T) {
	testing.expect_value(t, path_join("/", "x"), "/x")
	testing.expect_value(t, path_join("//", "x"), "//x")
	testing.expect_value(t, path_join("", "x"), "x")
}

@(test)
test_codegen_scoped_memo_and_action_checks :: proc(t: ^testing.T) {
	// Two imported modules with identical unqualified alias names must not share a decoder.
	ir_text := `{"modules":[{"name":"m","declarations":[
		{"kind":"typedef","name":"a::Item","type":{"kind":"int"}},
		{"kind":"typedef","name":"a::Items","type":{"kind":"list","elem":{"kind":"const","name":"Item"}}},
		{"kind":"typedef","name":"b::Item","type":{"kind":"bool"}},
		{"kind":"typedef","name":"b::Items","type":{"kind":"list","elem":{"kind":"const","name":"Item"}}},
		{"kind":"var","name":"op","typeAnnotation":{"kind":"int"}},
		{"kind":"var","name":"xs","typeAnnotation":{"kind":"const","name":"a::Items"}},
		{"kind":"var","name":"ys","typeAnnotation":{"kind":"const","name":"b::Items"}}
	]}]}`
	ir, ir_err := json_loads(ir_text)
	testing.expect_value(t, ir_err.kind, "")
	manifest_bytes := transmute([]byte)string(`{"spec":"m.qnt","module":"m","package":"p","prefix":"m","action":{"vars":["op","op"]}}`)
	m, msg, m_err := read_manifest("p/manifest.json", manifest_bytes)
	testing.expect_value(t, m_err.kind, "")
	testing.expect_value(t, msg, "")
	files, err, ok := codegen_render({m, manifest_bytes, transmute([]byte)string("module m {}"), ir}, "/work")
	testing.expect(t, ok, err)
	testing.expect(t, strings.contains(files[0].data, "xs: []i64,"), files[0].data)
	testing.expect(t, strings.contains(files[0].data, "ys: []bool,"), files[0].data)
	testing.expect_value(t, strings.count(files[0].data, "    op: i64,"), 1)

	// Single action var with a separate user record named Action must be rejected.
	collision_ir_text := `{"modules":[{"name":"m","declarations":[
		{"kind":"typedef","name":"Act","type":{"kind":"sum","fields":{"kind":"row","fields":[{"fieldName":"Go","fieldType":{"kind":"tup","fields":{"kind":"row","fields":[],"other":{"kind":"empty"}}}}],"other":{"kind":"empty"}}}},
		{"kind":"typedef","name":"Action","type":{"kind":"rec","fields":{"kind":"row","fields":[{"fieldName":"x","fieldType":{"kind":"int"}}],"other":{"kind":"empty"}}}},
		{"kind":"var","name":"act","typeAnnotation":{"kind":"const","name":"Act"}},
		{"kind":"var","name":"st","typeAnnotation":{"kind":"const","name":"Action"}}
	]}]}`
	collision_ir, col_err := json_loads(collision_ir_text)
	testing.expect_value(t, col_err.kind, "")
	col_manifest_bytes := transmute([]byte)string(`{"spec":"m.qnt","module":"m","package":"p","prefix":"m","action":{"var":"act"}}`)
	cm, cmsg, cm_err := read_manifest("p/manifest.json", col_manifest_bytes)
	testing.expect_value(t, cm_err.kind, "")
	testing.expect_value(t, cmsg, "")
	_, cerr, cok := codegen_render({cm, col_manifest_bytes, transmute([]byte)string("module m {}"), collision_ir}, "/work")
	testing.expect(t, !cok && strings.contains(cerr, `type name "Action" collides`), cerr)
}

@(test)
test_py_repr :: proc(t: ^testing.T) {
	cases := [][2]string{
		{"", "''"},
		{"a", "'a'"},
		{"a'b", `"a'b"`},
		{`a"b`, `'a"b'`},
		{`a'"b`, `'a\'"b'`},
		{"\\\t\n\r\x00\x7f", `'\\\t\n\r\x00\x7f'`},
		{"\u00a0", `'\xa0'`},
		{"\u200b", `'\u200b'`},
		{"\ue000", `'\ue000'`},
		{"\u0378", `'\u0378'`},
		{"\U0001f600", "'\U0001f600'"},
		{"é", "'é'"},
	}
	for c in cases {testing.expect_value(t, py_repr(c[0]), c[1])}
}

@(test)
test_float_repr :: proc(t: ^testing.T) {
	cases := []struct {
		value: f64,
		text:  string,
	}{
		{0, "0.0"}, {1, "1.0"}, {-1.5, "-1.5"}, {0.1, "0.1"}, {1e15, "1000000000000000.0"},
		{1e16, "1e+16"}, {0.0001, "0.0001"}, {0.00001, "1e-05"}, {1e100, "1e+100"},
		{inf_value(1), "inf"}, {inf_value(-1), "-inf"}, {nan_value(), "nan"},
	}
	for c in cases {testing.expect_value(t, float_repr(c.value), c.text)}
	testing.expect_value(t, float_repr(transmute(f64)u64(1 << 63)), "-0.0")
}

@(test)
test_text_decoding :: proc(t: ^testing.T) {
	testing.expect_value(t, universal_newlines("a\r\nb\rc\nd\r"), "a\nb\nc\nd\n")
	_, err := decode_utf8_strict([]byte{'a', 0xff})
	testing.expect(t, err.kind != "")
	text, ok_err := decode_utf8_strict(transmute([]byte)string("é"))
	testing.expect(t, ok_err.kind == "" && text == "é")
	testing.expect_value(t, strip_unicode("\u00a0 a b\u3000\n"), "a b")
}

@(test)
test_json_nesting_limit :: proc(t: ^testing.T) {
	deep :: proc(n: int) -> string {
		return strings.concatenate({strings.repeat("[", n, context.temp_allocator), strings.repeat("]", n, context.temp_allocator)}, context.temp_allocator)
	}
	_, within := json_loads(deep(JSON_MAX_DEPTH))
	testing.expect_value(t, within.kind, "")
	_, beyond := json_loads(deep(JSON_MAX_DEPTH + 1))
	testing.expect_value(t, beyond.kind, "RecursionError")
}

@(test)
test_realpath :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		made, made_err := os.make_directory_temp("", "realpath *", context.temp_allocator)
		if !testing.expect(t, made_err == nil) {return}
		defer os.remove_all(made)
		x: Attempt
		base, ok := realpath(&x, made, true)
		if !testing.expect(t, ok) {return}
		at :: proc(base, name: string) -> string {
			return strings.concatenate({base, "/", name}, context.temp_allocator)
		}
		testing.expect(t, os.make_directory(at(base, "dir")) == nil)
		testing.expect(t, os.symlink("dir", at(base, "one")) == nil)
		testing.expect(t, os.symlink(at(base, "one"), at(base, "two")) == nil)
		testing.expect(t, os.symlink("loop", at(base, "loop")) == nil)
		expect :: proc(t: ^testing.T, path: string, strict: bool, want: string, loc := #caller_location) {
			x: Attempt
			got, ok := realpath(&x, path, strict)
			testing.expect(t, ok, x.err.message, loc = loc)
			testing.expect_value(t, got, want, loc = loc)
		}
		expect(t, at(base, "two/../two/./missing/.."), false, at(base, "dir"))
		expect(t, at(base, "one//absent"), false, at(base, "dir/absent"))
		expect(t, at(base, "loop"), false, at(base, "loop"))
		for name in ([]string{"loop", "absent"}) {
			strict: Attempt
			_, resolved := realpath(&strict, at(base, name), true)
			testing.expectf(t, !resolved && strict.err.kind != "", "strict %s", name)
		}
		null: Attempt
		_, resolved := realpath(&null, "a\x00b", false)
		testing.expect(t, !resolved && null.err.kind == "ValueError")
	}
}
