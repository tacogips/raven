#+test
package formal

import "core:mem/virtual"
import "core:testing"

@(test)
simulated_definitions :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	simulated := #load("veil_testdata/simulated.json", string)
	testing.expect(t, simulated_definition(simulated, "r", "falseProperty"))
	for name in ([?]string{"never", "flag", "far", "lam", "tp", "r::falseProperty", ""}) {
		testing.expectf(t, !simulated_definition(simulated, "r", name), "accepted %q", name)
	}
	for main in ([?]string{"", "wrong"}) {
		testing.expect(t, !simulated_definition(simulated, main, "falseProperty"))
	}
	testing.expect(t, !simulated_definition(simulated[:len(simulated)/2], "r", "falseProperty"))
	for invalid in ([?]string{
		`{"errors":[{}],"modules":[{"name":"r","declarations":[{"kind":"def","name":"x","qualifier":"val","expr":{"kind":"bool"}}]}]}`,
		`{"modules":[{"name":"r","declarations":[{"kind":"def","name":"x","qualifier":"val"}]}]}`,
		`{"modules":[{"name":"r"},{"name":"r","declarations":[{"kind":"def","name":"x","qualifier":"val","expr":{"kind":"bool"}}]}]}`,
		`{"modules":[{"name":"r","declarations":[{"name":"x"},{"kind":"def","name":"x","qualifier":"val","expr":{"kind":"bool"}}]}]}`,
	}) {
		testing.expect(t, !simulated_definition(invalid, "r", "x"))
	}
}
