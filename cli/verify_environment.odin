package main

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "../formal"

VERIFY_FIXED_ENV :: [3][2]string{{"LANG", "C.UTF-8"}, {"LC_ALL", "C.UTF-8"}, {"TZ", "UTC"}}

verify_environment :: proc(plan: formal.Plan) -> int {
	for name in VERIFY_REMOVED_ENV {os.unset_env(name)}
	os.unset_env("LANGUAGE")
	os.unset_env(LEAN_VERIFIED_ENV)
	for setting in VERIFY_FIXED_ENV {
		if err := os.set_env(setting[0], setting[1]); err != nil {
			return fail(EXIT_FAILURE, "cannot set %s: %v", setting[0], err)
		}
	}
	for p in plan.parts {
		if p.kind == .Proof || p.kind == .Definitions || p.kind == .Bindings || (p.kind == .Vectors && p.lean) {
			return use_mise_lean()
		}
	}
	return 0
}

Env_Mode :: enum {Unclaimed, Tools, Replay, Declared_Replay}
Env_Group :: enum {Compile, Lean, Quint}
Env_Policy :: struct {
	mode: Env_Mode,
	groups: bit_set[Env_Group],
}
Env_Use :: enum {Inherit, Key, Remove}

part_env_policy :: proc(part: formal.Part) -> Env_Policy {
	switch part.kind {
	case .Setup: return {}
	case .Tool:
		return {.Tools, {.Quint}} if formal.group_tool(part.tool) else {}
	case .Build, .Extraction: return {.Tools, {.Compile}}
	case .Vectors: return {.Tools, {.Compile, .Lean} if part.lean else {.Compile, .Quint}}
	case .Proof, .Definitions, .Bindings: return {.Tools, {.Lean}}
	case .Check:
		return {.Tools, {.Quint}} if part.config.engine.name == .Veil else {}
	case .Codegen, .Model, .Refute: return {.Tools, {.Quint}}
	case .Replay: return {.Declared_Replay if part.inputs_declared else .Replay, {}}
	}
	return {}
}

start_env_policy :: proc(part: formal.Part, claimed: bool) -> Env_Policy {
	policy := part_env_policy(part)
	return {} if policy.mode == .Replay && !claimed else policy
}

env_use :: proc(policy: Env_Policy, name: string) -> Env_Use {
	if policy.mode == .Unclaimed {return .Inherit}
	declared := policy.mode == .Declared_Replay
	switch name {
	case "LANG", "LC_ALL", "TZ", "PATH", "HOME", "USER", "LOGNAME", "TMPDIR":
		return .Inherit
	case "RAVEN_VERIFY_FRESH", "RAVEN_KEEP_TEST_SCRATCH", "RAVEN_QUINT_KEEP_ALL", "RAVEN_OUTPUT_DIR",
	     "RAVEN_LEAN_AUDIT_DIR", "RAVEN_AUDIT_RESULTS", LEAN_VERIFIED_ENV, "RAVEN_VERIFY_SLOTS",
	     "RAVEN_VERIFY_SLOT_DIR", "RAVEN_VERIFY_SLOT", "RAVEN_AUDIT_LEAN_PATH",
	     "RAVEN_BUILD_ROOT", "RAVEN_VEIL_HOME", "RAVEN_VEIL_CACHE_GB", "RAVEN_ODIN_FLAGS",
	     "RAVEN_COMPILE_SLOTS", "RAVEN_COMPILE_SLOT_DIR", "RAVEN_PROGRAM_STORE_MB", "QUINT_HOME":
		return .Remove if declared else .Inherit
	case "RAVEN_SPEC_ROOT":
		return .Remove if policy.mode == .Tools && .Compile not_in policy.groups else .Key
	}
	if strings.has_prefix(name, "RAVEN_TOOL_") {return .Remove if declared else .Inherit}
	for prefix in ([3]string{"DYLD_", "LD_", "RAVEN_"}) {
		if strings.has_prefix(name, prefix) {return .Key}
	}
	if compile_env_name(name) || name == "ODIN_ROOT" || name == "ODIN_CLANG_PATH" ||
	   name == "ODIN_LLD_PATH" || name == "ODIN_NASM_PATH" || strings.has_prefix(name, "ODIN_ANDROID_") {
		return .Key if .Compile in policy.groups else .Remove
	}
	if strings.has_prefix(name, "LEAN_") || strings.has_prefix(name, "ELAN_") {
		return .Key if .Lean in policy.groups else .Remove
	}
	if strings.has_prefix(name, "QUINT_") {return .Key if .Quint in policy.groups else .Remove}
	for prefix in ([3]string{"ODIN_", "NODE_", "DENO_"}) {
		if strings.has_prefix(name, prefix) {return .Remove}
	}
	return .Remove if declared else .Inherit
}

// lifetime: the allocator owns both slices, which borrow strings from items.
part_environment :: proc(items: []string, policy: Env_Policy, allocator: mem.Allocator) -> ([]string, []string, mem.Allocator_Error) {
	counts: [Env_Use]int
	for item in items {
		name, _, _ := strings.partition(item, "=")
		counts[env_use(policy, name)] += 1
	}
	keyed, err := make([]string, counts[.Key], allocator)
	if err != nil {return nil, nil, err}
	removed, remove_err := make([]string, counts[.Remove], allocator)
	if remove_err != nil {
		delete(keyed, allocator)
		return nil, nil, remove_err
	}
	keys, drops := 0, 0
	for item in items {
		name, _, _ := strings.partition(item, "=")
		switch env_use(policy, name) {
		case .Key: keyed[keys] = item; keys += 1
		case .Remove: removed[drops] = name; drops += 1
		case .Inherit:
		}
	}
	slice.sort(removed)
	return keyed, removed, nil
}
