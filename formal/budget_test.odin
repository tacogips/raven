package formal

import "core:testing"

@(test)
verify_budget_boundaries :: proc(t: ^testing.T) {
	b := Budget{limit = 300}
	times := [?]i64{299_999, 300_000, 300_001}
	want := [?][3]Time_Verdict{
		{.Within, .Within, .Within},
		{.Within, .Within, .Within},
		{.Waited, .Waited, .Slow},
	}
	for wall, i in times {
		for cpu, j in times {
			testing.expect_value(t, time_verdict(b, {}, false, wall, cpu), want[i][j])
		}
	}
	entries := [?]Part_Budget{
		{label = "model queue.qnt", limit = 400, reason = "short"},
		{label = "model queue.qnt (safety)", limit = 600, reason = "exact"},
	}
	b.parts = entries[:]
	entry, found := part_budget(b, "model queue.qnt (safety)", "model queue.qnt")
	testing.expect(t, found)
	testing.expect_value(t, entry.reason, "exact")
	short, found_short := part_budget(b, "model queue.qnt (other)", "model queue.qnt")
	testing.expect(t, found_short)
	testing.expect_value(t, short.reason, "short")
	testing.expect_value(t, time_verdict(b, entry, true, 300_001, 300_001), Time_Verdict.Allowed)
	testing.expect_value(t, time_verdict(b, entry, true, 149_999, 149_999), Time_Verdict.Stale)
	testing.expect_value(t, time_verdict(b, entry, true, 150_000, 150_000), Time_Verdict.Within)
	testing.expect_value(t, time_verdict(b, entry, true, 149_999, -1), Time_Verdict.Within)
	testing.expect_value(t, time_verdict(b, entry, true, 600_001, -1), Time_Verdict.Waited)
	testing.expect_value(t, time_verdict(b, {}, false, 300_000, -1), Time_Verdict.Within)
	testing.expect_value(t, time_verdict(b, {}, false, 300_001, -1), Time_Verdict.Waited)
	testing.expect_value(t, suggested_limit(1), 60)
	testing.expect_value(t, suggested_limit(300_001), 480)
	testing.expect_value(t, suggested_limit(600_000), 900)
}

@(test)
model_budget_boundaries :: proc(t: ^testing.T) {
	testing.expect_value(t, model_stop({}, {}, false), 900)
	testing.expect_value(t, model_stop({}, {limit = 480}, true), 1440)
	testing.expect_value(t, model_stop({}, {stop = 1500}, true), 1500)
	testing.expect(t, model_stop({}, {limit = max(int)}, true) <= MAX_MODEL_STOP)
	testing.expect_value(t, time_verdict({}, {stop = 1500}, true, 1000, 1000), Time_Verdict.Within)
	fixtures := [?]struct{samples: int, wall, cpu: i64, slow: bool}{
		{100, 60_000, 9_999, false}, {100, 60_000, 10_000, true}, {200, 10_000, 10_000, false},
		{100, 60_000, -1, false}, {max(int), max(i64), max(i64), false},
	}
	for test in fixtures {
		_, slow := slow_rate(test.samples, test.wall, test.cpu, 20)
		testing.expect_value(t, slow, test.slow)
	}
	ms, ok := simulation_ms("[ok] No violation found (11000ms at 9 traces/second).")
	testing.expect(t, ok)
	testing.expect_value(t, ms, i64(11000))
	_, ok = simulation_ms("[ok] No violation found (11000ms at 9")
	testing.expect(t, !ok)
}
