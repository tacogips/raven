package main

import "core:fmt"
import "../formal"

verify_part_budget :: proc(budget: formal.Budget, plan: formal.Plan, index: int) -> (formal.Part_Budget, bool) {
	if len(budget.parts) == 0 {return {}, false}
	return formal.part_budget(budget, part_label(plan, index), part_short_label(plan.parts[index]))
}

verify_budget_labels :: proc(budget: formal.Budget, plan: formal.Plan) -> bool {
	valid := true
	for entry in budget.parts {
		found := false
		for part, index in plan.parts {
			if part.kind == .Tool || part.kind == .Setup {continue}
			if entry.label == part_short_label(part) || entry.label == part_label(plan, index) {
				found = true
				break
			}
		}
		if !found {
			fail(EXIT_USAGE, "%s: time.parts.%s: no part matches this label", CONFIG_FILE, entry.label)
			valid = false
		}
	}
	return valid
}

print_verify_budget :: proc(budget: formal.Budget, plan: formal.Plan, results: []Part_Result) -> bool {
	ordinary := formal.budget_limit(budget)
	slow := 0
	for result in results {
		if result.verdict == .Slow {slow += 1}
	}
	if slow > 0 {
		if budget.enforced {
			fmt.printfln("raven verify: %s above their limit", plural(slow, "part"))
		} else {
			fmt.printfln("raven verify: %s above %d s", plural(slow, "part"), ordinary)
		}
	}
	for result, index in results {
		if result.verdict == .Within {continue}
		label := part_label(plan, index)
		entry, found := verify_part_budget(budget, plan, index)
		limit := entry.limit if found && entry.limit != 0 else ordinary
		cpu := f64(result.cpu_ms) / 1000
		switch result.verdict {
		case .Within:
		case .Waited:
			if result.cpu_ms < 0 {
				fmt.printfln("waited %s: ran %.3f s; processor time unavailable", label, result.seconds)
			} else {
				fmt.printfln("waited %s: ran %.3f s but used %.3f s of processor time; not judged as slow", label, result.seconds, cpu)
			}
		case .Slow:
			used := min(i64(result.seconds * 1000), result.cpu_ms)
			fmt.printfln("slow %s: ran %.3f s, processor %.3f s, limit %d s", label, result.seconds, cpu, limit)
			fmt.println("  make it smaller or split it; if it must take this long, write in raven.json:")
			fmt.println(" ", print_budget_suggestion(budget, label, "limit", max(formal.suggested_limit(used), ordinary + 1)))
		case .Allowed:
			fmt.printfln("allowed %s: ran %.3f s, processor %.3f s, limit %d s (%s)", label, result.seconds, cpu, limit, entry.reason)
		case .Stale:
			fmt.printfln("stale %s: ran %.3f s, processor %.3f s; consider removing time.parts.%s from raven.json",
				label, result.seconds, cpu, entry.label)
		}
	}
	return budget.enforced && slow > 0
}

print_budget_suggestion :: proc(budget: formal.Budget, label, key: string, limit: int) -> string {
	entry := Json_Dict{
		{key, Json_Number_Int(fmt.aprint(limit))},
		{"reason", string("WHY")},
	}
	parts := Json_Dict{{label, entry}}
	fields := Json_Dict{{"parts", parts}}
	if budget.limit != 0 {
		fields = Json_Dict{{"limit", Json_Number_Int(fmt.aprint(budget.limit))}, {"parts", parts}}
	}
	return json_dumps(Json_Dict{{"version", Json_Number_Int("1")}, {"time", fields}})
}
