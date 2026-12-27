#+build !windows
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Pin both directories until the foreground program and cleanup have returned.
// In particular a deleted/recreated leaf cannot reuse the inode being checked.
run_in_private_directory :: proc(args: []string) -> int {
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
	if err := finish_run(name, keep, slot, base, owned); err != "" {
		write_stderr(strings.concatenate({"Raven verification storage: ", err, "\n"}))
		return fail(EXIT_FAILURE, "could not verify or remove private output %s", dir)
	}
	if keep {
		fmt.eprintfln("Retained verification output: %s", dir)
	}
	return 0
}

// Check the live directory handles before removing a run; "" on success.
finish_run :: proc(name: string, keep: bool, slot: os.File_Info, base, owned: posix.stat_t) -> string {
	REPLACED :: "verification directory was replaced"
	if !is_run_name(name) {return "invalid run name or action"}
	current: posix.stat_t
	if posix.lstat(".raven", &current) != .OK {return os_error(last_errno(), ".raven").message}
	if u64(current.st_dev) != u64(slot.device) || u64(current.st_ino) != u64(slot.inode) {return REPLACED}
	parent := posix.open(".raven", posix.O_Flags{.DIRECTORY, .CLOEXEC})
	if parent < 0 {return os_error(last_errno(), ".raven").message}
	defer posix.close(parent)
	opened: posix.stat_t
	if posix.fstat(parent, &opened) != .OK {return os_error(last_errno(), ".raven").message}
	if opened.st_dev != base.st_dev || opened.st_ino != base.st_ino {return REPLACED}
	leaf := strings.clone_to_cstring(name)
	child: posix.stat_t
	if posix.fstatat(parent, leaf, &child, {.SYMLINK_NOFOLLOW}) != .OK {return os_error(last_errno(), name).message}
	if child.st_dev != owned.st_dev || child.st_ino != owned.st_ino {return REPLACED}
	if keep {return ""}
	contents := posix.openat(parent, leaf, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if contents < 0 {return os_error(last_errno(), name).message}
	if err := remove_contents(contents, name); err.kind != "" {return err.message}
	if posix.unlinkat(parent, leaf, {.REMOVEDIR}) != .OK {return os_error(last_errno(), name).message}
	return ""
}
