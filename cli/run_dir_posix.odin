#+build !windows
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Pin both directories until the foreground program and cleanup have returned.
// In particular a deleted/recreated leaf cannot reuse the inode being checked.
run_in_private_directory :: proc(python: string, args: []string) -> int {
	root, root_err := os.get_absolute_path(".raven", context.allocator)
	slot, slot_err := os.lstat(".raven", context.allocator)
	if root_err != nil || slot_err != nil || slot.inode == 0 {
		return fail(EXIT_FAILURE, "cannot resolve Raven output")
	}
	flags := posix.O_Flags{.DIRECTORY, .NOFOLLOW, .CLOEXEC}
	parent := posix.open(strings.clone_to_cstring(root), flags)
	if parent < 0 {
		return fail(EXIT_FAILURE, "cannot open Raven output %s", root)
	}
	defer posix.close(parent)
	base: posix.stat_t
	if posix.fstat(parent, &base) != .OK || base.st_ino == 0 {
		return fail(EXIT_FAILURE, "cannot identify Raven output %s", root)
	}

	name := fmt.aprintf("run.%016x", rand.uint64())
	leaf := strings.clone_to_cstring(name)
	dir := join_path(root, name)
	if posix.mkdirat(parent, leaf, {.IRUSR, .IWUSR, .IXUSR}) != .OK {
		return fail(EXIT_FAILURE, "cannot create private verification directory %s", dir)
	}
	child := posix.openat(parent, leaf, flags)
	if child < 0 {
		return fail(EXIT_FAILURE, "cannot open private verification directory %s", dir)
	}
	defer posix.close(child)
	owned: posix.stat_t
	if posix.fstat(child, &owned) != .OK || owned.st_ino == 0 {
		return fail(EXIT_FAILURE, "cannot identify verification directory %s", dir)
	}

	code := run(args, extra_env = {fmt.aprintf("RAVEN_RUN_DIR=%s", dir)}, allow_tool_override = false)
	keep := os.get_env_alloc("RAVEN_KEEP_TEST_SCRATCH", context.allocator) == "1"
	if code != 0 {
		fmt.eprintfln("Retained verification output: %s", dir)
		return code
	}
	// shutil.rmtree(dir_fd=...) handles nested links without traversing them.
	action := "keep" if keep else "remove"
	cleanup := run({
		python, "-I", "-B", "-c", #load("run_dir.py", string), action, name,
		fmt.aprintf("%d", slot.device), fmt.aprintf("%d", slot.inode),
		fmt.aprintf("%d", base.st_dev), fmt.aprintf("%d", base.st_ino),
		fmt.aprintf("%d", owned.st_dev), fmt.aprintf("%d", owned.st_ino),
	}, allow_tool_override = false)
	if cleanup != 0 {
		return fail(EXIT_FAILURE, "could not verify or remove private output %s", dir)
	}
	if keep {
		fmt.eprintfln("Retained verification output: %s", dir)
	}
	return 0
}
