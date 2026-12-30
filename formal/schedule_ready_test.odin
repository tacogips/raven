package formal

import "core:testing"

@(test)
schedule_ready_agrees_with_next :: proc(t: ^testing.T) {
	need := [1]int{0}
	graph := [4][]int{nil, need[:], nil, need[:]}
	a := context.allocator
	s, ok := schedule_make(graph[:], 2, a)
	if !testing.expect(t, ok) {return}
	defer schedule_destroy(&s, a)
	probe :: proc(t: ^testing.T, s: ^Schedule, expected: bool) {
		states: [4]State
		copy(states[:], s.states)
		ready := schedule_ready(s)
		testing.expect_value(t, ready, expected)
		testing.expect_value(t, s.running, count_running(states[:]))
		copy_schedule := s^
		copy_schedule.states = states[:]
		_, started := schedule_next(&copy_schedule)
		testing.expect_value(t, ready, started)
	}
	probe(t, &s, true)
	schedule_next(&s)
	probe(t, &s, true)
	schedule_next(&s)
	probe(t, &s, false)
	schedule_finish(&s, 0, true)
	probe(t, &s, true)
	schedule_finish(&s, 2, true)
	schedule_next(&s)
	schedule_next(&s)
	probe(t, &s, false)
}

@(private = "file")
count_running :: proc(states: []State) -> int {
	count := 0
	for state in states {
		if state == .Running {count += 1}
	}
	return count
}
