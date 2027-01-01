package main

import "core:testing"
import "../formal"

@(test)
verify_shared_kinds :: proc(t: ^testing.T) {
	expected := [formal.Part_Kind]bool{
		.Setup = true, .Tool = true, .Extraction = true, .Build = true,
		.Check = true, .Vectors = true, .Replay = true,
		.Bindings = false, .Codegen = false, .Proof = false, .Definitions = false,
		.Model = false, .Refute = false,
	}
	for local, kind in expected {
		testing.expectf(t, kind_is_local(kind) == local, "%v: expected local = %v", kind, local)
	}
}
