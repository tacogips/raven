package formal

import "core:mem"
import "core:testing"

@(test)
closure_references :: proc(t: ^testing.T) {
	source := "/* /* import \"bad\" */ */ package p\n" +
	          "import x `../a`\nforeign import lib {\"lib.a\", \"system:c\"}\n" +
	          "a :: #load(\"table\", []byte)\nb :: #load_hash(\"hash\", md5)\n" +
	          "c :: #exists(\"flag\")\nd :: #load_directory(\"files\")\n"
	refs, err := odin_references(source, context.allocator)
	defer delete(refs.list)
	testing.expect(t, err == nil && refs.problem == "" && refs.runtime == "foreign import")
	want := [?]Reference{{.Import, "../a"}, {.Foreign, "lib.a"}, {.Foreign, "system:c"},
	                        {.Load, "table"}, {.Load, "hash"}, {.Load, "flag"}, {.Load_Directory, "files"}}
	testing.expect_value(t, len(refs.list), len(want))
	for ref, i in refs.list {
		if i < len(want) {testing.expect_value(t, ref, want[i])}
	}
	for bad in ([]string{"#load(PATH)", "#load(\"a\" + \"b\")", "foreign import lib {PATH}", "import \"a\\x2fb\""}) {
		out, scan_err := odin_references(bad, context.allocator)
		testing.expect(t, scan_err == nil && out.problem != "")
		delete(out.list)
	}
	for sample in ([]struct {source, problem: string}{
		{`@(extra_linker_flags="-lcustom") foreign import lib "system:c"`, "extra_linker_flags"},
		{`// extra_linker_flags
text :: "extra_linker_flags"`, ""},
	}) {
		out, scan_err := odin_references(sample.source, context.allocator)
		testing.expect(t, scan_err == nil)
		testing.expect_value(t, out.problem, sample.problem)
		delete(out.list)
	}
}

@(test)
closure_runtime :: proc(t: ^testing.T) {
	for sample in ([]struct {source, reason: string}{
		{"import sys \"core:os\"\nsys.write(sys.stdout, nil)", ""},
		{"import sys \"core:os\"\nsys.open(\"in\")", "core:os"},
		{`import "core:sys/posix"`, "core:sys/posix"},
		{`import "core:os/os2"`, "core:os/os2"},
		{`import "core:encoding/xml"`, "core:encoding/xml"},
		{`import "core:path/filepath"`, "core:path/filepath"},
		{`import "vendor:stb/image"`, "vendor:stb/image"},
		{`import "shared:files"`, "shared:files"},
		{`foreign { read_data :: proc() --- }`, "foreign"},
		{`import "base:intrinsics"
intrinsics.syscall(0)`, "base:intrinsics syscall"},
		{`import "base:intrinsics"
s :: "syscall"`, ""},
		{`import "core:container/queue"`, ""},
		{`import "core:crypto/sha2"`, ""},
		{`import "core:c"`, ""},
		{`import "core:simd"`, ""},
		{`import "core:c/libc"`, "core:c/libc"},
		{`import "core:c/frontend"`, "core:c/frontend"},
		{`import "core:c/other"`, "core:c/other"},
		{`import "core:simd/x86"`, "core:simd/x86"},
		{`import "core:simd/arm"`, "core:simd/arm"},
		{`import "core:mem/virtual"
virtual.map_file_from_path("in")`, "core:mem/virtual"},
		{`import vm "core:mem/virtual"
vm.map_file_from_path("in")`, "core:mem/virtual"},
		{`import "core:mem/virtual"
a: virtual.Arena
virtual.arena_init_growing(&a)`, ""},
	}) {
		refs, err := odin_references(sample.source, context.allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, refs.runtime, sample.reason)
		delete(refs.list)
	}
	word, err := lean_reads_outside("/- /- IO -/ System -/ def x := \"FS\"", context.allocator)
	testing.expect(t, err == nil && word == "")
	word, err = lean_reads_outside("public import Std\n#eval IO.println \"hello\"", context.allocator)
	testing.expect(t, err == nil && word == "IO")
	word, err = lean_reads_outside(`def x := s!"{IO.FS.readFile path}"`, context.allocator)
	testing.expect(t, err == nil && word == "IO")
	word, err = lean_reads_outside("def x := «IO».println", context.allocator)
	testing.expect(t, err == nil && word == "IO")
}

@(test)
closure_program_words :: proc(t: ^testing.T) {
	source := "// \"system:no\" ODIN_COMPILE_TIMESTAMP\nforeign import x {\"system:c\", `system:m`}; text :: \"system:\""
	words, timestamp, err := program_words(source, context.allocator)
	defer delete(words, context.allocator)
	testing.expect(t, err == nil && !timestamp && len(words) == 2)
	if len(words) == 2 {
		testing.expect_value(t, words[0], "c")
		testing.expect_value(t, words[1], "m")
	}
	for text in ([]string{"package sample", `// "system:no"`}) {
		names, has_timestamp, scan_err := program_words(text, context.allocator)
		defer delete(names, context.allocator)
		testing.expect(t, scan_err == nil && !has_timestamp && len(names) == 0)
	}
	names, has_timestamp, timestamp_err := program_words("value :: ODIN_COMPILE_TIMESTAMP", context.allocator)
	defer delete(names, context.allocator)
	testing.expect(t, timestamp_err == nil && has_timestamp && len(names) == 0)
}

@(test)
closure_lean_use :: proc(t: ^testing.T) {
	for sample in ([]struct {text: string, use: Lean_Use}{
		{`def x := s!"{f "q"} \{ {n}"`, {}},
		{`def x := f!"{m!"{←IO.getStdin}"}"`, {effect = "IO"}},
		{`def x := s!"{include_str "file"}"`, {outside = "include_str"}},
		{`def x := s!"{initialize}"`, {outside = "initialize"}},
		{`def x := s!"{extern}"`, {outside = "extern"}},
		{`def x := r"\" ++ IO.foo`, {outside = "raw string"}},
		{`def x := println! "{x}"`, {outside = "string interpolation"}},
		{`def x := throwError "{x}"`, {outside = "string interpolation"}},
		{`def x := trace[foo] "{x}"`, {outside = "string interpolation"}},
		{`def x := s!"{x`, {outside = "string interpolation"}},
		{`import all Lean.Elab`, {runs = "Lean"}},
		{`import Lake`, {runs = "Lake"}},
		{`inductive K | «end» | «from» | «begin»`, {}},
		{`def x := «IO».println`, {effect = "IO"}},
		{`def «a -- b» := IO.x`, {effect = "IO"}},
		{`def «a "q» := IO.x`, {effect = "IO"}},
		{`def «/-» := IO.x`, {effect = "IO"}},
		{`def x := s!"{«}» IO.x}"`, {effect = "IO"}},
		{`@[«init»] def z := 1`, {runs = "init"}},
		{`def «include_str» := 1`, {outside = "include_str"}},
		{`def «y := 1`, {outside = "quoted identifier"}},
		{`def y» := 1`, {outside = "quoted identifier"}},
		{`@[scoped init setup] def x := unsafeIO y`, {runs = "init"}},
		{`example : True := by decide +native`, {runs = "native"}},
		{"#print axioms x\n#check x\n#eval x\nrun_cmd pure ()", {runs = "#eval"}},
		{"#check x\n#eval! x\nunsafe def x := 0", {runs = "#eval"}},
		{`def init := 1`, {}},
	}) {
		use, err := lean_use(sample.text, context.allocator)
		testing.expect_value(t, err, mem.Allocator_Error.None)
		testing.expect_value(t, use, sample.use)
	}
}

@(test)
closure_quoted_imports :: proc(t: ^testing.T) {
	for source in ([?]string{"import «sub».L", "import sub.«L»"}) {
		imports, certain, err := lean_source_imports(source, context.allocator)
		defer delete(imports)
		testing.expect(t, !certain && err == nil)
	}
}
