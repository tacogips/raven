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
		// Use the same interpreter to prepare and to remove the directory.
		// Tool overrides belong to the requested program's environment.
		python, found := find_tool("python3.13", false)
		if !found {python, found = find_tool("python3", false)}
		if !found {
			return fail(EXIT_NOT_FOUND, "cannot find Python for verification storage")
		}
		python = absolute(python)
		if code := build_paths("prepare", python); code != 0 {return code}
		return run_in_private_directory(python, args[1:])
	}
}

// Share the bootstrap path resolver with mise. Isolated Python never imports
// modules from the caller's checkout. Existing builds need no helper process.
build_paths :: proc(action: string, interpreter := "") -> int {
	script :: #load("build_paths.py", string)
	// macOS can put its pre-tomllib /usr/bin/python3 ahead of mise.
	python := interpreter
	if python == "" {
		found: bool
		python, found = find_tool("python3.13")
		if !found {python = "python3"}
	}
	args := []string{python, "-I", "-B", "-c", script, "--project", ".", ""}
	switch action {
	case "home": args[7] = "--print-home"
	case "path": args[7] = "--print-path"
	case "prepare": return run(args[:7], allow_tool_override = interpreter == "")
	case "migrate": args[7] = "--migrate"
	case: return fail(EXIT_USAGE, BUILDS_ACTIONS)
	}
	return run(args)
}

// Accept only the physical run directory created by builds run for this checkout.
managed_run_root :: proc() -> string {
	when ODIN_OS == .Windows {return ""} else {
		root, err := os.get_absolute_path(".raven", context.allocator)
		if err != nil {return ""}
		hint := os.get_env_alloc("RAVEN_RUN_DIR", context.allocator)
		prefix := strings.concatenate({root, "/run."})
		if !strings.has_prefix(hint, prefix) || len(hint) != len(prefix) + 16 {return ""}
		for c in transmute([]byte)hint[len(prefix):] {
			if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {return ""}
		}
		info, stat_err := os.lstat(hint, context.allocator)
		if stat_err != nil || info.type != .Directory {return ""}
		return hint
	}
}
