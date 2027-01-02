package main

// Shared helpers: tool lookup, process spawning with argument arrays (never a shell),
// small filesystem and string utilities.
//
// Ownership: every allocation uses context.allocator, which main() points at a growing
// virtual arena that is released when the command finishes. Strings returned by these
// helpers are therefore valid for the whole command and must not be freed individually.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"


EXIT_FAILURE :: 1
EXIT_USAGE :: 2
EXIT_NOT_EXECUTABLE :: 126
EXIT_NOT_FOUND :: 127

PATH_SEP :: ';' when ODIN_OS == .Windows else ':'

// Prints "raven: message" to stderr and returns the exit code to propagate.
fail :: proc(code: int, format: string, args: ..any) -> int {
	fmt.eprint("raven: ")
	fmt.eprintfln(format, ..args)
	return code
}

// Writes text to stdout and fails when the stream rejects or truncates it.
write_stdout :: proc(text: string) -> int {
	n, err := os.write_string(os.stdout, text)
	if err != nil || n != len(text) {
		return fail(EXIT_FAILURE, "cannot write stdout: %v", err)
	}
	return 0
}

// ---------------------------------------------------------------- tools

// RAVEN_TOOL_<NAME> (dashes become underscores) overrides where a tool is found; tests use
// it to substitute fakes for tools that must not run (Apalache/TLC, the full suite).
tool_env_name :: proc(name: string) -> string {
	upper := strings.to_upper(name)
	b := strings.builder_make()
	strings.write_string(&b, "RAVEN_TOOL_")
	for r in upper {
		strings.write_rune(&b, '_' if r == '-' || r == '.' else r)
	}
	return strings.to_string(b)
}

has_path_separator :: proc(s: string) -> bool {
	return strings.contains_rune(s, '/') || (ODIN_OS == .Windows && strings.contains_rune(s, '\\'))
}

find_tool :: proc(name: string, allow_tool_override := true) -> (path: string, ok: bool) {
	if allow_tool_override {
		if override := os.get_env_alloc(tool_env_name(name), context.allocator); override != "" {
			return override, true
		}
	}
	if has_path_separator(name) {
		return name, true
	}
	path_var := os.get_env_alloc("PATH", context.allocator)
	for dir in strings.split(path_var, fmt.tprintf("%c", PATH_SEP)) {
		d := dir if dir != "" else "."
		candidate := join_path(d, name)
		if is_executable_file(candidate) {
			return candidate, true
		}
		when ODIN_OS == .Windows {
			if is_executable_file(strings.concatenate({candidate, ".exe"})) {
				return strings.concatenate({candidate, ".exe"}), true
			}
		}
	}
	return "", false
}

// ---------------------------------------------------------------- processes

exit_code_of :: proc(state: os.Process_State) -> int {
	if state.exited {
		return state.exit_code
	}
	return 128 + state.signal
}

// Environment of this process with KEY=VALUE pairs added or replaced.
env_with :: proc(extra: []string, removed: []string = nil) -> []string {
	export_output()
	current, err := os.environ(context.allocator)
	if err != nil {out_of_memory()}
	out, alloc_err := env_merge(current, extra, removed)
	if alloc_err != nil {out_of_memory()}
	return out
}

// lifetime: the command allocator owns the slice and the callers own the entries.
env_merge :: proc(current, extra, removed: []string) -> ([]string, mem.Allocator_Error) {
	out, err := make([]string, len(current)+len(extra)+1)
	if err != nil {return nil, err}
	count := 0
	outer: for entry in current {
		at := strings.index_byte(entry, '=')
		if at < 0 {continue}
		key := entry[:at]
		for name in removed {
			if key == name {continue outer}
		}
		for e in extra {
			name := e[:strings.index_byte(e, '=')]
			if key == name {continue outer}
		}
		out[count] = entry
		count += 1
	}
	count += copy(out[count:], extra)
	return out[:count], nil
}

// Runs argv[0] with the remaining arguments, inheriting stdio, and returns its exit code
// (128+signal if it was killed). `stdout` may redirect standard output into a file.
// extra_env holds KEY=VALUE pairs added to the inherited environment.
run :: proc(argv: []string, stdout: ^os.File = nil, extra_env: []string = nil, allow_tool_override := true, stderr: ^os.File = nil) -> int {
	export_output()
	exe, found := find_tool(argv[0], allow_tool_override)
	if !found {
		return fail(
			EXIT_NOT_FOUND,
			"cannot find %q on PATH (run through `mise exec --` or `mise run`)",
			argv[0],
		)
	}
	command := make([]string, len(argv))
	copy(command, argv)
	command[0] = exe
	desc := os.Process_Desc {
		command = command,
		stdin   = os.stdin,
		stdout  = stdout if stdout != nil else os.stdout,
		stderr  = stderr if stderr != nil else os.stderr,
	}
	if len(extra_env) > 0 {
		desc.env = env_with(extra_env)
	}
	process, start_err := os.process_start(desc)
	if start_err != nil {
		return fail(EXIT_NOT_EXECUTABLE, "cannot start %q: %v", exe, start_err)
	}
	code, waited := wait_exit_code(process)
	if !waited {
		return fail(EXIT_FAILURE, "waiting for %q failed", exe)
	}
	return code
}

// Runs a command, capturing stdout; stderr is forwarded to ours.
run_capture :: proc(argv: []string) -> (out: string, code: int) {
	export_output()
	exe, found := find_tool(argv[0])
	if !found {
		return "", EXIT_NOT_FOUND
	}
	command := make([]string, len(argv))
	copy(command, argv)
	command[0] = exe
	state, stdout, stderr, err := os.process_exec(os.Process_Desc{command = command}, context.allocator)
	if err != nil {
		return "", EXIT_NOT_EXECUTABLE
	}
	if len(stderr) > 0 {
		os.write(os.stderr, stderr)
	}
	return string(stdout), exit_code_of(state)
}

// ---------------------------------------------------------------- strings and paths

join_path :: proc(a, b: string) -> string {
	if a == "" {
		return b
	}
	if strings.has_suffix(a, "/") {
		return strings.concatenate({a, b})
	}
	return strings.concatenate({a, "/", b})
}

is_absolute :: proc(p: string) -> bool {
	if strings.has_prefix(p, "/") {
		return true
	}
	return ODIN_OS == .Windows && len(p) > 2 && p[1] == ':'
}

absolute :: proc(p: string) -> string {
	if is_absolute(p) {
		return p
	}
	cwd, err := os.get_working_directory(context.allocator)
	if err != nil {
		return p
	}
	return join_path(cwd, strings.trim_prefix(p, "./"))
}

trim_trailing_slashes :: proc(p: string) -> string {
	s := p
	for len(s) > 1 && s[len(s) - 1] == '/' {
		s = s[:len(s) - 1]
	}
	return s
}

basename :: proc(p: string) -> string {
	s := trim_trailing_slashes(p)
	i := strings.last_index_byte(s, '/')
	if ODIN_OS == .Windows {
		i = max(i, strings.last_index_byte(s, '\\'))
	}
	return s[i + 1:] if i >= 0 else s
}

dirname :: proc(p: string) -> string {
	s := trim_trailing_slashes(p)
	i := strings.last_index_byte(s, '/')
	if i < 0 {
		return "."
	}
	if i == 0 {
		return "/"
	}
	return s[:i]
}

// Splits like a shell word list without expansion: whitespace separates, '...' and "..."
// group (so RAVEN_ODIN_FLAGS can carry paths with spaces); there is no escaping.
split_flags :: proc(s: string) -> []string {
	out := make([dynamic]string)
	cur := strings.builder_make()
	in_word := false
	quote: rune
	for r in s {
		switch {
		case quote != 0:
			if r == quote {quote = 0} else {strings.write_rune(&cur, r)}
		case r == '"' || r == '\'':
			quote = r
			in_word = true
		case r == ' ' || r == '\t' || r == '\n' || r == '\r':
			if in_word {
				append(&out, strings.clone(strings.to_string(cur)))
				strings.builder_reset(&cur)
				in_word = false
			}
		case:
			strings.write_rune(&cur, r)
			in_word = true
		}
	}
	if in_word {
		append(&out, strings.clone(strings.to_string(cur)))
	}
	return out[:]
}

is_positive_int :: proc(s: string) -> bool {
	if len(s) == 0 || s[0] < '1' || s[0] > '9' {
		return false
	}
	for c in transmute([]byte)s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------- filesystem

mkdir_p :: proc(path: string) -> bool {
	if os.is_directory(path) {
		return true
	}
	return os.make_directory_all(path) == nil
}

read_text :: proc(path: string) -> (string, bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return "", false
	}
	return string(data), true
}

// Relative paths (slash separated) of every regular file below `root` with the suffix.
walk_files :: proc(root, suffix: string, out: ^[dynamic]string, prefix := "", include_file_links := false, skip_dir := "") -> bool {
	infos, err := os.read_directory_by_path(root, -1, context.allocator)
	if err != nil {
		return false
	}
	for info in infos {
		rel := join_path(prefix, info.name) if prefix != "" else info.name
		full := join_path(root, info.name)
		if info.type == .Directory {
			if rel != skip_dir && !walk_files(full, suffix, out, rel, include_file_links, skip_dir) {
				return false
			}
		} else if info.type == .Regular && strings.has_suffix(info.name, suffix) {
			append(out, rel)
		} else {
			when ODIN_OS == .Darwin || ODIN_OS == .Linux {
				if include_file_links && info.type == .Symlink && strings.has_suffix(info.name, suffix) {
					if !ir_link_is_regular(full) { return false }
					append(out, rel)
				}
			}
		}
	}
	return true
}

sorted :: proc(items: []string) -> []string {
	slice.sort(items)
	return items
}

// FNV-1a, 64 bit: a content fingerprint for build freshness (not for security).
Fnv :: struct {
	h: u64,
}

fnv_new :: proc() -> Fnv {
	return Fnv{0xcbf29ce484222325}
}

fnv_bytes :: proc(f: ^Fnv, data: []byte) {
	for b in data {
		f.h = (f.h ~ u64(b)) * 0x100000001b3
	}
}

fnv_string :: proc(f: ^Fnv, s: string) {
	fnv_bytes(f, transmute([]byte)s)
	// Length-prefix-free separator so ("ab","c") and ("a","bc") differ.
	fnv_bytes(f, []byte{0})
}

// Runs an already resolved program. A non-nil env replaces the caller's
// environment. The Veil cache is held while the child remains live.
run_prepared :: proc(argv, env: []string, directory: string, stdout: ^os.File = nil, stderr: ^os.File = nil,
	tick: time.Duration = 0, cache := "") -> int {
	process, err := os.process_start({
		command = argv, env = env, working_dir = directory, stdin = os.stdin,
		stdout = stdout if stdout != nil else os.stdout,
		stderr = stderr if stderr != nil else os.stderr,
	})
	if err != nil {return fail(EXIT_NOT_EXECUTABLE, "cannot start %q: %v", argv[0], err)}
	if tick > 0 {
		for {
			state, waited := os.process_wait(process, tick)
			if waited == .Timeout {
				veil_cache_dates(cache, time.now(), false)
				continue
			}
			if waited == nil {
				return 128 + state.signal if state.signal != 0 else state.exit_code
			}
			break
		}
	}
	code, ok := wait_exit_code(process)
	if !ok {return fail(EXIT_NO_VERDICT, "waiting for %q failed", argv[0])}
	return code
}
