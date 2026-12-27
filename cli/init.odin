package main

// raven init [--check]: prepares a project. See docs/migration/raven-init.md.
//
// Ownership: everything allocates from the command arena (context.allocator, see util.odin).

import "core:fmt"
import "core:os"
import "core:strings"
import "../support"

INIT_USAGE :: `raven init [--check]
Prepares the project in the working directory: the output storage and the quint-odin import
directory. --check changes nothing and fails when something is missing or stale.
Exit 0 set up or current, 1 refused, failed or not current, 2 usage; other codes are those of
raven builds prepare.`

LEAN_HELPERS := [?]string{"Audit.lean", "audit_axioms.py", "bindings.py", "runtime.c"}

OLD_COPY :: "old copy of Raven's sources; move it out of the project, raven carries its own"
DANGLING :: "link to a missing file; initialise the Raven submodule or remove the link"

// ---------------------------------------------------------------- support files

// The published tool tree of this process, "" until the first use.
tool_tree_dir: string

is_link :: proc(path: string) -> bool {
	info, err := os.lstat(path, context.allocator)
	return err == nil && info.type == .Symlink
}

entry_exists :: proc(path: string) -> bool {
	_, err := os.lstat(path, context.allocator)
	return err == nil
}

// Publishes the embedded tool tree below .raven/support once per process.
tool_tree :: proc() -> (dir: string, code: int) {
	if tool_tree_dir != "" {return tool_tree_dir, 0}
	if code = build_paths("prepare"); code != 0 {return "", code}
	files, files_err := support.tool_files(context.allocator)
	if files_err != .None {return "", fail(EXIT_FAILURE, "out of memory")}
	published, bad, err := support.publish_tree(".raven/support", files, context.allocator)
	#partial switch err {
	case .None:
	case .Changed:
		return "", fail(EXIT_FAILURE, "%s/%s was changed; remove %s and run the command again", published, bad, published)
	case:
		return "", fail(EXIT_FAILURE, "cannot write %s: %v", ".raven/support", err)
	}
	tool_tree_dir = published
	return published, 0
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
	// Without a prepared project root the embedded sources are not used and nothing is created.
	// A leftover _apalache-out also marks a root: `builds prepare` then reports the storage
	// conflict (and refuses a directory there without creating anything).
	if !entry_exists(".raven") && !entry_exists("_apalache-out") {
		return "", fail(EXIT_FAILURE, "%s not found; run from the project root, or run raven init there first", rel)
	}
	tree, tree_code := tool_tree()
	if tree_code != 0 {return "", tree_code}
	return join_path(tree, rel), 0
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
	real_dir :: proc(path: string) -> bool {
		info, err := os.lstat(path, context.allocator)
		return err == nil && info.type == .Directory
	}
	regular :: proc(path: string) -> bool {
		info, err := os.lstat(path, context.allocator)
		return err == nil && info.type == .Regular
	}
	if real_dir("ir") && os.is_file("ir/cmd/main.odin") {init_refuse(f, "ir", OLD_COPY)}
	if real_dir("cli") && os.is_file("cli/build_paths.py") {init_refuse(f, "cli", OLD_COPY)}
	if !is_link("lean-odin") {
		for name in LEAN_HELPERS {
			path := join_path("lean-odin", name)
			if regular(path) {init_refuse(f, path, OLD_COPY)}
		}
	}
}

support_links :: proc(f: ^Init_Findings) {
	paths := make([dynamic]string)
	append(&paths, support.IMPORT_DIR, "ir", "lean-odin")
	for name in LEAN_HELPERS {append(&paths, join_path("lean-odin", name))}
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

// Storage entries that `builds prepare` would make and are not there.
missing_storage :: proc() -> []string {
	missing := make([dynamic]string)
	root_ok := os.is_directory(".raven")
	if !root_ok {append(&missing, ".raven")}
	if (!root_ok && !os.is_directory("_apalache-out")) || (is_link(".raven") && !os.is_directory("_apalache-out")) {
		append(&missing, "_apalache-out")
	}
	return missing[:]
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
	check := false
	if len(args) > 0 {
		if len(args) == 1 && args[0] == "--check" {
			check = true
		} else if len(args) == 1 && args[0] == "--help" {
			fmt.println(INIT_USAGE)
			return 0
		} else {
			fmt.eprintln(INIT_USAGE)
			return EXIT_USAGE
		}
	}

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

	vendored_copy := !is_link(support.IMPORT_DIR) && os.exists("vendor/raven/quint-odin")
	if len(findings.refused) > 0 || check {
		for line in findings.refused {fmt.eprintln(line)}
		problems := len(findings.refused)
		if check {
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
		if vendored_copy {print_vendor_note()}
		if problems > 0 {return fail(EXIT_FAILURE, "project setup is not current; run raven init")}
		fmt.println("raven init: up to date")
		return 0
	}

	storage := [2]string{".raven", "_apalache-out"}
	existed: [2]bool
	for name, i in storage {existed[i] = entry_exists(name)}
	if code := build_paths("prepare"); code != 0 {return code}
	changes := 0
	for line in findings.kept {fmt.println(line)}
	for name, i in storage {
		if !existed[i] && entry_exists(name) {
			fmt.printfln("created %s", name)
			changes += 1
		}
	}
	if code := apply_plan(plan, &changes); code != 0 {return code}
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
