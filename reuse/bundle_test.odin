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
