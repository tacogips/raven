package formal

// What the sources of a project say about its formal work (design sections 3.2 to 3.4).
// Pure: no input or output.
//
// Ownership: everything allocates from `allocator`, which the caller keeps as an arena. The
// strings of a plan borrow the sources and the config. On an allocation failure the result is
// empty and the caller releases the arena.

import "core:mem"
import "core:slice"
import "core:strings"

Source_Kind :: enum {
	Quint,
	Lean,
	Odin,
	Manifest,
	Trace,
	Support,
}

Source :: struct {
	path:    string,    // relative to the root, slash separated
	kind:    Source_Kind,
	text:    string,    // Quint, Lean, Odin
	imports: []string,  // Lean: module names
	quint_inputs: []string, // filesystem matches for the manifest spec and direct Quint imports
	model:   string,    // Manifest: spec; Trace: #meta.source
	prefix:  string,    // Manifest
}

Engine_Config :: struct {
	set: bool,
	name: Engine,
	max_steps: int,
	reason: string,
}

Model_Config :: struct {
	main:    string,
	init:    string,
	step:    string,
	invariant: string,
	runs:    string,
	samples: int,
	traces:  int,
	steps:   int,
	seed:    int, // zero when omitted
	verify:  []string,
	refute:  []string,
	engine:  Engine_Config,
}

Replay_Config :: struct {
	inputs_declared: bool,
	runtime: []string,
	path:   string,
	models: []string,
	flags:  []string,
}

Path_Pair :: struct {
	path:  string,
	value: string,
}

Flag_Config :: struct {
	path:  string,
	flags: []string,
}

Model_Entry :: struct {
	path:    string,
	configs: []Model_Config,
}

Config :: struct {
	tests: Tests_Config,
	outside: Outside_Config,
	time:        Budget,
	odin_flags:  []string,
	models:      []Model_Entry,
	replays:     []Replay_Config,
	traces:      []Path_Pair,
	lean_roots:  []Path_Pair,
	bindings:    []Path_Pair,
	skip:        []Path_Pair,
	extractions: []Flag_Config,
}

Part_Kind :: enum {
	Setup,
	Tool,
	Bindings,
	Extraction,
	Codegen,
	Proof,
	Definitions,
	Build,
	Model,
	Check,
	Refute,
	Vectors,
	Replay,
}

Tool :: enum {
	None,
	Worker,
	Quint,
	Veil,
	Tlc,
	Apalache,
	Witnesses,
	Simulations,
}

Part :: struct {
	inputs_declared: bool,
	runtime: []string,
	kind:         Part_Kind,
	path:         string,   // what the inventory names
	detail:       string,   // text in parentheses, "" for none
	inputs:       []string, // for the selection
	after:        []int,    // indexes of parts, always smaller than its own
	imported:     []int,    // local Lean imports whose parts must settle first
	tool:         Tool,
	config:       Model_Config, // Model, Check, Refute: defaults filled in
	property:     string,       // name selected by a Refute part
	runs:         []string,
	simulate:     bool,
	traces:       bool,
	lean:         bool,     // Extraction, Vectors: Lean, else Quint
	module:       string,
	source:       string,   // Extraction: package; Bindings: proof; Replay: model
	root:         string,
	library:      string,
	package_name: string,
	imports:      []string,
	flags:        []string,
	files:        []string, // checked-in traces
	renew:        string,   // "" or the exact command
}

Finding :: struct {
	path:   string,
	reason: string,
	of:     Part_Kind, // unresolved: the renewal it concerns, .Setup for none
	inputs: []string,  // optional contributing paths (e.g. unmatched traces grouped by directory)
}

Plan :: struct {
	parts:      []Part,
	skipped:    []Finding,
	unresolved: []Finding,
}

DEFAULT_SAMPLES :: 1000
DEFAULT_TRACES :: 100
DEFAULT_STEPS :: 60
DEFAULT_SEED :: 12345

// ---------------------------------------------------------------- paths

path_dir :: proc(p: string) -> string {
	i := strings.last_index_byte(p, '/')
	return p[:i] if i >= 0 else "."
}

path_base :: proc(p: string) -> string {
	return p[strings.last_index_byte(p, '/') + 1:]
}

// p equals dir or lies below it; "." holds everything.
under :: proc(p, dir: string) -> bool {
	if dir == "." || p == dir {return true}
	return len(p) > len(dir) && p[len(dir)] == '/' && p[:len(dir)] == dir
}

// rel joined to dir with "." and ".." resolved; ok is false when it leaves the root.
path_join :: proc(dir, rel: string, allocator: mem.Allocator) -> (out: string, ok: bool, err: mem.Allocator_Error) {
	parts := make([dynamic]string, allocator) or_return
	for piece in ([]string{dir, rel}) {
		rest := piece
		for {
			item, more := strings.split_iterator(&rest, "/")
			if !more {break}
			switch item {
			case "", ".":
			case "..":
				if len(parts) == 0 {return "", false, nil}
				pop(&parts)
			case:
				append(&parts, item) or_return
			}
		}
	}
	if len(parts) == 0 {return ".", true, nil}
	out = strings.join(parts[:], "/", allocator) or_return
	return out, true, nil
}

@(private)
number :: proc(n: int, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	buffer: [24]byte
	i := len(buffer)
	v := n
	for {
		i -= 1
		buffer[i] = byte('0' + v % 10)
		v /= 10
		if v == 0 {break}
	}
	return strings.clone(string(buffer[i:]), allocator)
}

@(private)
cat :: proc(allocator: mem.Allocator, parts: ..string) -> (string, mem.Allocator_Error) {
	return strings.concatenate(parts, allocator)
}

// ---------------------------------------------------------------- analysis

@(private)
Model_Info :: struct {
	source:   int,
	module:   string,
	actions:  []string,
	values:   []string,
	runs:     []string,
	problem:  string, // "" or why the module is unresolved
	configs:  []Model_Config, // complete
	parts:    []int,          // model parts by config
	machine:  bool,
}

@(private)
Lean_Info :: struct {
	source:  int,
	file:    Lean_File,
	root:    string,
	rooted:  bool,
	locals:  []string, // direct local imports as paths below root
}

@(private)
Replay_Info :: struct {
	inputs_declared: bool,
	runtime: []string,
	dir:     string,
	models:  []string,
	flags:   []string,
	traces:  [dynamic]string,
	build:   int,
}

@(private)
Finding_Dependency :: struct {
	part:    int,
	finding: int,
}

@(private)
Work :: struct {
	sources:    []Source,
	config:     Config,
	allocator:  mem.Allocator,
	parts:      [dynamic]Part,
	skipped:    [dynamic]Finding,
	unresolved: [dynamic]Finding,
	finding_dependencies: [dynamic]Finding_Dependency,
	problems:   [dynamic]Finding,
	odin:       []Odin_File,
	skip_at:    []int, // index into config.skip, -1 when kept
	models:     [dynamic]Model_Info,
	lean:       [dynamic]Lean_Info,
	replays:    [dynamic]Replay_Info,
}

@(private)
find_source :: proc(w: ^Work, path: string, kind: Source_Kind) -> int {
	for s, i in w.sources {
		if s.kind == kind && s.path == path {return i}
	}
	return -1
}

@(private)
problem :: proc(w: ^Work, path, reason: string) -> mem.Allocator_Error {
	append(&w.problems, Finding{path = path, reason = reason}) or_return
	return nil
}

@(private)
unresolved :: proc(w: ^Work, path, reason: string, of := Part_Kind.Setup) -> mem.Allocator_Error {
	append(&w.unresolved, Finding{path = path, reason = reason, of = of}) or_return
	return nil
}

// Adds a part; the index is local until the final order is known.
@(private)
add_part :: proc(w: ^Work, part: Part, inputs: []string, after: []int, findings: []int = nil) -> (index: int, err: mem.Allocator_Error) {
	p := part
	p.inputs = clone_strings(inputs, w.allocator) or_return
	needs := make([]int, len(after), w.allocator) or_return
	copy(needs, after)
	p.after = needs
	index = len(w.parts)
	append(&w.parts, p) or_return
	for finding in findings {
		append(&w.finding_dependencies, Finding_Dependency{index, finding}) or_return
	}
	return index, nil
}

@(private)
is_formal :: proc(w: ^Work, i: int) -> bool {
	s := w.sources[i]
	switch s.kind {
	case .Quint, .Lean, .Manifest, .Trace:
		return true
	case .Odin:
		f := w.odin[i]
		return f.bindings_library != "" || f.codegen || f.imports_quint
	case .Support:
	}
	return false
}

@(private)
skipped_source :: proc(w: ^Work, i: int) -> bool {
	return w.skip_at[i] >= 0
}

@(private)
apply_skip :: proc(w: ^Work) -> mem.Allocator_Error {
	used := make([]bool, len(w.config.skip), w.allocator) or_return
	for s, i in w.sources {
		w.skip_at[i] = -1
		longest := 0
		for entry, j in w.config.skip {
			if under(s.path, entry.path) && len(entry.path) >= longest {
				w.skip_at[i] = j
				longest = len(entry.path)
			}
		}
		if w.skip_at[i] >= 0 {
			used[w.skip_at[i]] = true
			if is_formal(w, i) {
				append(&w.skipped, Finding{path = s.path, reason = w.config.skip[w.skip_at[i]].value}) or_return
			}
		}
	}
	for entry, j in w.config.skip {
		if !used[j] {problem(w, entry.path, "skip names nothing") or_return}
	}
	return nil
}

@(private)
has :: proc(items: []string, name: string) -> bool {
	return contains(items, name)
}

@(private)
complete :: proc(c: Model_Config) -> Model_Config {
	r := c
	if r.init == "" {r.init = "init"}
	if r.step == "" {r.step = "step"}
	if r.invariant == "" {r.invariant = "safe"}
	if r.samples == 0 {r.samples = DEFAULT_SAMPLES}
	if r.traces == 0 {r.traces = DEFAULT_TRACES}
	if r.steps == 0 {r.steps = DEFAULT_STEPS}
	return r
}

// Freshness checks for a source and its directly resolved inputs.
@(private)
extraction_freshness :: proc(w: ^Work, path: string, inputs: []string) -> (parts, findings: []int, err: mem.Allocator_Error) {
	checks := make([dynamic]int, w.allocator) or_return
	for p, i in w.parts {
		if p.kind == .Extraction && (p.path == path || has(inputs, p.path)) {append(&checks, i) or_return}
	}
	missing := make([dynamic]int, w.allocator) or_return
	for f, i in w.unresolved {
		if f.of == .Extraction && (f.path == path || has(inputs, f.path)) {append(&missing, i) or_return}
	}
	return checks[:], missing[:], nil
}

@(private)
model_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	used := make([]bool, len(w.config.models), w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Quint {continue}
		entry := -1
		for m, j in w.config.models {
			if m.path == s.path {entry = j}
		}
		if entry >= 0 {used[entry] = true}
		if skipped_source(w, i) {
			if entry >= 0 {problem(w, s.path, "models names a skipped file") or_return}
			continue
		}
		needs, findings := extraction_freshness(w, s.path, s.quint_inputs) or_return
		unconfigured := [1]Model_Config{}
		configs := unconfigured[:]
		if entry >= 0 {configs = w.config.models[entry].configs}
		modules := scan_quint(s.text, w.allocator) or_return
		info := Model_Info{source = i}
		full := make([]Model_Config, len(configs), w.allocator) or_return
		indexes := make([]int, len(configs), w.allocator) or_return
		info.configs, info.parts = full, indexes
		for c, k in configs {
			full[k] = complete(c)
			indexes[k] = -1
		}
		stem := strings.trim_suffix(path_base(s.path), ".qnt")
		for c, k in configs {
			chosen := -1
			wanted := c.main
			for m, j in modules {
				if m.name == (wanted if wanted != "" else stem) {chosen = j}
			}
			if chosen < 0 && wanted == "" && len(modules) == 1 {chosen = 0}
			if chosen < 0 {
				if wanted != "" {
					problem(w, s.path, cat(w.allocator, "no module ", wanted) or_return) or_return
				} else {
					unresolved(w, s.path, "no main module: none is named like the file and there is not exactly one") or_return
				}
				break
			}
			m := modules[chosen]
			cfg := full[k]
			info.module, info.actions, info.values, info.runs = m.name, m.actions, m.values, m.runs
			has_expectations := len(c.verify) > 0 || len(c.refute) > 0
			simulate: bool
			if has_expectations {
				if c.invariant == "" && (!has(m.values, "safe") || has(c.refute, "safe")) {
					cfg.invariant = c.verify[0] if len(c.verify) > 0 else ""
				}
				simulate = cfg.invariant != ""
			} else {
				for pair in ([][2]string{{c.init, "init"}, {c.step, "step"}}) {
					if pair[0] != "" && !has(m.actions, pair[0]) {
						problem(w, s.path, cat(w.allocator, "no action ", pair[0]) or_return) or_return
					}
				}
				if c.invariant != "" && !has(m.values, c.invariant) {
					problem(w, s.path, cat(w.allocator, "no value ", c.invariant) or_return) or_return
				}
				has_init, has_step := has(m.actions, cfg.init), has(m.actions, cfg.step)
				simulate = has_init && has_step && has(m.values, cfg.invariant)
				if has_init && has_step && !simulate {
					reason: string
					if c.invariant == "" {
						reason = default_invariant_hint(w.allocator, s.path, cfg.invariant, m.values) or_return
					} else {
						reason = cat(w.allocator, MISSING_INVARIANT_PREFIX, cfg.invariant) or_return
					}
					unresolved(w, s.path, reason) or_return
					continue
				}
			}
			full[k] = cfg
			runs := m.runs
			part := Part {
				kind     = .Model,
				path     = s.path,
				config   = cfg,
				runs     = runs,
				simulate = simulate,
				module   = m.name,
			}
			detail := make([dynamic]string, w.allocator) or_return
			if simulate {
				text := cat(w.allocator, "simulate ", number(cfg.samples, w.allocator) or_return, "x", number(cfg.steps, w.allocator) or_return) or_return
				append(&detail, text) or_return
			}
			if cfg.runs != "" {
				append(&detail, cat(w.allocator, "runs matching ", cfg.runs) or_return) or_return
			} else if len(runs) > 0 {
				text := cat(w.allocator, number(len(runs), w.allocator) or_return, " run" if len(runs) == 1 else " runs") or_return
				append(&detail, text) or_return
			}
			if c.main != "" {append(&detail, cat(w.allocator, "main ", c.main) or_return) or_return}
			if c.init != "" {append(&detail, cat(w.allocator, "init ", c.init) or_return) or_return}
			if c.step != "" {append(&detail, cat(w.allocator, "step ", c.step) or_return) or_return}
			if len(detail) == 0 {append(&detail, "typecheck only") or_return}
			part.detail = strings.join(detail[:], ", ", w.allocator) or_return
			indexes[k] = add_part(w, part, {s.path}, needs, findings) or_return
			info.machine = info.machine || (k == 0 && (simulate || len(runs) > 0 || cfg.runs != ""))
			if len(c.verify) > 0 {
				names := strings.join(c.verify, ", ", w.allocator) or_return
				detail := cat(w.allocator, names, ": ", engine_name(c.engine.name)) or_return
				if c.engine.name == .Apalache {
					detail = cat(w.allocator, detail, ", ", number(c.engine.max_steps, w.allocator) or_return, " steps") or_return
				}
				if c.engine.name != .Veil {detail = cat(w.allocator, detail, ", needs Java") or_return}
				if c.engine.set {detail = cat(w.allocator, detail, ": ", c.engine.reason) or_return}
				check := Part{kind = .Check, path = s.path, config = cfg, module = m.name, detail = detail}
				add_part(w, check, {s.path}, needs, findings) or_return
			}
			for name in c.refute {
				detail := cat(w.allocator, name, ": simulator, then veil") or_return
				refute := Part{kind = .Refute, path = s.path, config = cfg, module = m.name, property = name, detail = detail}
				add_part(w, refute, {s.path}, needs, findings) or_return
			}
		}
		append(&w.models, info) or_return
	}
	for m, j in w.config.models {
		if !used[j] {problem(w, m.path, "models names no .qnt file") or_return}
	}
	return nil
}

@(private)
is_standard_module :: proc(module: string) -> bool {
	first := module
	if i := strings.index_byte(module, '.'); i >= 0 {first = module[:i]}
	switch first {
	case "Init", "Std", "Lean", "Lake":
		return true
	}
	return false
}

@(private)
resolves :: proc(w: ^Work, root: string, paths: []string) -> (ok: bool, err: mem.Allocator_Error) {
	for rel in paths {
		full, inside := path_join(root, rel, w.allocator) or_return
		if !inside || find_source(w, full, .Lean) < 0 {return false, nil}
	}
	return true, nil
}

@(private)
lean_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	used := make([]bool, len(w.config.lean_roots), w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Lean {continue}
		entry := -1
		for r, j in w.config.lean_roots {
			if r.path == s.path {entry = j}
		}
		if entry >= 0 {used[entry] = true}
		if skipped_source(w, i) {
			if entry >= 0 {problem(w, s.path, "lean names a skipped file") or_return}
			continue
		}
		info := Lean_Info{source = i}
		info.file = scan_lean(s.text, w.allocator) or_return
		paths := make([dynamic]string, w.allocator) or_return
		for module in s.imports {
			if is_standard_module(module) {continue}
			buf := make([]byte, len(module) + len(".lean"), w.allocator) or_return
			copy(buf, transmute([]byte)module)
			for &b in buf[:len(module)] {
				if b == '.' {b = '/'}
			}
			copy(buf[len(module):], ".lean")
			append(&paths, string(buf)) or_return
		}
		if entry >= 0 {
			info.root = w.config.lean_roots[entry].value
			info.rooted = resolves(w, info.root, paths[:]) or_return
		} else {
			root := path_dir(s.path)
			for {
				if resolves(w, root, paths[:]) or_return {
					info.root, info.rooted = root, true
					break
				}
				if root == "." {break}
				root = path_dir(root)
			}
		}
		info.locals = paths[:]
		if !info.rooted {
			unresolved(w, s.path, "no directory resolves all its imports") or_return
			append(&w.lean, info) or_return
			continue
		}
		append(&w.lean, info) or_return
		part := Part{kind = .Proof if info.file.theorem else .Definitions, path = s.path, root = info.root}
		inputs := make([dynamic]string, w.allocator) or_return
		for rel in info.locals {
			full, _ := path_join(info.root, rel, w.allocator) or_return
			append(&inputs, full) or_return
		}
		needs, findings := extraction_freshness(w, "", inputs[:]) or_return
		add_part(w, part, {s.path}, needs, findings) or_return
	}
	for r, j in w.config.lean_roots {
		if !used[j] {problem(w, r.path, "lean names no .lean file") or_return}
	}
	return nil
}

@(private)
bindings_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	used := make([]bool, len(w.config.bindings), w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Odin {continue}
		f := w.odin[i]
		entry := -1
		for b, j in w.config.bindings {
			if b.path == s.path {entry = j}
		}
		if f.bindings_library == "" {continue}
		if entry >= 0 {used[entry] = true}
		if skipped_source(w, i) {
			if entry >= 0 {problem(w, s.path, "bindings names a skipped file") or_return}
			continue
		}
		proof := -1
		if entry >= 0 {
			wanted := w.config.bindings[entry].value
			for l, k in w.lean {
				if w.sources[l.source].path == wanted {proof = k}
			}
			if proof < 0 {
				problem(w, s.path, cat(w.allocator, "bindings names no Lean file: ", wanted) or_return) or_return
				continue
			}
		} else {
			best, ties := 0, 0
			for l, k in w.lean {
				shared := 0
				for name in l.file.exports {
					if has(f.link_names, name) {shared += 1}
				}
				if shared > best {
					best, ties, proof = shared, 1, k
				} else if shared == best && shared > 0 {
					ties += 1
				}
			}
			if best == 0 || ties != 1 {
				unresolved(w, s.path, "no one Lean file exports the functions it links", .Bindings) or_return
				continue
			}
		}
		info := w.lean[proof]
		if !info.rooted {
			unresolved(w, s.path, "its proof has no root", .Bindings) or_return
			continue
		}
		proof_path := w.sources[info.source].path
		part := Part {
			kind         = .Bindings,
			path         = s.path,
			source       = proof_path,
			root         = info.root,
			library      = f.bindings_library,
			package_name = f.package_name,
			imports      = info.locals,
			detail       = cat(w.allocator, "from ", proof_path) or_return,
			renew        = cat(w.allocator, "raven lean bindings --all ", s.path) or_return,
		}
		add_part(w, part, {s.path, proof_path}, {}) or_return
	}
	for b, j in w.config.bindings {
		if !used[j] {problem(w, b.path, "bindings names no generated bindings file") or_return}
	}
	return nil
}

@(private)
codegen_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	produced := make([]bool, len(w.sources), w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Manifest {continue}
		dir := path_dir(s.path)
		for suffix in ([]string{"_types.gen.odin", "_adapter.gen.odin"}) {
			name := cat(w.allocator, s.prefix, suffix) or_return
			full, inside := path_join(dir, name, w.allocator) or_return
			if !inside {continue}
			at := find_source(w, full, .Odin)
			if at >= 0 {
				produced[at] = true
				if skipped_source(w, i) && !skipped_source(w, at) && is_formal(w, at) {
					append(&w.skipped, Finding{path = full, reason = w.config.skip[w.skip_at[i]].value}) or_return
				}
			}
		}
		if skipped_source(w, i) {continue}
		part := Part {
			kind   = .Codegen,
			path   = s.path,
			detail = s.model,
			renew  = cat(w.allocator, "raven quint codegen --all ", s.path) or_return,
		}
		needs, findings := extraction_freshness(w, "", s.quint_inputs) or_return
		add_part(w, part, {s.path, s.model}, needs, findings) or_return
	}
	for s, i in w.sources {
		if s.kind == .Odin && w.odin[i].codegen && !produced[i] && !skipped_source(w, i) {
			unresolved(w, s.path, "generated decoder that no raven.model.json produces", .Codegen) or_return
		}
	}
	return nil
}

@(private)
extraction_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	used := make([]bool, len(w.config.extractions), w.allocator) or_return
	for s, i in w.sources {
		if s.kind != .Quint && s.kind != .Lean {continue}
		entry := -1
		for x, j in w.config.extractions {
			if x.path == s.path {entry = j}
		}
		e := scan_extraction(s.text, w.allocator) or_return
		if !e.found {continue}
		if entry >= 0 {used[entry] = true}
		if skipped_source(w, i) {
			if entry >= 0 {problem(w, s.path, "extractions names a skipped file") or_return}
			continue
		}
		source_found := false
		for other in w.sources {
			if other.kind == .Odin && e.source != "" && (path_dir(other.path) == e.source || other.path == e.source) {
				source_found = true
				break
			}
		}
		if !source_found {
			unresolved(w, s.path, cat(w.allocator, "its source is missing: ", e.source) or_return, .Extraction) or_return
			continue
		}
		lean := s.kind == .Lean
		module := ""
		if lean {
			file := scan_lean(s.text, w.allocator) or_return
			module = file.namespace
		} else {
			modules := scan_quint(s.text, w.allocator) or_return
			if len(modules) == 1 {module = modules[0].name}
		}
		if module == "" {
			unresolved(w, s.path, "the extraction has no one module", .Extraction) or_return
			continue
		}
		flags := make([dynamic]string, w.allocator) or_return
		append(&flags, ..e.flags) or_return
		if entry >= 0 {append(&flags, ..w.config.extractions[entry].flags) or_return}
		command := "raven ir extract-lean --all " if lean else "raven ir extract-quint --all "
		part := Part {
			kind   = .Extraction,
			path   = s.path,
			source = e.source,
			module = module,
			flags  = flags[:],
			lean   = lean,
			detail = cat(w.allocator, "from ", e.source) or_return,
			renew  = cat(w.allocator, command, s.path) or_return,
		}
		at := add_part(w, part, {s.path, e.source}, {}) or_return
		vectors := part
		vectors.kind = .Vectors
		vectors.renew = ""
		add_part(w, vectors, {s.path, e.source}, {at}) or_return
	}
	for x, j in w.config.extractions {
		if !used[j] {problem(w, x.path, "extractions names no extraction") or_return}
	}
	return nil
}

@(private)
part_tool :: proc(p: Part) -> Tool {
	#partial switch p.kind {
	case .Extraction:
		return .Worker
	case .Model, .Refute:
		return .Quint
	case .Check:
		switch p.config.engine.name {
		case .Veil: return .Veil
		case .Tlc: return .Tlc
		case .Apalache: return .Apalache
		}
	case .Vectors:
		if !p.lean {return .Quint}
	}
	return .None
}

@(private)
setup_and_tool_parts :: proc(w: ^Work) -> mem.Allocator_Error {
	for s, i in w.sources {
		if s.kind == .Support && !skipped_source(w, i) {
			add_part(w, Part{kind = .Setup, path = "quint-odin"}, {"quint-odin"}, {}) or_return
		}
	}
	need: [Tool]bool
	for p in w.parts {need[part_tool(p)] = true}
	need[.Quint] = need[.Quint] || need[.Veil]
	paths := [Tool]string{.None = "", .Worker = "worker", .Quint = "quint", .Veil = "veil", .Tlc = "tlc", .Apalache = "apalache", .Witnesses = "", .Simulations = ""}
	at: [Tool]int
	for tool in ([]Tool{.Worker, .Quint, .Veil, .Tlc, .Apalache}) {
		if !need[tool] {continue}
		needs: []int
		if tool == .Veil {needs = {at[.Quint]}}
		at[tool] = add_part(w, Part{kind = .Tool, tool = tool, path = paths[tool]}, {}, needs) or_return
	}
	for i in 0 ..< len(w.parts) {
		p := w.parts[i]
		tool := part_tool(p)
		if tool == .None {continue}
		needs := make([]int, len(p.after) + 1, w.allocator) or_return
		copy(needs, p.after)
		needs[len(p.after)] = at[tool]
		w.parts[i].after = needs
	}
	return together_parts(w, at[.Quint])
}

@(private)
Order :: struct {
	kind:  Part_Kind,
	tool:  Tool,
	path:  string,
	local: int,
}

@(private)
order_less :: proc(a, b: Order) -> bool {
	if a.kind != b.kind {return a.kind < b.kind}
	if a.tool != b.tool {return a.tool < b.tool}
	if a.path != b.path {return a.path < b.path}
	return a.local < b.local
}

@(private)
selected_path :: proc(p: Part, selection: []string) -> bool {
	for operand in selection {
		if under(p.path, operand) {return true}
		for input in p.inputs {
			if under(input, operand) {return true}
		}
	}
	return false
}

@(private)
findings_in :: proc(items: []Finding, selection: []string, allocator: mem.Allocator, required: []bool = nil) -> (out: []Finding, err: mem.Allocator_Error) {
	list := make([dynamic]Finding, allocator) or_return
	for f, i in items {
		if len(selection) == 0 || (required != nil && required[i]) {
			append(&list, f) or_return
			continue
		}
		keep := false
		for operand in selection {
			if under(f.path, operand) {
				keep = true
				break
			}
			for input in f.inputs {
				if under(input, operand) {
					keep = true
					break
				}
			}
			if keep {break}
		}
		if keep {append(&list, f) or_return}
	}
	slice.sort_by(list[:], proc(a, b: Finding) -> bool {return a.path < b.path if a.path != b.path else a.reason < b.reason})
	// safety: the result lives in the caller's arena or the command arena and is never deleted alone
	return list[:], nil
}

// Selects, orders and renumbers the parts. An empty selection is everything.
@(private)
finish :: proc(w: ^Work, selection: []string) -> (plan: Plan, err: mem.Allocator_Error) {
	wanted := make([]bool, len(w.parts), w.allocator) or_return
	for p, i in w.parts {
		wanted[i] = len(selection) == 0 || (p.kind != .Tool && selected_path(p, selection))
	}
	// Needs have smaller local indexes except for tools, which are added last; repeat until stable.
	changed := true
	for changed {
		changed = false
		for p, i in w.parts {
			if !wanted[i] {continue}
			for need in p.after {
				if !wanted[need] {
					wanted[need] = true
					changed = true
				}
			}
		}
	}
	order := make([dynamic]Order, w.allocator) or_return
	for p, i in w.parts {
		if wanted[i] {append(&order, Order{p.kind, p.tool, p.path, i}) or_return}
	}
	slice.sort_by(order[:], order_less)
	place := make([]int, len(w.parts), w.allocator) or_return
	for o, i in order {place[o.local] = i}
	parts := make([]Part, len(order), w.allocator) or_return
	for o, i in order {
		p := w.parts[o.local]
		needs := make([]int, len(p.after), w.allocator) or_return
		for need, k in p.after {needs[k] = place[need]}
		slice.sort(needs)
		p.after = needs
		count := 0
		for previous in p.imported {
			if wanted[previous] {count += 1}
		}
		imported := make([]int, count, w.allocator) or_return
		next := 0
		for previous in p.imported {
			if wanted[previous] {
				imported[next] = place[previous]
				next += 1
			}
		}
		p.imported = imported
		parts[i] = p
	}
	plan.parts = parts
	plan.skipped = findings_in(w.skipped[:], selection, w.allocator) or_return
	required := make([]bool, len(w.unresolved), w.allocator) or_return
	for dependency in w.finding_dependencies {
		if wanted[dependency.part] {required[dependency.finding] = true}
	}
	plan.unresolved = findings_in(w.unresolved[:], selection, w.allocator, required) or_return
	return plan, nil
}

// problems are errors of config against sources; when there are any, plan is empty.
// selection is a list of root-relative files or directories; empty or "." is everything.
discover :: proc(sources: []Source, config: Config, selection: []string, allocator: mem.Allocator) -> (plan: Plan, problems: []Finding, err: mem.Allocator_Error) {
	w := Work{sources = sources, config = config, allocator = allocator}
	w.parts = make([dynamic]Part, allocator) or_return
	w.skipped = make([dynamic]Finding, allocator) or_return
	w.unresolved = make([dynamic]Finding, allocator) or_return
	w.finding_dependencies = make([dynamic]Finding_Dependency, allocator) or_return
	w.problems = make([dynamic]Finding, allocator) or_return
	w.models = make([dynamic]Model_Info, allocator) or_return
	w.lean = make([dynamic]Lean_Info, allocator) or_return
	w.replays = make([dynamic]Replay_Info, allocator) or_return
	w.odin = make([]Odin_File, len(sources), allocator) or_return
	w.skip_at = make([]int, len(sources), allocator) or_return
	for s, i in sources {
		if s.kind == .Odin {w.odin[i] = scan_odin(s.text, allocator) or_return}
	}
	apply_skip(&w) or_return
	extraction_parts(&w) or_return
	model_parts(&w) or_return
	lean_parts(&w) or_return
	bindings_parts(&w) or_return
	lean_order_parts(&w) or_return
	codegen_parts(&w) or_return
	replay_directories(&w) or_return
	checked_traces(&w) or_return
	replay_parts(&w) or_return
	setup_and_tool_parts(&w) or_return
	if len(w.problems) > 0 {return {}, w.problems[:], nil}
	plan = finish(&w, selection) or_return
	return plan, nil, nil
}
