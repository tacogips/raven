#+feature dynamic-literals
// Replays traces of specs/verify_schedule.qnt against formal.Schedule.
package main

import "core:fmt"
import "core:os"
import q "../../../quint-odin"
import "../../../formal"

PARTS :: 6

// The graph of the model: 0 worker, 1 model, 2 build, 3 extraction, 4 replay, 5 vectors.
needs_3 := [1]int{0}
needs_4 := [2]int{1, 2}
needs_5 := [1]int{3}

// lifetime: after borrows the package globals above; states belong to schedule.
State :: struct {
	after:    [PARTS][]int,
	schedule: formal.Schedule,
}

code_of :: proc(state: formal.State) -> int {
	switch state {
	case .Waiting:
		return 0
	case .Running:
		return 1
	case .Passed:
		return 2
	case .Failed:
		return 3
	case .Blocked:
		return 4
	}
	return -1
}

int_of :: proc(row: q.Row, name: string) -> (int, bool) {
	n, ok := q.integer(row[name])
	return int(n), ok
}

init_action :: proc(s: ^State, row: q.Row) -> bool {
	formal.schedule_destroy(&s.schedule, context.allocator)
	s.after = {3 = needs_3[:], 4 = needs_4[:], 5 = needs_5[:]}
	schedule, ok := formal.schedule_make(s.after[:], 2, context.allocator)
	s.schedule = schedule
	return ok
}

start_action :: proc(s: ^State, row: q.Row) -> bool {
	want, ok := int_of(row, "arg")
	part, started := formal.schedule_next(&s.schedule)
	// The model starts the same part: the first one that may start.
	if !ok || !started || part != want {
		fmt.eprintln("schedule_next chose", part, started, "model", want)
		return false
	}
	return true
}

pass_action :: proc(s: ^State, row: q.Row) -> bool {
	part, ok := int_of(row, "arg")
	return ok && formal.schedule_finish(&s.schedule, part, true)
}

fail_action :: proc(s: ^State, row: q.Row) -> bool {
	part, ok := int_of(row, "arg")
	return ok && formal.schedule_finish(&s.schedule, part, false)
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	names := [PARTS]string{"s0", "s1", "s2", "s3", "s4", "s5"}
	running, failed := 0, 0
	if len(s.schedule.states) != PARTS {return false}
	for state, i in s.schedule.states {
		want, ok := int_of(row, names[i])
		if !ok || want != code_of(state) {
			fmt.eprintfln("part %d is %v, model %d", i, state, want)
			return false
		}
		if state == .Running {running += 1}
		if state == .Failed {failed += 1}
	}
	// A full pool starts nothing, whatever else is ready: asked on a copy, so nothing moves.
	if running == 2 {
		states: [PARTS]formal.State
		copy(states[:], s.schedule.states)
		probe := s.schedule
		probe.states = states[:]
		if part, started := formal.schedule_next(&probe); started {
			fmt.eprintln("model step: a full pool started part", part)
			return false
		}
	}
	want, ok := int_of(row, "failures")
	if !ok || want != failed || s.schedule.running != running || running > 2 {
		fmt.eprintfln("running %d, failed %d, model failures %d", s.schedule.running, failed, want)
		return false
	}
	return true
}

main :: proc() {
	model := q.Model(State) {
		selector = "op",
		actions = {"init" = init_action, "start" = start_action, "pass" = pass_action, "fail" = fail_action},
		matches = matches,
	}
	defer delete(model.actions)
	if len(os.args) < 2 {os.exit(2)}
	for path in os.args[1:] {
		state: State
		ok := q.replay(model, &state, path)
		formal.schedule_destroy(&state.schedule, context.allocator)
		if !ok {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args) - 1, "traces")
}
