package main

// raven init [--check]: prepares a project. See docs/migration/raven-init.md.
//
// Ownership: everything allocates from the command arena (context.allocator, see util.odin),
// except the publication of the tool tree, which has its own arena (see tool_tree).

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "../support"
import "../formal"

INIT_USAGE :: `raven init [--check]
raven init --build-script
raven init --verify
Prepares the project in the working directory: the output storage and the quint-odin import
directory. --check changes nothing and fails when something is missing or stale.
--build-script installs scripts/build_raven.py so fresh checkouts can reuse Raven.
--verify writes raven.json when there is none, with every question that raven verify cannot
answer as a skip entry without a reason; nothing else is touched.
Exit 0 set up or current, 1 refused, failed or not current, 2 usage; other codes are those of
raven builds prepare.`

// Leftovers of an earlier setup that raven no longer reads. They are reported, never removed.
UNUSED_LEAN := [?]string{"Audit.lean", "audit_axioms.py", "bindings.py"}
UNUSED_QUINT := [?]string{"codegen.py", "shrink.py"}
UNUSED_FILE :: "raven does not read it; it may be removed"
UNUSED_TREE :: "tool files of another raven version; it may be removed"
TREE_PARENT :: "support"

OLD_COPY :: "old copy of Raven's sources; move it out of the project, raven carries its own"
DANGLING :: "link to a missing file; initialise the Raven submodule or remove the link"

// ---------------------------------------------------------------- support files

// The published tool tree of this process, "" until the first use.
tool_tree_dir: string

is_link :: proc(path: string) -> bool {
	info, errno := stat_entry(path, false)
	return errno == 0 && info.kind == .Symlink
}

real_dir :: proc(path: string) -> bool {
	info, errno := stat_entry(path, false)
	return errno == 0 && info.kind == .Directory
}

regular_file :: proc(path: string) -> bool {
	info, errno := stat_entry(path, false)
	return errno == 0 && info.kind == .Regular
}

// Publishes the embedded tool tree below .raven/support once per process.
tool_tree :: proc() -> (dir: string, code: int) {
	if tool_tree_dir != "" {return tool_tree_dir, 0}
	out, setup_code := use_output()
	if setup_code != 0 {return "", setup_code}
	parent := join_path(out.dir, TREE_PARENT)
	published, bad, err := publish_tool_tree(parent)
	#partial switch err {
	case .None:
	case .Changed:
		return "", fail(EXIT_FAILURE, "%s/%s was changed; remove %s and run the command again", shown_path(out, published), bad, shown_path(out, published))
	case .Out_Of_Memory:
		return "", fail(EXIT_FAILURE, "out of memory")
	case:
		return "", fail(EXIT_FAILURE, "cannot write %s: %v", shown_path(out, parent), err)
	}
	tool_tree_dir = published
	return published, 0
}

// publish_tree removes its temporary directory when an allocation fails, so it must see the
// failure instead of the process ending in the command allocator.
publish_tool_tree :: proc(parent: string) -> (published, bad: string, err: support.Error) {
	outer := context.allocator
	// lifetime: the arena owns every allocation of the publication and is destroyed on return;
	// published and bad are cloned into the command arena (outer) before that.
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {return "", "", .Out_Of_Memory}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	files, files_err := support.tool_files(context.allocator)
	if files_err != .None {return "", "", files_err}
	dir, first_bad, publish_err := support.publish_tree(parent, files, context.allocator)
	// The command allocator ends the process when it fails.
	if command_arena.procedure != nil {outer = command_arena}
	dir_copy, dir_err := strings.clone(dir, outer)
	bad_copy, bad_err := strings.clone(first_bad, outer)
	if dir_err != nil || bad_err != nil {out_of_memory()}
	return dir_copy, bad_copy, publish_err
}

// Path of one support file, by the order of section 2.2: the file in the project, else the
// embedded copy. rel is a path of the tool tree.
support_path :: proc(rel: string) -> (path: string, code: int) {
	if os.exists(rel) {return rel, 0}
	first := rel
	if slash := strings.index_byte(rel, '/'); slash > 0 {first = rel[:slash]}
	for p in ([]string{rel, first}) {
		if is_link(p) && !os.exists(p) {
			return "", fail(EXIT_FAILURE, "%s is a %s", p, DANGLING)
		}
	}
	// Recognize a prepared project before creating any output.
	x: Attempt
	out, found := find_output(&x, ".")
	if !path_lexists(".raven") && !path_lexists("_apalache-out") &&
	   !regular_file(join_path(support.IMPORT_DIR, support.MANIFEST)) &&
	   !(found && os.is_directory(out.dir)) {
		return "", fail(EXIT_FAILURE, "%s not found; run from the project root, or run raven init there first", rel)
	}
	tree, tree_code := tool_tree()
	if tree_code != 0 {return "", tree_code}
	return join_path(tree, rel), 0
}

// ---------------------------------------------------------------- init --verify

// The empty reasons are refused by raven verify, so the file never turns a question into a pass.
init_verify :: proc() -> int {
	if path_lexists(CONFIG_FILE) {
		fmt.println("kept", CONFIG_FILE)
		return 0
	}
	sources, _, code := project_sources()
	if code != 0 {return code}
	plan, _, err := formal.discover(sources, {}, {}, context.allocator)
	if err != nil {return fail(EXIT_FAILURE, "out of memory")}
	text := strings.builder_make()
	strings.write_string(&text, "{\n  \"version\": 1,\n  \"time\": {}")
	paths := make([dynamic]string)
	seen := make(map[string]bool)
	for f in plan.unresolved {
		if f.path in seen {continue}
		seen[f.path] = true
		append(&paths, f.path)
	}
	if len(paths) > 0 {
		strings.write_string(&text, ",\n  \"skip\": {")
		for path, i in paths {
			strings.write_string(&text, "," if i > 0 else "")
			fmt.sbprintf(&text, "\n    %s: \"\"", json_dumps(Json_Data(path)))
		}
		strings.write_string(&text, "\n  }")
	}
	strings.write_string(&text, "\n}\n")
	if publish_err := publish_exclusive(CONFIG_FILE, transmute([]byte)strings.to_string(text)); publish_err.kind != "" {
		return fail(EXIT_FAILURE, "cannot write %s: %s", CONFIG_FILE, publish_err.message)
	}
	fmt.println("created", CONFIG_FILE)
	for f in plan.unresolved {fmt.printfln("open %s: %s", f.path, f.reason)}
	return 0
}

// ---------------------------------------------------------------- init

Init_Findings :: struct {
	refused: [dynamic]string,
	kept:    [dynamic]string,
}

init_refuse :: proc(f: ^Init_Findings, path, reason: string) {
	append(&f.refused, fmt.aprintf("refused %s: %s", path, reason))
}

old_copies :: proc(f: ^Init_Findings) {
	if real_dir("ir") && os.is_file("ir/cmd/main.odin") {init_refuse(f, "ir", OLD_COPY)}
	if real_dir("cli") && (os.is_file("cli/build_paths.py") || os.is_file("cli/raven-builds.md")) {
		init_refuse(f, "cli", OLD_COPY)
	}
	if !is_link("lean-odin") && regular_file("lean-odin/runtime.c") {
		init_refuse(f, "lean-odin/runtime.c", OLD_COPY)
	}
}

support_links :: proc(f: ^Init_Findings) {
	paths := [?]string{support.IMPORT_DIR, "ir", "lean-odin", "lean-odin/runtime.c"}
	for path in paths {
		if !is_link(path) {continue}
		if !os.exists(path) {
			init_refuse(f, path, DANGLING)
		} else if path == support.IMPORT_DIR && !os.is_file(join_path(path, "itf.odin")) {
			init_refuse(f, path, "link does not lead to Raven's quint-odin")
		} else {
			append(&f.kept, fmt.aprintf("kept %s (link)", path))
		}
	}
}

// Leftovers in dir: a link, also a dangling one, or a regular file.
unused_files :: proc(out: ^[dynamic]string, dir: string, names: []string) {
	for name in names {
		path := join_path(dir, name)
		if is_link(path) || regular_file(path) {
			append(out, fmt.aprintf("unused %s: %s", path, UNUSED_FILE))
		}
	}
}

// Tool trees of other versions: real directories named like one, except this binary's.
unused_trees :: proc(lines: ^[dynamic]string) -> (ok: bool) {
	x: Attempt
	out, found := find_output(&x, ".")
	if !found {return true}
	parent := join_path(out.dir, TREE_PARENT)
	if !os.is_directory(parent) {return true}
	files, files_err := support.tool_files(context.allocator)
	if files_err != .None {return false}
	own := support.tree_name(files)
	infos, list_err := os.read_directory_by_path(parent, -1, context.allocator)
	if list_err != nil {return true} // a report only: an unreadable cache is not a problem
	names := make([dynamic]string)
	for info in infos {
		if info.name == string(own[:]) || !is_tree_name(info.name) {continue}
		if real_dir(join_path(parent, info.name)) {append(&names, info.name)}
	}
	slice.sort(names[:])
	for name in names {
		append(lines, fmt.aprintf("unused %s/%s: %s", shown_path(out, parent), name, UNUSED_TREE))
	}
	return true
}

// 16 of [0-9a-f]
is_tree_name :: proc(name: string) -> bool {
	if len(name) != 16 {return false}
	for c in transmute([]byte)name {
		if !is_ascii_digit(c) && !(c >= 'a' && c <= 'f') {return false}
	}
	return true
}

print_unused :: proc() -> int {
	lines := make([dynamic]string)
	if !is_link("lean-odin") {unused_files(&lines, "lean-odin", UNUSED_LEAN[:])}
	if !is_link(support.IMPORT_DIR) && real_dir(support.IMPORT_DIR) {
		unused_files(&lines, support.IMPORT_DIR, UNUSED_QUINT[:])
	}
	if !unused_trees(&lines) {return fail(EXIT_FAILURE, "out of memory")}
	for line in lines {fmt.println(line)}
	return 0
}

// A present but unusable slot still needs attention.
missing_slot := [1]string{".raven"}

missing_storage :: proc() -> []string {
	if path_lexists(".raven") && !os.is_directory(".raven") {return missing_slot[:]}
	return nil
}

// What `--check` reports for the steps of a plan.
plan_findings :: proc(plan: support.Plan) -> []string {
	out := make([dynamic]string)
	if plan.unfinished {append(&out, "unfinished " + support.IMPORT_DIR)}
	for step in plan.steps {
		path := join_path(support.IMPORT_DIR, step.name)
		#partial switch step.kind {
		case .Write:
			append(&out, fmt.aprintf("%s %s", "stale" if step.update else "missing", path))
		case .Remove:
			append(&out, fmt.aprintf("obsolete %s", path))
		}
	}
	if len(out) == 0 && len(plan.steps) == 1 && plan.steps[0].kind == .Record_Final {
		append(&out, fmt.aprintf("stale %s/%s", support.IMPORT_DIR, support.MANIFEST))
	}
	return out[:]
}

apply_plan :: proc(plan: support.Plan, changes: ^int) -> int {
	// A plan that only records the result changes the manifest and nothing else.
	only_record := len(plan.steps) == 1 && plan.steps[0].kind == .Record_Final
	for step in plan.steps {
		path := support.IMPORT_DIR
		if step.name != "" {path = join_path(support.IMPORT_DIR, step.name)}
		err, os_err := support.apply_step(support.IMPORT_DIR, step)
		#partial switch err {
		case .None:
		case .Changed:
			return fail(EXIT_FAILURE, "%s was changed while raven init was running; nothing was overwritten", path)
		case:
			if os_err != nil {return fail(EXIT_FAILURE, "cannot write %s: %v; run raven init again", path, os_err)}
			return fail(EXIT_FAILURE, "cannot write %s: %v; run raven init again", path, err)
		}
		switch {
		case step.kind == .Write:
			fmt.printfln("%s %s", "updated" if step.update else "created", path)
			changes^ += 1
		case step.kind == .Remove:
			fmt.printfln("removed %s", path)
			changes^ += 1
		case only_record:
			fmt.printfln("updated %s", path)
			changes^ += 1
		}
	}
	return 0
}

cmd_init :: proc(args: []string) -> int {
	check, build_script := false, false
	if len(args) > 0 {
		if len(args) == 1 && args[0] == "--check" {
			check = true
		} else if len(args) == 1 && args[0] == "--build-script" {
			build_script = true
		} else if len(args) == 1 && args[0] == "--help" {
			fmt.println(INIT_USAGE)
			return 0
		} else if len(args) == 1 && args[0] == "--verify" {
			return init_verify()
		} else {
			fmt.eprintln(INIT_USAGE)
			return EXIT_USAGE
		}
	}

	if check {return init_project(true, false)}

	guard, lock_error := lock_init_project()
	if lock_error != "" {return fail(EXIT_FAILURE, "cannot lock project: %s", lock_error)}
	defer unlock_init_project(guard)
	return init_project(false, build_script)
}

@(private = "file")
init_project :: proc(check, build_script: bool) -> int {
	findings := Init_Findings{make([dynamic]string), make([dynamic]string)}
	old_copies(&findings)
	support_links(&findings)

	plan: support.Plan
	if !is_link(support.IMPORT_DIR) {
		files, files_err := support.import_files(context.allocator)
		if files_err != .None {return fail(EXIT_FAILURE, "out of memory")}
		planned, plan_err := support.plan_directory(support.IMPORT_DIR, files, context.allocator)
		#partial switch plan_err {
		case .None:
		case .Out_Of_Memory:
			return fail(EXIT_FAILURE, "out of memory")
		case:
			return fail(EXIT_FAILURE, "cannot read %s", support.IMPORT_DIR)
		}
		plan = planned
		for refusal in plan.refusals {
			path := support.IMPORT_DIR
			if refusal.name != "" {path = join_path(support.IMPORT_DIR, refusal.name)}
			init_refuse(&findings, path, refusal.reason)
		}
	}

	script_dir :: "scripts"
	script_path :: "scripts/" + support.BUILD_SCRIPT
	script_step, verdict, script_err := support.plan_build_script(script_dir, build_script, context.allocator)
	if script_err == .Out_Of_Memory {return fail(EXIT_FAILURE, "out of memory")}
	if script_err != .None {init_refuse(&findings, script_path, "cannot read")}
	else if verdict == .Refuse {init_refuse(&findings, script_path, support.EDITED)}

	vendored_copy := !is_link(support.IMPORT_DIR) && os.exists("vendor/raven/quint-odin")
	if len(findings.refused) > 0 || check {
		for line in findings.refused {fmt.eprintln(line)}
		problems := len(findings.refused)
		if check {
			if verdict == .Update {
				fmt.eprintfln("stale %s", script_path)
				problems += 1
			}
			for name in missing_storage() {
				fmt.eprintfln("missing %s", name)
				problems += 1
			}
			for line in plan_findings(plan) {
				fmt.eprintln(line)
				problems += 1
			}
		}
		if len(findings.refused) > 0 {return fail(EXIT_FAILURE, "nothing was changed")}
		for line in findings.kept {fmt.println(line)}
		if code := print_unused(); code != 0 {return code}
		if vendored_copy {print_vendor_note()}
		if problems > 0 {return fail(EXIT_FAILURE, "project setup is not current; run raven init")}
		fmt.println("raven init: up to date")
		return 0
	}

	storage := [2]string{".raven", "_apalache-out"}
	existed: [2]bool
	for name, i in storage {existed[i] = path_lexists(name)}
	ignored, _ := read_text(".gitignore")
	if existed[0] || states_link(ignored) {
		if code := build_paths("prepare"); code != 0 {return code}
	} else {
		if _, code := use_output(); code != 0 {return code}
	}
	changes := 0
	for line in findings.kept {fmt.println(line)}
	if code := print_unused(); code != 0 {return code}
	for name, i in storage {
		if !existed[i] && path_lexists(name) {
			fmt.printfln("created %s", name)
			changes += 1
		}
	}
	if code := apply_plan(plan, &changes); code != 0 {return code}
	if verdict == .Create || verdict == .Update {
		if err, os_err := support.apply_step(script_dir, {kind = .Make_Directory}); err != .None {
			return fail(EXIT_FAILURE, "cannot create %s: %v", script_dir, os_err)
		}
		if err, os_err := support.apply_step(script_dir, script_step); err != .None {
			return fail(EXIT_FAILURE, "cannot write %s: %v %v", script_path, err, os_err)
		}
		fmt.printfln("%s %s", "updated" if script_step.update else "created", script_path)
		changes += 1
	}
	if vendored_copy {print_vendor_note()}
	switch changes {
	case 0:
		fmt.println("raven init: up to date")
	case 1:
		fmt.println("raven init: 1 change")
	case:
		fmt.printfln("raven init: %d changes", changes)
	}
	return 0
}

print_vendor_note :: proc() {
	fmt.println("note: vendor/raven/quint-odin is a second copy; one program must import only one of them")
}
