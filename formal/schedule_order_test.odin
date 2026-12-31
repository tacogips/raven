#+test
#+feature dynamic-literals
package formal

import "core:mem"
import "core:mem/virtual"
import "core:testing"

@(test)
schedule_orders_lean_imports :: proc(t: ^testing.T) {
	zero, two, three := [1]int{0}, [1]int{2}, [1]int{3}
	after := [6][]int{3 = zero[:], 5 = two[:]}
	imported := [6][]int{1 = three[:]}
	ms := [6]i64{1, 9, 4, 2, 10, 6}
	expected := [6]i64{12, 9, 10, 11, 10, 6}
	order, ok := schedule_order(after[:], imported[:], ms[:], context.allocator)
	defer schedule_order_destroy(&order, context.allocator)
	if !testing.expect(t, ok && len(order.chain) == len(expected)) {return}
	for want, i in expected {testing.expect_value(t, order.chain[i], want)}
	imported[3] = imported[1]
	_, ok = schedule_order(after[:], imported[:], ms[:], context.allocator)
	testing.expect(t, !ok)
	one := [1]int{1}
	imported[3] = one[:]
	_, ok = schedule_order(after[:], imported[:], ms[:], context.allocator)
	testing.expect(t, !ok)
	imported[3] = nil
	ms = {max(i64), -9, 0, max(i64), 0, 0}
	for n in 1 ..= 7 {
		fault := Order_Alloc_Fault{n, context.allocator}
		// lifetime: fault outlives construction and destruction in this iteration.
		allocator := mem.Allocator{fail_order_allocation, &fault}
		timed, made := schedule_order(after[:], imported[:], ms[:], allocator)
		if n <= 6 {testing.expect(t, !made && timed.chain == nil && timed.imported == nil)}
		else {
			testing.expect(t, made)
			if made {
				testing.expect_value(t, timed.chain[0], i64(2 * SCHEDULE_DAY_MS))
				testing.expect_value(t, timed.chain[1], i64(0))
			}
		}
		schedule_order_destroy(&timed, allocator)
	}
}

Order_Alloc_Fault :: struct {remaining: int, backing: mem.Allocator}

fail_order_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                              old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	// lifetime: the test owns the fault counter until it destroys the schedule order.
	fault := cast(^Order_Alloc_Fault)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fault.remaining -= 1
		if fault.remaining == 0 {return nil, .Out_Of_Memory}
	}
	return fault.backing.procedure(fault.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
schedule_order_exhaustive :: proc(t: ^testing.T) {
	for n in 1 ..= 4 {
		needs, waits: [4][4]int
		after, imported: [4][]int
		for graph in 0 ..< 1 << uint(n * (n - 1) / 2) {
			bit := 0
			for part in 0 ..< n {
				count := 0
				for previous in 0 ..< part {
					if graph & (1 << uint(bit)) != 0 {needs[part][count] = previous; count += 1}
					bit += 1
				}
				after[part] = needs[part][:count]
			}
			for import_graph in 0 ..< 1 << uint(n * (n - 1)) {
				bit = 0
				for part in 0 ..< n {
					count := 0
					for previous in 0 ..< n {
						if part == previous {continue}
						if import_graph & (1 << uint(bit)) != 0 {waits[part][count] = previous; count += 1}
						bit += 1
					}
					imported[part] = waits[part][:count]
				}
				for ms in ([2][4]i64{{}, {2, 7, 1, 3}}) {
					ms_copy := ms
					order, ordered := schedule_order(after[:n], imported[:n], ms_copy[:n], context.allocator)
					if !ordered {break}
					defer schedule_order_destroy(&order, context.allocator)
					s, made := schedule_make(after[:n], n, context.allocator, order)
					if !testing.expect(t, made) {return}
					defer schedule_destroy(&s, context.allocator)
					for outcomes in 0 ..< 1 << uint(n) {
						want: [4]State
						for part in 0 ..< n {
							want[part] = .Passed if outcomes & (1 << uint(part)) != 0 else .Failed
							for need in after[part] {
								if want[need] != .Passed {want[part] = .Blocked; break}
							}
						}
						for jobs in 1 ..= n {
							// explore copies the schedule and its states before changing either.
							s.jobs = jobs
							x := Exhaustive{after = after[:n], outcomes = outcomes, want = want, jobs = jobs, ok = true}
							explore(&x, s)
							if !x.ok || x.ends == 0 {
								testing.expectf(t, false, "n=%d needs=%d imports=%d outcomes=%d jobs=%d", n, graph, import_graph, outcomes, jobs)
								return
							}
						}
					}
				}
			}
		}
	}
}

@(test)
discover_lean_import_order :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)
	sources := []Source{
		{path = "proofs/L.lean", kind = .Lean},
		{path = "proofs/P.lean", kind = .Lean, text = "theorem p : True := trivial", imports = {"proofs.L", "proofs.E"}},
		{path = "proofs/E.lean", kind = .Lean, text = "-- raven-ir extract-lean (raven-ir/1 lean)\n-- source: pkg\nnamespace E\n"},
		{path = "pkg/impl.odin", kind = .Odin, text = "package pkg"},
		{path = "a/L.lean", kind = .Lean},
		{path = "b/L.lean", kind = .Lean},
		{path = "C.lean", kind = .Lean, text = "theorem c : True := trivial", imports = {"a.L", "b.L"}},
		{path = "nest/F.lean", kind = .Lean},
		{path = "nest/A.lean", kind = .Lean, text = "theorem a : True := trivial", imports = {"F"}},
		{path = "B.lean", kind = .Lean, text = "theorem b : True := trivial", imports = {"nest.F", "nest.Explicit"}},
		{path = "nest/Explicit.lean", kind = .Lean},
	}
	config := Config{lean_roots = {{"nest/Explicit.lean", "nest"}}}
	plan, problems, err := discover(sources, config, nil, allocator)
	if !testing.expect(t, err == nil && len(problems) == 0 && len(plan.unresolved) == 0) {return}
	for want in ([]struct {kind: Part_Kind, path, root: string, imports: []string}{
		{.Proof, "proofs/P.lean", ".", {"proofs/L.lean", "proofs/E.lean"}},
		{.Definitions, "proofs/L.lean", ".", {}},
		{.Vectors, "proofs/E.lean", ".", {"proofs/E.lean"}},
		{.Definitions, "a/L.lean", ".", {}},
		{.Definitions, "b/L.lean", ".", {}},
		{.Proof, "C.lean", ".", {"a/L.lean", "b/L.lean"}},
		{.Definitions, "nest/F.lean", "nest", {}},
		{.Proof, "nest/A.lean", "nest", {"nest/F.lean"}},
		{.Proof, "B.lean", ".", {}},
		{.Definitions, "nest/Explicit.lean", "nest", {}},
	}) {
		found := false
		for part in plan.parts {
			if part.kind != want.kind || part.path != want.path {continue}
			found = true
			testing.expect_value(t, part.root, want.root)
			testing.expect_value(t, len(part.imported), len(want.imports))
			for dep, i in part.imported {
				if i < len(want.imports) {testing.expect_value(t, plan.parts[dep].path, want.imports[i])}
			}
		}
		testing.expectf(t, found, "missing %v %s", want.kind, want.path)
	}
	// C only has import edges. They never add parts to a selection.
	selected, issues, select_err := discover(sources, config, {"C.lean"}, allocator)
	if testing.expect(t, select_err == nil && len(issues) == 0 && len(selected.parts) == 1) {
		testing.expect(t, len(selected.parts[0].imported) == 0)
	}
}
