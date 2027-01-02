package formal

import "core:testing"
import "core:strings"
import "core:mem/virtual"

@(test)
choices_from_typechecked :: proc(t: ^testing.T) {
	arena: virtual.Arena
	err := virtual.arena_init_growing(&arena)
	if err != nil {testing.expect(t, false, "cannot allocate test arena"); return}
	defer virtual.arena_destroy(&arena)
	// lifetime: this test owns its arena and all parsed nodes through the assertions.
	context.allocator = virtual.arena_allocator(&arena)
	slow, issue := step_choices(#load("veil_testdata/choices-slow.json", string), "slow", "step")
	testing.expect_value(t, issue, "")
	testing.expect_value(t, slow.product, u64(20_736))
	testing.expect_value(t, slow.sizes, "12 x 12 x 12 x 12")
	testing.expect_value(t, slow.guard.product, u64(20_736))
	testing.expect(t, slow.certain && slow.exhaustive && !slow.enabled && !slow.open)
	report, ok := choices_parse(choices_text(slow))
	testing.expect(t, ok)
	testing.expect_value(t, report, slow)

	idle, idle_issue := step_choices(#load("veil_testdata/choices-idle.json", string), "bounded_model", "step")
	testing.expect_value(t, idle_issue, "")
	testing.expect_value(t, idle.product, u64(1))
	limited, cutoff_issue := step_choices(#load("veil_testdata/choices-slow.json", string), "slow", "step", 7)
	testing.expect_value(t, cutoff_issue, "")
	testing.expect_value(t, limited.product, u64(1))
	testing.expect(t, !limited.exhaustive)
	testing.expect_value(t, limited.guard.product, u64(0))
}

// These are small typechecked AST fragments. The real fixtures check the wire format.
@(test)
choice_analysis_boundaries :: proc(t: ^testing.T) {
	arena: virtual.Arena
	err := virtual.arena_init_growing(&arena)
	if err != nil {testing.expect(t, false, "cannot allocate test arena"); return}
	defer virtual.arena_destroy(&arena)
	// lifetime: this test owns its arena and all parsed nodes through the assertions.
	context.allocator = virtual.arena_allocator(&arena)
	as_step :: proc(expr: string, table := "{}") -> (Choices, string) {
		text, err := strings.concatenate({
			`{"modules":[{"name":"m","declarations":[{"id":100,"kind":"def","name":"step","expr":`,
			expr, `}]}],"table":`, table, "}",
		})
		if err != nil {return {}, "fixture allocation failed"}
		return step_choices(text, "m", "step")
	}
	with_choice :: proc(set: string) -> string {
		text, err := strings.concatenate({
			`{"id":1,"kind":"let","opdef":{"id":3,"qualifier":"nondet","expr":{"opcode":"oneOf","args":[`,
			set, `]}},"expr":{"id":13,"kind":"bool","value":false}}`,
		})
		return text if err == nil else ""
	}
	known := with_choice(`{"id":2,"kind":"app","opcode":"to","args":[{"kind":"int","value":1},{"kind":"int","value":12}]}`)
	all, _ := strings.concatenate({`{"id":14,"kind":"app","opcode":"actionAll","args":[{"id":15,"kind":"bool","value":false},`, known, "]}"})
	guarded, issue := as_step(all)
	testing.expect_value(t, issue, "")
	testing.expect_value(t, guarded.product, u64(1))
	either, _ := strings.concatenate({`{"id":14,"kind":"app","opcode":"actionAny","args":[`, known, `,{"id":15,"kind":"bool","value":true}]}`})
	enabled, enabled_issue := as_step(either)
	testing.expect_value(t, enabled_issue, "")
	testing.expect(t, enabled.enabled)
	escape, replaced := strings.replace_all(known, `{"id":13,"kind":"bool","value":false}`,
		`{"id":13,"kind":"app","opcode":"actionAny","args":[{"id":31,"kind":"bool","value":false},{"id":32,"kind":"bool","value":true}]}`)
	if !replaced || escape == "" {testing.expect(t, false, "cannot construct guard fixture"); return}
	escape_choices, escape_issue := as_step(escape)
	testing.expect_value(t, escape_issue, "")
	testing.expect(t, escape_choices.enabled && !escape_choices.open)
	testing.expect_value(t, escape_choices.guard.product, u64(0))
	big, big_issue := as_step(with_choice(`{"id":2,"kind":"app","opcode":"to","args":[{"kind":"int","value":1},{"kind":"int","value":100}]}`))
	testing.expect_value(t, big_issue, "")
	testing.expect_value(t, big.product, u64(1))
	testing.expect(t, !big.exhaustive)
	open, open_issue := as_step(with_choice(`{"id":2,"kind":"name","name":"dynamic"}`))
	testing.expect_value(t, open_issue, "")
	testing.expect(t, open.open && !open.exhaustive)
	recursive, recursive_issue := as_step(`{"id":1,"kind":"name","name":"again"}`,
		`{"1":{"kind":"def","qualifier":"action","expr":{"id":1,"kind":"name","name":"again"}}}`)
	_ = recursive
	testing.expect_value(t, recursive_issue, "recursive choice expression")
	_, bad_product := choices_parse("20 0 1 0 1\n4 x 3\n")
	_, trailing := choices_parse("12 0 1 0 1\n4 x 3\nx\n")
	testing.expect(t, !bad_product && !trailing)
	testing.expect_value(t, choice_multiply(max(u64) / 2 + 1, 2), max(u64))
}

@(test)
probe_statistics :: proc(t: ^testing.T) {
	small :: "Trace length statistics: max=3, min=3, average=3.00"
	full :: "Trace length statistics: max=61, min=61, average=61.00"
	answer, taken := probe_answer(small, 60)
	testing.expect_value(t, answer, Probe_Answer.Ended)
	testing.expect_value(t, taken, 2)
	answer, taken = probe_answer(small + "\n" + full, 60)
	testing.expect_value(t, answer, Probe_Answer.Runs_On)
	testing.expect_value(t, taken, 60)
	answer, _ = probe_answer("Trace length statistics: max=3, min=2", 60)
	testing.expect_value(t, answer, Probe_Answer.Undecided)
	answer, _ = probe_answer("unexpected", 60)
	testing.expect_value(t, answer, Probe_Answer.Undecided)
}
