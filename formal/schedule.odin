// Package formal holds the parts of `raven verify` that do no input or output: the scanners
// of the sources, the discovery of the parts and the schedule. See docs/migration/raven-verify.md.
package formal

import "core:mem"

State :: enum {
	Waiting,
	Running,
	Passed,
	Failed,
	Blocked,
}

Schedule :: struct {
	states:  []State, // owned
	after:   [][]int, // lifetime: borrowed from the caller until schedule_destroy
	order:   Schedule_Order, // lifetime: caller retains its edges and chains until schedule_destroy
	jobs:    int,
	running: int,
	first_waiting: int,
	started: bool,
}

// ok is false for jobs < 1, an index in after that is not smaller than its part, or no memory.
schedule_make :: proc(after: [][]int, jobs: int, allocator: mem.Allocator, order: Schedule_Order = {}) -> (s: Schedule, ok: bool) {
	if jobs < 1 || (order.imported != nil && len(order.imported) != len(after)) ||
	   (order.chain != nil && len(order.chain) != len(after)) {return {}, false}
	for edges in order.imported {
		for previous in edges {
			if previous < 0 || previous >= len(after) {return {}, false}
		}
	}
	for needs, part in after {
		for need in needs {
			if need < 0 || need >= part {return {}, false}
		}
	}
	states, err := make([]State, len(after), allocator)
	if err != nil {return {}, false}
	return Schedule{states = states, after = after, order = order, jobs = jobs}, true
}

schedule_destroy :: proc(s: ^Schedule, allocator: mem.Allocator) {
	delete(s.states, allocator)
	s^ = {}
}

// Preset a waiting part before the schedule starts.
schedule_preset :: proc(s: ^Schedule, part: int) -> bool {
	if s.started || part < 0 || part >= len(s.states) || s.states[part] != .Waiting {return false}
	s.states[part] = .Passed
	return true
}

// Only advances the index of the first waiting part.
schedule_ready :: proc(s: ^Schedule) -> bool {
	_, ready := schedule_candidate(s)
	return ready
}

@(private = "file")
schedule_candidate :: proc(s: ^Schedule) -> (part: int, ready: bool) {
	if s.running >= s.jobs {return 0, false}
	for s.first_waiting < len(s.states) && s.states[s.first_waiting] != .Waiting {
		s.first_waiting += 1
	}
	best := -1
	outer: for i in s.first_waiting ..< len(s.states) {
		if s.states[i] != .Waiting {continue}
		for need in s.after[i] {
			if s.states[need] != .Passed {continue outer}
		}
		if s.order.imported != nil {
			for previous in s.order.imported[i] {
				if s.states[previous] < .Passed {continue outer}
			}
		}
		if s.order.chain == nil {return i, true}
		if best < 0 || s.order.chain[i] > s.order.chain[best] {best = i}
	}
	return best, best >= 0
}

// The highest priority ready part, now Running.
schedule_next :: proc(s: ^Schedule) -> (part: int, ok: bool) {
	s.started = true
	next, ready := schedule_candidate(s)
	if !ready {return 0, false}
	s.states[next] = .Running
	s.running += 1
	if next == s.first_waiting {s.first_waiting += 1}
	return next, true
}

// ok is false, and nothing changes, unless part is Running. A failure blocks all that waits
// for it, also indirectly: needs have smaller indexes, so one pass upwards is complete.
schedule_finish :: proc(s: ^Schedule, part: int, passed: bool) -> (ok: bool) {
	if part < 0 || part >= len(s.states) || s.states[part] != .Running {return false}
	s.states[part] = .Passed if passed else .Failed
	s.running -= 1
	if passed {return true}
	for i in part + 1 ..< len(s.states) {
		if s.states[i] != .Waiting {continue}
		for need in s.after[i] {
			if s.states[need] == .Failed || s.states[need] == .Blocked {
				s.states[i] = .Blocked
				break
			}
		}
	}
	return true
}

schedule_settled :: proc(s: Schedule) -> bool {
	for state in s.states {
		if state == .Waiting || state == .Running {return false}
	}
	return true
}
