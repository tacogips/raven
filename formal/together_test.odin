package formal

import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

@(test)
together_report :: proc(t: ^testing.T) {
	names := []string{"a", "b"}
	a :: "not(a) was observed in 0 trace(s) out of 5 explored (0.00%)\n"
	b :: "not(b) was observed in 5 trace(s) out of 5 explored (100.00%)\n"
	for good in ([]string{a+b, "Observations:\n"+b+a}) {
		counts, ok := witness_report(good, names, 5, context.allocator)
		defer delete(counts)
		testing.expect(t, ok && slice.equal(counts, []int{0, 5}), good)
	}
	for bad in ([]string{
		"", a, a+b+a, "\x1b[0m"+a+b,
		a+"not(b) was observed in -1 trace(s) out of 5 explored (0.00%)\n",
		a+"not(b) was observed in 6 trace(s) out of 5 explored (100.00%)\n",
		a+"not(b) was observed in 5 trace(s) out of 6 explored (83.33%)\n",
	}) {
		counts, ok := witness_report(bad, names, 5, context.allocator)
		defer delete(counts)
		testing.expect(t, !ok && counts == nil, bad)
	}
}

@(test)
together_sources :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil {
		testing.fail(t)
		return
	}
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)
	main :: `module m {
		import lib.* from "./lib"
		val a = false
		val b = false
		// Int in a comment
		val c = "Nat"
	}`
	names := []string{"a", "b", "imported", "lib::imported"}
	result, err := witness_names({main, "module lib { val imported = true }"}, main, "m", names, allocator)
	testing.expect(t, err == nil && slice.equal(result, []string{"a", "b"}))
	for source in ([]string{"module lib { val imported = Int }", "module lib { val imported = Nat }"}) {
		result, err = witness_names({main, source}, main, "m", names, allocator)
		testing.expect(t, err == nil && len(result) == 0, source)
	}
}

@(test)
together_discovery :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil {
		testing.fail(t)
		return
	}
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)
	model :: `{
		var x: int
		action init = x' = 0
		action other = x' = 1
		action step = x' = x
		val safe = true
		val a = false
		val b = false
	}`
	sources := []Source{{path = "m.qnt", kind = .Quint, text = "module m "+model+"\nmodule n "+model}}
	configs := []Model_Config{
		{refute = {"a", "b"}},
		{refute = {"a"}, seed = 77},
		{refute = {"a"}, init = "other"},
		{refute = {"a"}, main = "n"},
		{invariant = "a"},
	}
	plan, problems, err := discover(sources, {models = {{path = "m.qnt", configs = configs}}}, nil, allocator)
	testing.expect(t, err == nil && len(problems) == 0)
	group_counts: [Tool]int
	for part, i in plan.parts {
		if part.kind != .Tool {continue}
		if !group_tool(part.tool) {continue}
		group_counts[part.tool] += 1
		runs, alloc_err := make([]bool, len(plan.parts), allocator)
		if alloc_err != nil {testing.fail(t); return}
		for &run in runs {run = true}
		names, count, names_err := together_names(plan, runs, i, allocator)
		testing.expect(t, names_err == nil && count == 2, "different selectors entered one group")
		expected := []string{"a", "b"} if part.tool == .Witnesses else {"safe", "a"}
		testing.expect(t, slice.equal(names, expected))
	}
	testing.expect(t, group_counts[.Witnesses] == 1 && group_counts[.Simulations] == 1)
}

@(test)
together_model :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil {
		testing.fail(t)
		return
	}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	old :: #load("veil_testdata/joined-0.35.0.json", string)
	new :: #load("veil_testdata/joined-0.35.1.json", string)
	checked :: #load("veil_testdata/joined-typecheck-0.35.1.json", string)
	request := Request{invariants = {"safe"}}
	baseline, _, problem := wrapper(old, request, "./m")
	testing.expectf(t, problem == "" && baseline != "", "baseline wrapper: %s", problem)
	actual, _, join_problem := wrapper(new, request, "./m", modules = checked)
	testing.expectf(t, join_problem == "" && actual == baseline, "joined wrapper disagrees: %s", join_problem)
	testing.expect(t, refute_definition(new, "safe", checked))
	testing.expect(t, !refute_definition(new, "missing", checked))

	for patch in ([][2]string{
		{`"errors":[]`, `"errors":[{}]`},
		{`"name":"m","declarations":`, `"name":"other","declarations":`},
		{`"name":"lib","declarations":`, `"name":"m","declarations":`},
		{`"name":"safe","qualifier":`, `"name":"q::safe","qualifier":`},
	}) {
		changed, replaced := strings.replace_all(checked, patch[0], patch[1])
		testing.expect(t, replaced, patch[0])
		result, issue := joined_model(new, changed)
		testing.expect(t, result == nil && issue != "", patch[1])
	}
	bad_addition, _ := strings.replace_all(new, `"kind":"def","name":"q::init"`, `"kind":"var","name":"q::init"`)
	bad_compile, _ := strings.replace_all(new, `"errors":[]`, `"errors":[{}]`)
	for broken in ([]string{bad_addition, bad_compile}) {
		result, issue := joined_model(broken, checked)
		testing.expect(t, result == nil && issue != "", issue)
	}
}
