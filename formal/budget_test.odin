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
		{"model queue.qnt", 400, "short"},
		{"model queue.qnt (safety)", 600, "exact"},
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
