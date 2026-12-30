package formal

import "core:mem"
import "core:testing"

@(test)
program_starts :: proc(t: ^testing.T) {
	for sample in ([]struct {text, start, word: string}{
		{"@(init) f :: proc() {}", "attribute", "init"},
		{"@fini f :: proc() {}", "attribute", "fini"},
		{`@(private, export, link_name="getpid") f :: proc() {}`, "attribute", "export"},
		{"@(require) x := 1", "attribute", "require"},
		{"@unexpected x := 1", "attribute", "unexpected"},
		{"when true { @(init) f :: proc() {} }", "when at file scope", ""},
		{`foreign import c "system:c"`, "foreign", ""},
		{`import "vendor:x"`, "import", "vendor:x"},
		{`import "shared:x"`, "import", "shared:x"},
		{"g := f()", "global", "g"},
		{"a, b := 1, f()", "global", "b"},
		{"h: int = f()", "global", "h"},
		{"k := (f)()", "global", "k"},
		{"k := p.max(1)", "global", "k"},
		{"k := factory[0]()", "global", "k"},
		{`m := max(1)
@(private="file") max :: proc "contextless"(n: int) -> int {return n}`, "global", "m"},
		{"main :: proc() {}", "main", ""},
		{"é := 1", "a declaration Raven cannot read", ""},
		{"été, x := 1, 2", "a declaration Raven cannot read", ""},
		{`// @(init) foreign
@(private) x: int = 1 + (2)
@(private="file") hidden := '@'
s :: "foreign ("
@(test) f :: proc() {anything()}
table := [2]u64{1, max(u64)}
v := transmute(f32)u32(1)`, "", ""},
	}) {
		file, err := scan_program("pkg/x_test.odin", sample.text, context.allocator)
		testing.expect_value(t, err, mem.Allocator_Error.None)
		testing.expect_value(t, file.start, sample.start)
		testing.expect_value(t, file.word, sample.word)
		program_file_destroy(&file, context.allocator)
	}
	file, err := scan_program("pkg/main.odin", "main :: proc() {}", context.allocator)
	defer program_file_destroy(&file, context.allocator)
	testing.expect(t, err == nil && file.start == "")
}

@(test)
program_names :: proc(t: ^testing.T) {
	test, err := scan_program("dep/x_test.odin", `@(private="file") hidden :: 1
helper :: 2
m := max(1)`, context.allocator)
	defer program_file_destroy(&test, context.allocator)
	testing.expect(t, err == nil && len(test.calls) == 1)
	if len(test.calls) == 1 {testing.expect_value(t, test.calls[0], Builtin_Call{"max", "m"})}
	for sample in ([]struct {text, same, selected, redeclared, second: string}{
		{`import q "../dep"
f :: proc() { hidden := q.helper; a.helper() }`, "", "helper", "", ""},
		{"value :: helper", "helper", "", "", ""},
		{`import "../dep"
q :: dep`, "", "", "", "gives package"},
		{`import "../dep"
x, q :: 1, ((dep))`, "", "", "", "gives package"},
		{`import "../dep"
f :: proc(dep: int) {g(1, dep); _ = [2]int{1, dep}}`, "", "", "", ""},
		{"#+feature dynamic-literals using-stmt\npackage p", "", "", "", "uses using-stmt"},
		{`@(private="file") max :: proc() {}`, "", "", "", ""},
		{"max :: proc() {}", "", "", "m", ""},
		{"when true {max :: proc() {}}", "", "", "m", ""},
		{"foreign c {max :: proc() ---}", "", "", "m", ""},
	}) {
		other, scan_err := scan_program("live.odin", sample.text, context.allocator)
		testing.expect_value(t, scan_err, mem.Allocator_Error.None)
		testing.expect_value(t, names_test_file(other, test, true), sample.same)
		testing.expect_value(t, names_test_file(other, test, false), sample.selected)
		testing.expect_value(t, redeclared_call(test, other), sample.redeclared)
		testing.expect_value(t, other.second, sample.second)
		program_file_destroy(&other, context.allocator)
	}
}

// Use the test runner's tracking allocator behind a precise allocation failure.
@(private = "file")
Scan_Fault :: struct {remaining: int, backing: mem.Allocator}

@(private = "file")
fail_scan_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                             old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	// lifetime: scanner_allocation holds this state until the scan and cleanup finish.
	fault := cast(^Scan_Fault)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fault.remaining -= 1
		if fault.remaining == 0 {return nil, .Out_Of_Memory}
	}
	return fault.backing.procedure(fault.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
scanner_allocation :: proc(t: ^testing.T) {
	for scanner in 0..<2 {
		succeeded := false
		for n in 1..=100 {
			fault := Scan_Fault{n, context.allocator}
			allocator := mem.Allocator{fail_scan_allocation, &fault}
			err: mem.Allocator_Error
			if scanner == 0 {
				file: Program_File
				file, err = scan_program("x_test.odin", `import "dep"
x := max(1)
y :: dep.value`, allocator)
				if err != nil {
					testing.expect(t, file.plain == nil && file.selected == nil && len(file.names) == 0 && len(file.calls) == 0)
				}
				program_file_destroy(&file, allocator)
			} else {
				use: Lean_Use
				use, err = lean_use(`def x := s!"{s!"{include_str "x"}"}"`, allocator)
				if err != nil {testing.expect_value(t, use, Lean_Use{})}
			}
			testing.expect(t, (err != nil) == (fault.remaining == 0))
			if err == nil {succeeded = true; break}
		}
		testing.expect(t, succeeded)
	}
}
