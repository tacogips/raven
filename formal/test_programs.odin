package formal

import "core:mem"
import "core:slice"
import "core:strings"

Test_Program :: struct {name: string, flags: []string, main: string}
Tests_Config :: struct {set: bool, roots: []string, programs: []Test_Program, apart: []Path_Pair}
Test_Package :: struct {path, name: string}

test_packages :: proc(sources: []Source, config: Tests_Config, allocator: mem.Allocator) -> (out: []Test_Package, problems: []Finding, err: mem.Allocator_Error) {
	items := make([dynamic]Test_Package, allocator) or_return
	issues := make([dynamic]Finding, allocator) or_return
	for source in sources {
		path := path_dir(source.path)
		in_root := false
		for root in config.roots {
			if root == "." || path == root || (strings.has_prefix(path, root) && path[len(root)] == '/') {in_root = true; break}
		}
		if !in_root || !strings.has_suffix(source.path, ".odin") {continue}
		if !strings.contains(source.text, "@") || !strings.contains(source.text, "test") {continue}
		name, has_test := test_package_source(source.text, allocator) or_return
		if name == "" || !has_test {continue}
		if strings.index_any(path, "\"\\\r\n\t") >= 0 {
			append(&issues, Finding{path = path, reason = "unsupported character in a test package path"}) or_return
			continue
		}
		seen := false
		for item in items {if item.path == path {seen = true; break}}
		if !seen {append(&items, Test_Package{path, name}) or_return}
	}
	slice.sort_by(items[:], proc(a, b: Test_Package) -> bool {return a.path < b.path})
	for apart in config.apart {
		found := false
		for item in items {if item.path == apart.path {found = true; break}}
		if !found {append(&issues, Finding{path = apart.path, reason = "apart package has no tests"}) or_return}
	}
	for program in config.programs {
		if program.main == "" {continue}
		found := false
		for item in items {if item.path == program.main && item.name == "main" {found = true; break}}
		if !found || test_package_apart(config, program.main) != "" {
			append(&issues, Finding{path = program.main, reason = "program main must name an included main package with tests"}) or_return
		}
	}
	for item, i in items {
		if item.name == "main" || test_package_apart(config, item.path) != "" {continue}
		for other in items[:i] {
			if item.name == other.name && test_package_apart(config, other.path) == "" {
				append(&issues, Finding{path = item.path, reason = "duplicate test package name; put all but one in apart"}) or_return
				break
			}
		}
	}
	return items[:], issues[:], nil // safety: the caller's arena owns both arrays; the returned slices borrow them.
}

@(private)
test_package_source :: proc(text: string, allocator: mem.Allocator) -> (name: string, has_test: bool, err: mem.Allocator_Error) {
	ts := tokens(text, .Odin, allocator) or_return
	defer delete(ts)
	for tok, i in ts {
		if tok.quote || i+1 == len(ts) {continue}
		if tok.text == "package" && name == "" && !ts[i+1].quote {name = ts[i+1].text}
		if tok.text != "@" {continue}
		if ts[i+1].text == "test" && !ts[i+1].quote {has_test = true}
		if ts[i+1].text == "(" && !ts[i+1].quote {
			depth := 1
			expect_name := true
			for attr in ts[i+2:] {
				if attr.quote {continue}
				if attr.text == ")" {
					depth -= 1
					if depth == 0 {break}
				}
				if depth == 1 && expect_name && attr.text == "test" {has_test = true}
				expect_name = depth == 1 && attr.text == ","
				if attr.text == "(" {depth += 1}
			}
		}
	}
	return
}

test_package_apart :: proc(config: Tests_Config, path: string) -> string {
	for apart in config.apart {if apart.path == path {return apart.value}}
	return ""
}

test_program_holds :: proc(program: Test_Program, item: Test_Package) -> bool {
	return item.name != "main" || program.main == item.path
}

test_program_source :: proc(program: Test_Program, packages: []Test_Package, config: Tests_Config, allocator: mem.Allocator) -> (out: string, err: mem.Allocator_Error) {
	builder := strings.builder_make(allocator)
	published := false
	defer if !published {strings.builder_destroy(&builder)}
	strings.write_string(&builder, "package raven_shared_tests\n") or_return
	for item, index in packages {
		if !test_program_holds(program, item) || test_package_apart(config, item.path) != "" {continue}
		ordinal := number(index, allocator) or_return
		defer delete(ordinal, allocator)
		pieces := []string{"@(require) import p", ordinal, " \"raven_tests:", item.path, "\"\n"}
		for piece in pieces {
			strings.write_string(&builder, piece) or_return
		}
	}
	out = strings.clone(strings.to_string(builder), allocator) or_return
	strings.builder_destroy(&builder)
	published = true
	return
}

@(private)
test_flag_ignored :: proc(flag: string, debug: bool) -> bool {
	return strings.has_prefix(flag, "-thread-count:") || flag == "-define:ODIN_TEST_TRACK_MEMORY=true" ||
	       (!debug && flag == "-define:ODIN_TEST_LOG_LEVEL=info")
}

@(private)
test_vet_flag :: proc(flag: string) -> bool {
	return flag == "-vet" || strings.has_prefix(flag, "-vet-")
}

test_program_flag_allowed :: proc(flag: string) -> bool {
	head, _, tail := strings.partition(flag, ":")
	switch head {
	case "-file", "-out", "-all-packages", "-overlay", "-build-mode": return false
	case "-define":
		name, _, _ := strings.partition(tail, "=")
		return name != "ODIN_TEST_NAMES" && name != "ODIN_TEST_THREADS" && name != "ODIN_TEST_RANDOM_SEED"
	}
	return strings.has_prefix(flag, "-") && !strings.has_prefix(flag, "--")
}

test_program_takes :: proc(program: Test_Program, flags: []string) -> bool {
	debug := slice.contains(flags, "-debug") || slice.contains(program.flags, "-debug")
	for flag in flags {
		if !test_program_flag_allowed(flag) {return false}
		if test_flag_ignored(flag, debug) || slice.contains(program.flags, flag) {continue}
		if strings.has_prefix(flag, "-vet-packages:") && slice.contains(program.flags, "-vet") {continue}
		return false
	}
	for flag in program.flags {
		if test_flag_ignored(flag, debug) || test_vet_flag(flag) {continue}
		if !slice.contains(flags, flag) {return false}
	}
	// Repeated options can be order-sensitive, including multiple values for one define.
	for flag, i in flags {
		if test_vet_flag(flag) {continue}
		for other in flags[:i] {
			if test_flag_key(flag) == test_flag_key(other) {return slice.equal(flags, program.flags)}
		}
	}
	for flag, i in program.flags {
		if test_vet_flag(flag) {continue}
		for other in program.flags[:i] {
			if test_flag_key(flag) == test_flag_key(other) {return slice.equal(flags, program.flags)}
		}
	}
	return true
}

@(private)
test_flag_key :: proc(flag: string) -> string {
	head, found, _ := strings.partition(flag, ":")
	if found != "" && (head == "-define" || head == "-collection") {
		key, _, _ := strings.partition(flag, "=")
		return key
	}
	return head
}

test_selection :: proc(name: string, args: []string) -> (eligible, selected: bool) {
	for arg in args {
		if arg == "-help" {return false, false}
		if !strings.has_prefix(arg, "-tests:") {continue}
		if selected {return false, true}
		selected = true
		names := arg[len("-tests:"):]
		for selection in strings.split_iterator(&names, ",") {
			pkg, dot, test := strings.partition(selection, ".")
			if dot == "" || pkg != name || (test != "*" && !test_identifier(test)) {return false, true}
		}
		if arg == "-tests:" || strings.has_suffix(arg, ",") {return false, true}
	}
	return true, selected
}

@(private)
test_identifier :: proc(name: string) -> bool {
	if name == "" {return false}
	for b, i in transmute([]byte)name {
		if !(b == '_' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || i > 0 && b >= '0' && b <= '9') {return false}
	}
	return true
}
