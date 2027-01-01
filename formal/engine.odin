package formal

import "core:fmt"
import "core:strconv"
import "core:strings"

Engine :: enum {Veil, Tlc, Apalache}
Engine_Path :: enum {Information, As_Given, Automatic}

Request :: struct {
	spec, main, init, step: string,
	invariants: []string,
	witnessed: string,
	simulation: Refute_Simulation,
}

Refute_Simulation :: struct {
	seed, samples, steps: string,
}

Choice :: struct {
	path: Engine_Path,
	engine: Engine,
	line: string,
	request: Request,
}

engine_name :: proc(engine: Engine) -> string {
	switch engine {
	case .Veil: return "veil"
	case .Tlc: return "tlc"
	case .Apalache: return "apalache"
	}
	return ""
}

parse_engine :: proc(name: string) -> (Engine, bool) {
	switch name {
	case "veil": return .Veil, true
	case "tlc": return .Tlc, true
	case "apalache": return .Apalache, true
	}
	return .Veil, false
}

quint_identifier :: proc(name: string) -> bool {
	if len(name) == 0 {return false}
	for b, i in transmute([]byte)name {
		if (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || b == '_' {continue}
		if i > 0 && b >= '0' && b <= '9' {continue}
		return false
	}
	return true
}

quint_name :: proc(name: string) -> bool {
	rest := name
	for {
		i := strings.index(rest, "::")
		part := rest if i < 0 else rest[:i]
		if !quint_identifier(part) || part == "true" || part == "false" {return false}
		if i < 0 {return true}
		rest = rest[i+2:]
	}
}

information_args :: proc(args: []string) -> bool {
	return len(args) == 0 || (len(args) == 1 &&
		(args[0] == "help" || args[0] == "--help" || args[0] == "--version"))
}

@(private)
option_parts :: proc(arg: string) -> (key, value: string, attached: bool) {
	at := strings.index_byte(arg, '=')
	if at < 0 {return arg, "", false}
	return arg[:at], arg[at+1:], true
}

// Chooses without reading the model, the environment or installation state.
choose :: proc(args: []string) -> (choice: Choice, problem: string) {
	if information_args(args) {return {path = .Information}, ""}
	explicit := false
	for arg, i in args {
		if arg == "--" {break}
		key, value, attached := option_parts(arg)
		if key != "--backend" {continue}
		if explicit {return {}, "--backend may only be given once"}
		explicit = true
		if !attached && i+1 < len(args) {value = args[i+1]}
		engine, ok := parse_engine(value)
		if !ok {return {}, "--backend requires veil, tlc or apalache"}
		choice.path, choice.engine = .As_Given, engine
	}
	if explicit {
		choice.line = fmt.aprintf(
			"raven: engine %s (--backend): options go to Quint as given%s; not checked by Raven: that every operator has a value",
			engine_name(choice.engine), "" if choice.engine == .Veil else ", needs Java")
		return
	}

	steps: int
	choice.request, steps, problem = parse_request(args, false)
	if problem != "" {return}
	if steps > 0 {
		choice.path, choice.engine = .As_Given, .Apalache
		choice.line = fmt.aprintf("raven: engine apalache (--max-steps): only %d steps, needs Java; not checked by Raven: that every operator has a value. Without --max-steps Veil checks every reachable state", steps)
	} else {
		choice.path, choice.engine = .Automatic, .Veil
		choice.line = "raven: engine veil (default): checks every reachable state"
	}
	return
}

refute_request :: proc(args: []string) -> (Request, string) {
	if len(args) < 2 || !strings.has_suffix(args[0], ".qnt") || !quint_name(args[1]) {
		return {}, "usage: raven quint refute SPEC NAME [NAME ...] [--main M] [--init A] [--step A] [--seed N] [--sim-samples N] [--sim-steps N]"
	}
	request, _, problem := parse_request(args, true)
	return request, problem
}

@(private)
parse_request :: proc(args: []string, refute: bool) -> (request: Request, bound: int, problem: string) {
	names := make([dynamic]string)
	start := 0
	if refute {
		request.spec = args[0]
		start = 1
		for start < len(args) && !strings.has_prefix(args[start], "-") {
			if _, err := append(&names, args[start]); err != nil {return {}, 0, "cannot allocate invariant names"}
			start += 1
		}
	}
	for i := start; i < len(args); i += 1 {
		arg := args[i]
		if !strings.has_prefix(arg, "-") {
			if request.spec != "" || !strings.has_suffix(arg, ".qnt") {
				return {}, 0, "expected exactly one specification ending in .qnt"
			}
			request.spec = arg
			continue
		}
		key, value, attached := option_parts(arg)
		simulation_option := key == "--seed" || key == "--sim-samples" || key == "--sim-steps"
		witness_option := key == "--witnessed"
		verification_option := key == "--invariant" || key == "--invariants" || key == "--max-steps"
		if key != "--main" && key != "--init" && key != "--step" &&
		   !(simulation_option || witness_option if refute else verification_option) {
			return {}, 0, fmt.aprintf("%s is not accepted by refute", key) if refute else
				fmt.aprintf("%s needs an explicit engine: add --backend veil, tlc or apalache", key)
		}
		if !attached {
			if i+1 == len(args) || strings.has_prefix(args[i+1], "-") {
				return {}, 0, fmt.aprintf("%s requires a value", key)
			}
			i += 1
			value = args[i]
		}
		target: ^string
		switch key {
		case "--main": target = &request.main
		case "--init": target = &request.init
		case "--step": target = &request.step
		case "--witnessed": target = &request.witnessed
		case "--seed": target = &request.simulation.seed
		case "--sim-samples": target = &request.simulation.samples
		case "--sim-steps": target = &request.simulation.steps
		case "--max-steps":
			n, ok := strconv.parse_int(value, 10)
			if !ok || n <= 0 || fmt.aprint(n) != value {
				return {}, 0, "--max-steps requires a positive integer"
			}
			if bound > 0 {return {}, 0, "--max-steps may only be given once"}
			bound = n
		case "--invariant":
			append(&names, ..strings.split(value, ","))
		case "--invariants":
			append(&names, value)
			for i+1 < len(args) && !strings.has_prefix(args[i+1], "-") {
				i += 1
				append(&names, args[i])
			}
		}
		if target != nil {
			if target^ != "" {return {}, 0, fmt.aprintf("%s may only be given once", key)}
			if simulation_option {
				n, ok := strconv.parse_u64(value, 10)
				if key == "--seed" {
					if !ok || fmt.aprint(n) != value {return {}, 0, "--seed requires an unsigned 64-bit decimal integer"}
				} else {
					// Quint parses counts as JavaScript numbers and the seed as a string.
					if !ok || n == 0 || n > (1<<53)-1 || fmt.aprint(n) != value {
						return {}, 0, fmt.aprintf("%s requires a positive decimal integer up to 9007199254740991", key)
					}
				}
			} else if witness_option {
				if value == "" || strings.contains(value, "\x00") {return {}, 0, "--witnessed requires an output file"}
			} else if !quint_name(value) {
				return {}, 0, fmt.aprintf("%s requires a name: define it in the model", key)
			}
			target^ = value
		}
	}
	if request.spec == "" {return {}, 0, "expected exactly one specification ending in .qnt"}
	if bound == 0 && len(names) == 0 {return {}, 0, "name what must hold: --invariant NAME"}
	seen := make(map[string]bool)
	for name in names {
		if !quint_name(name) {return {}, 0, fmt.aprintf("expected an invariant name, got %q: define it in the model", name)}
		if seen[name] {return {}, 0, fmt.aprintf("invariant %s was given twice", name)}
		seen[name] = true
	}
	request.invariants = names[:]
	if refute {
		if request.simulation.seed == "" {request.simulation.seed = "42"}
		if request.simulation.samples == "" {request.simulation.samples = "20000"}
		if request.simulation.steps == "" {request.simulation.steps = "60"}
	}
	return
}
