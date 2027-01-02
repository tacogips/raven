package formal

import "core:strconv"
import "core:strings"

TIME_LIMIT_SECONDS :: #config(RAVEN_TEST_TIME_LIMIT, 300)

STOP_FACTOR :: 3
WALL_FACTOR :: 4
RATE_FLOOR :: 20
RATE_MEASURED_MS :: #config(RAVEN_TEST_RATE_MEASURED_MS, 10_000)
MAX_MODEL_STOP :: int(min(i64(max(int)), max(i64) / (WALL_FACTOR * 1000)))

Part_Budget :: struct {
	label:  string,
	limit:  int,
	stop: int,
	combinations: u64,
	rate: Maybe(int),
	reason: string,
}

Budget :: struct {
	enforced: bool,
	limit:    int,
	combinations: u64,
	parts:    []Part_Budget,
}

Time_Verdict :: enum {Within, Waited, Slow, Allowed, Stale}

budget_limit :: proc(b: Budget) -> int {
	return b.limit if b.limit != 0 else TIME_LIMIT_SECONDS
}

// The returned entry borrows strings from the caller's budget.
part_budget :: proc(b: Budget, label, short_label: string) -> (Part_Budget, bool) {
	for entry in b.parts {
		if entry.label == label {return entry, true}
	}
	for entry in b.parts {
		if entry.label == short_label {return entry, true}
	}
	return {}, false
}

time_verdict :: proc(b: Budget, entry: Part_Budget, found: bool, wall_ms, cpu_ms: i64) -> Time_Verdict {
	has_limit := found && entry.limit != 0
	ordinary := i64(budget_limit(b)) * 1000
	limit := i64(entry.limit) * 1000 if has_limit else ordinary
	if cpu_ms < 0 {return .Waited if wall_ms > limit else .Within}
	used := min(wall_ms, cpu_ms)
	if used > limit {return .Slow}
	if wall_ms > limit {return .Waited}
	if used > ordinary {return .Allowed}
	if has_limit && used < ordinary / 2 {return .Stale}
	return .Within
}

suggested_limit :: proc(used_ms: i64) -> int {
	// A minute is 40 seconds of measured time after scaling by 1.5.
	minutes := used_ms / 40_000
	if used_ms % 40_000 > 0 {minutes += 1}
	return int(min(max(minutes, 1) * 60, i64(max(int)) / 1000))
}

model_stop :: proc(b: Budget, entry: Part_Budget, found: bool) -> int {
	if found && entry.stop > 0 {return entry.stop}
	limit := entry.limit if found && entry.limit > 0 else budget_limit(b)
	return min(limit, MAX_MODEL_STOP / STOP_FACTOR) * STOP_FACTOR
}

combination_limit :: proc(b: Budget, entry: Part_Budget) -> u64 {
	if entry.combinations != 0 {return entry.combinations}
	return b.combinations if b.combinations != 0 else LARGE_CHOICES
}

simulation_ms :: proc(text: string) -> (i64, bool) {
	prefix :: "[ok] No violation found ("
	suffix :: " traces/second)."
	last := ""
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, prefix) {last = line}
	}
	if !strings.has_suffix(last, suffix) {return 0, false}
	rest = last[len(prefix):len(last)-len(suffix)]
	duration, found := strings.split_iterator(&rest, "ms at ")
	rate := rest
	ms, duration_ok := strconv.parse_i64(duration, 10)
	_, rate_ok := strconv.parse_u64(rate, 10)
	return ms, found && duration_ok && ms >= 0 && rate_ok
}

slow_rate :: proc(samples: int, wall_ms, cpu_ms: i64, floor: int) -> (i64, bool) {
	measured_ms := min(wall_ms, cpu_ms)
	if measured_ms < RATE_MEASURED_MS || floor <= 0 || samples <= 0 ||
	   i64(samples) > max(i64) / 10_000 || measured_ms > max(i64) / i64(floor) {
		return 0, false
	}
	return i64(samples) * 10_000 / measured_ms, i64(samples) * 1000 < i64(floor) * measured_ms
}
