package main

import "core:mem"
import "core:os"
import "core:strings"
import "../reuse"
import rule "../reuse/rule"

RAVEN_STORE_MB :: u64(512)

// lifetime: the caller's allocator owns dir.
raven_store_dir :: proc(allocator: mem.Allocator) -> (dir: string, problem: string) {
	attempt: Attempt
	policy, ok := policy_dir(&attempt, ".")
	if !ok {return "", attempt.err.message}
	parent, _ := os.split_path(policy.target)
	for component in ([3]string{"shared", "raven", "v1"}) {
		next, alloc_err := strings.concatenate({parent, "/", component}, allocator)
		if alloc_err != nil {return "", "cannot allocate the shared store path"}
		if !reuse.private_directory(next, true, allocator) {return next, "not a private directory"}
		parent = next
	}
	return parent, ""
}

cmd_builds_keep_self :: proc(args: []string) -> int {
	usage :: "expected raven builds keep-self KEY"
	if len(args) != 1 {return fail(EXIT_USAGE, usage)}
	key, valid := reuse.parse_digest(args[0])
	if !valid {return fail(EXIT_USAGE, usage)}
	when ODIN_OS == .Windows {return fail(EXIT_FAILURE, "raven builds keep-self needs POSIX")}

	limit, soft, code := program_store_limit(RAVEN_STORE_MB)
	if code != 0 {return code}
	allocator := context.allocator
	dir, problem := raven_store_dir(allocator)
	if problem != "" {return fail(EXIT_FAILURE, "program store %s: %s", dir, problem)}
	exe, exe_err := os.get_executable_path(allocator)
	if exe_err != nil {return fail(EXIT_FAILURE, "cannot locate the running binary: %v", exe_err)}
	store := reuse.Program_Store{dir = dir, limit = limit, soft = soft}
	fault: reuse.Program_Fault
	work, work_err := reuse.work_begin(store, "raven", allocator, &fault)
	if work_err != .None {return odin_program_error(store, work_err, &fault)}
	defer reuse.work_discard(&work)
	if copy_err := os.copy_file(work.program, exe); copy_err != nil {
		return fail(EXIT_FAILURE, "cannot copy Raven to %s: %v", work.program, copy_err)
	}
	program, err := reuse.program_publish(store, &work, rule.record_of(.Passed, {known = true, key = key}),
	                                      "raven", "raven", allocator, fault = &fault)
	if err != .None {return odin_program_error(store, err, &fault)}
	reuse.program_close(&program)
	return 0
}
