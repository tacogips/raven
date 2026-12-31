#+test
package reuse

import "core:mem"
import "core:testing"

@(test)
bundle_round_trip :: proc(t: ^testing.T) {
	allocator := context.allocator
	binary := [3]byte{0, 255, 10}
	files := [2]Bundle_File{{"random/zero.itf.json", {}}, {"runs/bytes.itf.json", binary[:]}}
	wire, err := bundle_encode(files[:], allocator)
	if !testing.expect(t, err == nil) {return}
	defer delete(wire, allocator)
	read, ok := bundle_decode(wire, allocator)
	if !testing.expect(t, ok && len(read) == len(files)) {return}
	defer delete(read, allocator)
	for file, i in read {
		testing.expect_value(t, file.name, files[i].name)
		testing.expect_value(t, string(file.data), string(files[i].data))
	}
	for invalid in ([?]string{
		"", "raven-bundle 2 0\n", "raven-bundle 1 01\n", "raven-bundle 1 +1\n",
		"raven-bundle 1 18446744073709551616\n", "raven-bundle 1 1\n",
		"raven-bundle 1 1\n18446744073709551616 random/x.itf.json\n",
		"raven-bundle 1 1\n01 random/x.itf.json\na", "raven-bundle 1 1\n+1 random/x.itf.json\na",
		"raven-bundle 1 1\n2 random/x.itf.json\na", "raven-bundle 1 1\n0 random/x.itf.json",
		"raven-bundle 1 1\n0 random/../x.itf.json\n", "raven-bundle 1 1\n0 /x.itf.json\n",
		"raven-bundle 1 1\n0 foo/bar.itf.json\n", "raven-bundle 1 1\n0 random/.x.itf.json\n",
		"raven-bundle 1 1\n0 random/x.itf\n", "raven-bundle 1 1\n0 runs/a\x7f.itf.json\n",
		"raven-bundle 1 1\n0 runs/a\x01.itf.json\n", "raven-bundle 1 1\n0 runs/a.itf.json\nx",
		"raven-bundle 1 2\n0 runs/a.itf.json\n0 runs/a.itf.json\n",
		"raven-bundle 1 2\n0 runs/a.itf.json\n0 random/a.itf.json\n",
	}) {
		bad, valid := bundle_decode(transmute([]byte)invalid, allocator)
		defer delete(bad, allocator)
		testing.expectf(t, !valid && len(bad) == 0, "accepted %q", invalid)
	}
	bad, bad_err := bundle_encode({{"random/../x.itf.json", nil}}, allocator)
	defer delete(bad, allocator)
	testing.expect(t, len(bad) == 0 && bad_err != nil)
	larger, limit_err := bundle_encode(files[:], allocator, len(wire)-1)
	defer delete(larger, allocator)
	testing.expect(t, len(larger) == 0 && limit_err != nil)
	// lifetime: both fault allocators borrow their stack state through the call.
	fault := Fault{allocator = allocator, at = 1}
	failing := mem.Allocator{fail_alloc, &fault}
	no_wire, no_wire_err := bundle_encode(files[:], failing)
	defer delete(no_wire, failing)
	testing.expect(t, len(no_wire) == 0 && no_wire_err == .Out_Of_Memory)
	fault.calls = 0
	no_files, no_files_ok := bundle_decode(wire, failing)
	defer delete(no_files, failing)
	testing.expect(t, len(no_files) == 0 && !no_files_ok)
}

@(test)
bundle_pack_limits :: proc(t: ^testing.T) {
	allocator := context.allocator
	payload, alloc_err := make([]byte, 1024*1024, allocator)
	if !testing.expect(t, alloc_err == nil) {return}
	defer delete(payload, allocator)
	wire, encode_err := bundle_encode({{"random/one.itf.json", payload}}, allocator)
	if !testing.expect(t, encode_err == nil) {return}
	defer delete(wire, allocator)
	packed, result := bundle_pack(wire, len(wire), allocator)
	if !testing.expect(t, result == .Done) {return}
	defer delete(packed)
	testing.expect(t, len(packed) < len(wire))
	unpacked, ok := bundle_unpack(packed[:], len(wire), allocator)
	defer delete(unpacked)
	testing.expect(t, ok && string(unpacked[:]) == string(wire))
	for limit in ([?]int{len(wire)-1, 0, -1}) {
		out, accepted := bundle_unpack(packed[:], limit, allocator)
		defer delete(out)
		testing.expectf(t, !accepted && out == nil, "accepted output limit %d", limit)
	}
	small, small_result := bundle_pack(wire, 8, allocator)
	defer delete(small)
	testing.expect(t, small_result == .Too_Large && small == nil)
	packed[len(packed)-1] ~= 1
	for damaged in ([?][]byte{nil, packed[:len(packed)-1], packed[:]}) {
		out, accepted := bundle_unpack(damaged, len(wire), allocator)
		defer delete(out)
		testing.expect(t, !accepted && out == nil)
	}
	packed[len(packed)-1] ~= 1
	for pack in ([?]bool{true, false}) {
		for at in 1..=150 {
			fault := Fault{allocator = allocator, at = at}
			// lifetime: fault lives through compression and deletion of any output.
			failing := mem.Allocator{fail_alloc, &fault}
			out: [dynamic]byte
			accepted: bool
			if pack {
				pack_result: Pack_Result
				out, pack_result = bundle_pack(wire, len(wire), failing)
				accepted = pack_result == .Done
			} else {
				out, accepted = bundle_unpack(packed[:], len(wire), failing)
			}
			testing.expect(t, accepted == (fault.calls < at))
			delete(out)
			if fault.calls < at {break}
		}
	}
}
