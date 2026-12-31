#+test
package main

import "core:mem/virtual"
import "core:testing"
import "../formal"

// A part that asks for a tool first may do so under its own arena. The answer must not live there.
@(test)
test_reuse_tool_info_outlives_a_part :: proc(t: ^testing.T) {
	command, part: virtual.Arena
	testing.expect(t, virtual.arena_init_growing(&command) == nil)
	defer virtual.arena_destroy(&command)
	testing.expect(t, virtual.arena_init_growing(&part) == nil)
	defer virtual.arena_destroy(&part)

	state := Verify_Reuse{allocator = virtual.arena_allocator(&command)}
	{
		context.allocator = virtual.arena_allocator(&part)
		reuse_tool_info(&state, .Evaluator)
	}
	testing.expect_value(t, part.total_used, 0)
	testing.expect(t, state.tools[.Evaluator].loaded && state.tools[.Evaluator].root != "")
}

@(test)
env_use_table :: proc(t: ^testing.T) {
	policies := [?]Env_Policy{
		{}, {.Tools, {.Compile}}, {.Tools, {.Lean}}, {.Tools, {.Quint}}, {.Replay, {}}, {.Declared_Replay, {}},
	}
	for row in ([?]struct {name: string, uses: [6]Env_Use}{
		{"LANG", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Inherit}},
		{"LD_X", {.Inherit, .Key, .Key, .Key, .Key, .Key}},
		{"RAVEN_BUILD_ROOT", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Remove}},
		{"RAVEN_TOOL_CC", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Remove}},
		{"RAVEN_COMPILE_SLOTS", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Remove}},
		{"RAVEN_SPEC_ROOT", {.Inherit, .Key, .Remove, .Remove, .Key, .Key}},
		{"RAVEN_OTHER", {.Inherit, .Key, .Key, .Key, .Key, .Key}},
		{"PATH", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Inherit}},
		{"QUINT_HOME", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Remove}},
		{"SDKROOT", {.Inherit, .Key, .Remove, .Remove, .Remove, .Remove}},
		{"ODIN_ROOT", {.Inherit, .Key, .Remove, .Remove, .Remove, .Remove}},
		{"LEAN_NAT_MAX_SIZE", {.Inherit, .Remove, .Key, .Remove, .Remove, .Remove}},
		{"ELAN_TOOLCHAIN", {.Inherit, .Remove, .Key, .Remove, .Remove, .Remove}},
		{"QUINT_RETRY_NONDET_SMALLER_THAN", {.Inherit, .Remove, .Remove, .Key, .Remove, .Remove}},
		{"NODE_OPTIONS", {.Inherit, .Remove, .Remove, .Remove, .Remove, .Remove}},
		{"DENO_TLS_CA_STORE", {.Inherit, .Remove, .Remove, .Remove, .Remove, .Remove}},
		{"ODIN_CHECK_JOBS", {.Inherit, .Remove, .Remove, .Remove, .Remove, .Remove}},
		{"DISPLAY", {.Inherit, .Inherit, .Inherit, .Inherit, .Inherit, .Remove}},
	}) {
		for policy, i in policies {
			testing.expectf(t, env_use(policy, row.name) == row.uses[i], "%s for %v", row.name, policy)
		}
	}
}

@(test)
env_start_policy :: proc(t: ^testing.T) {
	replay := formal.Part{kind = .Replay}
	testing.expect_value(t, start_env_policy(replay, false).mode, Env_Mode.Unclaimed)
	testing.expect_value(t, start_env_policy(replay, true).mode, Env_Mode.Replay)
	replay.inputs_declared = true
	for part in ([3]formal.Part{replay, {kind = .Build}, {kind = .Proof}}) {
		testing.expect_value(t, start_env_policy(part, true), start_env_policy(part, false))
	}
}

@(test)
env_lists_leave_no_gap :: proc(t: ^testing.T) {
	names := [?]string{"SDKROOT", "DEVELOPER_DIR", "MACOSX_DEPLOYMENT_TARGET", "CPATH", "LIBRARY_PATH",
		"LANG", "LC_ALL", "TZ", "RAVEN_SPEC_ROOT", "RAVEN_X", "ODIN_X", "LEAN_X", "QUINT_X", "ELAN_X",
		"DENO_X", "NODE_X", "DYLD_X", "LD_X", "RAVEN_COMPILE_SLOTS", "RAVEN_COMPILE_SLOT_DIR", "RAVEN_PROGRAM_STORE_MB"}
	for kind in formal.Part_Kind {
		for marked in ([2]bool{false, true}) {
			part := formal.Part{kind = kind, inputs_declared = marked, lean = marked}
			part.config.engine.name = .Veil
			policy := part_env_policy(part)
			if policy.mode == .Unclaimed {continue}
			for name, i in names {
				if i >= 5 && i <= 7 || i >= len(names)-3 {continue}
				testing.expectf(t, env_use(policy, name) != .Inherit, "%s for %v", name, part.kind)
			}
		}
	}
}

@(test)
test_verify_jobs :: proc(t: ^testing.T) {
	for sample in ([?][3]int{{0, 6, 6}, {0, 1024, 64}, {0, 1, 1}, {2, 6, 2}, {64, 2, 64}}) {
		testing.expect_value(t, verify_jobs(sample[0], sample[1]), sample[2])
	}
	testing.expect_value(t, verify_pool_size(5), 5)
}

@(test)
test_odin_build_env_key :: proc(t: ^testing.T) {
	for name in ([?]string{"SDKROOT", "CPATH", "CLANG_TEST", "LD_PRELOAD", "DYLD_LIBRARY_PATH", "ODIN_ROOT",
	                       "ODIN_CLANG_PATH", "ODIN_LLD_PATH", "ODIN_NASM_PATH", "ODIN_ANDROID_TEST", "SOURCE_DATE_EPOCH"}) {
		testing.expectf(t, odin_build_env_key(name), "missing %s", name)
	}
	for name in ([?]string{"LANG", "LC_ALL", "LC_CTYPE", "TZ", "ODIN_X", "ODIN_CHECK_JOBS", "RAVEN_X", "RAVEN_SPEC_ROOT"}) {
		testing.expectf(t, !odin_build_env_key(name), "unexpected %s", name)
	}
}
