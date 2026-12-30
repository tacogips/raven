package formal

// Replay programs, their models and the checked-in traces (design 3.2). Same ownership as
// discover.odin: everything lives in the caller's arena.

import "core:mem"
import "core:slice"
import "core:strings"

@(private)
model_index :: proc(w: ^Work, path: string) -> int {
	for m, i in w.models {
		if w.sources[m.source].path == path {return i}
	}
	return -1
}

@(private)
is_machine :: proc(w: ^Work, path: string) -> bool {
	i := model_index(w, path)
	return i >= 0 && w.models[i].machine
}

// The model of a replay directory by the first rule that applies (design 3.2). found is
// false after an unresolved finding.
@(private)
replay_models :: proc(w: ^Work, dir: string, config: int) -> (models: []string, found: bool, err: mem.Allocator_Error) {
	list := make([dynamic]string, w.allocator) or_return
	if config >= 0 && len(w.config.replays[config].models) > 0 {
		for path in w.config.replays[config].models {
			if !is_machine(w, path) {
				problem(w, dir, cat(w.allocator, "replays names no state machine: ", path) or_return) or_return
				return nil, false, nil
			}
			append(&list, path) or_return
		}
		// safety: the result lives in the caller's arena or the command arena and is never deleted alone
		return list[:], true, nil
	}
	for s, i in w.sources {
		if s.kind == .Manifest && path_dir(s.path) == dir && !skipped_source(w, i) {
			if !is_machine(w, s.model) {
				unresolved(w, dir, cat(w.allocator, "raven.model.json names no state machine: ", s.model) or_return) or_return
				return nil, false, nil
			}
			append(&list, s.model) or_return
			// safety: the result lives in the caller's arena or the command arena and is never deleted alone
			return list[:], true, nil
		}
	}
	existing := make([dynamic]string, w.allocator) or_return
	parent := path_dir(dir)
	for s, i in w.sources {
		if s.kind != .Odin || path_dir(s.path) != dir || strings.has_suffix(s.path, "_test.odin") || skipped_source(w, i) {continue}
		for name in w.odin[i].models {
			for base in ([]string{".", dir, parent}) {
				full, inside := path_join(base, name, w.allocator) or_return
				if inside && find_source(w, full, .Quint) >= 0 && !has(existing[:], full) {
					append(&existing, full) or_return
				}
			}
		}
	}
	if len(existing) == 1 && is_machine(w, existing[0]) {
		append(&list, existing[0]) or_return
		// safety: the result lives in the caller's arena or the command arena and is never deleted alone
		return list[:], true, nil
	}
	if len(existing) > 0 {
		machines := 0
		for path in existing {
			if is_machine(w, path) {
				machines += 1
				clear(&list)
				append(&list, path) or_return
			}
		}
		// safety: the result lives in the caller's arena or the command arena and is never deleted alone
		if machines == 1 && len(existing) > 1 {return list[:], true, nil}
		unresolved(w, dir, "names no one state machine; say it under replays in raven.json") or_return
		return nil, false, nil
	}
	for place in ([]string{dir, parent}) {
		clear(&list)
		for m in w.models {
			path := w.sources[m.source].path
			if m.machine && path_dir(path) == place {append(&list, path) or_return}
		}
		// safety: the result lives in the caller's arena or the command arena and is never deleted alone
		if len(list) == 1 {return list[:], true, nil}
		if len(list) > 1 {break}
	}
	unresolved(w, dir, "has no one state machine; say it under replays in raven.json") or_return
	return nil, false, nil
}

@(private)
replay_index :: proc(w: ^Work, dir: string) -> int {
	for r, i in w.replays {
		if r.dir == dir {return i}
	}
	return -1
}

@(private)
replay_config_index :: proc(w: ^Work, dir: string) -> int {
	config := -1
	for r, i in w.config.replays {
		if r.path == dir {config = i}
	}
	return config
}

@(private)
register_replay :: proc(w: ^Work, dir: string, config: int) -> (registered: bool, err: mem.Allocator_Error) {
	explicit := config >= 0 && len(w.config.replays[config].models) > 0
	program := false
	for s, i in w.sources {
		if s.kind != .Odin || path_dir(s.path) != dir || skipped_source(w, i) {continue}
		if strings.has_suffix(s.path, "_test.odin") || w.odin[i].package_name != "main" {continue}
		if explicit || w.odin[i].imports_quint {
			program = true
			break
		}
	}
	if !program {return false, nil}

	info := Replay_Info{dir = dir, build = -1}
	info.traces = make([dynamic]string, w.allocator) or_return
	flags := make([dynamic]string, w.allocator) or_return
	append(&flags, ..w.config.odin_flags) or_return
	if config >= 0 {
		entry := w.config.replays[config]
		append(&flags, ..entry.flags) or_return
		info.inputs_declared = entry.inputs_declared
		info.runtime = clone_strings(entry.runtime, w.allocator) or_return
	}
	info.flags = flags[:]
	// Retain the program for trace lookup even if its model configuration reports a problem.
	models, _ := replay_models(w, dir, config) or_return
	info.models = models
	append(&w.replays, info) or_return
	return true, nil
}

@(private)
replay_directories :: proc(w: ^Work) -> mem.Allocator_Error {
	seen := make([dynamic]string, w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Odin || !w.odin[i].imports_quint || skipped_source(w, i) {continue}
		dir := path_dir(s.path)
		if has(seen[:], dir) {continue}
		append(&seen, dir) or_return
		registered := register_replay(w, dir, replay_config_index(w, dir)) or_return
		if !registered {
			append(&w.skipped, Finding{path = dir, reason = "imports quint-odin but is no program; raven verify runs no odin test"}) or_return
		}
	}
	for r in w.config.replays {
		if replay_index(w, r.path) >= 0 {continue}
		if !has(seen[:], r.path) {
			config := replay_config_index(w, r.path)
			if len(w.config.replays[config].models) > 0 {
				registered := register_replay(w, r.path, config) or_return
				if registered {continue}
			}
		}
		problem(w, r.path, "replays names no replay program") or_return
	}
	return nil
}

@(private)
checked_traces :: proc(w: ^Work) -> mem.Allocator_Error {
	used := make([]bool, len(w.config.traces), w.allocator) or_return
	lost := make([dynamic]string, w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Trace {continue}
		entry, longest := -1, 0
		for t, j in w.config.traces {
			if under(s.path, t.path) && len(t.path) >= longest {entry, longest = j, len(t.path)}
		}
		if entry >= 0 {used[entry] = true}
		if skipped_source(w, i) {continue}
		target := -1
		if entry >= 0 {
			target = replay_index(w, w.config.traces[entry].value)
			if target < 0 {
				problem(w, s.path, cat(w.allocator, "traces names no replay program: ", w.config.traces[entry].value) or_return) or_return
				continue
			}
		} else {
			for r, k in w.replays {
				if under(s.path, r.dir) && (target < 0 || len(r.dir) > len(w.replays[target].dir)) {target = k}
			}
			if target < 0 && s.model != "" {
				serving, count := -1, 0
				for r, k in w.replays {
					if has(r.models, s.model) {serving, count = k, count + 1}
				}
				if count == 1 {target = serving}
			}
		}
		if target < 0 {
			dir := path_dir(s.path)
			found_idx := -1
			for existing, idx in lost {
				if existing == dir {
					found_idx = idx
					break
				}
			}
			if found_idx < 0 {
				append(&lost, dir) or_return
				finding_inputs := make([dynamic]string, w.allocator) or_return
				append(&finding_inputs, s.path) or_return
				append(&w.unresolved, Finding{
					path   = dir,
					reason = "traces that no replay program is known for; say it under traces in raven.json",
					of     = .Setup,
					inputs = finding_inputs[:],
				}) or_return
			} else {
				// Attach additional unmatched trace paths so file-level selection matches them.
				for &f in w.unresolved {
					if f.path == dir && f.of == .Setup && len(f.inputs) > 0 {
						extra := make([]string, len(f.inputs) + 1, w.allocator) or_return
						copy(extra, f.inputs)
						extra[len(f.inputs)] = s.path
						f.inputs = extra
						break
					}
				}
			}
			continue
		}
		append(&w.replays[target].traces, s.path) or_return
	}
	for t, j in w.config.traces {
		if !used[j] {problem(w, t.path, "traces names no checked-in trace") or_return}
	}
	return nil
}

@(private)
replay_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	for &r in w.replays {
		if len(r.models) == 0 && len(r.traces) == 0 {continue}
		build := Part{kind = .Build, path = r.dir, flags = r.flags}
		needs := make([dynamic]int, w.allocator) or_return
		for p, i in w.parts {
			if (p.kind == .Codegen || p.kind == .Bindings) && path_dir(p.path) == r.dir {
				append(&needs, i) or_return
			}
		}
		findings := make([dynamic]int, w.allocator) or_return
		for f, i in w.unresolved {
			if (f.of == .Codegen || f.of == .Bindings) && path_dir(f.path) == r.dir {
				append(&findings, i) or_return
			}
		}
		r.build = add_part(w, build, {r.dir}, needs[:], findings[:]) or_return
		for model in r.models {
			m := model_index(w, model)
			if m < 0 || w.models[m].parts[0] < 0 {continue}
			at := w.models[m].parts[0]
			w.parts[at].traces = true
			part := Part{kind = .Replay, path = r.dir, source = model, detail = model, inputs_declared = r.inputs_declared, runtime = r.runtime}
			add_part(w, part, {r.dir, model}, {r.build, at}) or_return
		}
		if len(r.traces) > 0 {
			slice.sort(r.traces[:])
			inputs := make([dynamic]string, w.allocator) or_return
			append(&inputs, r.dir) or_return
			append(&inputs, ..r.traces[:]) or_return
			count := number(len(r.traces), w.allocator) or_return
			part := Part {
				kind   = .Replay,
				path   = r.dir,
				files  = r.traces[:],
				inputs_declared = r.inputs_declared,
				runtime = r.runtime,
				detail = cat(w.allocator, count, " checked-in trace" if len(r.traces) == 1 else " checked-in traces") or_return,
			}
			add_part(w, part, inputs[:], {r.build}) or_return
		}
	}
	return nil
}
