package main

// raven.json (design 3.3). Every error is collected; with one, nothing runs.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../formal"
import q "../quint-odin"

CONFIG_FILE :: "raven.json"

@(private = "file")
Reader :: struct {
	errors: [dynamic]string,
}

@(private = "file")
Sort :: enum {
	Any,
	File,
	Directory,
}

@(private = "file")
complain :: proc(r: ^Reader, where_at, message: string) {
	append(&r.errors, fmt.aprintf("%s: %s", where_at, message))
}

@(private = "file")
object_of :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> q.Json_Object {
	object, ok := value.(q.Json_Object)
	if !ok {complain(r, where_at, "expected an object")}
	return object
}

@(private = "file")
string_of :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> string {
	text, ok := value.(string)
	if !ok || text == "" {
		complain(r, where_at, "expected a non-empty string")
		return ""
	}
	return text
}

@(private = "file")
strings_of :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> []string {
	array, ok := value.(q.Json_Array)
	if !ok {
		complain(r, where_at, "expected an array of strings")
		return nil
	}
	out := make([dynamic]string)
	for item in array {
		text, is_string := item.(string)
		if !is_string {
			complain(r, where_at, "expected an array of strings")
			return nil
		}
		append(&out, text)
	}
	return out[:]
}

@(private = "file")
positive_of :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> int {
	text, ok := value.(q.Json_Int)
	if ok {
		if n, parsed := strconv.parse_int(string(text), 10); parsed && n > 0 {return n}
	}
	complain(r, where_at, "expected a positive integer")
	return 0
}

@(private = "file")
combinations_of :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> u64 {
	if number, ok := value.(q.Json_Int); ok {
		text := string(number)
		if len(text) > 0 && text[0] >= '1' && text[0] <= '9' {
			// JSON has validated the digits. No analyzed product exceeds max(u64).
			if len(text) > 20 || (len(text) == 20 && text > "18446744073709551615") {return max(u64)}
			if limit, parsed := strconv.parse_u64(text, 10); parsed {return limit}
		}
	}
	complain(r, where_at, "expected a positive integer")
	return 0
}

@(private = "file")
rate_of :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> Maybe(int) {
	if text, ok := value.(q.Json_Int); ok {
		if n, parsed := strconv.parse_int(string(text), 10); parsed && n >= 0 && n < formal.RATE_FLOOR {
			return n
		}
	}
	complain(r, where_at, "expected an integer from 0 to 19")
	return nil
}

// A path below the root that names something of the right sort.
@(private = "file")
path_of :: proc(r: ^Reader, where_at, path: string, sort: Sort) -> string {
	if path == "" || is_absolute(path) {
		complain(r, where_at, fmt.aprintf("not a path below the root: %q", path))
		return ""
	}
	pieces := make([dynamic]string)
	rest := path
	for {
		piece, more := strings.split_iterator(&rest, "/")
		if !more {break}
		switch piece {
		case "", ".":
		case "..":
			complain(r, where_at, fmt.aprintf("not a path below the root: %q", path))
			return ""
		case:
			append(&pieces, piece)
		}
	}
	if len(pieces) == 0 {
		complain(r, where_at, fmt.aprintf("not a path below the root: %q", path))
		return ""
	}
	clean := strings.join(pieces[:], "/")
	right := false
	switch sort {
	case .Any:
		right = os.exists(clean)
	case .File:
		right = os.is_file(clean)
	case .Directory:
		right = os.is_directory(clean)
	}
	if !right {
		complain(r, where_at, fmt.aprintf("no such %s: %s", "file or directory" if sort == .Any else "file" if sort == .File else "directory", clean))
		return ""
	}
	return clean
}

@(private = "file")
property_names :: proc(r: ^Reader, at: string, value: q.Json_Value) -> []string {
	names := strings_of(r, at, value)
	if len(names) == 0 {complain(r, at, "expected a non-empty list of invariant names")}
	for name, i in names {
		if !formal.quint_name(name) {
			complain(r, at, fmt.aprintf("%q is not an invariant name; verify and refute take names such as [\"safe\"]", name))
		}
		if slice.contains(names[:i], name) {complain(r, at, fmt.aprintf("duplicate invariant %q", name))}
	}
	return names
}

@(private = "file")
model_engine :: proc(r: ^Reader, at: string, value: q.Json_Value) -> formal.Engine_Config {
	engine := formal.Engine_Config{set = true}
	named, max_given := false, false
	for member in object_of(r, at, value) {
		key := fmt.aprintf("%s.%s", at, member.key)
		switch member.key {
		case "name":
			engine.name, named = formal.parse_engine(string_of(r, key, member.value))
		case "reason":
			engine.reason = string_of(r, key, member.value)
		case "max_steps":
			max_given = true
			engine.max_steps = positive_of(r, key, member.value)
		case:
			complain(r, key, "unknown engine key")
		}
	}
	if !named {complain(r, at, "engine.name must be veil, tlc or apalache")}
	if strings.trim_space(engine.reason) == "" {complain(r, at, "engine.reason must be non-empty")}
	if named && engine.name == .Apalache && !max_given {complain(r, at, "apalache requires engine.max_steps")}
	if named && engine.name != .Apalache && max_given {complain(r, at, "engine.max_steps requires apalache")}
	return engine
}

@(private = "file")
model_config :: proc(r: ^Reader, where_at: string, value: q.Json_Value) -> formal.Model_Config {
	c: formal.Model_Config
	for m in object_of(r, where_at, value) {
		at := fmt.aprintf("%s.%s", where_at, m.key)
		switch m.key {
		case "main":
			c.main = string_of(r, at, m.value)
		case "init":
			c.init = string_of(r, at, m.value)
		case "step":
			c.step = string_of(r, at, m.value)
		case "invariant":
			c.invariant = string_of(r, at, m.value)
		case "runs":
			c.runs = string_of(r, at, m.value)
		case "samples":
			c.samples = positive_of(r, at, m.value)
		case "traces":
			c.traces = positive_of(r, at, m.value)
		case "steps":
			c.steps = positive_of(r, at, m.value)
		case "seed":
			c.seed = positive_of(r, at, m.value)
		case "verify":
			c.verify = property_names(r, at, m.value)
		case "refute":
			c.refute = property_names(r, at, m.value)
		case "engine":
			c.engine = model_engine(r, at, m.value)
		case:
			complain(r, where_at, fmt.aprintf("unknown key %q", m.key))
		}
	}
	for name in c.refute {
		if slice.contains(c.verify, name) {complain(r, where_at, fmt.aprintf("%q is in both verify and refute", name))}
	}
	if c.engine.set && len(c.verify) == 0 {complain(r, where_at, "engine requires verify")}
	for pair in ([][2]string{{"main", c.main}, {"init", c.init}, {"step", c.step}, {"invariant", c.invariant}}) {
		if pair[1] != "" && !formal.quint_name(pair[1]) {complain(r, where_at, fmt.aprintf("%s requires a name", pair[0]))}
	}
	return c
}

// An object that holds exactly the one named key.
@(private = "file")
single_key :: proc(r: ^Reader, where_at, key: string, value: q.Json_Value) -> (inner: q.Json_Value, found: bool) {
	for m in object_of(r, where_at, value) {
		if m.key == key {
			inner, found = m.value, true
		} else {
			complain(r, where_at, fmt.aprintf("unknown key %q", m.key))
		}
	}
	if !found {complain(r, where_at, fmt.aprintf("missing key %q", key))}
	return
}

@(private = "file")
time_config :: proc(r: ^Reader, value: q.Json_Value) -> formal.Budget {
	budget := formal.Budget{enforced = true}
	variants: q.Json_Object
	for member in object_of(r, "time", value) {
		switch member.key {
		case "limit":
			budget.limit = positive_of(r, "time.limit", member.value)
			if budget.limit > 300 {complain(r, "time.limit", "expected an integer from 1 to 300")}
		case "combinations":
			budget.combinations = combinations_of(r, "time.combinations", member.value)
		case "parts":
			variants = object_of(r, "time.parts", member.value)
		case:
			complain(r, "time", fmt.aprintf("unknown key %q", member.key))
		}
	}
	parts, err := make([]formal.Part_Budget, len(variants))
	if err != nil {
		complain(r, "time.parts", "out of memory")
		return budget
	}
	for variant, i in variants {
		at := fmt.aprintf("time.parts.%s", variant.key)
		entry := formal.Part_Budget{label = variant.key}
		for member in object_of(r, at, variant.value) {
			switch member.key {
			case "limit":
				entry.limit = positive_of(r, fmt.aprintf("%s.limit", at), member.value)
			case "stop":
				entry.stop = positive_of(r, fmt.aprintf("%s.stop", at), member.value)
			case "combinations":
				entry.combinations = combinations_of(r, fmt.aprintf("%s.combinations", at), member.value)
			case "rate":
				entry.rate = rate_of(r, fmt.aprintf("%s.rate", at), member.value)
			case "reason":
				entry.reason = string_of(r, fmt.aprintf("%s.reason", at), member.value)
			case:
				complain(r, at, fmt.aprintf("unknown key %q", member.key))
			}
		}
		if entry.limit != 0 && (entry.limit <= formal.budget_limit(budget) || i64(entry.limit) > max(i64) / 1000) {
			complain(r, at, "limit must be above the project limit and fit in milliseconds")
		}
		if (entry.stop != 0 || entry.rate != nil || entry.combinations != 0) && !strings.has_prefix(entry.label, "model ") {
			complain(r, at, "stop, rate and combinations require a model label")
		}
		if entry.stop != 0 && (entry.stop < max(formal.budget_limit(budget), entry.limit) || entry.stop > formal.MAX_MODEL_STOP) {
			complain(r, at, "stop must be at least the effective limit and fit in wall milliseconds")
		}
		if entry.limit == 0 && entry.stop == 0 && entry.rate == nil && entry.combinations == 0 {
			complain(r, at, "needs at least one of limit, stop, rate or combinations")
		}
		if strings.trim_space(entry.reason) == "" {complain(r, at, "needs a non-blank reason")}
		parts[i] = entry
	}
	budget.parts = parts
	return budget
}

// found is false without a raven.json; code is 2 after reported errors.
read_verify_config :: proc() -> (config: formal.Config, found: bool, code: int) {
	if !path_lexists(CONFIG_FILE) {return {}, false, 0}
	if !os.is_file(CONFIG_FILE) {
		return {}, false, fail(EXIT_USAGE, "%s is not a regular file", CONFIG_FILE)
	}
	data, read_err := os.read_entire_file(CONFIG_FILE, context.allocator)
	if read_err != nil {return {}, false, fail(EXIT_USAGE, "cannot read %s: %v", CONFIG_FILE, read_err)}
	value, json_err := q.json_parse(data, context.allocator)
	if fault, failed := json_err.?; failed {
		return {}, false, fail(EXIT_USAGE, "%s: %s at byte %d", CONFIG_FILE, fault.detail, fault.offset)
	}
	r := Reader{errors = make([dynamic]string)}
	models := make([dynamic]formal.Model_Entry)
	replays := make([dynamic]formal.Replay_Config)
	traces := make([dynamic]formal.Path_Pair)
	lean_roots := make([dynamic]formal.Path_Pair)
	bindings := make([dynamic]formal.Path_Pair)
	skips := make([dynamic]formal.Path_Pair)
	extractions := make([dynamic]formal.Flag_Config)
	version := false
	for member in object_of(&r, "top level", value) {
		key := member.key
		switch key {
		case "version":
			version = true
			n, ok := member.value.(q.Json_Int)
			if !ok || string(n) != "1" {complain(&r, key, "only version 1 is known")}
		case "tests":
			config.tests = tests_config(&r, member.value)
		case "outside":
			config.outside = outside_config(&r, member.value)
		case "time":
			config.time = time_config(&r, member.value)
		case "odin_flags":
			config.odin_flags = strings_of(&r, key, member.value)
		case "models":
			for entry in object_of(&r, key, member.value) {
				at := fmt.aprintf("models.%s", entry.key)
				path := path_of(&r, at, entry.key, .File)
				configs := make([dynamic]formal.Model_Config)
				if array, is_array := entry.value.(q.Json_Array); is_array {
					for item in array {append(&configs, model_config(&r, at, item))}
					if len(array) == 0 {complain(&r, at, "expected at least one configuration")}
				} else {
					append(&configs, model_config(&r, at, entry.value))
				}
				append(&models, formal.Model_Entry{path, configs[:]})
			}
		case "replays":
			for entry in object_of(&r, key, member.value) {
				at := fmt.aprintf("replays.%s", entry.key)
				replay := formal.Replay_Config{path = path_of(&r, at, entry.key, .Directory)}
				for m in object_of(&r, at, entry.value) {
					switch m.key {
					case "models":
						names := strings_of(&r, at, m.value)
						paths := make([dynamic]string)
						for name in names {append(&paths, path_of(&r, at, name, .File))}
						replay.models = paths[:]
					case "flags":
						replay.flags = strings_of(&r, at, m.value)
					case "inputs":
						at_inputs := fmt.aprintf("%s.inputs", at)
						names := strings_of(&r, at_inputs, m.value)
						paths := make([]string, len(names))
						for name, i in names {paths[i] = path_of(&r, at_inputs, name, .Any)}
						replay.inputs_declared = true
						replay.runtime = paths
					case:
						complain(&r, at, fmt.aprintf("unknown key %q", m.key))
					}
				}
				append(&replays, replay)
			}
		case "traces":
			for entry in object_of(&r, key, member.value) {
				at := fmt.aprintf("traces.%s", entry.key)
				target := string_of(&r, at, entry.value)
				pair := formal.Path_Pair{path_of(&r, at, entry.key, .Any), path_of(&r, at, target, .Directory) if target != "" else ""}
				append(&traces, pair)
			}
		case "lean", "bindings":
			inner := "root" if key == "lean" else "lean"
			for entry in object_of(&r, key, member.value) {
				at := fmt.aprintf("%s.%s", key, entry.key)
				path := path_of(&r, at, entry.key, .File)
				target := ""
				if v, ok := single_key(&r, at, inner, entry.value); ok {
					text := string_of(&r, at, v)
					if text == "." && key == "lean" {
						target = "."
					} else if text != "" {
						target = path_of(&r, at, text, .Directory if key == "lean" else .File)
					}
				}
				append(&lean_roots if key == "lean" else &bindings, formal.Path_Pair{path, target})
			}
		case "extractions":
			for entry in object_of(&r, key, member.value) {
				at := fmt.aprintf("extractions.%s", entry.key)
				flags: []string
				path := path_of(&r, at, entry.key, .File)
				if v, ok := single_key(&r, at, "flags", entry.value); ok {flags = strings_of(&r, at, v)}
				append(&extractions, formal.Flag_Config{path, flags})
			}
		case "skip":
			for entry in object_of(&r, key, member.value) {
				at := fmt.aprintf("skip.%s", entry.key)
				reason, is_string := entry.value.(string)
				if !is_string || strings.trim_space(reason) == "" {complain(&r, at, "needs a non-empty reason")}
				append(&skips, formal.Path_Pair{path_of(&r, at, entry.key, .Any), reason})
			}
		case:
			complain(&r, "top level", fmt.aprintf("unknown key %q", key))
		}
	}
	if !version {complain(&r, "version", "missing")}
	if len(r.errors) > 0 {
		for message in r.errors {fail(EXIT_USAGE, "%s: %s", CONFIG_FILE, message)}
		return {}, true, EXIT_USAGE
	}
	config.models, config.replays, config.traces = models[:], replays[:], traces[:]
	config.lean_roots, config.bindings = lean_roots[:], bindings[:]
	config.skip, config.extractions = skips[:], extractions[:]
	return config, true, 0
}

// lifetime: the command owns r and the parsed JSON through discovery.
@(private = "file")
tests_config :: proc(r: ^Reader, value: q.Json_Value) -> formal.Tests_Config {
	tests := formal.Tests_Config{set = true}
	roots := make([dynamic]string)
	programs := make([dynamic]formal.Test_Program)
	apart := make([dynamic]formal.Path_Pair)
	for member in object_of(r, "tests", value) {
		switch member.key {
		case "roots":
			for name in strings_of(r, "tests.roots", member.value) {
				root := "." if name == "." else path_of(r, "tests.roots", name, .Directory)
				if _, err := append(&roots, root); err != nil {out_of_memory()}
			}
		case "programs":
			for entry in object_of(r, "tests.programs", member.value) {
				at := fmt.aprintf("tests.programs.%s", entry.key)
				program := formal.Test_Program{name = entry.key}
				if entry.key == "" || strings.has_prefix(entry.key, "-") {complain(r, at, "expected a program name")}
				for option in object_of(r, at, entry.value) {
					switch option.key {
					case "flags":
						program.flags = strings_of(r, at, option.value)
						for flag in program.flags {
							if !formal.test_program_flag_allowed(flag) || strings.has_prefix(flag, "-collection:raven_tests=") {
								complain(r, at, fmt.aprintf("unsupported program flag %q", flag))
							}
						}
					case "main":
						name := string_of(r, at, option.value)
						program.main = "." if name == "." else path_of(r, at, name, .Directory)
					case:
						complain(r, at, fmt.aprintf("unknown key %q", option.key))
					}
				}
				if _, err := append(&programs, program); err != nil {out_of_memory()}
			}
		case "apart":
			for entry in object_of(r, "tests.apart", member.value) {
				at := fmt.aprintf("tests.apart.%s", entry.key)
				reason := string_of(r, at, entry.value)
				if strings.trim_space(reason) == "" {complain(r, at, "needs a non-blank reason")}
				path := "." if entry.key == "." else path_of(r, at, entry.key, .Directory)
				if _, err := append(&apart, formal.Path_Pair{path, reason}); err != nil {out_of_memory()}
			}
		case:
			complain(r, "tests", fmt.aprintf("unknown key %q", member.key))
		}
	}
	if len(roots) == 0 {complain(r, "tests.roots", "expected at least one root")}
	if len(programs) == 0 {complain(r, "tests.programs", "expected at least one program")}
	tests.roots, tests.programs, tests.apart = roots[:], programs[:], apart[:]
	return tests
}

// lifetime: the command owns r and the parsed JSON through inventory.
@(private = "file")
outside_config :: proc(r: ^Reader, value: q.Json_Value) -> formal.Outside_Config {
	config: formal.Outside_Config
	places := make([dynamic]formal.Declared_Place)
	for member in object_of(r, "outside", value) {
		switch member.key {
		case "starters":
			config.starters = strings_of(r, "outside.starters", member.value)
			for &name in config.starters {
				name = strings.trim_prefix(name, "./")
				if name == "" {complain(r, "outside.starters", "expected non-empty starters")}
			}
		case "places":
			for entry in object_of(r, "outside.places", member.value) {
				at := fmt.aprintf("outside.places.%s", entry.key)
				place := formal.Declared_Place{key = entry.key}
				// A deleted file is a stale declaration, so do not require its existence.
				if entry.key == "" {complain(r, at, "expected a place key")}
				for field in object_of(r, at, entry.value) {
					switch field.key {
					case "count": place.count = positive_of(r, at, field.value)
					case "why": place.why = string_of(r, at, field.value)
					case "reason":
						switch string_of(r, at, field.value) {
						case "tamper": place.reason = .Tamper
						case "coverage": place.reason = .Coverage
						case "control": place.reason = .Control
						case "release": place.reason = .Release
						}
					case: complain(r, at, fmt.aprintf("unknown key %q", field.key))
					}
				}
				if place.count == 0 {complain(r, at, "needs a positive count")}
				if place.reason == .Invalid {complain(r, at, "reason must be tamper, coverage, control, or release")}
				if strings.trim_space(place.why) == "" {complain(r, at, "needs a non-blank why")}
				if _, err := append(&places, place); err != nil {out_of_memory()}
			}
		case: complain(r, "outside", fmt.aprintf("unknown key %q", member.key))
		}
	}
	config.places = places[:]
	return config
}

// The test entry point can still use its local program during a partial configuration edit.
read_tests_config :: proc() -> (tests: formal.Tests_Config, problem: string) {
	if !path_lexists(CONFIG_FILE) {return}
	if !os.is_file(CONFIG_FILE) {return {}, "raven.json is not a regular file"}
	data, read_err := os.read_entire_file(CONFIG_FILE, context.allocator)
	if read_err != nil {return {}, fmt.aprintf("cannot read %s: %v", CONFIG_FILE, read_err)}
	value, json_err := q.json_parse(data, context.allocator)
	if fault, failed := json_err.?; failed {return {}, fmt.aprintf("%s: %s at byte %d", CONFIG_FILE, fault.detail, fault.offset)}
	r := Reader{errors = make([dynamic]string)}
	for member in object_of(&r, "top level", value) {
		if member.key == "tests" {tests = tests_config(&r, member.value)}
	}
	if len(r.errors) > 0 {return tests, strings.join(r.errors[:], "\n")}
	return
}
