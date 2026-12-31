#+test
package main

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"

@(test)
lean_verified_wire :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	hex := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	absolute := "C:/run/L.olean" when ODIN_OS == .Windows else "/run/L.olean"
	row := fmt.aprintf("module %s %s proofs/L.lean\t%s\n", hex, hex, absolute)
	head := LEAN_VERIFIED_HEADER + "root .\nkeep\n"
	body := strings.concatenate({head, row})
	manifest, ok := lean_verified_parse(strings.concatenate({body, verified_sum_line(body)}))
	testing.expect(t, ok && manifest.root == "." && manifest.keep && manifest.rows["proofs/L.lean"].path == absolute)
	for edit in ([11][2]string{
		{"raven-lean-modules 1", "raven-lean-modules 2"}, {"root .\n", ""}, {"keep", "other"},
		{absolute, "relative/L.olean"}, {"L.olean", "L\x01.olean"},
		{"proofs/L.lean", "proofs/../L.lean"}, {"proofs/L.lean", "Lean/L.lean"},
		{"proofs/L.lean", "Init/L.lean"}, {"proofs/L.lean", "Std/L.lean"},
		{"proofs/L.lean", "Lake/L.lean"}, {"0123", "A123"},
	}) {
		bad, _ := strings.replace_all(body, edit[0], edit[1])
		_, valid := lean_verified_parse(strings.concatenate({bad, verified_sum_line(bad)}))
		testing.expectf(t, !valid, "accepted %q", bad)
	}
	other, _ := strings.replace_all(row, "proofs/L.lean", "Proofs/l.lean")
	bad := strings.concatenate({body, other})
	for text in ([2]string{strings.concatenate({bad, verified_sum_line(bad)}), strings.concatenate({body, "sum ", hex, "\n"})}) {
		_, valid := lean_verified_parse(text)
		testing.expect(t, !valid)
	}
}

@(test)
verify_times_wire :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	body := VERIFY_TIMES_HEADER + "1 proof P.lean\n86400000 proof Q.lean\n"
	values, ok := verify_times_parse(strings.concatenate({body, verified_sum_line(body)}), context.allocator)
	testing.expect(t, ok && values["proof P.lean"] == 1 && values["proof Q.lean"] == 86400000)
	for row in ([8]string{"0 proof P.lean\n", "01 proof P.lean\n", "86400001 proof P.lean\n",
	                      "-1 proof P.lean\n", "+1 proof P.lean\n", "1 proof \x7f\n",
	                      "2 proof P.lean\n3 proof P.lean\n", "2\n"}) {
		bad := strings.concatenate({VERIFY_TIMES_HEADER, row})
		_, valid := verify_times_parse(strings.concatenate({bad, verified_sum_line(bad)}), context.allocator)
		testing.expectf(t, !valid, "accepted %q", row)
	}
	for bad in ([2]string{body, strings.concatenate({"foreign\n", verified_sum_line("foreign\n")})}) {
		_, valid := verify_times_parse(bad, context.allocator)
		testing.expect(t, !valid)
	}
	b := strings.builder_make()
	for i in 0 ..= VERIFY_TIMES_LABELS {fmt.sbprintf(&b, "1 proof %d\n", i)}
	many := strings.concatenate({VERIFY_TIMES_HEADER, strings.to_string(b)})
	_, accepted := verify_times_parse(strings.concatenate({many, verified_sum_line(many)}), context.allocator)
	testing.expect(t, !accepted)
	oversize, alloc_err := make([]byte, VERIFY_TIMES_LIMIT + 1, context.allocator)
	if testing.expect(t, alloc_err == nil) {
		_, accepted = verify_times_parse(string(oversize), context.allocator)
		testing.expect(t, !accepted)
	}
}
