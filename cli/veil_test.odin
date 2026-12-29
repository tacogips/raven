package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
veil_environment_isolated :: proc(t: ^testing.T) {
	lookup :: proc(key: string) -> (string, bool) {
		switch key {
		case "HOME": return "/caller", true
		case "SSL_CERT_FILE": return "/caller/ca", true
		case "PATH", "LAKE", "LEAN_PATH", "ELAN_HOME", "QUINT_LEAN_DIR", "MISE_ENV": return "foreign", true
		}
		return "", false
	}
	env := veil_environment("/private/veil", "/private/with spaces", "/private/veil/veil/elan/bin:/usr/bin", lookup)
	testing.expect(t, len(env) == 7)
	testing.expect(t, env[0] == "PATH=/private/veil/veil/elan/bin:/usr/bin")
	testing.expect(t, env[2] == "ELAN_HOME=/private/veil/veil/elan")
	testing.expect(t, env[3] == "TMPDIR=/private/with spaces")
	testing.expect(t, env[4] == "HOME=/private/veil/user-home" && env[5] == "GIT_CONFIG_NOSYSTEM=1")
	testing.expect(t, env[6] == "SSL_CERT_FILE=/caller/ca")
	testing.expect(t, !strings.contains(strings.join(env, "\n"), "foreign"))
}

@(test)
veil_cache_selection :: proc(t: ^testing.T) {
	now := time.now()
	items := []Veil_Cached{
		{"c", time.time_add(now, -1*time.Minute), 90},
		{"b", time.time_add(now, -11*time.Minute), 10},
		{"a", time.time_add(now, -2*time.Hour), 20},
	}
	victims := veil_cache_victims(items, now, 95)
	testing.expect(t, len(victims) == 2 && victims[0].path == "a" && victims[1].path == "b")
	victims = veil_cache_victims(items, now, 85)
	testing.expect(t, len(victims) == 2, "a recent checker stays even when the cache remains over limit")
	testing.expect(t, len(veil_cache_victims(items, now, 120)) == 0)
	testing.expect(t, veil_workspace_name("workspace-1f711585ad60c8a2"))
	testing.expect(t, !veil_checker_name("installing-xyz") && !veil_checker_name("f00000000000000z"))
}

when ODIN_OS != .Windows {
	@(test)
	veil_resolve_mise_shims :: proc(t: ^testing.T) {
		arena: virtual.Arena
		_ = virtual.arena_init_growing(&arena)
		context.allocator = virtual.arena_allocator(&arena)
		defer virtual.arena_destroy(&arena)
		root, err := os.make_directory_temp(".raven", "veil-mise-shims.", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer os.remove_all(root)
		attempt: Attempt
		resolved, valid := resolve_path(&attempt, absolute(root), true)
		if !testing.expect(t, valid) {return}
		root = resolved
		shims, later := join_path(root, "shims"), join_path(root, "later")
		for dir in ([]string{shims, later}) {
			if !testing.expect(t, os.make_directory(dir) == nil, dir) {return}
		}
		mise := join_path(root, "mise")
		managed := join_path(root, "managed-npm")
		script :: `#!/usr/bin/env python3
from pathlib import Path
import sys

if sys.argv[1:] == ["which", "npm"]:
    print(Path(__file__).parent / "managed-npm")
else:
    print("inactive mise shim", file=sys.stderr)
    raise SystemExit(1)
`
		if !testing.expect(t, os.write_entire_file(mise, script) == nil) {return}
		if !testing.expect(t, os.chmod(mise, {.Read_User, .Execute_User}) == nil) {return}
		for name in ([]string{"npm", "npx"}) {
			if !testing.expect(t, make_link(mise, join_path(shims, name)).kind == "", name) {return}
		}
		for path in ([]string{managed, join_path(later, "npm"), join_path(later, "npx")}) {
			if !testing.expect(t, os.write_entire_file(path, path) == nil, path) {return}
			if !testing.expect(t, os.chmod(path, {.Read_User, .Execute_User}) == nil, path) {return}
		}
		search := strings.join({shims, later}, ":")
		active, active_ok := resolve_real_tool_on_path("npm", search)
		testing.expect(t, active_ok)
		testing.expect_value(t, active, managed)
		inactive, inactive_ok := resolve_real_tool_on_path("npx", search)
		testing.expect(t, inactive_ok)
		testing.expect_value(t, inactive, join_path(later, "npx"))
	}

	@(test)
	veil_install_path_isolated :: proc(t: ^testing.T) {
		arena: virtual.Arena
		_ = virtual.arena_init_growing(&arena)
		context.allocator = virtual.arena_allocator(&arena)
		defer virtual.arena_destroy(&arena)
		root, err := os.make_directory_temp(".raven", "veil-install-path.", context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer os.remove_all(root)
		for foreign_tools in ([][]string{{"elan", "lean", "lake"}, {"lake"}, nil}) {
			case_dir, case_err := os.make_directory_temp(root, "case.", context.allocator)
			if !testing.expect(t, case_err == nil) {return}
			tools := join_path(case_dir, "tools")
			system := []string{join_path(case_dir, "usr-bin"), join_path(case_dir, "bin")}
			for directory in ([]string{tools, system[0], system[1]}) {
				if !testing.expect(t, os.make_directory(directory) == nil, directory) {return}
			}
			for tool in foreign_tools {
				path := join_path(system[1], tool)
				testing.expect(t, os.write_entire_file(path, tool) == nil, path)
				testing.expect(t, os.chmod(path, {.Read_User, .Execute_User}) == nil, path)
			}
			executables := []string{"tar", "cat"}
			for executable, i in executables {
				path := join_path(system[i], executable)
				testing.expect(t, os.write_entire_file(path, path) == nil, path)
				testing.expect(t, os.chmod(path, {.Read_User, .Execute_User}) == nil, path)
			}
			note := join_path(system[0], "note")
			testing.expect(t, os.write_entire_file(note, "non-executable") == nil)
			path, ok := veil_install_path(tools, system)
			testing.expect(t, ok)
			if len(foreign_tools) == 0 {
				testing.expect_value(t, path, strings.join({tools, system[0], system[1]}, ":"))
				testing.expect_value(t, len(veil_entries(tools)), 0)
			} else {
				testing.expect_value(t, path, tools)
				for tool, i in executables {
					link, read_err := os.read_link(join_path(tools, tool), context.allocator)
					testing.expect(t, read_err == nil, tool)
					testing.expect_value(t, link, join_path(system[i], tool))
				}
				for name in ([]string{"elan", "lean", "lake", "note"}) {
					testing.expect(t, !path_lexists(join_path(tools, name)), name)
				}
			}
		}
	}
}

@(test)
veil_checker_dates :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	root, err := os.make_directory_temp(".raven", "veil-cache-dates.", context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(root)
	base := join_path(root, "veil/workspace-0123456789abcdef/.lake/quint_checkers")
	now := time.unix(time.to_unix_seconds(time.now()), 0)
	used := time.time_add(now, -time.Hour)
	held := time.time_add(used, VEIL_CACHE_FUTURE)
	paths := []string{join_path(base, "000000000000000a"), join_path(base, "000000000000000b"), join_path(base, "installing-c")}
	for path, i in paths {
		if !testing.expect(t, mkdir_p(path), path) {return}
		testing.expect(t, os.write_entire_file(join_path(path, "checker"), "test") == nil, path)
		testing.expect(t, os.change_times(path, used, held if i == 1 else used) == nil, path)
	}
	// A workspace whose checker directory is missing is tolerated.
	testing.expect(t, mkdir_p(join_path(root, "veil/workspace-fedcba9876543210/.lake")))
	for _ in 0 ..< 2 {
		veil_cache_dates(root, now, false)
		for path, i in paths {
			info, stat_err := os.stat(path, context.allocator)
			testing.expect(t, stat_err == nil, path)
			testing.expectf(t, info.modification_time == (used if i == 2 else held), "unexpected mtime for %s", path)
		}
	}
	items := veil_cache_dates(root, now, true)
	testing.expect_value(t, len(items), 2)
	for item in items {
		testing.expect(t, item.path == paths[0] || item.path == paths[1], item.path)
		testing.expect(t, item.used == used && item.size == 4, item.path)
	}
}

@(test)
veil_prune_old_leftovers :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	root, err := os.make_directory_temp(".raven", "veil-prune.", context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(root)
	workspace := join_path(root, "veil/workspace-0123456789abcdef")
	patterns := []string{
		"QuintVerify_%s.lean", ".lake/model_checker_builds/QuintVerify_%s",
		".lake/quint_checkers/installing-%s", ".lake/model_checkers/.QuintVerify_%s.tmp",
		".lake/raven-trash.%s",
	}
	now := time.now()
	for pattern in patterns {
		for name in ([]string{"old", "young"}) {
			path := join_path(workspace, fmt.aprintf(pattern, name))
			if strings.has_suffix(path, ".lean") {
				testing.expect(t, mkdir_p(workspace))
				testing.expect(t, os.write_entire_file(path, "leftover") == nil, path)
			} else {
				testing.expect(t, mkdir_p(path), path)
			}
			date := time.time_add(now, -61*time.Minute if name == "old" else -59*time.Minute)
			testing.expect(t, os.change_times(path, date, date) == nil, path)
		}
	}
	testing.expect(t, veil_prune({home = root, cache_gb = 5}, false))
	for pattern in patterns {
		old := join_path(workspace, fmt.aprintf(pattern, "old"))
		young := join_path(workspace, fmt.aprintf(pattern, "young"))
		testing.expect(t, !os.exists(old), old)
		testing.expect(t, os.exists(young), young)
	}
}
