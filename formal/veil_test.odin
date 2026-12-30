package formal

import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

@(test)
veil_choose_requests :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	Case :: struct {args: []string, path: Engine_Path, engine: Engine}
	valid := []Case{
		{nil, .Information, .Veil}, {{"--help"}, .Information, .Veil},
		{{"help"}, .Information, .Veil}, {{"--version"}, .Information, .Veil},
		{{"m.qnt", "--invariant", "safe"}, .Automatic, .Veil},
		{{"--init=other", "m.qnt", "--step=step8", "--invariant=A,B"}, .Automatic, .Veil},
		{{"m.qnt", "--invariants", "A", "lib::B"}, .Automatic, .Veil},
		{{"m.qnt", "--max-steps=8"}, .As_Given, .Apalache},
		{{"m.qnt", "--max-steps", "8", "--invariant", "A"}, .As_Given, .Apalache},
		{{"m.qnt", "--backend", "tlc", "--x", "--", "--backend"}, .As_Given, .Tlc},
		{{"m.qnt", "--backend=apalache", "--temporal", "safe"}, .As_Given, .Apalache},
		{{"m.qnt", "--backend=veil", "--max-steps", "8"}, .As_Given, .Veil},
	}
	for c in valid {
		choice, issue := choose(c.args)
		testing.expect(t, issue == "" && choice.path == c.path && choice.engine == c.engine, issue)
	}
	invalid := [][]string{
		{"m.qnt"}, {"m.qnt", "n.qnt", "--invariant", "A"}, {"m", "--invariant", "A"},
		{"--invariant", "A"}, {"m.qnt", "--invariant", "A,A"}, {"m.qnt", "--invariants"},
		{"m.qnt", "--invariant", ""}, {"m.qnt", "--invariant", "n < 5"},
		{"m.qnt", "--invariant", "true"}, {"m.qnt", "--invariant", "false"},
		{"m.qnt", "--invariant", "lib::"}, {"m.qnt", "--invariant", "lib::true"},
		{"m.qnt", "--init", "false", "--invariant", "A"}, {"m.qnt", "--step", "true", "--invariant", "A"},
		{"m.qnt", "--main", "A", "--main=B", "--invariant", "A"},
		{"m.qnt", "--backend"}, {"m.qnt", "--backend="}, {"m.qnt", "--backend=x"},
		{"m.qnt", "--backend=veil", "--backend", "tlc"}, {"m.qnt", "--", "--backend=tlc"},
		{"m.qnt", "--max-steps"}, {"m.qnt", "--max-steps=0"}, {"m.qnt", "--max-steps=-1"},
		{"m.qnt", "--max-steps=x"}, {"m.qnt", "--max-steps=1.5"}, {"m.qnt", "--max-steps=2", "--max-steps=3"},
	}
	for args in invalid {
		_, issue := choose(args)
		testing.expect(t, issue != "", strings.join(args, " "))
	}
	for option in ([]string{"--temporal", "--inductive-invariant", "--tlc-config", "--out", "--observation", "--proofs", "--state-constraints", "--verbosity", "--search-observations"}) {
		for bound in ([][]string{nil, {"--max-steps", "8"}}) {
			args := make([dynamic]string)
			append(&args, "m.qnt", "--invariant", "A", option, "value")
			append(&args, ..bound)
			_, issue := choose(args[:])
			testing.expect(t, strings.contains(issue, "explicit engine"), option)
		}
	}
	r, issue := refute_request({"x.qnt", "s::A", "--main=M", "--init", "init8", "--step=step8"})
	testing.expect(t, issue == "" && r.main == "M" && r.init == "init8" && r.step == "step8" && r.invariants[0] == "s::A")
	_, issue = refute_request({"x.qnt", "A", "--max-steps", "8"})
	testing.expect(t, issue != "")
}

@(test)
veil_verdict_contract :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	TRACE :: `[{"id":0,"kind":"app","opcode":"Rec","args":[{"kind":"str","value":"x"},{"kind":"int","value":18446744073709551615}]}]`
	VIOLATION :: `{"status":"violation","violated":["raven_inv1"],"trace":`+TRACE+`}`
	Case :: struct {code: int, text: string, status: Verdict_Status, simulator: bool}
	cases := []Case{
		{0, `{"status":"ok","exploredStates":4}`, .Holds, false},
		{0, `{"status":"ok","exploredStates":0}`, .No_Verdict, false},
		{0, `{"status":"ok"}`, .No_Verdict, false},
		{0, `{"status":"ok","exploredStates":4,"violated":["raven_inv1"]}`, .No_Verdict, false},
		{1, `{"status":"ok","exploredStates":4}`, .No_Verdict, false},
		{0, `{"status":"ok","status":"ok","exploredStates":4}`, .No_Verdict, false},
		{0, `{"status":"ok","exploredStates":4,"errors":[{}]}`, .No_Verdict, false},
		{0, `{"status":"ok","exploredStates":4,"errors":""}`, .No_Verdict, false},
		{0, `{"status":"ok","exploredStates":4,"violated":""}`, .No_Verdict, false},
		{0, `{"status":"failure","exploredStates":4}`, .No_Verdict, false},
		{1, VIOLATION, .Violated, false},
		{0, VIOLATION, .No_Verdict, false}, {143, VIOLATION, .No_Verdict, false},
		{1, `{"status":"violation","violated":["raven_inv1"],"trace":[]}`, .No_Verdict, false},
		{1, `{"status":"violation","violated":["raven_inv1"]}`, .No_Verdict, false},
		{1, `{"status":"error","violated":["raven_inv1"],"trace":`+TRACE+`}`, .No_Verdict, false},
		{1, `{"status":"violation","violated":["other"],"trace":`+TRACE+`}`, .No_Verdict, false},
		{1, `{"status":"violation","violated":[],"trace":`+TRACE+`}`, .No_Verdict, false},
		{1, `{"status":"violation","violated":["raven_defined"],"trace":`+TRACE+`}`, .Undefined, false},
		{1, `{"status":"violation","violated":["raven_inv1","raven_defined"],"trace":`+TRACE+`}`, .Violated, false},
		{1, `{"status":"violation","violated":["raven_defined","raven_inv1"],"trace":`+TRACE+`}`, .Violated, false},
		{1, `{"status":"violation","violated":["raven_inv1","raven_inv1"],"trace":`+TRACE+`}`, .No_Verdict, false},
		{1, `{"status":"violation","trace":`+TRACE+`}`, .No_Verdict, false},
		{1, `{"status":"violation","trace":`+TRACE+`}`, .Violated, true},
		{1, `{"status":"violation","violated":["other"],"trace":`+TRACE+`}`, .No_Verdict, true},
		{1, `{"status":"violation","trace":[{}]}`, .No_Verdict, true},
		{1, `{"status":"violation","trace":[]}`, .No_Verdict, true},
		{0, `{"status":"ok"}`, .Holds, true}, {1, `{"status":"ok"}`, .No_Verdict, true},
		{1, `{"status":"failure"}`, .No_Verdict, false},
		{1, `{"status":"error"}`, .No_Verdict, true},
		{1, `{"status":"violation"`, .No_Verdict, true},
	}
	for c in cases {
		names := []string{"raven_inv1", "raven_defined"}
		if c.simulator {names = {"safe"}}
		result := quint_verdict(c.code, c.text, names, c.simulator, !c.simulator)
		testing.expect(t, result.status == c.status, c.text)
		if result.status == .Violated {
			testing.expect(t, verdict_trace(result) == "[State 0]\nx = 18446744073709551615\n")
		}
	}
	message := quint_message(`{"errors":[{"explanation":"bad","locs":[{"source":"m.qnt","start":{"line":0,"col":2}}]},{"explanation":"other"}],"message":"failed"}`)
	testing.expect(t, len(message.errors) == 2 && message.errors[0] == "m.qnt:1:3: bad" && message.errors[1] == "other" && message.message == "failed")
}

@(test)
veil_closed_ir :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	base := #load("veil_fixture.json", string)
	request := Request{invariants = {"safe"}}
	model, _, err := wrapper(base, request, "./src/specs/counter")
	testing.expect(t, err == "", err)
	testing.expect(t, strings.contains(model, "eq(implies(true, raven_m0::safe), true)"), model)
	Edits :: struct {old, new, diagnostic: string}
	for edit in ([]Edits{
		{`"stage":`, `"extra":0,"stage":`, "extra"},
		{`"warnings":[],`, "", "missing field warnings of the compiled model"},
		{`"errors":[]`, `"errors":[{}]`, "invalid compiled model"},
		{`"id":1,"name":`, `"extra":0,"id":1,"name":`, "extra"},
		{`"id":1,"name":`, `"name":`, "invalid module"},
		{`],"table":`, `,{"id":40,"name":"counter","declarations":[]}],"table":`, "two modules named counter"},
		{`"kind":"def","id":2`, `"kind":"assume","id":2`, "assume"},
		{`"kind":"def","id":2`, `"kind":"instance","id":2`, "instance"},
		{`"kind":"def","id":2`, `"kind":"const","id":2`, "const"},
		{`"kind":"def","id":2`, `"kind":"def","extra":0,"id":2`, "extra"},
		{`"name":"init","qualifier":"action",`, `"name":"init",`, "invalid definition"},
		{`"kind":"bool","id":7,"value":true`, `"kind":"zork","id":7`, "node zork"},
		{`"kind":"bool","id":7,"value":true`, `"kind":"bool","id":7`, "invalid boolean"},
		{`"kind":"bool","id":7,"value":true`, `"kind":"bool","id":7,"value":true,"doc":""`, "field doc"},
		{`"kind":"bool","id":7,"value":true`, `"kind":"app","id":7,"opcode":"zork","args":[]`, "operator zork"},
		{`"kind":"bool","id":7,"value":true`, `"kind":"app","id":7,"opcode":"eq","args":[]`, "arguments of eq"},
		{`"qualifier":"val","expr":{"kind":"bool","id":7`, `"qualifier":"temporal","expr":{"kind":"bool","id":7`, "temporal safe"},
		{`"qualifier":"val","expr":{"kind":"bool","id":7`, `"qualifier":"run","expr":{"kind":"bool","id":7`, "run safe"},
		{`"qualifier":"val","expr":{"kind":"bool","id":7`, `"qualifier":"observation","expr":{"kind":"bool","id":7`, "observation safe"},
	}) {
		changed, _ := strings.replace_all(base, edit.old, edit.new)
		_, _, problem := wrapper(changed, request, "./src/specs/counter")
		testing.expect(t, changed != base && strings.contains(problem, edit.diagnostic), problem)
	}
	for extra in ([]struct {decl, diagnostic: string}{
		{`{"kind":"var","id":40,"name":"v","typeAnnotation":{"kind":"int"}}`, "invalid variable"},
		{`{"kind":"typedef","id":40,"name":"T"}`, "invalid type definition"},
		{`{"kind":"import","id":40}`, "invalid import"},
		{`{"kind":"export","id":40}`, "invalid export"},
	}) {
		changed, _ := strings.replace_all(base, `"declarations":[`, strings.concatenate({`"declarations":[`, extra.decl, ","}))
		_, _, problem := wrapper(changed, request, "./src/specs/counter")
		testing.expect(t, strings.contains(problem, extra.diagnostic), problem)
	}
	changed, _ := strings.replace_all(base, `"qualifier":"val","expr":{"kind":"bool","id":7`, `"qualifier":"invariant","doc":"description","expr":{"kind":"bool","id":7`)
	documented, _, problem := wrapper(changed, request, "./src/specs/counter")
	testing.expect(t, problem == "" && documented == model, problem)
}

@(test)
veil_ir_expression_refusals :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	base := #load("veil_fixture.json", string)
	BODY :: `{"kind":"bool","id":44,"value":true}`
	UNARY :: `{"kind":"app","id":7,"opcode":"forall","args":[{"kind":"app","id":43,"opcode":"Set","args":[]},`
	LET :: `{"kind":"let","id":7,"opdef":{"kind":"def","id":40,"name":"v","qualifier":"nondet","expr":`
	DOMAIN :: `{"kind":"app","id":41,"opcode":"Set","args":[]}`
	Case :: struct {expr, diagnostic: string}
	for c in ([]Case{
		{`{"kind":"name","id":7,"name":"missing"}`, "name missing in safe"},
		{`{"kind":"name","id":7}`, "invalid name in safe"},
		{`{"kind":"str","id":7}`, "invalid string in safe"},
		{`{"kind":"int","id":7}`, "invalid integer in safe"},
		{`{"kind":"app","id":7,"opcode":"Map"}`, "invalid application in safe"},
		{`{"kind":"app","id":7,"opcode":"Map","args":[` + BODY + `]}`, "unsupported arguments of Map in safe"},
		{`{"kind":"app","id":7,"opcode":"oneOf","args":[` + DOMAIN + `]}`, "operator oneOf in this position in safe"},
		{`{"kind":"app","id":7,"opcode":"not","args":[{"kind":"lambda","id":42,"params":[],"qualifier":"def","expr":` + BODY + `}]}`,
			"operator value in safe"},
		{`{"kind":"let","id":7,"expr":` + BODY + `}`, "invalid let in safe"},
		{UNARY + `{"kind":"lambda","id":42,"params":[{"id":46,"name":"v"}],"qualifier":"unknown","expr":` + BODY + `}]}`,
			"lambda qualifier unknown in safe"},
		{UNARY + `{"kind":"lambda","id":42,"params":[{"id":46,"name":"v"}],"expr":` + BODY + `}]}`,
			"invalid lambda in safe"},
		{UNARY + `{"kind":"lambda","id":42,"params":[{"id":46}],"qualifier":"def","expr":` + BODY + `}]}`,
			"invalid parameter in safe"},
		{LET + `{"kind":"app","id":42,"opcode":"size","args":[` + DOMAIN + `]}}, "expr":` + BODY + `}`,
			"nondet without oneOf in safe"},
	}) {
		changed, replaced := strings.replace_all(base, `{"kind":"bool","id":7,"value":true}`, c.expr)
		_, _, problem := wrapper(changed, {invariants = {"safe"}}, "./src/specs/counter")
		testing.expectf(t, replaced && strings.contains(problem, c.diagnostic), "expected %q, got %q", c.diagnostic, problem)
	}
}

@(test)
veil_ir_invariant_order :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	base := #load("veil_fixture.json", string)
	first :: `{"kind":"name","id":14,"name":"safe"}`
	second :: `{"kind":"name","id":42,"name":"other"}`
	base, _ = strings.replace_all(base, `{"kind":"def","id":8`,
		`{"kind":"def","id":40,"name":"other","qualifier":"val","expr":{"kind":"bool","id":41,"value":true}},{"kind":"def","id":8`)
	base, _ = strings.replace_all(base, `"14":{"id":6}`, `"14":{"id":6},"42":{"id":40}`)
	base, _ = strings.replace_all(base, first, first + "," + second)
	base, _ = strings.replace_all(base, `"invariants":["safe"]`, `"invariants":["safe,other"]`)
	request := Request{invariants = {"safe", "other"}}
	_, _, ok := wrapper(base, request, "./src/specs/counter")
	testing.expect(t, ok == "", ok)
	reversed_names, _ := strings.replace_all(base, `"safe,other"`, `"other,safe"`)
	_, _, names := wrapper(reversed_names, request, "./src/specs/counter")
	testing.expect(t, names == "compiled invariant names do not match the request", names)
	reversed_args, _ := strings.replace_all(base, first + "," + second, second + "," + first)
	_, _, args := wrapper(reversed_args, request, "./src/specs/counter")
	testing.expect(t, args == "compiled invariant at position 1 does not match safe", args)
}

// Fresh name numbers depend on traversal order. Keep the names and the
// structure of the expression so the assertions can check scope and guards.
@(private = "file")
veil_guard_text :: proc(model: string) -> string {
	out := strings.builder_make()
	for tail := model; tail != ""; {
		before, match, after := strings.partition(tail, "raven_")
		strings.write_string(&out, before)
		if match == "" {break}
		strings.write_string(&out, match)
		end := 0
		for end < len(after) && after[end] >= '0' && after[end] <= '9' {end += 1}
		tail = after[end+1:] if end > 0 && end < len(after) && after[end] == '_' else after
	}
	return strings.to_string(out)
}

@(test)
veil_definedness_guards :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	NONZERO :: "neq(raven_m0::n, 0)"
	KEY :: "in(raven_m0::n, keys(raven_m0::dict))"
	INDEX :: "and(ilte(0, raven_m0::n), ilt(raven_m0::n, length(raven_m0::xs)))"
	NOT_EMPTY :: "ilt(0, length(raven_m0::xs))"
	ELEMENTS :: "forall(raven_m0::group, raven_element => neq(raven_element, 0))"
	LEFT :: `(raven_pair, raven_y) => { val raven_x = item(raven_pair, 2)
val raven_defined = and(item(raven_pair, 1), neq(raven_x, 0))
(raven_defined, ite(raven_defined, idiv(raven_y, raven_x), raven_x)) }`
	RIGHT :: `(raven_x, raven_pair) => { val raven_y = item(raven_pair, 2)
val raven_defined = and(item(raven_pair, 1), neq(raven_y, 0))
(raven_defined, ite(raven_defined, idiv(raven_x, raven_y), raven_y)) }`
	Guard :: struct {name, text: string}
	actions := []Guard{
		{"init", "in(1, keys(raven_m0::dict))"},
		{"step", "and(implies(igt(raven_m0::n, 0), " + NONZERO + "), implies(ilte(raven_m0::n, 0), " + INDEX + "), forall(raven_m0::group, raven_k => neq(raven_k, 0)))"},
	}
	properties := []Guard{
		{"hasGet", KEY},
		{"hasSet", KEY},
		{"hasSetBy", "and(" + KEY + `, { val raven_value = get(raven_m0::dict, raven_m0::n)
neq(raven_value, 0) })`},
		{"hasNth", INDEX},
		{"hasReplaceAt", INDEX},
		{"hasHead", NOT_EMPTY},
		{"hasTail", NOT_EMPTY},
		{"hasSlice", "and(ilte(0, raven_m0::n), ilte(raven_m0::n, iadd(raven_m0::n, 1)), ilte(iadd(raven_m0::n, 1), length(raven_m0::xs)))"},
		{"hasDiv", NONZERO},
		{"hasMod", NONZERO},
		{"hasPow", "or(ilt(0, raven_m0::n), and(eq(raven_m0::n, 0), neq(0, 0)))"},
		{"hasAssert", NONZERO},
		{"safeLiterals", ""},
		{"guardedAnd", "implies(igt(raven_m0::n, 0), " + NONZERO + ")"},
		{"guardedOr", "or(eq(raven_m0::n, 1), " + NONZERO + ")"},
		{"guardedImplies", "implies(" + NONZERO + ", " + NONZERO + ")"},
		{"guardedIf", "ite(eq(raven_m0::n, 0), " + INDEX + ", " + NONZERO + ")"},
		{"guardedForall", ELEMENTS},
		{"guardedExists", ELEMENTS},
		{"guardedFilter", ELEMENTS},
		{"guardedMap", ELEMENTS},
		{"guardedMapBy", ELEMENTS},
		{"guardedSelect", `forall(indices(raven_m0::xs), raven_index => { val raven_element = nth(raven_m0::xs, raven_index)
neq(raven_element, 0) })`},
		{"guardedFold", "item(fold(raven_m0::group, (true, 1), " + LEFT + "), 1)"},
		{"guardedFoldl", "item(foldl(raven_m0::xs, (true, 1), " + LEFT + "), 1)"},
		{"guardedFoldr", "item(foldr(raven_m0::xs, (true, 1), " + RIGHT + "), 1)"},
		{"guardedMatch", "match raven_m0::choice { | Empty => true | One(raven_k) => neq(raven_k, 0) }"},
		{"guardedCall", "and(" + NONZERO + ", raven_ok_divide(imod(2, raven_m0::n)))"},
		{"guardedHigher", "and(" + NONZERO + `, { def raven_ok(raven_z) = neq(raven_z, 0)
{ val raven_k = imod(2, raven_m0::n)
raven_ok(raven_k) } })`},
		{"guardedNamed", "forall(raven_m0::group, raven_element => raven_ok_divide(raven_element))"},
		{"guardedLocalVal", "{ val raven_ok = " + NONZERO + `
ite(eq(raven_m0::n, 0), true, raven_ok) }`},
		{"guardedLocalDef", `{ def raven_ok(raven_k) = neq(raven_k, 0)
ite(eq(raven_m0::n, 0), true, raven_ok(raven_m0::n)) }`},
		{"unusedLocal", ""},
	}
	names := make([]string, len(properties))
	for property, i in properties {names[i] = property.name}
	fixture := #load("veil_testdata/definedness.json", string)
	model, _, problem := wrapper(fixture, {invariants = names}, "./src/definedness")
	if !testing.expect(t, problem == "", problem) {return}
	model = veil_guard_text(model)

	conditions := make([dynamic]string)
	for group in ([][]Guard{actions, properties}) {
		for guard in group {
			name := strings.concatenate({"raven_ok_", guard.name})
			prefix := fmt.aprintf("\n  val %s: bool = ", name)
			if guard.text == "" {
				testing.expectf(t, !strings.contains(model, prefix), "%s should have no guard", guard.name)
			} else {
				expected := strings.concatenate({prefix, guard.text, "\n"})
				testing.expectf(t, strings.contains(model, expected), "missing guard for %s: %s", guard.name, guard.text)
				append(&conditions, name)
			}
		}
	}
	testing.expect(t, strings.contains(model, "def raven_ok_divide(raven_k: int): bool = neq(raven_k, 0)\n"))
	defined := fmt.aprintf("val raven_defined = eq(and(%s), true)\n", strings.join(conditions[:], ", "))
	testing.expect(t, strings.contains(model, defined))
	for property, i in properties {
		guard := fmt.aprintf("and(raven_ok_init, raven_ok_%s)", property.name) if property.text != "" else "raven_ok_init"
		expected := fmt.aprintf("val raven_inv%d = eq(implies(%s, raven_m0::%s), true)\n", i + 1, guard, property.name)
		testing.expect(t, strings.contains(model, expected), expected)
	}
}

@(test)
veil_reviewed_guard_positions :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	names := []string{"stringKey", "divZero", "powZero", "impliesBoth", "impliesGuard", "ifBoth", "ifGuard",
		"collection", "foldInputs", "matched", "setByInputs", "partialArgs", "higherNamed",
		"modZero", "collectionInput", "selectInput", "selectBoth", "foldCollection", "foldStart", "matchValue",
		"orFirst", "andFirst", "duplicateKeys"}
	recorded := #load("veil_testdata/reviewed.json", string)
	has_set_fold: bool
	model, _, issue := wrapper(recorded, {invariants = names}, "./src/reviewed", set_fold = &has_set_fold)
	if !testing.expect(t, issue == "", issue) {return}
	testing.expect(t, has_set_fold)
	model = veil_guard_text(model)
	N :: "neq(raven_m0::n, 0)"
	NEXT :: "neq(iadd(raven_m0::n, 1), 0)"
	guards := []string{
		`in("a\b", keys(raven_m0::dict))`, "neq(0, 0)", "or(ilt(0, 0), and(eq(0, 0), neq(0, 0)))",
		"and(" + N + ", implies(eq(idiv(1, raven_m0::n), 5), " + NEXT + "))",
		N, "and(" + N + ", ite(eq(idiv(1, raven_m0::n), 5), " + NEXT + ", true))", N,
		"and(" + N + ", forall(", "and(and(" + N + ", " + NEXT + "), item(fold(", "and(" + N + ", match ",
		"and(" + N + ", in(", "and(" + N + ", and(", "and({ val raven_k = raven_m0::n\nraven_ok_divide(raven_k)",
		"neq(0, 0)", "in(raven_m0::n, keys(Map(Tup(1, Set(2)))))",
		"in(raven_m0::n, keys(Map(Tup(1, List(2)))))", "and(in(raven_m0::n, keys(Map(Tup(1, List(1))))), forall(indices(",
		"in(raven_m0::n, keys(Map(Tup(1, Set(2)))))", N,
		"in(raven_m0::n, keys(Map(Tup(1,", N, N, "eq(size(map(Set(Tup(1, 1), Tup(1, 3)),",
	}
	for property, i in names {
		expected := fmt.aprintf("val raven_ok_%s: bool = %s", property, guards[i])
		testing.expect(t, strings.contains(model, expected), expected)
	}
	testing.expect(t, strings.contains(model, "val raven_ok_step: bool = and(and(" + N + ", forall("))
	testing.expect(t, strings.contains(model, ")), " + NEXT + ")\n"), model)
}

@(test)
veil_imported_action_coverage :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	for pair in ([][2]string{
		{#load("veil_testdata/coverage-init.json", string), "init does not assign extra (module state)"},
		{#load("veil_testdata/coverage-step.json", string), "step does not assign extra (module state)"},
	}) {
		_, _, issue := wrapper(pair[0], {invariants = {"safe"}}, "./coverage")
		testing.expect(t, issue == pair[1], issue)
	}
}

@(test)
veil_string_values :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	for value in ([]string{`a\b`, "tab\t", "x\x7f", "x\u00a0", "x\x01"}) {
		node := make(Quint_Object)
		node["kind"], node["value"] = string("str"), value
		text, ok := ir_value_text(node)
		testing.expect(t, ok && text == fmt.aprintf("\"%s\"", value))
	}
	for value in ([]string{"quote\"", "line\n", "line\r"}) {
		_, ok := quint_literal(value)
		testing.expect(t, !ok)
	}
}

@(test)
veil_refuses_operator_forms :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	Case :: struct {name, diagnostic, compiled: string}
	for c in ([]Case{
		{"refusedAlias", "operator alias alias", #load("veil_testdata/refusedAlias.json", string)},
		{"refusedBuiltin", "operator given as head", #load("veil_testdata/refusedBuiltin.json", string)},
		{"refusedLet", "operator given as let", #load("veil_testdata/refusedLet.json", string)},
		{"refusedLocalOperator", "local operator with an operator parameter", #load("veil_testdata/refusedLocalOperator.json", string)},
		{"refusedChooseSome", "operator chooseSome", #load("veil_testdata/refusedChooseSome.json", string)},
	}) {
		model, _, problem := wrapper(c.compiled, {invariants = {c.name}}, "./src/definedness")
		testing.expect_value(t, model, "")
		testing.expect_value(t, problem, fmt.aprintf("%s in %s", c.diagnostic, c.name))
	}
}

@(test)
veil_discover :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	a := virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	LOCAL :: `module m {
  action init = true
  action step = true
  invariant safe = true
}`
	IMPORTED :: `module m { import queue.* from "./queue" }`
	modules, scan_err := scan_quint(LOCAL, a)
	if !testing.expect(t, scan_err == .None && len(modules) == 1) {return}
	testing.expect(t, slice.equal(modules[0].actions, {"init", "step"}))
	testing.expect(t, slice.equal(modules[0].values, {"safe"}))

	Want :: struct {
		kind: Part_Kind,
		tool: Tool,
		detail: string,
		after: []int,
	}
	QUINT := Want{.Tool, .Quint, "", nil}
	VEIL := Want{.Tool, .Veil, "", {0}}
	TLC := Want{.Tool, .Tlc, "", nil}
	APALACHE := Want{.Tool, .Apalache, "", nil}
	SIMULATE := Want{.Model, .None, "simulate 1000x60", {0}}
	REFUTE := Want{.Refute, .None, "shorter: simulator, then veil", {0}}
	Case :: struct {
		label, source: string,
		config: []Model_Config,
		invariant: string,
		simulate: bool,
		parts: []Want,
	}
	cases := []Case{
		{"unconfigured", LOCAL, nil, "safe", true, {QUINT, SIMULATE}},
		{"local safe takes precedence", LOCAL, {{verify = {"ok", "other"}}}, "safe", true,
			{QUINT, VEIL, SIMULATE, {.Check, .None, "ok, other: veil", {1}}}},
		{"imported and default", IMPORTED, {{verify = {"ok"}, refute = {"shorter"}}}, "ok", true,
			{QUINT, VEIL, SIMULATE, {.Check, .None, "ok: veil", {1}}, REFUTE}},
		{"imported and explicit", IMPORTED,
			{{init = "start", step = "advance", invariant = "safe", refute = {"shorter"}}}, "safe", true,
			{QUINT, {.Model, .None, "simulate 1000x60, init start, step advance", {0}}, REFUTE}},
		{"refute alone", IMPORTED, {{refute = {"shorter"}}}, "", false,
			{QUINT, {.Model, .None, "typecheck only", {0}}, REFUTE}},
		{"explicit Veil", IMPORTED, {{verify = {"safe"}, engine = {true, .Veil, 0, "explicit"}}}, "safe", true,
			{QUINT, VEIL, SIMULATE, {.Check, .None, "safe: veil: explicit", {1}}}},
		{"TLC", IMPORTED, {{verify = {"safe"}, refute = {"shorter"}, engine = {true, .Tlc, 0, "compatibility"}}}, "safe", true,
			{QUINT, TLC, SIMULATE, {.Check, .None, "safe: tlc, needs Java: compatibility", {1}}, REFUTE}},
		{"Apalache", IMPORTED, {{verify = {"safe"}, engine = {true, .Apalache, 8, "bounded"}}}, "safe", true,
			{QUINT, APALACHE, SIMULATE, {.Check, .None, "safe: apalache, 8 steps, needs Java: bounded", {1}}}},
	}
	for c in cases {
		config: Config
		if len(c.config) != 0 {config.models = {{path = "m.qnt", configs = c.config}}}
		plan, issues, err := discover({{path = "m.qnt", kind = .Quint, text = c.source}}, config, {}, a)
		testing.expect(t, err == .None && len(issues) == 0 && len(plan.unresolved) == 0, c.label)
		if !testing.expectf(t, len(plan.parts) == len(c.parts), "%s: %v", c.label, plan.parts) {continue}
		for want, i in c.parts {
			part := plan.parts[i]
			testing.expectf(t, part.kind == want.kind && part.tool == want.tool && part.detail == want.detail &&
				slice.equal(part.after, want.after), "%s part %d: %v", c.label, i, part)
			#partial switch part.kind {
			case .Model:
				testing.expect(t, part.simulate == c.simulate && part.config.invariant == c.invariant, c.label)
				testing.expect_value(t, part.module, "m")
			case .Check:
				testing.expect_value(t, part.config.engine, c.config[0].engine)
				testing.expect(t, slice.equal(part.config.verify, c.config[0].verify), c.label)
			case .Refute:
				testing.expect_value(t, part.property, "shorter")
			}
		}
	}

	config := Config{models = {{path = "m.qnt", configs = {{init = "start", step = "advance", invariant = "safe"}}}}}
	plan, issues, err := discover({{path = "m.qnt", kind = .Quint, text = IMPORTED}}, config, {}, a)
	testing.expect(t, err == .None && len(plan.parts) == 0)
	if testing.expect_value(t, len(issues), 3) {
		testing.expect_value(t, issues[0].reason, "no action start")
		testing.expect_value(t, issues[1].reason, "no action advance")
		testing.expect_value(t, issues[2].reason, "no value safe")
	}
}
