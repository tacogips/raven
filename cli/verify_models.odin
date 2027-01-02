package main

import "core:fmt"
import "../formal"

Model_Limits :: struct {stop, rate: int, combinations: u64}

model_limits :: proc(budget: formal.Budget, plan: formal.Plan, index: int) -> Model_Limits {
	part := plan.parts[index]
	if part.kind == .Model {
		entry, found := verify_part_budget(budget, plan, index)
		return {formal.model_stop(budget, entry, found), entry.rate.? or_else formal.RATE_FLOOR,
			formal.combination_limit(budget, entry)}
	}
	limits := Model_Limits{}
	if part.tool == .Simulations {
		limits.rate = formal.RATE_FLOOR
		for member, i in plan.parts {
			if member.kind != .Model {continue}
			group, found := formal.together_of(plan, i)
			if !found || group != index {continue}
			m := model_limits(budget, plan, i)
			limits.stop, limits.rate = max(limits.stop, m.stop), min(limits.rate, m.rate)
		}
	}
	return limits
}

// A shared run can enforce only one combination policy.
common_combinations :: proc(budget: formal.Budget, plan: formal.Plan, index: int, active: []bool) -> u64 {
	limit: u64
	for member, i in plan.parts {
		if member.kind != .Model || !active[i] {continue}
		group, found := formal.together_of(plan, i)
		if !found || group != index {continue}
		entry, _ := verify_part_budget(budget, plan, i)
		next := formal.combination_limit(budget, entry)
		if limit != 0 && next != limit {return 0}
		limit = next
	}
	return limit
}

model_name :: proc(plan: formal.Plan, part: int) -> string {
	return part_short_label(plan.parts[part]) if plan.parts[part].kind == .Model else fmt.aprintf("model %s", plan.parts[part].path)
}

@(private = "file")
choice_product :: proc(product: u64) -> string {
	if product == max(u64) {return fmt.aprintf("at least %d", product)}
	return fmt.aprint(product)
}

choices_warning :: proc(name: string, choices: formal.Choices, limit: u64, taken, steps: int) -> string {
	return fmt.aprintf("combination limit exceeded for %s: step chooses from %s combinations (%s), above %d; probe ended after %d of %d steps with no enabled action found\n  add an idle step for an ended run, or choose values inside the action that uses them, after its guards",
		name, choice_product(choices.product), choices.sizes, limit, taken, steps)
}

guard_warning :: proc(name: string, guard: formal.Guard_Choices, limit: u64) -> string {
	return fmt.aprintf("combination limit exceeded for %s: %s is below %s combinations (%s) of retried choices it does not read, above %d if the guard rejects\n  move the guard before those choices, and choose values inside the action that uses them",
		name, guard.location, choice_product(guard.product), guard.sizes, limit)
}

choices_note :: proc(name: string, choices: formal.Choices) -> string {
	if choices.open {
		return fmt.aprintf("note %s: step choice product is unknown; using the simulation rate and time limit", name)
	}
	return fmt.aprintf("note %s: step can choose from %s combinations (%s); an exhaustive end at that product was not established",
		name, choice_product(choices.product), choices.sizes)
}

rate_warning :: proc(name: string, samples: int, used_ms, tenths: i64, floor: int, choices: formal.Choices, limit: u64) -> string {
	message := fmt.aprintf("warning %s: %d.%d traces per second (%d samples, %.1f s), below %d",
		name, tenths / 10, tenths % 10, samples, f64(used_ms) / 1000, floor)
	if choices.product > limit && !choices.open {
		return fmt.aprintf("%s\n  possible cause: step can choose from %s combinations (%s)", message, choice_product(choices.product), choices.sizes)
	}
	return message
}

stop_message :: proc(name: string, stop: int, hung: bool, choices: formal.Choices, limit: u64, budget: formal.Budget) -> string {
	cause := "no large choice was found in step; look for large sets or values in the invariant and the actions"
	if choices.open {
		cause = "step choice product is unknown; look for state-dependent sets, expensive invariants or large states"
	} else if choices.product > limit {
		cause = fmt.aprintf("step can choose from %s combinations (%s) before its guards", choice_product(choices.product), choices.sizes)
	}
	seconds := i64(stop)
	unit := "processor time"
	if hung {
		seconds *= formal.WALL_FACTOR
		unit = "elapsed time"
	}
	suggested := min(stop, formal.MAX_MODEL_STOP / 2) * 2 if stop < formal.MAX_MODEL_STOP / 2 else formal.MAX_MODEL_STOP
	return fmt.aprintf("stopped %s: above its limit of %d s of %s\n  possible cause: %s\n  if it must take this long, write in raven.json:\n  %s",
		name, seconds, unit, cause, print_budget_suggestion(budget, name, "stop", suggested))
}
