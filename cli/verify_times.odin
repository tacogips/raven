package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../formal"

VERIFY_TIMES_HEADER :: "raven-verify-times 1\n"
VERIFY_TIMES_LIMIT :: 1024 * 1024
VERIFY_TIMES_LABELS :: 4096

// lifetime: label strings borrow text; the map belongs to the supplied allocator.
verify_times_parse :: proc(text: string, allocator: mem.Allocator) -> (map[string]i64, bool) {
	if len(text) > VERIFY_TIMES_LIMIT {return nil, false}
	body, valid := verified_sum_body(text)
	if !valid || !strings.has_prefix(body, VERIFY_TIMES_HEADER) {return nil, false}
	values, err := make(map[string]i64, 16, allocator)
	if err != nil {return nil, false}
	valid = false
	defer if !valid {delete(values)}
	remaining := strings.trim_prefix(body, VERIFY_TIMES_HEADER)
	for remaining != "" {
		line, _, tail := strings.partition(remaining, "\n")
		remaining = tail
		number, _, label := strings.partition(line, " ")
		if len(values) == VERIFY_TIMES_LABELS || number == "" || number[0] == '0' ||
		   label == "" || label[0] == ' ' || !verified_printable(label) || label in values {return nil, false}
		for c in transmute([]byte)number {
			if c < '0' || c > '9' {return nil, false}
		}
		ms, ok := strconv.parse_i64(number, 10)
		if !ok || ms < 1 || ms > formal.SCHEDULE_DAY_MS {return nil, false}
		if _, set_err := map_insert(&values, label, ms); set_err != nil {return nil, false}
	}
	valid = true
	return values, true
}

verify_times_load :: proc(state: ^Verify_Reuse) -> map[string]i64 {
	if state.store.dir == "" {return nil}
	data, ok := lean_read_regular(join_path(state.store.dir, "times"), VERIFY_TIMES_LIMIT)
	if !ok {return nil}
	values, valid := verify_times_parse(string(data), context.allocator)
	return values if valid else nil
}

verify_times_read :: proc(state: ^Verify_Reuse) -> []i64 {
	values := verify_times_load(state)
	if len(values) == 0 {return nil}
	ms, err := make([]i64, len(state.plan.parts), context.allocator)
	if err != nil {return nil}
	for runs, i in state.run_parts {
		if runs {ms[i] = values[part_label(state.plan, i)]}
	}
	return ms
}

verify_times_write :: proc(state: ^Verify_Reuse, results: []Part_Result) {
	if state.store.dir == "" {return}
	values := verify_times_load(state)
	labels, err := make([]string, len(results), context.allocator)
	if err != nil {return}
	known, known_err := make(map[string]bool, 16, context.allocator)
	if known_err != nil {return}
	wrote := false
	for result, i in results {
		label := part_label(state.plan, i)
		if !verified_printable(label) {continue}
		labels[i] = label
		if _, set_err := map_insert(&known, label, true); set_err != nil {return}
		if !state.run_parts[i] || result.state != .Passed {continue}
		ms := i64(clamp(result.seconds * 1000 + 0.5, 1, formal.SCHEDULE_DAY_MS))
		if _, set_err := map_insert(&values, label, ms); set_err != nil {return}
		wrote = true
	}
	if !wrote {return}
	slice.sort(labels)
	other, other_err := make([dynamic]string, 0, len(values), context.allocator)
	if other_err != nil {return}
	for label in values {
		if label not_in known {
			if _, push_err := append(&other, label); push_err != nil {return}
		}
	}
	slice.sort(other[:])
	lines, lines_err := make([dynamic]string, 0, min(len(values), VERIFY_TIMES_LABELS) + 1, context.allocator)
	if lines_err != nil {return}
	if _, push_err := append(&lines, VERIFY_TIMES_HEADER); push_err != nil {return}
	size := len(VERIFY_TIMES_HEADER) + 69
	previous := ""
	for group in ([2][]string{labels, other[:]}) {
		for label in group {
			ms := values[label]
			if ms == 0 || label == previous || len(lines) > VERIFY_TIMES_LABELS {continue}
			line := fmt.aprintf("%d %s\n", ms, label)
			if len(line) > VERIFY_TIMES_LIMIT - size {continue}
			if _, push_err := append(&lines, line); push_err != nil {return}
			size += len(line)
			previous = label
		}
	}
	body, body_err := strings.concatenate(lines[:])
	if body_err != nil {return}
	wire, wire_err := strings.concatenate({body, verified_sum_line(body)})
	if wire_err != nil {return}
	// Replace the history entry itself, even if corrupted history is a symlink.
	if !mkdir_p(state.store.dir) {return}
	scratch, scratch_err := os.make_directory_temp(state.store.dir, "times.", context.allocator)
	if scratch_err != nil {return}
	defer os.remove_all(scratch)
	path := join_path(scratch, "times")
	if publish_files({{path, wire}}).kind == "" {os.rename(path, join_path(state.store.dir, "times"))}
}
