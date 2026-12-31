package formal

TIME_LIMIT_SECONDS :: #config(RAVEN_TEST_TIME_LIMIT, 300)

Part_Budget :: struct {
	label:  string,
	limit:  int,
	reason: string,
}

Budget :: struct {
	enforced: bool,
	limit:    int,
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
	ordinary := i64(budget_limit(b)) * 1000
	limit := i64(entry.limit) * 1000 if found else ordinary
	if cpu_ms < 0 {return .Waited if wall_ms > limit else .Within}
	used := min(wall_ms, cpu_ms)
	if used > limit {return .Slow}
	if wall_ms > limit {return .Waited}
	if used > ordinary {return .Allowed}
	if found && used < ordinary / 2 {return .Stale}
	return .Within
}

suggested_limit :: proc(used_ms: i64) -> int {
	// A minute is 40 seconds of measured time after scaling by 1.5.
	minutes := used_ms / 40_000
	if used_ms % 40_000 > 0 {minutes += 1}
	return int(min(max(minutes, 1) * 60, i64(max(int)) / 1000))
}
