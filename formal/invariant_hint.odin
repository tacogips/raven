package formal

import "core:mem"

@(private)
MISSING_INVARIANT_PREFIX :: "has init and step but no invariant "

@(private)
default_invariant_hint :: proc(allocator: mem.Allocator, path, invariant: string, values: []string) -> (string, mem.Allocator_Error) {
	has_inv := has(values, "inv")
	has_invariant := has(values, "invariant")
	suffix := ""
	switch {
	case has_inv && has_invariant:
		suffix = ". Candidates to review: inv, invariant"
	case has_inv:
		suffix = ". Candidate to review: inv"
	case has_invariant:
		suffix = ". Candidate to review: invariant"
	}
	return cat(allocator, MISSING_INVARIANT_PREFIX, invariant, ". Set models.", path, ".invariant in raven.json", suffix)
}
