package formal

import "core:mem"
import "core:mem/virtual"
import "core:testing"

@(private = "file")
DOOR_PATH :: "specs/door.qnt"
@(private = "file")
DOOR_INIT :: "module door {\n  action init = true\n"
@(private = "file")
DOOR_MACHINE :: DOOR_INIT + "  action step = true\n"
@(private = "file")
DOOR_INV :: DOOR_MACHINE + "  val inv = true\n}\n"
@(private = "file")
DOOR_BOTH :: DOOR_MACHINE + "  val inv = true\n  val invariant = true\n"
@(private = "file")
OTHER_MODULE :: "module other { action init = true action step = true val invariant = true }"

@(private = "file")
REASON_SETTING :: "has init and step but no invariant safe. Set models.specs/door.qnt.invariant in raven.json"
@(private = "file")
REASON_INV :: REASON_SETTING + ". Candidate to review: inv"
@(private = "file")
REASON_INVARIANT :: REASON_SETTING + ". Candidate to review: invariant"
@(private = "file")
REASON_BOTH :: REASON_SETTING + ". Candidates to review: inv, invariant"

@(private = "file")
discover_hint_fixture :: proc(t: ^testing.T, a: mem.Allocator, path, source: string, configs: []Model_Config, selection: []string, loc := #caller_location) -> Plan {
	config: Config
	if len(configs) > 0 {
		config.models = []Model_Entry{{path = path, configs = configs}}
	}
	plan, problems, err := discover({{path = path, kind = .Quint, text = source}}, config, selection, a)
	testing.expect_value(t, err, mem.Allocator_Error.None, loc = loc)
	testing.expect_value(t, len(problems), 0, loc = loc)
	testing.expect_value(t, len(plan.skipped), 0, loc = loc)
	return plan
}

@(private = "file")
expect_hint_finding :: proc(t: ^testing.T, plan: Plan, path, reason: string, loc := #caller_location) {
	if testing.expect_value(t, len(plan.unresolved), 1, loc = loc) {
		finding := plan.unresolved[0]
		testing.expect_value(t, finding.path, path, loc = loc)
		testing.expect_value(t, finding.reason, reason, loc = loc)
		testing.expect_value(t, finding.of, Part_Kind.Setup, loc = loc)
		testing.expect_value(t, len(finding.inputs), 0, loc = loc)
	}
}

@(private = "file")
expect_hint_model :: proc(t: ^testing.T, plan: Plan, module, invariant, detail: string, simulate: bool, runs: []string, loc := #caller_location) {
	if !testing.expect_value(t, len(plan.parts), 2, loc = loc) {return}
	tool, model := plan.parts[0], plan.parts[1]
	testing.expect_value(t, tool.kind, Part_Kind.Tool, loc = loc)
	testing.expect_value(t, tool.tool, Tool.Quint, loc = loc)
	testing.expect_value(t, tool.path, "quint", loc = loc)
	testing.expect_value(t, model.kind, Part_Kind.Model, loc = loc)
	testing.expect_value(t, model.path, DOOR_PATH, loc = loc)
	testing.expect_value(t, model.module, module, loc = loc)
	testing.expect_value(t, model.config.invariant, invariant, loc = loc)
	testing.expect_value(t, model.detail, detail, loc = loc)
	testing.expect_value(t, model.simulate, simulate, loc = loc)
	if testing.expect_value(t, len(model.runs), len(runs), loc = loc) {
		for run, i in runs {
			testing.expect_value(t, model.runs[i], run, loc = loc)
		}
	}
}

@(test)
invariant_hint_candidates :: proc(t: ^testing.T) {
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), mem.Allocator_Error.None)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	cases := [?]struct{source, reason: string}{
		{DOOR_INV, REASON_INV},
		{DOOR_MACHINE + "  val invariant = true\n}\n", REASON_INVARIANT},
		{DOOR_BOTH + "}\n", REASON_BOTH},
		{DOOR_MACHINE + "  val invariant = true\n  val inv = true\n}\n", REASON_BOTH},
		{DOOR_MACHINE + "  def inv = true\n}\n", REASON_INV},
		{DOOR_MACHINE + "}\n", REASON_SETTING},
		{DOOR_MACHINE + `
  val inv_all = true
  val Inv = true
  action inv = true
  val label = "val invariant"
  /* val inv = true */
}
`, REASON_SETTING},
		{DOOR_MACHINE + "  val inv = true\n  run smoke = assert(true)\n}\n", REASON_INV},
	}
	for c in cases {
		plan := discover_hint_fixture(t, a, DOOR_PATH, c.source, {}, {DOOR_PATH})
		testing.expect_value(t, len(plan.parts), 0)
		expect_hint_finding(t, plan, DOOR_PATH, c.reason)
	}
}

@(test)
invariant_hint_module_and_selection :: proc(t: ^testing.T) {
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), mem.Allocator_Error.None)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	source := DOOR_INV + OTHER_MODULE
	by_stem := discover_hint_fixture(t, a, DOOR_PATH, source, {}, {DOOR_PATH})
	testing.expect_value(t, len(by_stem.parts), 0)
	expect_hint_finding(t, by_stem, DOOR_PATH, REASON_INV)

	by_main := discover_hint_fixture(t, a, DOOR_PATH, source, {{main = "other"}}, {DOOR_PATH})
	testing.expect_value(t, len(by_main.parts), 0)
	expect_hint_finding(t, by_main, DOOR_PATH, REASON_INVARIANT)

	mixed := discover_hint_fixture(t, a, DOOR_PATH, source, {{}, {main = "other", invariant = "invariant"}}, {DOOR_PATH})
	expect_hint_finding(t, mixed, DOOR_PATH, REASON_INV)
	expect_hint_model(t, mixed, "other", "invariant", "simulate 1000x60, main other", true, {})

	nested_path :: "my specs/v1/door.qnt"
	nested := discover_hint_fixture(t, a, nested_path, DOOR_INV, {}, {nested_path})
	testing.expect_value(t, len(nested.parts), 0)
	expect_hint_finding(t, nested, nested_path, "has init and step but no invariant safe. Set models.my specs/v1/door.qnt.invariant in raven.json. Candidate to review: inv")

	excluded := discover_hint_fixture(t, a, DOOR_PATH, DOOR_INV, {}, {"elsewhere"})
	testing.expect_value(t, len(excluded.parts), 0)
	testing.expect_value(t, len(excluded.unresolved), 0)
}

@(test)
invariant_hint_model_discovery :: proc(t: ^testing.T) {
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), mem.Allocator_Error.None)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	with_safe :: DOOR_BOTH + "  val safe = true\n}\n"
	default_safe := discover_hint_fixture(t, a, DOOR_PATH, with_safe, {}, {DOOR_PATH})
	testing.expect_value(t, len(default_safe.unresolved), 0)
	expect_hint_model(t, default_safe, "door", "safe", "simulate 1000x60", true, {})

	for source in ([]string{DOOR_BOTH + "}\n", with_safe}) {
		for invariant in ([]string{"inv", "invariant"}) {
			explicit := discover_hint_fixture(t, a, DOOR_PATH, source, {{invariant = invariant}}, {DOOR_PATH})
			testing.expect_value(t, len(explicit.unresolved), 0)
			expect_hint_model(t, explicit, "door", invariant, "simulate 1000x60", true, {})
		}
	}

	without_step :: DOOR_INIT + "  val inv = true\n"
	typecheck := discover_hint_fixture(t, a, DOOR_PATH, without_step + "}\n", {}, {DOOR_PATH})
	testing.expect_value(t, len(typecheck.unresolved), 0)
	expect_hint_model(t, typecheck, "door", "safe", "typecheck only", false, {})

	run_only := discover_hint_fixture(t, a, DOOR_PATH, without_step + "  run smoke = assert(true)\n}\n", {}, {DOOR_PATH})
	testing.expect_value(t, len(run_only.unresolved), 0)
	expect_hint_model(t, run_only, "door", "safe", "1 run", false, {"smoke"})
}

@(test)
invariant_hint_explicit_selector_errors :: proc(t: ^testing.T) {
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), mem.Allocator_Error.None)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	cases := [?]struct{source, invariant, reason: string}{
		{DOOR_INV, "typo", "no value typo"},
		{DOOR_INV, "safe", "no value safe"},
		{DOOR_MACHINE + "  val inv = true\n  val safe = true\n}\n", "typo", "no value typo"},
	}
	for c in cases {
		config := Config{models = []Model_Entry{{path = DOOR_PATH, configs = []Model_Config{{invariant = c.invariant}}}}}
		plan, problems, err := discover({{path = DOOR_PATH, kind = .Quint, text = c.source}}, config, {DOOR_PATH}, a)
		testing.expect_value(t, err, mem.Allocator_Error.None)
		testing.expect_value(t, len(plan.parts), 0)
		testing.expect_value(t, len(plan.skipped), 0)
		testing.expect_value(t, len(plan.unresolved), 0)
		if testing.expect_value(t, len(problems), 1) {
			finding := problems[0]
			testing.expect_value(t, finding.path, DOOR_PATH)
			testing.expect_value(t, finding.reason, c.reason)
			testing.expect_value(t, finding.of, Part_Kind.Setup)
			testing.expect_value(t, len(finding.inputs), 0)
		}
	}
}
