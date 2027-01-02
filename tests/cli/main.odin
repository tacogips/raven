package main

// Integration tests for the native raven CLI (cli/), written in Odin and run without a shell:
//
//   mise exec -- odin run tests/cli -out:.raven/cli_tests -- [path/to/bin/raven]
//
// The binary under test defaults to bin/raven (with its raven-ir/raven-lean/raven-quint aliases
// next to it); the working directory must be the repository root. RAVEN_CLI_TEST_SLOW=1 adds
// the minute-long real `raven-lean build` cases. Nothing here starts Apalache, TLC or the
// repository's full suite: tools that must not run are replaced through RAVEN_TOOL_<NAME>
// with this same binary acting as a recording fake (see fake_main).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:strconv"

// ------------------------------------------------------------------ recording fake

// With RAVEN_FAKE_LOG set this program is a fake tool: it appends one tab-separated line
// "<invoked name>\targ..." to the log and exits with RAVEN_FAKE_EXIT. As `odin` it also
// answers `version` and `build` (the output file becomes a copy of the fake, which then
// serves as the IR worker) and exits RAVEN_FAKE_ODIN_EXIT for `check`.
fake_main :: proc(log_path: string) {
	args := os.args
	name := base(args[0])
	rest := args[1:]
	fields := make([dynamic]string)
	append(&fields, name)
	append(&fields, ..rest)
	line := strings.join(fields[:], "\t")
	f, err := os.open(log_path, {.Write, .Create, .Append})
	if err == nil {
		fmt.fprintln(f, line)
		for key in ([]string{"RAVEN_RUNNER_BIN", "LEAN_PATH"}) {
			if v := os.get_env_alloc(key, context.allocator); v != "" {
				fmt.fprintfln(f, "env\t%s\t%s", key, v)
			}
		}
		os.close(f)
	}
	exit_code := atoi(os.get_env_alloc("RAVEN_FAKE_EXIT", context.allocator))
	if prefix := os.get_env_alloc("RAVEN_FAKE_MISE_PREFIX", context.allocator); prefix != "" {
		switch {
		case name == "fake-mise":
			fmt.println(prefix)
		case len(rest) > 0 && rest[0] == "--run":
			seen := fmt.aprintf("%s\n%s\n", os.get_env_alloc("PATH", context.allocator), os.get_env_alloc("RAVEN_TOOL_LEAN", context.allocator))
			_ = os.write_entire_file(fmt.aprintf("%s/audit-env", prefix), transmute([]byte)seen)
		}
	}
	if exit_code == 0 {
		if name == "fake-quint" && len(rest) == 1 && rest[0] == "--version" {fmt.println("0.35.1")}
		fake_outputs(name, rest)
	}
	// A probe of a shrink: the trace fails at its first state.
	if (name == "run" || name == "replay" || name == "my exe") && len(rest) == 1 && strings.has_suffix(rest[0], "/case.json") {
		fmt.eprintfln("%s step 0 action A", rest[0])
		os.exit(1)
	}
	if name == "fake-odin" && len(rest) > 0 {
		switch rest[0] {
		case "version":
			v := os.get_env_alloc("RAVEN_FAKE_VERSION", context.allocator)
			fmt.println(v if v != "" else "fake-odin 1")
			os.exit(0)
		case "build":
			build_exit := atoi(os.get_env_alloc("RAVEN_FAKE_BUILD_EXIT", context.allocator))
			for a in rest {
				if build_exit != 0 && strings.has_prefix(a, "-out:") {
					_ = os.write_entire_file(a[len("-out:"):], transmute([]byte)string("partial"))
					os.exit(build_exit)
				}
				if strings.has_prefix(a, "-out:") {
					self, _ := os.get_executable_path(context.allocator)
					out := a[len("-out:"):]
					// As the real linker: a new file. macOS kills a program whose file was rewritten in place after it ran.
					if os.exists(out) && os.remove(out) != nil {os.exit(1)}
					if os.copy_file(out, self) != nil {os.exit(1)}
					os.chmod(out, {.Read_User, .Write_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other})
				}
			}
			os.exit(0)
		case "check":
			os.exit(atoi(os.get_env_alloc("RAVEN_FAKE_ODIN_EXIT", context.allocator)))
		}
	}
	os.exit(exit_code)
}

// The files a successful tool leaves: the typechecked IR, a compiled module and the
// result of the audit program.
fake_outputs :: proc(name: string, rest: []string) {
	IR :: `{"modules":[{"name":"m","declarations":[{"kind":"typedef","name":"Act","type":{"kind":"sum","fields":{"kind":"row","fields":[{"fieldName":"Inc","fieldType":{"kind":"tup","fields":{"kind":"row","fields":[],"other":{"kind":"empty"}}}}],"other":{"kind":"empty"}}}},{"kind":"var","name":"last","typeAnnotation":{"kind":"const","name":"Act"}},{"kind":"var","name":"count","typeAnnotation":{"kind":"int"}}]}]}`
	CLEAN :: `{"mode":"axioms","declarations":1,"theorems":1,"problems":[],"exports":[]}`
	for a, i in rest {
		if i + 1 >= len(rest) {break}
		if name == "fake-quint" && a == "--out" {
			if rest[0] == "compile" {_ = os.write_entire_file(rest[i+1], #load("../../formal/veil_fixture.json", string))}
			if rest[0] == "typecheck" {_ = os.write_entire_file(rest[i+1], #load("../../formal/veil_fixture_typecheck.json", string))}
			if rest[0] == "verify" {_ = os.write_entire_file(rest[i+1], `{"status":"ok","exploredStates":4}`)}
		}
		if name == "quint" && a == "--out" {_ = os.write_entire_file(rest[i + 1], transmute([]byte)string(IR))}
		if (name == "fake-lean" || strings.has_prefix(name, "lean")) && a == "-o" {_ = os.write_entire_file(rest[i + 1], transmute([]byte)string("olean"))}
	}
	if len(rest) > 0 && rest[0] == "--run" {_ = os.write_entire_file(rest[len(rest) - 1], transmute([]byte)string(CLEAN))}
}

atoi :: proc(s: string) -> int {
	n := 0
	for c in transmute([]byte)s {
		if c < '0' || c > '9' {break}
		n = n * 10 + int(c - '0')
	}
	return n
}

base :: proc(p: string) -> string {
	i := strings.last_index_byte(p, '/')
	return p[i + 1:] if i >= 0 else p
}

// ------------------------------------------------------------------ harness

Result :: struct {
	code: int,
	out:  string,
	err:  string,
}

failures := 0
passed := 0
root: string
bin_dir: string

check :: proc(ok: bool, what: string, detail: string = "") {
	if ok {
		passed += 1
	} else {
		failures += 1
		fmt.eprintfln("FAIL: %s %s", what, detail)
	}
}

check_int :: proc(got, want: int, what: string) {
	check(got == want, what, fmt.tprintf("(got %d, want %d)", got, want))
}

check_contains :: proc(hay, needle, what: string) {
	check(strings.contains(hay, needle), what, fmt.tprintf("(missing %q in %q)", needle, hay))
}

env_with :: proc(extra: []string) -> []string {
	current, _ := os.environ(context.allocator)
	out := make([dynamic]string)
	outer: for entry in current {
		for e in extra {
			key := e[:strings.index_byte(e, '=')]
			if strings.has_prefix(entry, key) && len(entry) > len(key) && entry[len(key)] == '=' {
				continue outer
			}
		}
		append(&out, entry)
	}
	append(&out, ..extra)
	return out[:]
}

// Runs argv (argv[0] is a path) in `dir` with extra KEY=VALUE environment, capturing output.
exec :: proc(argv: []string, env: []string = nil, dir := "") -> Result {
	desc := os.Process_Desc {
		command     = argv,
		working_dir = dir,
	}
	if dir != "" {
		// Fixture outputs live with the disposable checkout, even when the
		// caller uses an explicit build root or a shared fallback store.
		fixture_env := make([dynamic]string, 0, len(env) + 1)
		append(&fixture_env, ..env)
		append(&fixture_env, fmt.aprintf("RAVEN_BUILD_ROOT=%s/build outputs", dir))
		desc.env = env_with(fixture_env[:])
	} else if len(env) > 0 {
		desc.env = env_with(env)
	}
	state, out, err_out, err := os.process_exec(desc, context.allocator)
	if err != nil {
		fmt.eprintfln("cannot execute %v: %v", argv, err)
		return Result{code = -1}
	}
	code := state.exit_code if state.exited else 128 + state.signal
	return Result{code, string(out), string(err_out)}
}

fresh_dir :: proc(name: string) -> string {
	dir := fmt.aprintf("%s/.raven/cli-tests/%s", root, name)
	os.remove_all(dir)
	os.make_directory_all(dir)
	return dir
}

prepare_fixture :: proc(dir: string) -> string {
	prepared := exec({tool("raven"), "builds", "prepare"}, nil, dir)
	check(prepared.code == 0, "prepare legacy fixture", prepared.err)
	// Builds prepare writes the absolute target into the link.
	path, err := os.read_link(fmt.aprintf("%s/.raven", dir), context.allocator)
	check(err == nil, "read legacy fixture link", fmt.tprintf("%v", err))
	return path
}

write :: proc(path, text: string) {
	os.make_directory_all(dir_of(path))
	_ = os.write_entire_file(path, transmute([]byte)text)
}

dir_of :: proc(p: string) -> string {
	i := strings.last_index_byte(p, '/')
	return p[:i] if i > 0 else "."
}

read :: proc(path: string) -> string {
	data, err := os.read_entire_file(path, context.allocator)
	return string(data) if err == nil else ""
}

copy_tree :: proc(src, dst: string) {
	os.make_directory_all(dst)
	infos, err := os.read_directory_by_path(src, -1, context.allocator)
	if err != nil {return}
	for info in infos {
		s := fmt.aprintf("%s/%s", src, info.name)
		d := fmt.aprintf("%s/%s", dst, info.name)
		if info.type == .Directory {
			copy_tree(s, d)
		} else {
			os.copy_file(d, s)
		}
	}
}

// Fake tools: symlinks named fake-<tool> pointing at this binary.
make_fakes :: proc(dir: string, names: []string) {
	self, _ := os.get_executable_path(context.allocator)
	for n in names {
		os.symlink(self, fmt.aprintf("%s/fake-%s", dir, n))
	}
}

log_lines :: proc(path: string) -> []string {
	text := read(path)
	if text == "" {return nil}
	return strings.split_lines(strings.trim_right(text, "\n"))
}

// The log with the random names of probes replaced, each probe and variable line once.
tool_lines :: proc(path: string) -> []string {
	out := make([dynamic]string)
	seen := make(map[string]bool)
	for line in log_lines(path) {
		text := line
		if strings.has_prefix(line, "quint\ttypecheck\t") {
			if at := strings.index(line, "\t--out\t"); at >= 0 {text = line[:at]}
		}
		if strings.contains(line, "/shrink.") {
			text = fmt.aprintf("%s\tprobe", line[:strings.index_byte(line, '\t')])
		}
		if strings.has_prefix(text, "env\t") || strings.has_suffix(text, "\tprobe") {
			if seen[text] {continue}
			seen[text] = true
		}
		append(&out, text)
	}
	return out[:]
}

// Lean invocations without their variables; the two steps of an audit by name.
audit_lines :: proc(lines: []string) -> []string {
	out := make([dynamic]string)
	for line in lines {
		fields := strings.split(line, "\t")
		switch {
		case fields[0] == "env":
		case strings.has_suffix(line, "RavenAudited.lean"):
			append(&out, "audit compile")
		case len(fields) == 6 && strings.has_suffix(fields[4], "/RavenAudited.olean"):
			append(&out, strings.join({fields[0], fields[1], fields[2], fields[3], "<audit>/RavenAudited.olean", fields[5]}, "\t"))
		case len(fields) > 3 && fields[1] == "--run":
			append(&out, fmt.aprintf("audit run %s", fields[3]))
		case:
			append(&out, line)
		}
	}
	return out[:]
}

count_prefix :: proc(lines: []string, prefix: string) -> int {
	n := 0
	for l in lines {
		if strings.has_prefix(l, prefix) {n += 1}
	}
	return n
}

tool :: proc(name: string) -> string {
	return fmt.aprintf("%s/%s", bin_dir, name)
}

// ------------------------------------------------------------------ tests

test_dispatch :: proc() {
	fmt.println("== dispatch: subcommands, aliases, usage errors ==")
	r := exec({tool("raven"), "help"})
	check_int(r.code, 0, "raven help exit")
	check_contains(r.out, "raven verify", "raven help text")
	check_contains(r.out, "raven skill", "agent skill in help")
	want := read(".agents/skills/raven-builds/SKILL.md")
	check(len(want) > 0, "nonempty skill")
	for folder in ([]string{".codex", ".claude"}) {
		check(read(fmt.aprintf("%s/skills/raven-builds/SKILL.md", folder)) == want, "skill mirrors agree")
	}
	r = exec({tool("raven"), "skill"})
	check(r.code == 0 && r.out == want && r.err == "", "skill is exact markdown")
	r = exec({tool("raven"), "skill", "prompt"})
	check(r.code == 0 && r.out == want && r.err == "", "skill prompt is exact markdown")
	r = exec({tool("raven"), "skill", "unknown"})
	check(r.code == 2 && r.out == "", "invalid skill emits no prompt")
	r = exec({tool("raven")})
	check_int(r.code, 0, "bare raven prints help")
	r = exec({tool("raven"), "nonsense"})
	check_int(r.code, 2, "unknown subcommand exits 2")
	check_contains(r.err, "raven verify", "unknown subcommand prints usage on stderr")
	r = exec({tool("raven"), "version"})
	check_int(r.code, 0, "version exit")

	// Root help names every builds action and separates home from path.
	r = exec({tool("raven"), "--help"})
	for needle in ([]string{"raven home", "raven builds path", "raven builds prepare", "raven builds migrate", "raven builds run --", "raven builds odin", "raven builds tests", "raven formal places|require"}) {
		check_contains(r.out, needle, "root help lists builds commands")
	}
	// Group help: both spellings identical, stdout only, status 0.
	flag := exec({tool("raven"), "builds", "--help"})
	word := exec({tool("raven"), "builds", "help"})
	check(flag.code == 0 && flag.err == "" && flag.out != "", "builds --help succeeds on stdout")
	check(word.code == 0 && word.out == flag.out && word.err == "", "builds help equals builds --help")
	check_contains(flag.out, "path", "builds help lists path")
	check_contains(flag.out, "prepare", "builds help lists prepare")
	check_contains(flag.out, "migrate", "builds help lists migrate")
	check_contains(flag.out, "unlink", "builds help lists unlink")
	check_contains(flag.out, "run -- PROGRAM", "builds help lists run")
	check_contains(flag.out, "raven builds odin build|test PACKAGE", "builds help lists odin")
	check_contains(flag.out, "raven builds tests [--list | --run] [NAME...]", "builds help lists tests")
	check_contains(flag.out, `output="$(raven home)"`, "builds help quotes home capture")
	check_contains(flag.out, `target="$(raven builds path)"`, "builds help quotes path capture")
	check_contains(flag.out, "one managed foreground child", "builds help explains child")
	check_contains(flag.out, "RAVEN_RUN_DIR", "builds help names run directory")
	check_contains(flag.out, "keeps it", "builds help explains failure retention")
	check_contains(flag.out, "raven skill", "builds help points to skill")
	run_help := exec({tool("raven"), "builds", "run", "--help"})
	check(run_help.code == 0 && run_help.err == "" && run_help.out != "", "builds run --help succeeds on stdout")
	check_contains(run_help.out, "run -- PROGRAM", "run help shows syntax")
	check_contains(run_help.out, "retained", "run help explains retention")

	// Usage errors: shared diagnostic for group problems, run syntax for run problems.
	group_bad := [][]string{{"builds"}, {"builds", "bogus"}, {"builds", "--bogus"}, {"builds", "path", "extra"}, {"builds", "--help", "extra"}, {"builds", "help", "extra"}}
	for bad in group_bad {
		argv := make([dynamic]string)
		append(&argv, tool("raven"))
		append(&argv, ..bad)
		r = exec(argv[:])
		check(r.code == 2 && r.out == "", fmt.tprintf("builds usage error %v exits 2 with empty stdout", bad))
		check_contains(r.err, "path, prepare, migrate, unlink, run, odin or tests", fmt.tprintf("builds usage error %v lists actions", bad))
		check_contains(r.err, "raven builds --help", fmt.tprintf("builds usage error %v points to help", bad))
	}
	run_bad := [][]string{{"builds", "run"}, {"builds", "run", "--"}, {"builds", "run", "--bogus"}, {"builds", "run", "--help", "--", "marker"}, {"builds", "run", "--help", "extra"}, {"builds", "run", "--", ""}}
	for bad in run_bad {
		argv := make([dynamic]string)
		append(&argv, tool("raven"))
		append(&argv, ..bad)
		r = exec(argv[:])
		check(r.code == 2 && r.out == "", fmt.tprintf("run usage error %v exits 2 with empty stdout", bad))
		check_contains(r.err, "expected raven builds run -- PROGRAM", fmt.tprintf("run usage error %v keeps run syntax", bad))
	}

	tests_help := exec({tool("raven"), "builds", "tests", "--help"})
	check(tests_help.code == 0 && tests_help.err == "", "builds tests --help succeeds on stdout")
	check_contains(tests_help.out, "raven builds tests [--list | --run] [NAME...]", "builds tests help shows syntax")
	r = exec({tool("raven"), "builds", "tests", "--bogus"})
	check(r.code == 2 && r.out == "", "builds tests usage error exits 2 with empty stdout")
	check_contains(r.err, "raven builds tests [--list | --run] [NAME...]", "builds tests usage error keeps its syntax")
	formal_help := exec({tool("raven"), "formal", "--help"})
	check(formal_help.code == 0 && formal_help.err == "", "formal --help succeeds on stdout")
	check_contains(formal_help.out, "raven formal places [--json]", "formal help lists places")
	check_contains(formal_help.out, "raven formal require [--planned]", "formal help lists require")
	for bad in ([][]string{{"formal"}, {"formal", "bogus"}, {"formal", "places", "--bogus"}, {"formal", "require"}}) {
		argv := make([dynamic]string)
		append(&argv, tool("raven"))
		append(&argv, ..bad)
		r = exec(argv[:])
		check(r.code == 2 && r.out == "", fmt.tprintf("formal usage error %v exits 2 with empty stdout", bad))
		check_contains(r.err, "raven formal places [--json]", fmt.tprintf("formal usage error %v shows syntax", bad))
	}

	for t in ([]string{"ir", "lean", "quint"}) {
		sub := exec({tool("raven"), t, "help"})
		alias := exec({tool(fmt.aprintf("raven-%s", t)), "help"})
		check_int(sub.code, 0, fmt.tprintf("raven %s help", t))
		check_int(alias.code, 0, fmt.tprintf("raven-%s help", t))
		check(sub.out == alias.out && sub.out != "", fmt.tprintf("raven %s and raven-%s print identical usage", t, t))
		check_contains(alias.out, fmt.tprintf("raven-%s", t), "usage names the alias")
		bad := exec({tool(fmt.aprintf("raven-%s", t)), "bogus-command"})
		check_int(bad.code, 2, fmt.tprintf("raven-%s unknown command exits 2", t))
		check(bad.out == "" && bad.err != "", fmt.tprintf("raven-%s usage error goes to stderr", t))
	}
	// The alias form of a subcommand also works: `raven raven-ir help`.
	r = exec({tool("raven"), "raven-ir", "help"})
	check_int(r.code, 0, "raven raven-ir help")
}

test_errors :: proc() {
	fmt.println("== errors: exit codes and diagnostics ==")
	dir := fresh_dir("errors")
	r := exec({tool("raven-lean"), "prove", "no/such/file.lean"})
	check_int(r.code, 2, "missing Lean file exits 2")
	check_contains(r.err, "No such Lean file: no/such/file.lean", "missing Lean file message")

	write(fmt.aprintf("%s/notlean.txt", dir), "x")
	r = exec({tool("raven-lean"), "build", fmt.aprintf("%s/notlean.txt", dir)}, {"RAVEN_TOOL_LEAN=/nonexistent/lean"})
	check_int(r.code, 2, "non-.lean build input exits 2")
	check_contains(r.err, "must end in .lean", "extension message")

	write(fmt.aprintf("%s/bad name.lean", dir), "x")
	r = exec({tool("raven-lean"), "build", fmt.aprintf("%s/bad name.lean", dir)}, {"RAVEN_TOOL_LEAN=/nonexistent/lean"})
	check_int(r.code, 2, "ill-formed module path exits 2")
	check_contains(r.err, "alphanumeric", "module path message")

	r = exec({tool("raven-quint"), "test", "specs/counter.qnt", "safe", "0"})
	check_int(r.code, 2, "traces=0 exits 2")
	r = exec({tool("raven-quint"), "simulate", "specs/counter.qnt", "safe", "3", "abc"})
	check_int(r.code, 2, "non-numeric steps exits 2")
	for bad in ([][]string{{"replay"}, {"codegen"}, {"check-codegen"}, {"shrink"}, {"shrink", "one"}, {"shrink", "a", "b", "c"}}) {
		argv := make([dynamic]string)
		append(&argv, tool("raven-quint"))
		append(&argv, ..bad)
		r = exec(argv[:])
		check_int(r.code, 2, fmt.tprintf("raven-quint %v exits 2", bad))
	}

	// A missing tool is reported as 127, not a crash.
	r = exec({tool("raven-quint"), "check"}, {"PATH=/nonexistent-dir"})
	check_int(r.code, 127, "tool not on PATH exits 127")
	check_contains(r.err, "cannot find \"quint\"", "missing tool message")

	// A failing external tool: its exit code is propagated unchanged.
	make_fakes(dir, {"quint"})
	log := fmt.aprintf("%s/log", dir)
	r = exec(
		{tool("raven-quint"), "check", "a b/spec.qnt"},
		{fmt.aprintf("RAVEN_TOOL_QUINT=%s/fake-quint", dir), fmt.aprintf("RAVEN_FAKE_LOG=%s", log), "RAVEN_FAKE_EXIT=7"},
	)
	check_int(r.code, 7, "external exit code propagated")

	// Unknown IR command never builds the worker.
	r = exec({tool("raven-ir"), "check-nothing"}, nil, dir)
	check_int(r.code, 2, "ir unknown command exits 2")
	check(!os.exists(fmt.aprintf("%s/.raven", dir)), "usage error does not create .raven")
}

test_inputs :: proc() {
	fmt.println("== inputs: argument arrays, spaced paths, defaults (fake tools) ==")
	dir := fresh_dir("inputs")
	output := prepare_fixture(dir)
	make_fakes(dir, {"quint", "odin", "lean"})
	log := fmt.aprintf("%s/log", dir)
	env := []string {
		fmt.aprintf("RAVEN_TOOL_QUINT=%s/fake-quint", dir),
		fmt.aprintf("RAVEN_TOOL_ODIN=%s/fake-odin", dir),
		fmt.aprintf("RAVEN_TOOL_LEAN=%s/fake-lean", dir),
		fmt.aprintf("RAVEN_FAKE_LOG=%s", log),
	}
	run :: proc(argv: []string, env: []string, dir: string) -> Result {
		return exec(argv, env, dir)
	}

	for manifest in ([][2]string{{"m 1", "m one.qnt"}, {"m2", "m two.qnt"}}) {
		write(fmt.aprintf("%s/%s", dir, manifest[1]), "module m {}\n")
		write(fmt.aprintf("%s/%s.json", dir, manifest[0]), fmt.aprintf(`{{"spec":"%s","package":"main","prefix":"p_%s","action":{{"var":"last"}}}}`, manifest[1], manifest[0][len(manifest[0]) - 1:]))
	}
	write(fmt.aprintf("%s/t 1.json", dir), `{"states":[{}]}`)
	os.make_directory_all(fmt.aprintf("%s/bin x", dir))
	make_fakes(fmt.aprintf("%s/bin x", dir), {"run"})
	check(os.rename(fmt.aprintf("%s/bin x/fake-run", dir), fmt.aprintf("%s/bin x/run", dir)) == nil, "name the fake runner")

	// Exercise the PATH fallback with the Quint override cleared.
	self, _ := os.get_executable_path(context.allocator)
	os.make_directory_all(fmt.aprintf("%s/on path", dir))
	check(os.symlink(self, fmt.aprintf("%s/on path/quint", dir)) == nil, "install the fake quint on PATH")
	quint_path := fmt.aprintf("PATH=%s/on path:%s", dir, os.get_env_alloc("PATH", context.allocator))
	with_path := []string{"RAVEN_TOOL_QUINT=", env[1], env[2], env[3], quint_path}

	r := run({tool("raven-quint"), "verify", "my specs/s p.qnt", "--backend", "tlc", "--invariant", "safe"}, env, dir)
	check_int(r.code, 0, "quint verify")
	r = run({tool("raven-quint"), "check"}, env, dir)
	check(r.code == 0, "quint check of the default spec", r.err)
	r = run({tool("raven-quint"), "check", "odd dir/x y.qnt"}, env, dir)
	check(r.code == 0, "quint check of a spaced path", r.err)
	r = run({tool("raven-quint"), "codegen", "m 1.json", "m2.json"}, with_path, dir)
	check(r.code == 0, "codegen of two manifests", r.err)
	check_contains(r.out, "wrote p_1_types.gen.odin", "codegen writes beside the manifest")
	r = run({tool("raven-quint"), "check-codegen", "m 1.json"}, with_path, dir)
	check_int(r.code, 0, "generated files are up to date")
	r = run({tool("raven-quint"), "shrink", "t 1.json", "o 2.json", "--runner", "bin x/run"}, env, dir)
	check_int(r.code, 0, "shrink with an explicit runner")
	check(read(fmt.aprintf("%s/o 2.json", dir)) == "{\"states\":[{}]}\n", "shrunk trace")
	os.remove(fmt.aprintf("%s/o 2.json", dir))
	r = run({tool("raven-quint"), "shrink", "t 1.json", "o 2.json"}, env, dir)
	check_int(r.code, 0, "shrink with the built runner")
	r = run({tool("raven-quint"), "replay", "tr 1.itf.json", "tr2.itf.json"}, env, dir)
	check(r.code == 0, "replay with the rebuilt runner", fmt.tprintf("(exit %d) %s", r.code, r.err))
	lines := tool_lines(log)
	want := []string {
		"fake-quint\tverify\tmy specs/s p.qnt\t--backend\ttlc\t--invariant\tsafe\t--server-endpoint\tlocalhost:",
		"fake-quint\ttypecheck\tspecs/counter.qnt",
		"fake-quint\ttypecheck\todd dir/x y.qnt",
		"quint\ttypecheck\tm one.qnt",
		"quint\ttypecheck\tm two.qnt",
		"quint\ttypecheck\tm one.qnt",
		"run\tprobe",
		fmt.aprintf("fake-odin\tbuild\treplay\t-out:%s/replay", output),
		"replay\tprobe",
		fmt.aprintf("env\tRAVEN_RUNNER_BIN\t%s/replay", output),
		fmt.aprintf("fake-odin\tbuild\treplay\t-out:%s/replay", output),
		"replay\ttr 1.itf.json\ttr2.itf.json",
	}
	check_int(len(lines), len(want), "recorded invocation count")
	for w, i in want {
		got := lines[i] if i < len(lines) else "<missing>"
		if i == 0 {
			port_text := strings.trim_prefix(got, w)
			port, parsed := strconv.parse_int(port_text, 10)
			check(strings.has_prefix(got, w) && parsed && port > 0 && port <= 65535 && port != 8822 && port_text == fmt.tprintf("%d", port), "standalone verify endpoint and argv", got)
		} else {
			check(got == w, fmt.tprintf("invocation %d", i), fmt.tprintf("(got %q, want %q)", got, w))
		}
	}

	os.remove(log)
	r = run({tool("raven"), "quint", "verify", "spec path.qnt", "--backend=tlc", "--server-endpoint=custom:12", "--", "tail value"}, env, dir)
	check_int(r.code, 0, "quint alias explicit endpoint")
	r = run({tool("raven-quint"), "verify", "spec path.qnt", "--backend=apalache", "--server-endpoint", "custom:34"}, env, dir)
	check_int(r.code, 0, "quint explicit endpoint")
	r = run({tool("raven"), "quint", "verify", "spec path.qnt", "--backend=apalache", "--server-endpoint", "custom:56"}, env, dir)
	check_int(r.code, 0, "quint alias split endpoint")
	r = run({tool("raven-quint"), "verify", "spec path.qnt", "--backend=apalache", "--server-endpoint=custom:78"}, env, dir)
	check_int(r.code, 0, "quint standalone equals endpoint")
	lines = log_lines(log)
	check_int(len(lines), 4, "explicit endpoint invocation count")
	if len(lines) == 4 {
		check(lines[0] == "fake-quint\tverify\tspec path.qnt\t--backend=tlc\t--server-endpoint=custom:12\t--\ttail value", "alias preserves argv", lines[0])
		check(lines[1] == "fake-quint\tverify\tspec path.qnt\t--backend=apalache\t--server-endpoint\tcustom:34", "standalone preserves override", lines[1])
		check(lines[2] == "fake-quint\tverify\tspec path.qnt\t--backend=apalache\t--server-endpoint\tcustom:56", "alias preserves split override", lines[2])
		check(lines[3] == "fake-quint\tverify\tspec path.qnt\t--backend=apalache\t--server-endpoint=custom:78", "standalone preserves equals override", lines[3])
	}
	os.remove(log)
	r = run({tool("raven-quint"), "verify", "spec.qnt", "--backend=apalache", "--serverEndpoint", "custom:90"}, env, dir)
	check_int(r.code, 0, "camel split endpoint status")
	r = run({tool("raven"), "quint", "verify", "spec.qnt", "--backend=apalache", "--serverEndpoint=custom:91"}, env, dir)
	check_int(r.code, 0, "camel joined endpoint status")
	lines = log_lines(log)
	check_int(len(lines), 2, "camel endpoint invocation count")
	if len(lines) == 2 {
		check(lines[0] == "fake-quint\tverify\tspec.qnt\t--backend=apalache\t--serverEndpoint\tcustom:90", "camel split endpoint argv", lines[0])
		check(lines[1] == "fake-quint\tverify\tspec.qnt\t--backend=apalache\t--serverEndpoint=custom:91", "camel joined endpoint argv", lines[1])
	}
	os.remove(log)
	r = run({tool("raven-quint"), "verify", "--help"}, env, dir)
	check_int(r.code, 0, "verify help status")
	lines = log_lines(log)
	check_int(len(lines), 1, "verify help invocation count")
	if len(lines) == 1 {check(lines[0] == "fake-quint\tverify\t--help", "verify help unchanged", lines[0])}
	os.remove(log)
	r = run({tool("raven-quint"), "verify", "spec.qnt", "--backend=tlc", "--MAX-STEPS=1", "--maxSteps=2", "--unknown", "value"}, {fmt.aprintf("RAVEN_TOOL_QUINT=%s/fake-quint", dir), fmt.aprintf("RAVEN_FAKE_LOG=%s", log), "RAVEN_FAKE_EXIT=7"}, dir)
	check_int(r.code, 7, "verify propagates Quint failure")
	lines = log_lines(log)
	check_int(len(lines), 1, "verify failure invocation count")
	if len(lines) == 1 {
		prefix := "fake-quint\tverify\tspec.qnt\t--backend=tlc\t--MAX-STEPS=1\t--maxSteps=2\t--unknown\tvalue\t--server-endpoint\tlocalhost:"
		port_text := strings.trim_prefix(lines[0], prefix)
		port, parsed := strconv.parse_int(port_text, 10)
		check(strings.has_prefix(lines[0], prefix) && parsed && port > 0 && port <= 65535 && port_text == fmt.tprintf("%d", port), "verify forwards Quint options", lines[0])
	}
	os.remove(log)
	r = run({tool("raven"), "quint", "verify", "spec.qnt", "--backend=tlc", "--", "tail value"}, env, dir)
	check_int(r.code, 0, "managed separator status")
	lines = log_lines(log)
	check_int(len(lines), 1, "managed separator invocation count")
	if len(lines) == 1 {
		prefix := "fake-quint\tverify\tspec.qnt\t--backend=tlc\t--server-endpoint\tlocalhost:"
		suffix := "\t--\ttail value"
		port_text := strings.trim_suffix(strings.trim_prefix(lines[0], prefix), suffix)
		port, parsed := strconv.parse_int(port_text, 10)
		check(strings.has_prefix(lines[0], prefix) && strings.has_suffix(lines[0], suffix) && parsed && port > 0 && port <= 65535 && port_text == fmt.tprintf("%d", port), "managed endpoint precedes separator", lines[0])
	}

	// A consumer builds raven from its submodule and runs in the app root: nothing of the
	// submodule is needed at run time, and application paths are passed on unchanged.
	os.remove(log)
	write(fmt.aprintf("%s/my spec.qnt", dir), "module m {}\n")
	write(fmt.aprintf("%s/my spec.json", dir), `{"spec":"my spec.qnt","package":"main","prefix":"mine","action":{"var":"last"}}`)
	write(fmt.aprintf("%s/bad trace", dir), `{"states":[{}]}`)
	r = run({tool("raven-quint"), "codegen", "my spec.json"}, with_path, dir)
	check_int(r.code, 0, "application codegen")
	r = run({tool("raven-quint"), "check-codegen", "my spec.json"}, with_path, dir)
	check_int(r.code, 0, "application check-codegen")
	os.make_directory_all(fmt.aprintf("%s/bin", dir))
	make_fakes(fmt.aprintf("%s/bin", dir), {"my exe"})
	check(os.rename(fmt.aprintf("%s/bin/fake-my exe", dir), fmt.aprintf("%s/bin/my exe", dir)) == nil, "name the application runner")
	r = run({tool("raven-quint"), "shrink", "bad trace", "min trace", "--runner", "bin/my exe"}, env, dir)
	check_int(r.code, 0, "application explicit runner")
	check(os.exists(fmt.aprintf("%s/min trace", dir)), "preserve application paths")
	check_contains(read(log), fmt.aprintf("my exe\t%s/shrink.", output), "the application runner is probed")

	// A failing codegen step stops the loop.
	os.remove(log)
	r = run({tool("raven-quint"), "codegen", "m 1.json", "m2.json"}, {env[3], quint_path, "RAVEN_TOOL_QUINT=", "RAVEN_FAKE_EXIT=4"}, dir)
	check_int(r.code, 1, "codegen stops at the first failing manifest")
	check_contains(r.err, "failed (status 4)", "codegen reports the Quint status")
	check_int(len(log_lines(log)), 1, "no manifest runs after a failure")

	// RAVEN_RUNNER selects a differently named runner binary; spaces survive.
	os.remove(log)
	r = run({tool("raven-quint"), "replay", "t.json"}, {env[1], env[3], "RAVEN_RUNNER=pkgs/my runner/"}, dir)
	lines = log_lines(log)
	build_ok := false
	if len(lines) > 0 {
		pre := fmt.aprintf("fake-odin\tbuild\tpkgs/my runner/\t-out:%s/runner.", output)
		suf :: "/runner_my runner"
		l := lines[0]
		if strings.has_prefix(l, pre) && strings.has_suffix(l, suf) {
			token := l[len(pre):len(l) - len(suf)]
			build_ok = len(token) > 0 && !strings.contains_any(token, "/ \t")
		}
	}
	check(build_ok, "RAVEN_RUNNER package and unique output name", fmt.tprintf("%v", lines))
	check(!os.exists(fmt.aprintf("%s/.raven/runner_my runner", dir)), "no shared runner path")

	// The fake installation exposes only the log path to isolated children.
	veil_root := fresh_dir("veil")
	defer os.remove_all(veil_root)
	veil_alias_dir, alias_err := os.make_directory_temp("/tmp", "raven-veil.", context.allocator)
	check(alias_err == nil, "create Veil fixture alias directory", fmt.tprintf("%v", alias_err))
	if alias_err != nil {return}
	defer os.remove_all(veil_alias_dir)
	veil_alias := fmt.aprintf("%s/fixtures", veil_alias_dir)
	link_err := os.symlink(veil_root, veil_alias)
	check(link_err == nil, "link Veil fixture from a plain path", fmt.tprintf("%v", link_err))
	if link_err != nil {return}
	system := "darwin" when ODIN_OS == .Darwin else "linux"
	arch := "arm64" when ODIN_ARCH == .arm64 else "x64"
	home := fmt.aprintf("%s/quint-0.35.1-%s-%s", veil_root, system, arch)
	elan := fmt.aprintf("%s/veil/elan/bin/elan", home)
	_ = os.make_directory_all(fmt.aprintf("%s/veil/elan/bin", home))
	write(elan, "")
	_ = os.chmod(elan, {.Read_User, .Write_User, .Execute_User})
	toolchain := fmt.aprintf("%s/veil/elan/toolchains/leanprover--lean4---v4.35.0/bin", home)
	_ = os.make_directory_all(toolchain)
	_ = os.make_directory_all(fmt.aprintf("%s/tools", home))
	_ = os.symlink("/usr/bin/true", fmt.aprintf("%s/lean", toolchain))
	_ = os.symlink("/usr/bin/true", fmt.aprintf("%s/lake", toolchain))
	_ = os.symlink("/usr/bin/true", fmt.aprintf("%s/tools/git", home))
	workspace := fmt.aprintf("%s/veil/workspace-0123456789abcdef", home)
	for name in ([]string{"Lasso", "Loom", "Qq", "VerifiedHAMT", "aesop", "auto", "batteries", "cvc5",
		"lentil", "proofwidgets", "smt", "veil"}) {
		_ = os.make_directory_all(fmt.aprintf("%s/.lake/packages/%s", workspace, name))
	}
	write(fmt.aprintf("%s/.quint-built", workspace), "")
	lake_args :: `  moreLeanArgs := #["-DmaxRecDepth=4096"] -- Raven Veil` + "\n"
	write(fmt.aprintf("%s/lakefile.lean", workspace), lake_args)
	write(fmt.aprintf("%s/.raven-ready", home), "0.35.1\n" + lake_args)
	write(fmt.aprintf("%s.lock", home), "")
	write(fmt.aprintf("%s/fake.json", home), log)
	_ = os.make_directory_all(fmt.aprintf("%s/specs", dir))
	write(fmt.aprintf("%s/specs/counter.qnt", dir), "module counter {}\n")
	veil_env := make([dynamic]string)
	append(&veil_env, ..env)
	append(&veil_env, fmt.aprintf("RAVEN_VEIL_HOME=%s", veil_alias))
	os.remove(log)
	r = run({tool("raven"), "verify"}, veil_env[:], dir)
	check_int(r.code, 1, "verify with a fake quint stops at the incomplete trace set")
	check_contains(r.err, "Incomplete trace set", "incomplete trace message")
	check_contains(r.out, "holds safe: veil, 4 states", "starter uses Veil")
	lines = log_lines(log)
	check_int(len(lines), 7, "verify ran seven quint invocations")
	if len(lines) == 7 {
		check(lines[0] == "fake-quint\ttypecheck\tspecs/counter.qnt", "verify step 1", lines[0])
		check(lines[1] == "fake-quint\t--version" && lines[2] == "fake-quint\tveil\tstatus", "Veil readiness", fmt.tprintf("%v", lines))
		check(strings.has_prefix(lines[3], "fake-quint\tcompile\t") &&
			strings.contains(lines[3], "/build outputs/") && strings.contains(lines[3], "/veil.") && strings.contains(lines[3], "/sources/") &&
			strings.contains(lines[3], "/specs/counter.qnt\t--target\tjson"), "Veil compiles the source snapshot", lines[3])
		check(strings.has_prefix(lines[4], "fake-quint\ttypecheck\t") && strings.contains(lines[4], "/sources/"), "Veil reads source declarations", lines[4])
		check(strings.contains(lines[5], "\t--backend\tveil\t"), "Veil checks wrapper", lines[5])
		check(strings.has_prefix(lines[6], "fake-quint\trun\tspecs/counter.qnt\t--backend\trust"), "verify step 3", lines[6])
	}
	// verify stops at the first failing step with its exit code.
	os.remove(log)
	r = run({tool("raven"), "verify"}, {env[0], env[3], "RAVEN_FAKE_EXIT=5"}, dir)
	check_int(r.code, 5, "verify propagates the first failure")
	check_int(len(log_lines(log)), 1, "verify stops after the first failing step")

	// Lean: local imports are built first, in order, with the olean directory on LEAN_PATH.
	os.remove(log)
	src := fmt.aprintf("%s/src root", dir)
	write(fmt.aprintf("%s/A.lean", src), "import B\nimport Std.Data\nimport   sub.C -- c\n")
	write(fmt.aprintf("%s/B.lean", src), "import sub.C\n")
	write(fmt.aprintf("%s/sub/C.lean", src), "-- leaf\n")
	write(fmt.aprintf("%s/Unrelated.lean", src), "-- not imported\n")
	cached := fmt.aprintf("%s/oleans x/Unrelated.olean", dir)
	write(cached, "unrelated output")
	r = run({tool("raven-lean"), "prove", fmt.aprintf("%s/A.lean", src)}, {env[2], env[3], fmt.aprintf("RAVEN_LEAN_SRC=%s", src), "RAVEN_LEAN_OLEAN=oleans x"}, dir)
	check_int(r.code, 0, "lean prove with local imports")
	lines = log_lines(log)
	olean := ""
	if len(lines) > 1 {
		olean = strings.trim_prefix(lines[1], "env\tLEAN_PATH\t")
	}
	real_dir, dir_error := os.get_absolute_path(dir, context.allocator)
	check(dir_error == nil && strings.has_prefix(olean, fmt.aprintf("%s/oleans x/verify.", real_dir)), "imports use private Lean directory")
	check(olean != "" && !os.is_directory(olean), "private Lean directory removed")
	check(os.is_file(cached), "proof check preserves other compiled modules")
	wl := []string {
		fmt.aprintf("fake-lean\t-DwarningAsError=true\t--root=%s\t-o\t%s/sub/C.olean\t%s/sub/C.lean", src, olean, src),
		"audit run defs",
		fmt.aprintf("fake-lean\t-DwarningAsError=true\t--root=%s\t-o\t%s/B.olean\t%s/B.lean", src, olean, src),
		"audit run defs",
		fmt.aprintf("fake-lean\t-DwarningAsError=true\t--root=%s\t-o\t<audit>/RavenAudited.olean\t%s/A.lean", src, src),
		"audit run axioms",
	}
	got_lines := audit_lines(lines)
	check_int(len(got_lines), len(wl), "lean prove invocation count")
	for w, i in wl {
		got := got_lines[i] if i < len(got_lines) else "<missing>"
		check(got == w, fmt.tprintf("lean invocation %d", i), fmt.tprintf("(got %q, want %q)", got, w))
	}
	// audit does not compile the file itself.
	os.remove(log)
	r = run({tool("raven-lean"), "audit", fmt.aprintf("%s/B.lean", src)}, {env[2], env[3], fmt.aprintf("RAVEN_LEAN_SRC=%s", src), "RAVEN_LEAN_OLEAN=oleans x"}, dir)
	compiled := 0
	for line in log_lines(log) {
		if strings.has_prefix(line, "fake-lean\t-DwarningAsError=true\t--root") && !strings.has_suffix(line, "RavenAudited.lean") {compiled += 1}
	}
	check_int(compiled, 1, "audit builds only the imported module")
	// olean outside RAVEN_LEAN_SRC is rejected after its imports build.
	write(fmt.aprintf("%s/Outside.lean", dir), "-- none\n")
	r = run({tool("raven-lean"), "olean", fmt.aprintf("%s/Outside.lean", dir)}, {env[2], env[3], fmt.aprintf("RAVEN_LEAN_SRC=%s", src)}, dir)
	check_int(r.code, 2, "olean outside RAVEN_LEAN_SRC exits 2")
	// A failing compile propagates its code.
	r = run({tool("raven-lean"), "prove", fmt.aprintf("%s/B.lean", src)}, {env[2], env[3], fmt.aprintf("RAVEN_LEAN_SRC=%s", src), "RAVEN_FAKE_EXIT=9"}, dir)
	check_int(r.code, 9, "lean failure code propagated")

	// The mise install can include a native toolchain. Only select its Lean executable.
	make_fakes(dir, {"mise"})
	prefix := fmt.aprintf("%s/Lean install", dir)
	lean_name := "lean.exe" when ODIN_OS == .Windows else "lean"
	lean := fmt.aprintf("%s/bin/%s", prefix, lean_name)
	check(os.make_directory_all(dir_of(lean)) == nil, "create mise toolchain fixture")
	check(os.symlink(fmt.aprintf("%s/fake-lean", dir), lean) == nil, "install fake mise Lean")
	path := os.get_env_alloc("PATH", context.allocator)
	os.remove(log)
	r = run({tool("raven-lean"), "prove", "Outside.lean"}, {
		env[3], "RAVEN_TOOL_LEAN=",
		fmt.aprintf("RAVEN_TOOL_MISE=%s/fake-mise", dir),
		fmt.aprintf("RAVEN_FAKE_MISE_PREFIX=%s", prefix),
	}, dir)
	check_int(r.code, 0, "lean prove with mise discovery")
	check_contains(strings.join(audit_lines(log_lines(log)), "\n"), fmt.aprintf("%s\t-DwarningAsError=true\t--root=.\t-o\t<audit>/RavenAudited.olean\tOutside.lean", lean_name), "proof uses mise Lean")
	seen := read(fmt.aprintf("%s/audit-env", prefix))
	check(seen == fmt.aprintf("%s/bin:%s\n%s\n", prefix, path, lean), "Lean receives its own directory before the original PATH, and the selected Lean", seen)
}

test_ir_linked_sources :: proc() {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		dir := fresh_dir("ir-linked")
		prepare_fixture(dir)
		make_fakes(dir, {"odin"})
		write(fmt.aprintf("%s/vendor/raven/cmd.odin", dir), "cmd one")
		write(fmt.aprintf("%s/vendor/raven/args.odin", dir), "args one")
		write(fmt.aprintf("%s/vendor/raven/args2.odin", dir), "args two")
		write(fmt.aprintf("%s/pkg/main.odin", dir), "package p\n")
		os.make_directory_all(fmt.aprintf("%s/ir/cmd", dir))
		os.make_directory_all(fmt.aprintf("%s/ir/args", dir))
		cmd := fmt.aprintf("%s/ir/cmd/main.odin", dir)
		args := fmt.aprintf("%s/ir/args/args.odin", dir)
		check(os.symlink("../../vendor/raven/cmd.odin", cmd) == nil, "link cmd")
		check(os.symlink("../../vendor/raven/args.odin", args) == nil, "link args")
		log := fmt.aprintf("%s/log", dir)
		env := []string{fmt.aprintf("RAVEN_TOOL_ODIN=%s/fake-odin", dir), fmt.aprintf("RAVEN_FAKE_LOG=%s", log)}
		for step in 0..<6 {
			if step == 2 { write(fmt.aprintf("%s/vendor/raven/cmd.odin", dir), "cmd two") }
			if step == 4 {
				os.remove(args)
				check(os.symlink("../../vendor/raven/args2.odin", args) == nil, "retarget args")
			}
			r := exec({tool("raven-ir"), "check", "pkg"}, env, dir)
			check_int(r.code, 0, "linked source check")
			check_int(count_prefix(log_lines(log), "fake-odin\tbuild"), step / 2 + 1, "linked source rebuild and reuse")
			check_int(count_prefix(log_lines(log), "raven-ir\tcheck"), step + 1, "worker dispatched")
		}
		alias := fmt.aprintf("%s/ir/alias", dir)
		write(fmt.aprintf("%s/vendor/raven/extra.odin", dir), "ignored")
		check(os.symlink("../vendor/raven", alias) == nil, "directory alias")
		r := exec({tool("raven-ir"), "check", "pkg"}, env, dir)
		check_int(r.code, 0, "directory alias ignored")
		check_int(count_prefix(log_lines(log), "fake-odin\tbuild"), 3, "directory alias does not rebuild")
		write(fmt.aprintf("%s/vendor/raven/extra.odin", dir), "ignored edit")
		r = exec({tool("raven-ir"), "check", "pkg"}, env, dir)
		check_int(r.code, 0, "directory alias target edit ignored")
		check_int(count_prefix(log_lines(log), "fake-odin\tbuild"), 3, "directory alias target edit does not rebuild")
		stamp := read(fmt.aprintf("%s/.raven/raven-ir.stamp", dir))
		bad := fmt.aprintf("%s/ir/bad.odin", dir)
		targets := make([dynamic]string)
		append(&targets, "missing", "../vendor/raven")
		when ODIN_OS == .Darwin {
			fifo := fmt.aprintf("%s/vendor/raven/pipe", dir)
			check(make_test_fifo(fifo), "create FIFO")
			append(&targets, "../vendor/raven/pipe")
		}
		for target in targets {
			check(os.symlink(target, bad) == nil, "invalid link created")
			before := len(log_lines(log))
			r = exec({tool("raven-ir"), "check", "pkg"}, env, dir)
			check(r.code != 0, "invalid link rejected")
			check_contains(r.err, "cannot fingerprint ir/", "fingerprint diagnostic")
			check_int(count_prefix(log_lines(log)[before:], "raven-ir\t"), 0, "invalid link does not dispatch")
			check(read(fmt.aprintf("%s/.raven/raven-ir.stamp", dir)) == stamp, "stamp unchanged")
			os.remove(bad)
			r = exec({tool("raven-ir"), "check", "pkg"}, env, dir)
			check_int(r.code, 0, "reuse after invalid link removed")
			check_int(count_prefix(log_lines(log), "fake-odin\tbuild"), 3, "no rebuild after invalid link")
		}
	}
}

test_ir_wrapper :: proc() {
	test_ir_linked_sources()
	fmt.println("== ir wrapper: odin check flags, advanced flags, worker freshness (fake odin) ==")
	dir := fresh_dir("ir-fresh")
	output := prepare_fixture(dir)
	make_fakes(dir, {"odin"})
	write(fmt.aprintf("%s/ir/cmd/main.odin", dir), "package main\n")
	write(fmt.aprintf("%s/ir/a.odin", dir), "package ir\nA :: 1\n")
	write(fmt.aprintf("%s/pkg dir/p.odin", dir), "package p\n")
	log := fmt.aprintf("%s/log", dir)
	base_env := []string{fmt.aprintf("RAVEN_TOOL_ODIN=%s/fake-odin", dir), fmt.aprintf("RAVEN_FAKE_LOG=%s", log)}
	ATTR :: "-custom-attribute:raven_checked,raven_wrap,raven_thread"

	r := exec(
		{tool("raven-ir"), "check", "--fragment=advanced", "pkg dir", "pkg dir/p.odin"},
		{base_env[0], base_env[1], "RAVEN_SPEC_ROOT=/spec root", "RAVEN_ODIN_FLAGS=-vet \"-collection:x=/a b\""},
		dir,
	)
	check_int(r.code, 0, "ir check through fakes")
	lines := log_lines(log)
	check_int(count_prefix(lines, fmt.aprintf("fake-odin\tbuild\tir/cmd\t-out:%s/raven-ir.new.", output)), 1, "worker built once")
	check(
		os.exists(fmt.aprintf("%s/.raven/raven-ir", dir)) && os.exists(fmt.aprintf("%s/.raven/raven-ir.stamp", dir)),
		"worker and stamp published",
	)
	check_int(count_prefix(lines, fmt.aprintf("fake-odin\tbuild\tir/cmd\t-out:%s/raven-ir.new.", output)), 1, "build line")
	check(
		fmt.aprintf("fake-odin\tcheck\tpkg dir\t-no-entry-point\t-collection:raven=/spec root\t-vet\t-collection:x=/a b\t%s", ATTR) in set_of(lines),
		"directory operand: no -file, advanced collection, RAVEN_ODIN_FLAGS words",
		fmt.tprintf("%v", lines),
	)
	check(
		fmt.aprintf("fake-odin\tcheck\tpkg dir/p.odin\t-file\t-no-entry-point\t-collection:raven=/spec root\t-vet\t-collection:x=/a b\t%s", ATTR) in set_of(lines),
		"file operand gets -file",
		fmt.tprintf("%v", lines),
	)
	check(lines[len(lines) - 1] == "raven-ir\tcheck\t--fragment=advanced\tpkg dir\tpkg dir/p.odin", "worker receives the original arguments", lines[len(lines) - 1])

	builds :: proc(log: string) -> int {
		return count_prefix(log_lines(log), "fake-odin\tbuild")
	}
	run_again :: proc(env: []string, dir: string) {
		exec({tool("raven-ir"), "dump", "pkg dir"}, env, dir)
	}
	run_again(base_env, dir)
	check_int(builds(log), 1, "unchanged sources: no rebuild")
	advanced_test := fmt.aprintf("%s/ir/adv_tests/case.odin", dir)
	for source in ([]string{"package adv_tests\nA :: 1\n", "package adv_tests\nA :: 2\n"}) {
		write(advanced_test, source)
		run_again(base_env, dir)
		check_int(builds(log), 1, "advanced test source does not rebuild the worker")
	}
	os.remove(advanced_test)
	run_again(base_env, dir)
	check_int(builds(log), 1, "removing an advanced test source does not rebuild the worker")
	// Rewriting identical content (new mtime) does not rebuild; changing content does.
	write(fmt.aprintf("%s/ir/a.odin", dir), "package ir\nA :: 1\n")
	run_again(base_env, dir)
	check_int(builds(log), 1, "same content, new mtime: no rebuild")
	write(fmt.aprintf("%s/ir/a.odin", dir), "package ir\nA :: 2\n")
	run_again(base_env, dir)
	check_int(builds(log), 2, "edited source rebuilds")
	write(fmt.aprintf("%s/ir/sub/adv_tests/new.odin", dir), "package adv_tests\n")
	run_again(base_env, dir)
	check_int(builds(log), 3, "added source rebuilds")
	os.remove(fmt.aprintf("%s/ir/sub/adv_tests/new.odin", dir))
	run_again(base_env, dir)
	check_int(builds(log), 4, "removed source rebuilds")
	run_again(base_env, dir)
	check_int(builds(log), 4, "stable again")
	run_again({base_env[0], base_env[1], "RAVEN_FAKE_VERSION=other-compiler"}, dir)
	check_int(builds(log), 5, "compiler version change rebuilds")
	os.remove(fmt.aprintf("%s/.raven/raven-ir", dir))
	run_again(base_env, dir)
	check_int(builds(log), 6, "missing worker rebuilds")
	os.remove(fmt.aprintf("%s/.raven/raven-ir.stamp", dir))
	run_again(base_env, dir)
	check_int(builds(log), 7, "missing stamp rebuilds")
	r = exec({tool("raven-ir"), "build-worker", "--force"}, base_env, dir)
	check_int(builds(log), 8, "build-worker --force rebuilds")
	r = exec({tool("raven-ir"), "build-worker"}, base_env, dir)
	check_int(builds(log), 8, "build-worker is a no-op when fresh")
	r = exec({tool("raven-ir"), "build-worker", "--bogus"}, base_env, dir)
	check_int(r.code, 2, "build-worker rejects unknown options")

	// RAVEN_IR_NO_ODIN_CHECK skips the compiler gate; a failing gate stops before the worker.
	os.remove(log)
	r = exec({tool("raven-ir"), "check", "pkg dir"}, {base_env[0], base_env[1], "RAVEN_IR_NO_ODIN_CHECK=1"}, dir)
	check_int(count_prefix(log_lines(log), "fake-odin\tcheck"), 0, "RAVEN_IR_NO_ODIN_CHECK skips odin check")
	check_int(count_prefix(log_lines(log), "raven-ir\t"), 1, "worker still runs")
	os.remove(log)
	r = exec({tool("raven-ir"), "check", "pkg dir"}, {base_env[0], base_env[1], "RAVEN_FAKE_ODIN_EXIT=3"}, dir)
	check_int(r.code, 3, "odin check failure code propagated")
	check_int(count_prefix(log_lines(log), "raven-ir\t"), 0, "worker not run after a failed compiler gate")
	os.remove(log)
	r = exec({tool("raven-ir"), "obligations", "pkg dir"}, {base_env[0], base_env[1], "RAVEN_FAKE_EXIT=6"}, dir)
	check_int(r.code, 6, "worker exit code propagated")
	// check-quint: its trailing operand is not an Odin source.
	os.remove(log)
	r = exec({tool("raven-ir"), "check-quint", "pkg dir", "spec x.qnt"}, base_env, dir)
	check_int(count_prefix(log_lines(log), "fake-odin\tcheck\tpkg dir\t"), 1, "check-quint checks the package")
	check_int(count_prefix(log_lines(log), "fake-odin\tcheck\tspec x.qnt"), 0, "check-quint skips the .qnt operand")
	// Failed odin build: the old worker is kept and nothing half-written is published.
	write(fmt.aprintf("%s/ir/a.odin", dir), "package ir\nA :: 3\n")
	before := read(fmt.aprintf("%s/.raven/raven-ir.stamp", dir))
	r = exec({tool("raven-ir"), "build-worker"}, {base_env[0], base_env[1], "RAVEN_FAKE_BUILD_EXIT=1"}, dir)
	check_int(r.code, 1, "failing compiler build fails build-worker")
	check(read(fmt.aprintf("%s/.raven/raven-ir.stamp", dir)) == before, "stamp unchanged after a failed build")
	r = exec({tool("raven-ir"), "check", "pkg dir"}, {base_env[0], base_env[1], "RAVEN_FAKE_BUILD_EXIT=1"}, dir)
	check_int(r.code, 1, "check does not run a worker that failed to build")
	leftovers := 0
	infos, _ := os.read_directory_by_path(fmt.aprintf("%s/.raven", dir), -1, context.allocator)
	for info in infos {
		if strings.contains(info.name, ".new.") {leftovers += 1}
	}
	check_int(leftovers, 0, "no temporary worker files left behind")
}

set_of :: proc(lines: []string) -> map[string]struct{} {
	m := make(map[string]struct{})
	for l in lines {m[l] = {}}
	return m
}

test_real_compilation :: proc() {
	fmt.println("== real tools: odin check, IR worker build, extraction, quint, lean audit ==")
	dir := fresh_dir("real")
	// Spaced paths with the real compiler.
	copy_tree(fmt.aprintf("%s/examples/gate_controller", root), fmt.aprintf("%s/spaced dir/gate controller", dir))
	r := exec({tool("raven-ir"), "check", fmt.aprintf("%s/spaced dir/gate controller", dir)})
	check_int(r.code, 0, "real raven-ir check on a spaced path")
	check_contains(r.out, "ok ", "check output")
	check_contains(r.out, "3 obligations", "gate controller carries three obligations")

	r = exec({tool("raven-ir"), "check", "examples/gate_controller", "tests/ir_corpus/valid/scalars.odin"})
	check_int(r.code, 0, "real check of a package and a file")

	r = exec({tool("raven-ir"), "obligations", "examples/gate_controller"})
	check_int(r.code, 0, "obligations")
	check_contains(r.out, "No_Overflow", "obligation kind")

	// Invalid Odin is rejected by the compiler gate with the compiler's exit code.
	bad := fmt.aprintf("%s/bad.odin", dir)
	write(bad, "package bad\nf :: proc() { x := }\n")
	r = exec({tool("raven-ir"), "check", bad})
	check(r.code != 0, "invalid Odin fails the compiler gate")
	// ... unless the gate is disabled, in which case the fragment check decides.
	r = exec({tool("raven-ir"), "check", bad}, {"RAVEN_IR_NO_ODIN_CHECK=1"})
	check(r.code != 0, "fragment check still rejects unparsable source")
	r = exec({tool("raven-ir"), "check", fmt.aprintf("%s/missing.odin", dir)})
	check(r.code != 0, "missing source fails")

	// Extraction round trip and staleness detection.
	qnt := fmt.aprintf("%s/gate controller.qnt", dir)
	r = exec({tool("raven-ir"), "extract-quint", "examples/gate_controller", "-o", qnt})
	check_int(r.code, 0, "extract-quint -o")
	r = exec({tool("raven-ir"), "check-quint", "examples/gate_controller", qnt})
	check_int(r.code, 0, "check-quint on a fresh extraction")
	write(qnt, strings.concatenate({read(qnt), "\n// edited\n"}))
	r = exec({tool("raven-ir"), "check-quint", "examples/gate_controller", qnt})
	check(r.code != 0, "check-quint rejects an edited file")
	lean_out := fmt.aprintf("%s/Gate Controller.lean", dir)
	r = exec({tool("raven-ir"), "extract-lean", "examples/gate_controller", "-o", lean_out})
	check_int(r.code, 0, "extract-lean -o")
	r = exec({tool("raven-ir"), "check-lean", "examples/gate_controller", lean_out})
	check_int(r.code, 0, "check-lean on a fresh extraction")
	r = exec({tool("raven-ir"), "dump", "examples/gate_controller"})
	check_int(r.code, 0, "dump")
	check(strings.has_prefix(r.out, "{"), "dump prints JSON")

	// Quint: typecheck, simulate with traces, replay through the real runner.
	r = exec({tool("raven-quint"), "verify", "specs/counter.qnt", "--backend", "tlc", "--invariant", "safe", "--max-steps", "6"})
	check_int(r.code, 0, "real standalone managed quint verify")
	r = exec({tool("raven"), "quint", "verify", "--help"})
	check_int(r.code, 0, "real quint alias verify help")
	check_contains(r.out, "verify", "real quint verify help output")
	r = exec({tool("raven-quint"), "check"})
	check_int(r.code, 0, "quint typecheck of the default spec")
	r = exec({tool("raven-quint"), "test", "specs/counter.qnt", "safe", "2", "8", "3"})
	check_int(r.code, 0, "quint run + replay through the Odin runner")
	check_contains(r.out, "Replayed 2 traces", "replay count")
	check_contains(r.out, "(seed 3)", "seed reported")
	r = exec({tool("raven-quint"), "simulate", "specs/counter.qnt", "safe", "2", "5"})
	check_int(r.code, 0, "simulate")
	r = exec({tool("raven-quint"), "check-codegen", "examples/counter_declarative/raven.model.json"})
	check_int(r.code, 0, "check-codegen of the checked-in model")
	check_contains(r.out, "up to date", "codegen freshness")
	r = exec({tool("raven-quint"), "replay", fmt.aprintf("%s/missing trace.itf.json", dir)})
	check(r.code != 0, "replay of a missing trace fails")

	// Lean: the audit of the verified core (a full build is covered by RAVEN_CLI_TEST_SLOW).
	r = exec({tool("raven-lean"), "audit", "proofs/Verified.lean"})
	check_int(r.code, 0, "real lean axiom audit")
	check_contains(r.out, "axiom audit ok", "audit output")
	r = exec({tool("raven-lean"), "audit", "tests/lean_negative/CustomAxiom.lean"})
	check(r.code != 0, "audit rejects a custom axiom")
}

test_slow_lean :: proc() {
	if os.get_env_alloc("RAVEN_CLI_TEST_SLOW", context.allocator) != "1" {
		fmt.println("== skipped: real raven-lean build (set RAVEN_CLI_TEST_SLOW=1) ==")
		return
	}
	fmt.println("== real raven-lean build into an isolated output directory ==")
	dir := fresh_dir("lean-build")
	env := []string{fmt.aprintf("RAVEN_LEAN_OUT=%s/out dir", dir)}
	r := exec({tool("raven-lean"), "build"}, env)
	check_int(r.code, 0, "raven-lean build with checked-in bindings")
	check(os.exists(fmt.aprintf("%s/out dir/app", dir)), "Odin binary built")
	r = exec({tool("raven-lean"), "run"}, env)
	check_int(r.code, 0, "raven-lean run")
	check_contains(r.out, "edge-value checks passed", "run output")
	// A stale checked-in bindings file is reported and exits 1.
	stale := fmt.aprintf("%s/stale.odin", dir)
	write(stale, "package lean_odin\n")
	r = exec({tool("raven-lean"), "build"}, {env[0], fmt.aprintf("RAVEN_LEAN_BINDINGS=%s", stale)})
	check_int(r.code, 1, "stale bindings exit 1")
	check_contains(r.err, "Review ABI changes", "stale bindings message")
	// `bindings` rewrites them.
	r = exec({tool("raven-lean"), "bindings"}, {env[0], fmt.aprintf("RAVEN_LEAN_BINDINGS=%s", stale)})
	check_int(r.code, 0, "raven-lean bindings")
	check(read(stale) == read(fmt.aprintf("%s/lean-odin/lean.odin", root)), "regenerated bindings equal the checked-in file")
}

test_bootstrap :: proc() {
	fmt.println("== clean bootstrap: odin build cli, self-link, worker build in a fresh tree ==")
	dir := fresh_dir("bootstrap")
	tree := fmt.aprintf("%s/clean tree", dir)
	copy_tree(fmt.aprintf("%s/cli", root), fmt.aprintf("%s/cli", tree))
	copy_tree(fmt.aprintf("%s/ir", root), fmt.aprintf("%s/ir", tree))
	// The binary embeds these.
	for name in ([]string{"support", "formal", "reuse", "quint-odin", "lean-odin", "tests/parity_native/spec"}) {
		copy_tree(fmt.aprintf("%s/%s", root, name), fmt.aprintf("%s/%s", tree, name))
	}
	// ir/ir_test.odin imports the gate controller example, so the compiler parses it too.
	copy_tree(fmt.aprintf("%s/examples/gate_controller", root), fmt.aprintf("%s/examples/gate_controller", tree))
	os.make_directory_all(fmt.aprintf("%s/bin", tree))
	check(!os.exists(fmt.aprintf("%s/.raven", tree)), "fresh tree has no .raven")

	r := exec({"odin", "build", "cli", "-out:bin/raven"}, nil, tree)
	check(r.code == 0, "odin build cli in a clean tree", r.err)
	for name in ([]string{"raven"}) {
		check(os.exists(fmt.aprintf("%s/bin/%s", tree, name)), "binary exists")
	}
	r = exec({fmt.aprintf("%s/bin/raven", tree), "self-link"}, nil, tree)
	check_int(r.code, 0, "self-link")
	for name in ([]string{"raven-ir", "raven-lean", "raven-quint"}) {
		p := fmt.aprintf("%s/bin/%s", tree, name)
		check(os.exists(p), fmt.tprintf("alias %s created", name))
		out := exec({p, "help"}, nil, tree)
		check(out.code == 0 && strings.contains(out.out, name), fmt.tprintf("alias %s runs as itself", name))
	}
	// Re-running self-link replaces the aliases.
	r = exec({fmt.aprintf("%s/bin/raven", tree), "self-link"}, nil, tree)
	check_int(r.code, 0, "self-link is idempotent")

	prepare_fixture(tree)
	r = exec({fmt.aprintf("%s/bin/raven-ir", tree), "build-worker"}, nil, tree)
	check(r.code == 0, "worker builds in a clean tree", r.err)
	check(os.exists(fmt.aprintf("%s/.raven/raven-ir", tree)), "worker under .raven")
	write(fmt.aprintf("%s/probe/p.odin", tree), "package probe\n\nadd :: proc(a, b: u8) -> u8 { return a + b }\n")
	r = exec({fmt.aprintf("%s/bin/raven-ir", tree), "check", "probe"}, nil, tree)
	check(r.code == 0 && strings.contains(r.out, "ok probe"), "freshly built worker runs and checks a package", r.err)

	// No shell anywhere in the CLI sources.
	infos, _ := os.read_directory_by_path(fmt.aprintf("%s/cli", root), -1, context.allocator)
	for info in infos {
		if !strings.has_suffix(info.name, ".odin") || strings.has_suffix(info.name, "_test.odin") {continue}
		text := read(fmt.aprintf("%s/cli/%s", root, info.name))
		for banned in ([]string{"\"sh\"", "\"bash\"", "\"/bin/sh\"", "\"-c\", \""}) {
			check(!strings.contains(text, banned), fmt.tprintf("%s has no shell invocation (%s)", info.name, banned))
		}
	}
}

main :: proc() {
	if log := os.get_env_alloc("RAVEN_FAKE_LOG", context.allocator); log != "" {
		fake_main(log)
	}
	if base(os.args[0]) == "fake-quint" {
		home := os.get_env_alloc("QUINT_HOME", context.allocator)
		log := read(fmt.aprintf("%s/fake.json", home))
		if log != "" {fake_main(log)}
		os.exit(1)
	}
	cwd, _ := os.get_working_directory(context.allocator)
	root = cwd
	bin := "bin/raven"
	if len(os.args) > 1 {
		bin = os.args[1]
	}
	abs_bin := bin if strings.has_prefix(bin, "/") else fmt.aprintf("%s/%s", root, bin)
	bin_dir = abs_bin[:strings.last_index_byte(abs_bin, '/')]
	if !os.exists(abs_bin) {
		fmt.eprintfln("%s not found; build it first (mise run build:cli)", abs_bin)
		os.exit(2)
	}
	test_dispatch()
	test_errors()
	test_inputs()
	test_ir_wrapper()
	test_bootstrap()
	test_real_compilation()
	test_slow_lean()
	fmt.printfln("\n%d checks passed, %d failed", passed, failures)
	os.exit(1 if failures > 0 else 0)
}
