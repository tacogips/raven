#+test
package main

import "core:mem/virtual"
import "core:testing"

// A part that asks for a tool first may do so under its own arena. The answer must not live there.
@(test)
test_reuse_tool_info_outlives_a_part :: proc(t: ^testing.T) {
	command, part: virtual.Arena
	testing.expect(t, virtual.arena_init_growing(&command) == nil)
	defer virtual.arena_destroy(&command)
	testing.expect(t, virtual.arena_init_growing(&part) == nil)
	defer virtual.arena_destroy(&part)

	state := Verify_Reuse{allocator = virtual.arena_allocator(&command)}
	{
		context.allocator = virtual.arena_allocator(&part)
		reuse_tool_info(&state, .Evaluator)
	}
	testing.expect_value(t, part.total_used, 0)
	testing.expect(t, state.tools[.Evaluator].loaded && state.tools[.Evaluator].root != "")
}
