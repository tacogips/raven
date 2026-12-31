#+build windows
package main

import "../formal"

// Project mode needs POSIX; cmd_verify refuses before anything is planned.
run_plan :: proc(plan: formal.Plan, budget: formal.Budget, dir: string, jobs: int, reuse_state: ^Verify_Reuse, slot_count: int, inherited_slot: string) -> (results: []Part_Result, ok: bool) {
	return nil, false
}

verify_system :: proc() -> string {return ""}
