package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../formal"
import "../reuse"
import rule "../reuse/rule"

// lifetime: the command arena owns the project identifier.
project_identity :: proc(root: string) -> (project, problem: string) {
	git, found := find_tool("git")
	if !found {return "", "git is unavailable"}
	environment, err := os.environ(context.allocator)
	if err != nil {return "", "cannot read the git environment"}
	env, alloc_err := make([dynamic]string, 0, len(environment))
	if alloc_err != nil {return "", "cannot allocate the git environment"}
	for item in environment {
		name, _, _ := strings.partition(item, "=")
		if name == "GIT_DIR" || name == "GIT_WORK_TREE" || name == "GIT_COMMON_DIR" {continue}
		if _, push_err := append(&env, item); push_err != nil {return "", "cannot allocate the git environment"}
	}
	result, stdout, _, proc_err := os.process_exec({
		command = {git, "rev-parse", "--path-format=absolute", "--git-common-dir", "--show-prefix"},
		working_dir = root, env = env[:],
	}, context.allocator)
	if proc_err != nil || exit_code_of(result) != 0 {return "", "cannot identify a git worktree"}
	common, separator, prefix := strings.partition(string(stdout), "\n")
	if separator == "" || !is_absolute(common) || !strings.has_suffix(prefix, "\n") {
		return "", "cannot identify the git common directory"
	}
	prefix = prefix[:len(prefix)-1]
	if strings.contains_any(prefix, "\n\r") {return "", "cannot read the git worktree prefix"}
	attempt: Attempt
	canonical, ok := realpath(&attempt, common, true)
	if !ok {return "", "cannot resolve the git common directory"}
	wire, wire_err := strings.concatenate({canonical, "\x00", prefix, "\x00"})
	if wire_err != nil {return "", "cannot allocate the project identity"}
	hex := reuse.hex_digest(reuse.content_digest(wire))
	id, id_err := strings.clone(string(hex[:]))
	if id_err != nil {return "", "cannot allocate the project identity"}
	return id, ""
}

// lifetime: state, the output path and the store strings belong to the command arena.
shared_open :: proc(state: ^Verify_Reuse, out: Output, create: bool) {
	attempt: Attempt
	policy, ok := policy_dir(&attempt, ".")
	if !ok || out.dir == "" || out.dir != policy.target {
		state.unshared = "the output directory is outside the build policy"
		return
	}
	project, problem := project_identity(state.root)
	if problem != "" {state.unshared = problem; return}
	base, _ := os.split_path(out.dir)
	dir := base
	for component in ([3]string{"shared", project, "v1"}) {
		path, alloc_err := strings.concatenate({dir, "/", component})
		if alloc_err != nil {state.unshared = "cannot allocate the shared store path"; return}
		dir = path
		if !reuse.private_directory(dir, create, state.allocator) {
			state.unshared = fmt.aprintf("%s is not a private directory", dir)
			if create {fmt.printfln("note: passes are not shared: %s", state.unshared)}
			return
		}
	}
	state.project = project
	state.shared = {dir = dir, origin = state.root}
}

kind_is_local :: proc(kind: formal.Part_Kind) -> bool {
	switch kind {
	case .Setup, .Tool, .Extraction, .Build, .Check, .Vectors, .Replay:
		return true
	case .Bindings, .Codegen, .Proof, .Definitions, .Model, .Refute:
		return false
	}
	return true
}

// lifetime: state owns both store paths.
part_store :: proc(state: ^Verify_Reuse, index: int) -> reuse.Store {
	return state.store if state.choices[index].is_local else state.shared
}

// lifetime: state owns the root and output paths; data is borrowed for the scan.
product_portable :: proc(state: ^Verify_Reuse, index: int, data: []byte) -> bool {
	if state.choices[index].is_local {return true}
	return !strings.contains(string(data), state.root) && !strings.contains(string(data), state.output)
}

// lifetime: state owns the choices and store paths.
shared_lookup :: proc(state: ^Verify_Reuse, create: bool) {
	keys, keys_err := make([dynamic]rule.Digest, 0, len(state.choices))
	indices, indices_err := make([dynamic]int, 0, len(state.choices))
	if keys_err != nil || indices_err != nil {state.failed_store = state.shared.dir; return}
	for &choice, i in state.choices {
		if !choice.before.known {continue}
		if choice.is_local {
			record := reuse.store_lookup(state.store, choice.before.key, context.allocator)
			choice.reusable = rule.may_reuse(false, choice.before, record)
		} else if !create {
			record, origin := reuse.store_lookup_from(state.shared, choice.before.key, context.allocator)
			choice.reusable = rule.may_reuse(false, choice.before, record)
			choice.from = origin
		} else {
			if _, err := append(&keys, choice.before.key); err != nil {state.failed_store = state.shared.dir; return}
			if _, err := append(&indices, i); err != nil {state.failed_store = state.shared.dir; return}
		}
	}
	if len(keys) == 0 {return}
	hits, hit_err := make([]bool, len(keys))
	if hit_err != nil ||
	   reuse.store_use(state.shared, keys[:], hits, context.allocator) != .None {
		state.failed_store = state.shared.dir
		return
	}
	for hit, i in hits {state.choices[indices[i]].reusable = hit}
}
