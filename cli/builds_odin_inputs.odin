package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "../formal"
import "../reuse"

Odin_Link_Environment :: struct {
	library_path, search: string,
	search_ok: bool,
}
Odin_Link_Inputs :: struct {
	libraries, frameworks, library_dirs, framework_dirs: [dynamic]string,
}

compile_env_name :: proc(name: string) -> bool {
	switch name {
	case "SDKROOT", "DEVELOPER_DIR", "TOOLCHAINS", "MACOSX_DEPLOYMENT_TARGET",
	     "CPATH", "C_INCLUDE_PATH", "LIBRARY_PATH", "COMPILER_PATH", "GCC_EXEC_PREFIX",
	     "CCC_OVERRIDE_OPTIONS", "SOURCE_DATE_EPOCH", "ZERO_AR_DATE":
		return true
	}
	return strings.has_prefix(name, "CLANG_") || strings.has_prefix(name, "LLVM_")
}

odin_build_env_key :: proc(name: string) -> bool {
	return !strings.has_prefix(name, "RAVEN_") && env_use({.Tools, {.Compile}}, name) == .Key
}

odin_build_environment :: proc(clang: string, allocator: mem.Allocator) -> []string {
	current, err := os.environ(allocator)
	if err != nil {out_of_memory()}
	env, alloc_err := make([dynamic]string, 0, len(current)+len(VERIFY_FIXED_ENV)+1, allocator)
	if alloc_err != nil {out_of_memory()}
	for entry in current {
		name, _, _ := strings.partition(entry, "=")
		if name == "ODIN_CLANG_PATH" && clang != "" {continue}
		if odin_build_env_key(name) || name == "PATH" || name == "HOME" || name == "USER" ||
		   name == "LOGNAME" || name == "TMPDIR" || name == "TERM" || name == "NO_COLOR" || name == "COLORTERM" {
			if _, err := append(&env, entry); err != nil {out_of_memory()}
		}
	}
	for setting in VERIFY_FIXED_ENV {
		entry, err := strings.concatenate({setting[0], "=", setting[1]}, allocator)
		if err != nil {out_of_memory()}
		if _, push_err := append(&env, entry); push_err != nil {out_of_memory()}
	}
	if clang != "" {
		entry, err := strings.concatenate({"ODIN_CLANG_PATH=", clang}, allocator)
		if err != nil {out_of_memory()}
		if _, push_err := append(&env, entry); push_err != nil {out_of_memory()}
	}
	return env[:]
}

// lifetime: apple and the returned environment belong to the command arena.
odin_program_environment :: proc(apple: ^Apple_Tools, clang: Reuse_Tool_Info, allocator: mem.Allocator) -> []string {
	env := odin_build_environment(clang.path, allocator)
	if !apple.ok {return env}
	extra, err := apple_env(apple^, allocator)
	if err == nil {
		merged, merge_err := env_merge(env, extra, nil)
		if merge_err == nil {return merged}
	}
	apple.ok = false
	return odin_build_environment("/usr/bin/clang" if clang.real else clang.path, allocator)
}

odin_text_flag :: proc(flag: string, has_value: bool) -> bool {
	if has_value {
		switch flag {
		case "-define", "-custom-attribute", "-o", "-strict-style-packages", "-target",
		     "-microarch", "-target-features", "-sanitize", "-stack-protector", "-reloc-mode",
		     "-minimum-os-version", "-thread-count", "-integer-division-by-zero",
		     "-source-code-locations", "-path-prefix-map", "-max-error-count",
		     "-did-you-mean-limit", "-error-pos-style":
			return true
		case "-linker":
			return false // handled as an exact flag below
		}
		return false
	}
	switch flag {
	case "-debug", "-vet", "-strict-style", "-file", "-all-packages",
	     "-disable-assert", "-no-bounds-check", "-no-type-assert", "-no-crt",
	     "-no-rpath", "-no-thread-local", "-no-threaded-checker", "-no-atomic-analysis",
	     "-no-escape-analysis", "-strict-target-features", "-min-link-libs",
	     "-use-separate-modules", "-use-single-module", "-default-to-nil-allocator",
	     "-default-to-panic-allocator", "-disable-init-fini", "-disable-non-constant-globals",
	     "-disallow-do", "-dynamic-map-calls", "-lifetime-markers", "-ignore-unknown-attributes",
	     "-ignore-unused-defineables", "-ignore-warnings", "-terse-errors", "-json-errors":
		return true
	}
	return strings.has_prefix(flag, "-vet-")
}

// lifetime: c and link belong to the current capture.
odin_extra_linker_inputs :: proc(c: ^reuse.Capture, link: ^Odin_Link_Inputs, text: string) {
	if strings.contains_any(text, "\\\n\r") {
		reuse.give_up(c, "cannot identify escaped extra linker flags")
		return
	}
	words := split_flags(text)
	for i := 0; i < len(words); i += 1 {
		word := words[i]
		if word == "-framework" || word == "-L" || word == "-F" {
			i += 1
			if i == len(words) || words[i] == "" || strings.has_prefix(words[i], "-") {
				reuse.give_up(c, "missing operand in extra linker flags")
				return
			}
			switch word {
			case "-framework": append(&link.frameworks, words[i])
			case "-L": append(&link.library_dirs, words[i])
			case "-F": append(&link.framework_dirs, words[i])
			}
		} else if len(word) > 2 && strings.has_prefix(word, "-l") {
			append(&link.libraries, word[2:])
		} else if len(word) > 2 && strings.has_prefix(word, "-L") {
			append(&link.library_dirs, word[2:])
		} else if len(word) > 2 && strings.has_prefix(word, "-F") {
			append(&link.framework_dirs, word[2:])
		} else if word == "-Wl,-dead_strip" || word == "-Wl,-headerpad_max_install_names" ||
		          word == "-pthread" || word == "-static" ||
		          strings.has_prefix(word, "-Wl,-rpath,") || strings.has_prefix(word, "-Wl,-stack_size,") {
			if strings.count(word, ",") > 2 {reuse.give_up(c, "cannot identify extra linker flags"); return}
		} else if word != "" && !strings.has_prefix(word, "-") && !strings.has_prefix(word, "@") {
			reuse.add_link_file(c, absolute(word))
		} else {
			reuse.give_up(c, fmt.aprintf("cannot identify extra linker flag %s", word))
			return
		}
		if c.failed {return}
	}
}

// lifetime: c, link and collections belong to the current capture.
odin_build_flags :: proc(c: ^reuse.Capture, flags: []string, link: ^Odin_Link_Inputs, collections: ^[dynamic]formal.Path_Pair) {
	for arg, i in flags {
		reuse.add_value(c, fmt.aprintf("flag.%d", i), arg)
		if c.failed {return}
		flag, separator, value := strings.partition(arg, ":")
		switch flag {
		case "-collection":
			odin_input_flags(c, {arg}, collections)
		case "-extra-linker-flags":
			odin_extra_linker_inputs(c, link, value)
		case:
			if arg != "-linker:default" && !odin_text_flag(flag, separator != "") {
				reuse.give_up(c, fmt.aprintf("cannot identify inputs of Odin flag %s", arg))
			}
		}
	}
}

// lifetime: c and link belong to the current capture.
odin_library_inputs :: proc(c: ^reuse.Capture, link: ^Odin_Link_Inputs, env: Odin_Link_Environment) {
	for dir in strings.split(env.library_path, ":") {
		if dir != "" {append(&link.library_dirs, dir)}
	}
	append(&link.library_dirs, "/usr/local/lib", "/opt/homebrew/lib", "/opt/local/lib")
	when ODIN_OS == .Linux {
		if len(link.libraries) != 0 {
			found := false
			for line in strings.split(env.search, "\n") {
				if !strings.has_prefix(line, "libraries: =") {continue}
				found = true
				for dir in strings.split(line[len("libraries: ="):], ":") {
					if dir != "" {append(&link.library_dirs, dir)}
				}
			}
			if !found || !env.search_ok {reuse.give_up(c, "cannot determine clang library search paths"); return}
		}
	}
	for name in link.libraries {
		if strings.has_suffix(name, ".framework") {
			if _, err := append(&link.frameworks, strings.trim_suffix(name, ".framework")); err != nil {
				reuse.give_up(c, "out of memory")
				return
			}
			continue
		}
		if strings.has_suffix(name, ".lib") {continue}
		if name == "" || strings.contains_any(name, "/\\:") {
			reuse.give_up(c, fmt.aprintf("cannot identify system library %s", name))
			return
		}
		for dir in link.library_dirs {
			for ext in ([]string{".a", ".dylib", ".tbd", ".so"}) {
				reuse.add_link_candidate(c, fmt.aprintf("%s/lib%s%s", absolute(dir), name, ext))
				if c.failed {return}
			}
		}
	}
	for name in link.frameworks {
		if name == "" || strings.contains_any(name, "/\\:") {reuse.give_up(c, "cannot identify framework"); return}
		for dir in link.framework_dirs {
			reuse.add_tree(c, fmt.aprintf("%s/%s.framework", absolute(dir), name), required = false)
		}
	}
}

// lifetime: the command arena owns the cache, previous round and patched runner.
odin_build_capture :: proc(state: ^Verify_Reuse, opts: Odin_Build, odin: Reuse_Tool_Info, env: []string, libraries: Odin_Link_Environment, previous: ^reuse.Cache) -> (^reuse.Cache, bool, string, reuse.Capture) {
	allocator := state.allocator
	cache, alloc_err := new(reuse.Cache, allocator)
	if alloc_err != nil {return nil, false, "", {}}
	made, cache_err := reuse.cache_make(allocator)
	if cache_err != nil {return nil, false, "", {}}
	cache^ = made
	cache.project_root = state.root
	cache.previous = previous
	c, err := reuse.capture_make(cache, allocator)
	if err != nil {return cache, false, "", {}}
	c.link = true
	runner := ""
	if opts.test && odin.root != "" {
		source := reuse.add_source(&c, join_path(odin.root, "core/testing/runner.odin"), required = false)
		patched, compatible, patch_err := patch_runner(source, allocator)
		if patch_err != nil {reuse.give_up(&c, "out of memory patching test runner")}
		if compatible {runner = patched}
	}
	reuse.add_value(&c, "kind", "odin-test" if opts.test else "odin-build")
	reuse.add_value(&c, "project", state.root)
	reuse.add_value(&c, "system", state.system)
	reuse.add_value(&c, "operand", opts.operand)
	if opts.test {
		if runner != "" {
			reuse.add_digest(&c, "runner", reuse.content_digest(runner))
		} else {
			reuse.add_value(&c, "runner", "original")
		}
	}
	reuse.add_value(&c, "raven-source-v1", string(state.raven_source[:]))
	reuse_add_tool(state, &c, .Odin)
	reuse_add_tool(state, &c, .Clang)
	for entry in env {
		name, _, value := strings.partition(entry, "=")
		if odin_build_env_key(name) {reuse.add_value(&c, fmt.aprintf("env.%s", name), value)}
	}
	link := Odin_Link_Inputs{}
	link.libraries.allocator = allocator
	link.frameworks.allocator = allocator
	link.library_dirs.allocator = allocator
	link.framework_dirs.allocator = allocator
	defer {
		delete(link.libraries)
		delete(link.frameworks)
		delete(link.library_dirs)
		delete(link.framework_dirs)
	}
	collections: [dynamic]formal.Path_Pair
	collections.allocator = allocator
	defer delete(collections)
	odin_build_flags(&c, opts.flags[:], &link, &collections)
	if !c.failed {
		used := reuse.add_odin(&c, opts.operand, collections[:])
		defer delete(used.system)
		append(&link.libraries, ..used.system[:])
		for tree in ([]string{"vendor", "shared"}) {
			if (tree == "vendor" && !used.vendor) || (tree == "shared" && !used.shared) {continue}
			path := join_path(odin.root, tree)
			reuse.add_tree_words(&c, path, &link.libraries)
		}
		odin_library_inputs(&c, &link, libraries)
	}
	return cache, true, runner, c
}

// lifetime: c belongs to the before-compilation capture and lives through this call.
odin_compiler_witness :: proc(c: ^reuse.Capture, work, root: string) -> string {
	alloc := context.allocator
	path := join_path(work, "deps.json")
	bytes, read_err := os.read_entire_file(path, alloc)
	if read_err != nil {return "cannot read Odin dependency list"}
	deps: struct {
		source_files, load_files: []string,
	}
	if json.unmarshal(bytes, &deps, allocator = alloc) != nil || len(deps.source_files) == 0 {
		return "cannot read Odin dependency list"
	}
	compiler_root, root_err := os.get_absolute_path(root, alloc)
	if root_err != nil {return "cannot resolve Odin root"}
	for list in ([2][]string{deps.source_files, deps.load_files}) {
		for file in list {
			resolved, err := os.get_absolute_path(file, alloc)
			if err != nil || (!path_is_relative_to(resolved, compiler_root) && !reuse.capture_covers(c, resolved)) {
				return fmt.aprintf("the compiler read %s", file)
			}
		}
	}
	return ""
}
