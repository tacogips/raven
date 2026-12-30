package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "../formal"

VEIL_QUINT_VERSION :: "0.35.0"
VEIL_INSTALL_HINT :: "Veil is not installed; run: raven veil install (about 5 GB)"
VEIL_USAGE :: "raven veil install [--check] | clean [--all]"
VEIL_SYSTEM_DIRS := [?]string{"/usr/bin", "/bin", "/usr/sbin", "/sbin"}
VEIL_ALLOWED_ENV := [?]string{
	"USER", "LOGNAME", "LANG", "LC_ALL", "TERM", "NO_COLOR", "FORCE_COLOR",
	"SSL_CERT_FILE", "SSL_CERT_DIR", "http_proxy", "https_proxy", "no_proxy",
	"HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY",
}
VEIL_INSTALL_ENV := [?]string{
	"ALL_PROXY", "all_proxy", "CURL_CA_BUNDLE", "GIT_SSL_CAINFO", "GIT_SSL_CAPATH",
	"NODE_EXTRA_CA_CERTS", "npm_config_registry", "NPM_CONFIG_REGISTRY",
}

Veil_Settings :: struct {
	root, home, lock: string,
	cache_gb: int,
}

veil_safe_path :: proc(path: string) -> bool {
	if !is_absolute(path) {return false}
	for c in transmute([]byte)path {
		if is_word_byte(c) || c >= 128 {continue}
		switch c {
		case '/', '.', '-', '+', '@', ',':
		case: return false
		}
	}
	return true
}

veil_settings :: proc() -> (Veil_Settings, int) {
	root, root_set := os.lookup_env_alloc("RAVEN_VEIL_HOME", context.allocator)
	limit, limit_set := os.lookup_env_alloc("RAVEN_VEIL_CACHE_GB", context.allocator)
	user_home, _ := expand_user_text("~")
	if !root_set || !limit_set {
		base := os.get_env_alloc("XDG_CONFIG_HOME", context.allocator)
		if base == "" {base = join_path(user_home, ".config")}
		config := join_path(base, "raven/config.toml")
		_, access := stat_entry(config, false)
		if !is_missing_errno(access) {
			if access != 0 {return {}, fail(EXIT_USAGE, "cannot read %s: %s", config, os_error(access, config).message)}
			info, target_access := stat_entry(config, true)
			if target_access != 0 {return {}, fail(EXIT_USAGE, "cannot read %s: %s", config, os_error(target_access, config).message)}
			if info.kind != .Regular {return {}, fail(EXIT_USAGE, "cannot read %s: expected a regular file", config)}
			bytes, err := os.read_entire_file(config, context.allocator)
			if err != nil {return {}, fail(EXIT_USAGE, "cannot read %s: %v", config, err)}
			text := string(bytes)
			if !root_set {
				item, state, err := toml_setting(text, "veil", "home")
				if err.kind != "" {return {}, fail(EXIT_USAGE, "%s: %s", config, err.message)}
				if state == .Not_A_Table {return {}, fail(EXIT_USAGE, "%s: expected a [veil] table", config)}
				if state == .Present {
					if item.kind != .String || item.text == "" {return {}, fail(EXIT_USAGE, "%s: expected a nonempty veil.home string", config)}
					root, root_set = item.text, true
				}
			}
			if !limit_set {
				item, state, err := toml_setting(text, "veil", "cache-gb")
				if err.kind != "" {return {}, fail(EXIT_USAGE, "%s: %s", config, err.message)}
				if state == .Not_A_Table {return {}, fail(EXIT_USAGE, "%s: expected a [veil] table", config)}
				if state == .Present {
					if item.kind != .Other {return {}, fail(EXIT_USAGE, "%s: expected a positive veil.cache-gb integer", config)}
					limit, _ = strings.replace_all(strings.trim_prefix(item.text, "+"), "_", "")
					limit_set = true
				}
			}
		}
	}
	if !root_set {root = join_path(user_home, ".cache/raven/veil")}
	if strings.has_prefix(root, "~/") {root = join_path(user_home, root[2:])}
	if !veil_safe_path(root) {
		return {}, fail(EXIT_USAGE, "Veil home must be absolute and use only letters, digits or / . _ - + @ ,; make a link with a plain name and set RAVEN_VEIL_HOME to that link")
	}
	gb := 5
	if limit_set {
		value, valid := strconv.parse_int(limit, 10)
		if !valid || !is_positive_int(limit) || i64(value) > max(i64)/VEIL_BYTE_GB {
			return {}, fail(EXIT_USAGE, "Veil cache limit must be a positive integer in GB (RAVEN_VEIL_CACHE_GB or veil.cache-gb)")
		}
		gb = value
	}
	platform := "darwin" if ODIN_OS == .Darwin else "linux"
	arch := "arm64" if ODIN_ARCH == .arm64 else "x64"
	home := join_path(root, fmt.aprintf("quint-%s-%s-%s", VEIL_QUINT_VERSION, platform, arch))
	return {root, home, strings.concatenate({home, ".lock"}), gb}, 0
}

veil_env_lookup :: proc(name: string) -> (string, bool) {
	return os.lookup_env_alloc(name, context.allocator)
}

veil_environment :: proc(home, tmp, path: string, lookup: proc(string) -> (string, bool)) -> []string {
	env := make([dynamic]string)
	append(&env,
		fmt.aprintf("PATH=%s", path),
		fmt.aprintf("QUINT_HOME=%s", home),
		fmt.aprintf("ELAN_HOME=%s/veil/elan", home),
		fmt.aprintf("TMPDIR=%s", tmp),
		fmt.aprintf("HOME=%s/user-home", home),
		"GIT_CONFIG_NOSYSTEM=1")
	for name in VEIL_ALLOWED_ENV {
		if value, set := lookup(name); set {append(&env, fmt.aprintf("%s=%s", name, value))}
	}
	return env[:]
}

veil_runtime_env :: proc(settings: Veil_Settings, tmp: string) -> []string {
	path := fmt.aprintf("%s/tools:%s/veil/elan/bin:%s", settings.home, settings.home, strings.join(VEIL_SYSTEM_DIRS[:], ":"))
	return veil_environment(settings.home, tmp, path, veil_env_lookup)
}

Veil_Inactive_Shim :: struct {
	path, message: string,
}

veil_tool_candidate :: proc(name, candidate: string, inactive: ^Veil_Inactive_Shim = nil) -> (path: string, found: bool) {
	path = absolute(candidate)
	if !is_executable_file(path) {return "", false}
	attempt: Attempt
	resolved, valid := resolve_path(&attempt, path, true)
	if !valid {return "", false}
	mise_name := "mise.exe" when ODIN_OS == .Windows else "mise"
	if basename(resolved) == mise_name && name != "mise" {
		child, err := run_captured({resolved, "which", name})
		target := strings.trim_space(string(child.stdout))
		if err.kind != "" || child.status != 0 || !is_absolute(target) || !is_executable_file(target) {
			if inactive != nil && inactive.path == "" {
				message, _, _ := strings.partition(strings.trim_space(string(child.stderr)), "\n")
				inactive^ = {path, strings.trim_space(message)}
			}
			return "", false
		}
		path = target
	}
	return path, true
}

resolve_real_tool_on_path :: proc(name, path_var: string, inactive: ^Veil_Inactive_Shim = nil) -> (string, bool) {
	for dir in strings.split(path_var, fmt.tprintf("%c", PATH_SEP)) {
		candidate := join_path(dir if dir != "" else ".", name)
		if path, found := veil_tool_candidate(name, candidate, inactive); found {return path, true}
		when ODIN_OS == .Windows {
			candidate = strings.concatenate({candidate, ".exe"})
			if path, found := veil_tool_candidate(name, candidate, inactive); found {return path, true}
		}
	}
	return "", false
}

resolve_real_tool :: proc(name: string) -> (path, problem: string) {
	override_name := tool_env_name(name)
	override := os.get_env_alloc(override_name, context.allocator)
	inactive: Veil_Inactive_Shim
	found: bool
	if override != "" {
		path, found = veil_tool_candidate(name, override, &inactive)
	} else {
		path, found = resolve_real_tool_on_path(name, os.get_env_alloc("PATH", context.allocator), &inactive)
	}
	if found {return path, ""}
	if inactive.path != "" {
		source := fmt.aprintf("%s=%q", override_name, override) if override != "" else fmt.aprintf("%s on PATH (%s)", name, inactive.path)
		if inactive.message != "" {
			return "", fmt.aprintf("%s is a mise shim in %s: %s; or set %s to an executable",
				source, absolute("."), inactive.message, override_name)
		}
		tool := "node" if name == "npm" || name == "npx" else "github:quint-co/quint" if name == "quint" else name
		return "", fmt.aprintf("%s is a mise shim with no active %s in %s; run mise use %s or set %s to an executable",
			source, name, absolute("."), tool, override_name)
	}
	if override != "" {return "", fmt.aprintf("%s=%q does not point to an executable", override_name, override)}
	return "", ""
}

// Veil is installed once per machine, so outside a project its installer accepts the
// pinned Quint that mise already holds. Nothing is downloaded and checks do not use it.
veil_mise_quint :: proc() -> string {
	if os.get_env_alloc(tool_env_name("quint"), context.allocator) != "" {return ""}
	mise, found := resolve_real_tool_on_path("mise", os.get_env_alloc("PATH", context.allocator))
	if !found {return ""}
	child, err := run_captured({mise, "where", "github:quint-co/quint@" + VEIL_QUINT_VERSION})
	directory := strings.trim_space(string(child.stdout))
	if err.kind != "" || child.status != 0 || !is_absolute(directory) {return ""}
	quint := join_path(directory, "quint")
	return quint if is_executable_file(quint) else ""
}

veil_quint :: proc(exit: int, installer := false) -> (string, int) {
	prefix := "no verdict: " if exit == EXIT_NO_VERDICT else ""
	quint, problem := resolve_real_tool("quint")
	if quint == "" && installer {quint = veil_mise_quint()}
	if quint == "" {
		return "", fail(exit, "%s%s", prefix, problem if problem != "" else "cannot find quint on PATH")
	}
	version, code := run_capture({quint, "--version"})
	if code != 0 || strings.trim_space(version) != VEIL_QUINT_VERSION {
		return "", fail(exit, "%sVeil requires Quint %s (found %q); --backend tlc needs Java", prefix, VEIL_QUINT_VERSION, strings.trim_space(version))
	}
	return quint, 0
}

veil_real_directory :: proc(path: string) -> bool {
	entry, err := stat_entry(path, false)
	return err == 0 && entry.kind == .Directory
}

veil_marker :: proc(settings: Veil_Settings) -> string {
	return join_path(settings.home, ".raven-ready")
}

VEIL_REPAIR_HINT :: "run: raven veil install. If repair fails, run: raven veil clean --all, then raven veil install"
VEIL_TOOLCHAIN :: "veil/elan/toolchains/leanprover--lean4---v4.35.0/bin"
VEIL_LAKE_DEFAULT :: "  moreLeanArgs := #[]"
VEIL_LAKE_ARGS :: `  moreLeanArgs := #["-DmaxRecDepth=4096"] -- Raven Veil`
VEIL_READY_STAMP :: VEIL_QUINT_VERSION + "\n" + VEIL_LAKE_ARGS + "\n"
VEIL_PACKAGES := [?]string{
	"Lasso", "Loom", "Qq", "VerifiedHAMT", "aesop", "auto", "batteries", "cvc5",
	"lentil", "proofwidgets", "smt", "veil",
}

veil_dependencies :: proc(settings: Veil_Settings, quint: string, env: []string, quiet: ^os.File) -> string {
	for name in ([]string{"tools", "veil", "veil/elan"}) {
		if !veil_real_directory(join_path(settings.home, name)) {return fmt.aprintf("Veil is missing its %s directory", name)}
	}
	user_home := join_path(settings.home, "user-home")
	if path_lexists(user_home) && !veil_real_directory(user_home) {return "Veil's private home is not a directory"}
	toolchain := join_path(settings.home, VEIL_TOOLCHAIN)
	for name in ([]string{"tools/git", "veil/elan/bin/elan"}) {
		if !is_executable_file(join_path(settings.home, name)) {return fmt.aprintf("Veil is missing %s", name)}
	}
	if run_prepared({join_path(settings.home, "tools/git"), "--version"}, env, "", quiet, quiet) != 0 {
		return "Veil's git cannot run; set RAVEN_TOOL_GIT to a working executable"
	}
	for name in ([]string{"lean", "lake"}) {
		path := join_path(toolchain, name)
		if !is_executable_file(path) || run_prepared({path, "--version"}, env, "", quiet, quiet) != 0 {
			return fmt.aprintf("Veil's pinned toolchain cannot run %s", name)
		}
	}
	problem: string
	workspaces := veil_workspaces(settings.home, &problem)
	if problem != "" {return problem}
	if len(workspaces) == 0 {return "Veil's workspace is missing"}
	for workspace in workspaces {
		if !os.is_file(join_path(workspace, ".quint-built")) {continue}
		if !veil_real_directory(join_path(workspace, ".lake")) {continue}
		packages := join_path(workspace, ".lake/packages")
		if !veil_real_directory(packages) {continue}
		complete := true
		for name in VEIL_PACKAGES {
			complete = complete && veil_real_directory(join_path(packages, name))
		}
		if complete && run_prepared({quint, "veil", "status"}, env, "", quiet, quiet) == 0 {return ""}
	}
	return "Veil's workspace or packages are incomplete"
}

veil_ready_problem :: proc(settings: Veil_Settings, quint: string, env: []string, quiet: ^os.File) -> string {
	if !veil_real_directory(settings.home) || !os.is_file(veil_marker(settings)) {return VEIL_INSTALL_HINT}
	if issue := veil_dependencies(settings, quint, env, quiet); issue != "" {
		return fmt.aprintf("%s; %s", issue, VEIL_REPAIR_HINT)
	}
	stamp, _ := read_text(veil_marker(settings))
	if stamp != VEIL_READY_STAMP || !veil_lake_policy(settings) {
		return "Veil's Lean build settings are outdated or missing; run: raven veil install"
	}
	return ""
}

veil_lake_policy :: proc(settings: Veil_Settings, install_tmp := "") -> bool {
	for workspace in veil_workspaces(settings.home) {
		if !os.is_file(join_path(workspace, ".quint-built")) {continue}
		config := join_path(workspace, "lakefile.lean")
		info, access := stat_entry(config, false)
		if access != 0 || info.kind != .Regular {return false}
		text, ok := read_text(config)
		if !ok {return false}
		lines := strings.split(text, "\n")
		index := -1
		for line, i in lines {
			if !strings.has_prefix(line, "  moreLeanArgs := ") {continue}
			if index >= 0 {return false}
			index = i
		}
		if index < 0 {return false}
		previous := lines[index]
		if previous == VEIL_LAKE_ARGS {continue}
		if install_tmp == "" || (previous != VEIL_LAKE_DEFAULT && !strings.has_suffix(previous, " -- Raven Veil")) {
			return false
		}
		// Lake passes package moreLeanArgs to external files via `lake lean`.
		// Quint's checker digest does not include this workspace edit.
		lines[index] = VEIL_LAKE_ARGS
		tmp := join_path(install_tmp, "lakefile.lean")
		if os.write_entire_file(tmp, strings.join(lines, "\n")) != nil || os.rename(tmp, config) != nil {return false}
	}
	return true
}

veil_install_path :: proc(directory: string, system_dirs: []string) -> (string, bool) {
	restrict := false
	for path in system_dirs {
		for tool in ([]string{"elan", "lean", "lake"}) {
			if is_executable_file(join_path(path, tool)) {restrict = true}
		}
	}
	if !restrict {return fmt.aprintf("%s:%s", directory, strings.join(system_dirs, ":")), true}
	for path in system_dirs {
		for info in veil_entries(path) {
			if info.name == "elan" || info.name == "lean" || info.name == "lake" {continue}
			dst, src := join_path(directory, info.name), join_path(path, info.name)
			if path_lexists(dst) || !is_executable_file(src) {continue}
			if make_link(src, dst).kind != "" {return "", false}
		}
	}
	return directory, true
}

veil_write_launcher :: proc(path, target: string) -> bool {
	quoted, _ := strings.replace_all(target, "'", `'\''`)
	return os.write_entire_file(path, fmt.aprintf("#!/bin/sh\nexec '%s' \"$@\"\n", quoted)) == nil &&
	       os.chmod(path, {.Read_User, .Write_User, .Execute_User}) == nil
}

veil_install_tools :: proc(directory: string) -> ([]string, bool) {
	tools := make([dynamic]string)
	append(&tools, "git", "curl", "npm", "npx", "node")
	when ODIN_OS == .Linux {append(&tools, "unzip")}
	targets := make([]string, len(tools))
	for name, i in tools {
		target, problem := resolve_real_tool(name)
		if target == "" {
			if problem == "" {problem = fmt.aprintf("Veil installation requires %s on PATH, or set %s", name, tool_env_name(name))}
			fail(EXIT_FAILURE, "%s", problem)
			return nil, false
		}
		targets[i] = target
	}
	for name, i in tools {
		path := join_path(directory, name)
		when ODIN_OS != .Windows {
			// A script npm, such as the one mise installs, looks for node next to the path
			// it was started by, so it is started where it lives and not through a link.
			if name == "npm" || name == "npx" {
				if !veil_write_launcher(path, targets[i]) {
					fail(EXIT_FAILURE, "cannot write Veil tool %s", name)
					return nil, false
				}
				continue
			}
		}
		if err := make_link(targets[i], path); err.kind != "" {
			fail(EXIT_FAILURE, "cannot link Veil tool %s: %s", name, err.message)
			return nil, false
		}
	}
	return tools[:], true
}

VEIL_WARM :: `module warm {
  var x: int
  action init = x' = 0
  action step = if (x < 2) x' = x + 1 else x' = x
  val safe = x <= 2
  val small = x < 2
}
`

veil_install :: proc(settings: Veil_Settings, quint: string, quiet: ^os.File) -> int {
	if veil_ready_problem(settings, quint, veil_runtime_env(settings, "/tmp"), quiet) == "" {
		fmt.printfln("ready %s", settings.home)
		return 0
	}
	if (path_lexists(settings.home) && !veil_real_directory(settings.home)) || !mkdir_p(settings.home) {
		return fail(EXIT_FAILURE, "cannot prepare Veil installation directory %s", settings.home)
	}
	if !veil_remove_tree(veil_marker(settings)) {return EXIT_FAILURE}
	veil := join_path(settings.home, "veil")
	if path_lexists(veil) && !veil_real_directory(veil) {
		return fail(EXIT_FAILURE, "cannot prepare Veil directory %s", veil)
	}
	// A Quint started by Raven inherits the exclusive lock. Its setup file
	// cannot belong to a running Raven installation now, even if a PID was reused.
	if !veil_remove_tree(join_path(veil, ".setup.lock")) {return EXIT_FAILURE}
	tools, tmp := join_path(settings.home, "tools"), join_path(settings.home, "tmp")
	if !veil_remove_tree(tools) || !veil_remove_tree(tmp) || !mkdir_p(tools) || !mkdir_p(tmp) {return EXIT_FAILURE}
	defer veil_remove_tree(tmp)
	user_home := join_path(settings.home, "user-home")
	if (path_lexists(user_home) && !veil_real_directory(user_home)) || !mkdir_p(user_home) {
		return fail(EXIT_FAILURE, "cannot prepare private Veil home %s", user_home)
	}
	// A failed tool preflight in a new installation shouldn't leave tool links.
	// Keep the ownership witness for an older or partially installed workspace.
	keep_tools := path_lexists(join_path(settings.home, "veil"))
	defer if !keep_tools {veil_remove_tree(tools)}
	defer if !keep_tools {veil_remove_tree(user_home)}
	names, linked := veil_install_tools(tools)
	if !linked {return EXIT_FAILURE}
	path, ok := veil_install_path(tools, VEIL_SYSTEM_DIRS[:])
	if !ok {return fail(EXIT_FAILURE, "cannot prepare Veil tool links")}
	env := make([dynamic]string)
	append(&env, ..veil_environment(settings.home, tmp, path, veil_env_lookup))
	for name in VEIL_INSTALL_ENV {
		if value, set := veil_env_lookup(name); set {append(&env, fmt.aprintf("%s=%s", name, value))}
	}
	for name in names {
		version_arg := "-v" if name == "unzip" else "--version"
		if run_prepared({join_path(tools, name), version_arg}, env[:], tmp, quiet) != 0 {
			return fail(EXIT_FAILURE, "%s cannot run on the Veil installation PATH; set %s to an executable", name, tool_env_name(name))
		}
	}
	model := join_path(tmp, "warm.qnt")
	if err := os.write_entire_file(model, VEIL_WARM); err != nil {
		return fail(EXIT_FAILURE, "cannot write Veil warm model: %v", err)
	}
	fmt.printfln("raven: installing Veil for Quint %s in %s", VEIL_QUINT_VERSION, settings.home)
	fmt.println("raven: downloads elan 4.2.4, Lean 4.35.0 (about 0.6 GB), Veil and Lake dependencies, npm packages, solvers and Quint's Rust evaluator")
	fmt.println("raven: needs about 5 GB of disk, git, curl and npm; takes from several minutes to most of an hour")
	keep_tools = true
	if run_prepared({quint, "veil", "install"}, env[:], tmp) != 0 {
		return fail(EXIT_FAILURE, "quint veil install failed; see the failing command above and check the proxy, certificate or npm registry settings")
	}
	runtime := veil_runtime_env(settings, tmp)
	if issue := veil_dependencies(settings, quint, runtime, quiet); issue != "" {
		return fail(EXIT_FAILURE, "Veil installation did not become ready: %s; %s", issue, VEIL_REPAIR_HINT)
	}
	if !veil_lake_policy(settings, tmp) {
		return fail(EXIT_FAILURE, "cannot set Veil's Lean build options; run: raven veil clean --all, then raven veil install")
	}
	// No other Raven check can use the workspace until the updated policy is
	// installed, the old artifacts are removed and both warm checks pass.
	problem: string
	for workspace in veil_workspaces(settings.home, &problem) {
		if !veil_remove_workspace_entry(workspace, ".lake/quint_checkers", &problem) {return EXIT_FAILURE}
	}
	if problem != "" {return fail(EXIT_FAILURE, "%s", problem)}
	if !veil_prune(settings, true) {return EXIT_FAILURE}
	if run_prepared({quint, "run", model, "--backend", "rust", "--invariant", "safe", "--max-samples", "1", "--max-steps", "3", "--seed", "42"}, runtime, tmp) != 0 {
		return fail(EXIT_FAILURE, "warming Quint's Rust evaluator failed")
	}
	for name in ([]string{"safe", "small"}) {
		out := join_path(tmp, fmt.aprintf("%s.json", name))
		code := run_prepared({quint, "verify", model, "--backend", "veil", "--invariant", name, "--out", out}, runtime, tmp, quiet)
		text, _ := read_text(out)
		verdict := formal.quint_verdict(code, text, {name})
		if verdict.status != (.Holds if name == "safe" else .Violated) {
			report_quint_error("verify", code, text, verdict.reason)
			return fail(EXIT_FAILURE, "Veil installation self-check %s failed; run: raven veil clean --all, then raven veil install", name)
		}
	}
	if err := os.write_entire_file(veil_marker(settings), VEIL_READY_STAMP); err != nil {
		return fail(EXIT_FAILURE, "cannot mark Veil installation ready: %v", err)
	}
	fmt.printfln("ready %s", settings.home)
	return 0
}

veil_clean :: proc(settings: Veil_Settings, all: bool) -> int {
	home, stat_err := os.lstat(settings.home, context.allocator)
	if stat_err == .Not_Exist {return 0}
	if stat_err != nil {return fail(EXIT_FAILURE, "cannot inspect %s: %v", settings.home, stat_err)}
	if home.type != .Directory {
		return fail(EXIT_FAILURE, "refusing to clean unrecognized Veil directory %s", settings.home)
	}
	tools := join_path(settings.home, "tools")
	entries, err := os.read_directory_by_path(settings.home, -1, context.allocator)
	if err != nil {return fail(EXIT_FAILURE, "cannot list %s: %v", settings.home, err)}
	if len(entries) > 0 && !os.is_file(veil_marker(settings)) && !veil_real_directory(tools) {
		return fail(EXIT_FAILURE, "refusing to clean unrecognized Veil installation %s", settings.home)
	}
	if !all {
		if !veil_prune(settings, true) {return EXIT_FAILURE}
		fmt.printfln("removed Veil checkers and temporary builds in %s", settings.home)
		return 0
	}
	// Keep an ownership witness until the final directory is empty.
	problem: string
	workspaces := veil_workspaces(settings.home, &problem)
	if problem != "" {return fail(EXIT_FAILURE, "%s", problem)}
	if !veil_real_directory(tools) && !mkdir_p(tools) {return EXIT_FAILURE}
	if !veil_remove_tree(veil_marker(settings)) {return EXIT_FAILURE}
	for workspace in workspaces {
		if !veil_remove_tree(join_path(workspace, ".quint-built")) {return EXIT_FAILURE}
	}
	for info in entries {
		if info.name == "tools" || info.name == ".raven-ready" {continue}
		if !veil_remove_tree(join_path(settings.home, info.name)) {return EXIT_FAILURE}
	}
	if !veil_remove_tree(tools) {return EXIT_FAILURE}
	if remove_err := os.remove(settings.home); remove_err != nil {return fail(EXIT_FAILURE, "cannot remove %s: %v", settings.home, remove_err)}
	fmt.printfln("removed Veil installation %s", settings.home)
	return 0
}

cmd_veil :: proc(args: []string) -> int {
	if len(args) == 0 || (len(args) == 1 && (args[0] == "help" || args[0] == "--help")) {
		fmt.println(VEIL_USAGE)
		return 0
	}
	if len(args) > 2 || (args[0] != "install" && args[0] != "clean") ||
	   (len(args) == 2 && args[1] != ("--check" if args[0] == "install" else "--all")) {
		return fail(EXIT_USAGE, "%s", VEIL_USAGE)
	}
	when ODIN_OS == .Windows {
		return fail(EXIT_FAILURE, "Veil requires Darwin or Linux")
	}
	settings, code := veil_settings()
	if code != 0 {return code}
	check := len(args) == 2 && args[0] == "install"
	if args[0] == "clean" {
		_, home_err := stat_entry(settings.home, false)
		_, lock_err := stat_entry(settings.lock, false)
		if is_missing_errno(home_err) && is_missing_errno(lock_err) {return 0}
	}
	if !check && !mkdir_p(settings.root) {return fail(EXIT_FAILURE, "cannot create %s", settings.root)}
	if args[0] == "clean" {
		lock, locked := veil_lock(settings.lock, true, true, true)
		if !locked {return fail(EXIT_FAILURE, "cannot lock %s", settings.lock)}
		defer veil_unlock(lock)
		return veil_clean(settings, len(args) == 2)
	}
	quiet, err := os.open("/dev/null", os.O_WRONLY)
	if err != nil {return fail(EXIT_FAILURE, "cannot open /dev/null: %v", err)}
	defer os.close(quiet)
	quint: string
	if lock, locked := veil_lock(settings.lock, false, false, true); locked {
		defer veil_unlock(lock)
		if check || os.is_file(veil_marker(settings)) {
			quint, code = veil_quint(EXIT_FAILURE, installer = true)
			if code != 0 {return code}
			issue := veil_ready_problem(settings, quint, veil_runtime_env(settings, "/tmp"), quiet)
			if check {
				fmt.printfln("%s %s", "ready" if issue == "" else "not installed", settings.home)
				veil_size(settings)
				return 0 if issue == "" else fail(EXIT_FAILURE, "%s", issue)
			}
			if issue == "" {
				fmt.printfln("ready %s", settings.home)
				return 0
			}
		}
	} else if check {
		if !path_lexists(settings.lock) {
			fmt.printfln("not installed %s", settings.home)
			veil_size(settings)
			return fail(EXIT_FAILURE, "%s", VEIL_INSTALL_HINT)
		}
		return fail(EXIT_FAILURE, "cannot lock %s", settings.lock)
	}
	// The shared lease is closed before repair. Another installer may win
	// the exclusive lock, so veil_install checks readiness again under it.
	lock, locked := veil_lock(settings.lock, true, true, true)
	if !locked {return fail(EXIT_FAILURE, "cannot lock %s", settings.lock)}
	defer veil_unlock(lock)
	if quint == "" {
		quint, code = veil_quint(EXIT_FAILURE, installer = true)
		if code != 0 {return code}
	}
	return veil_install(settings, quint, quiet)
}

// Hold the cache while the process runs. A second pass takes the lock
// exclusively, if available, before renaming or removing any entries.
run_veil :: proc(argv: []string, settings: Veil_Settings, env: []string, stdout: ^os.File) -> int {
	veil_cache_dates(settings.home, time.now(), false)
	defer veil_cache_dates(settings.home, time.now(), false)
	return run_prepared(argv, env, "", stdout, tick = time.Second*VEIL_CACHE_TICK, cache = settings.home)
}

veil_limit :: proc(settings: Veil_Settings) {
	if lock, locked := veil_lock(settings.lock, true, false, false); locked {
		defer veil_unlock(lock)
		if os.is_file(veil_marker(settings)) {veil_prune(settings, false)}
	}
}
