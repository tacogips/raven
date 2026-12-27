#+build windows
package main

import "../formal"

// Project mode needs POSIX; cmd_verify refuses before anything is planned.
run_plan :: proc(plan: formal.Plan, dir: string, jobs: int) -> (results: []Part_Result, ok: bool) {
	return nil, false
}
