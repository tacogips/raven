package main

import "core:fmt"
import "core:os"
import "core:strings"

cmd_builds_run :: proc(args: []string) -> int {
	if len(args) == 1 && args[0] == "--help" {
		fmt.println(BUILDS_RUN_USAGE)
		return 0
	}
	if len(args) < 2 || args[0] != "--" || args[1] == "" {
		return fail(EXIT_USAGE, "expected raven builds run -- PROGRAM [ARG...]")
	}
	when ODIN_OS == .Windows {
		return fail(EXIT_FAILURE, "private verification runs require POSIX directory handles")
	} else {
		if code := build_paths("prepare"); code != 0 {return code}
		return run_in_private_directory(args[1:])
	}
}

// run. and 16 of [0-9a-f]
is_run_name :: proc(name: string) -> bool {
	if len(name) != 20 || !strings.has_prefix(name, "run.") {return false}
	for c in transmute([]byte)name[4:] {
		if !is_ascii_digit(c) && !(c >= 'a' && c <= 'f') {return false}
	}
	return true
}

// Accept only the physical run directory created by builds run for this checkout.
managed_run_root :: proc() -> string {
	when ODIN_OS == .Windows {return ""} else {
		root, err := os.get_absolute_path(".raven", context.allocator)
		if err != nil {return ""}
		hint := os.get_env_alloc("RAVEN_RUN_DIR", context.allocator)
		prefix := strings.concatenate({root, "/"})
		if !strings.has_prefix(hint, prefix) || !is_run_name(hint[len(prefix):]) {return ""}
		info, stat_err := os.lstat(hint, context.allocator)
		if stat_err != nil || info.type != .Directory {return ""}
		return hint
	}
}
