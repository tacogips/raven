#+build windows
package main

import "core:os"

errno_value_missing :: proc() -> int {return 2}
errno_value_denied :: proc() -> int {return 5}

run_captured :: proc(argv: []string, env: []string = nil) -> (result: Captured, err: Text_Error) {
	export_output()
	state, stdout, stderr, exec_err := os.process_exec({command = argv, env = env}, context.allocator)
	if exec_err != nil {return {}, os_error(errno_of(exec_err), argv[0])}
	return Captured{state.exit_code, stdout, stderr}, {}
}
