package formal

import "core:mem"
import "core:slice"
import "core:strings"
import "core:text/regex"

Witness :: struct {name, run: string}
Requirement :: struct {
	path: string,
	proof: bool,
	theorems, samples, steps, traces: int,
	seeds: []int,
	names: Model_Config,
	runs, verify, refute: []string,
	witnesses: []Witness,
	replay: string,
}

require_simulation :: proc(need: Requirement) -> bool {
	return need.samples > 0 || need.steps > 0 || need.traces > 0 || len(need.seeds) > 0 ||
	       need.names.init != "" || need.names.step != "" || need.names.invariant != ""
}

// The indexes live in the caller's arena. A supplied mask limits selection to parts with passes.
covered :: proc(plan: Plan, text: string, need: Requirement, allocator: mem.Allocator, eligible: []bool = nil) -> (parts: []int, problem: string, err: mem.Allocator_Error) {
	result := make([dynamic]int, allocator) or_return
	if need.proof {
		ts := tokens(text, .Lean, allocator) or_return
		defer delete(ts)
		count := 0
		for t in ts {if is_word(t, "theorem") || is_word(t, "lemma") {count += 1}}
		for part, i in plan.parts {
			if part.kind == .Proof && part.path == need.path && count >= max(1, need.theorems) && cover_eligible(eligible, i) {
				append(&result, i) or_return
				return result[:], "", nil // safety: the caller's arena owns the result storage; the returned slice borrows it.
			}
		}
		return nil, "wanted a proof with the requested theorem count", nil
	}
	simulation := require_simulation(need)
	default_seeds := [1]int{DEFAULT_SEED}
	seeds := need.seeds if len(need.seeds) > 0 else default_seeds[:]
	only_typechecks := false
	for seed in seeds {
		matched := false
		for part, i in plan.parts {
			if part.kind != .Model || part.path != need.path || !cover_eligible(eligible, i) {continue}
			if need.names.main != "" && need.names.main != part.module {continue}
			if simulation && !part.simulate {only_typechecks = true; continue}
			if simulation && !cover_simulation(part, need, seed) {continue}
			if !(cover_runs(part, text, need, allocator) or_return) {continue}
			candidate := make([dynamic]int, allocator) or_return
			defer delete(candidate)
			append(&candidate, i) or_return
			if !(cover_checks(plan, part, need, eligible, &candidate) or_return) {continue}
			if need.replay != "" {
				replay_index := -1
				for replay, j in plan.parts {
					if replay.kind == .Replay && replay.path == need.replay && slice.contains(replay.after, i) && cover_eligible(eligible, j) {
						replay_index = j
						break
					}
				}
				if replay_index < 0 {continue}
				append(&candidate, replay_index) or_return
			}
			for j in candidate {if !slice.contains(result[:], j) {append(&result, j) or_return}}
			matched = true
			break
		}
		if !matched {
			if only_typechecks {return nil, "wanted a simulation, Raven only typechecks this model or no simulation meets the requirement", nil}
			return nil, "wanted all requested coverage in one configuration per seed; raven.json has no matching configuration (run patterns must use letters, digits and _^$|().*)", nil
		}
	}
	return result[:], "", nil // safety: the caller's arena owns the result storage; the returned slice borrows it.
}

@(private)
cover_eligible :: proc(eligible: []bool, i: int) -> bool {
	return eligible == nil || eligible[i]
}

@(private)
cover_simulation :: proc(part: Part, need: Requirement, seed: int) -> bool {
	want := complete(need.names)
	actual := part.config
	actual_seed := DEFAULT_SEED if actual.seed == 0 else actual.seed
	wanted_seed := DEFAULT_SEED if seed == 0 else seed
	return actual.samples >= need.samples && actual.steps >= need.steps && actual_seed == wanted_seed &&
	       actual.init == want.init && actual.step == want.step && actual.invariant == want.invariant &&
	       (need.traces == 0 || (part.traces && actual.traces >= need.traces && actual.samples >= need.traces))
}

@(private)
cover_checks :: proc(plan: Plan, model: Part, need: Requirement, eligible: []bool, parts: ^[dynamic]int) -> (ok: bool, err: mem.Allocator_Error) {
	for kind in ([2]Part_Kind{.Check, .Refute}) {
		names := need.verify if kind == .Check else need.refute
		for name in names {
			found := false
			for part, i in plan.parts {
				if part.kind != kind || part.path != model.path || part.module != model.module ||
				   !cover_config(part.config, model.config) || !cover_eligible(eligible, i) {continue}
				if (kind == .Check && slice.contains(part.config.verify, name)) || (kind == .Refute && part.property == name) {
					append(parts, i) or_return
					found = true
					break
				}
			}
			if !found {return false, nil}
		}
	}
	return true, nil
}

@(private)
cover_config :: proc(a, b: Model_Config) -> bool {
	return a.main == b.main && a.init == b.init && a.step == b.step && a.invariant == b.invariant &&
	       a.runs == b.runs && a.samples == b.samples && a.steps == b.steps && a.seed == b.seed &&
	       a.engine == b.engine && slice.equal(a.verify, b.verify) && slice.equal(a.refute, b.refute)
}

@(private)
cover_runs :: proc(part: Part, text: string, need: Requirement, allocator: mem.Allocator) -> (ok: bool, err: mem.Allocator_Error) {
	if len(need.runs) == 0 && len(need.witnesses) == 0 {return true, nil}
	pattern: regex.Regular_Expression
	if part.config.runs != "" {
		for b in transmute([]byte)part.config.runs {
			if !word_byte(b, .Quint) && strings.index_byte("^$|().*", b) < 0 {return false, nil}
		}
		re, re_err := regex.create(part.config.runs, permanent_allocator = allocator, temporary_allocator = allocator)
		if re_err != nil {return false, nil}
		pattern = re
	}
	defer if part.config.runs != "" {regex.destroy(pattern, allocator)}
	for run in need.runs {
		if !cover_run(part, pattern, run, allocator) {return false, nil}
	}
	for witness in need.witnesses {
		if !cover_run(part, pattern, witness.run, allocator) {return false, nil}
		if !(asserts(text, part.module, witness.run, witness.name, allocator) or_return) {return false, nil}
	}
	return true, nil
}

@(private)
cover_run :: proc(part: Part, pattern: regex.Regular_Expression, run: string, allocator: mem.Allocator) -> bool {
	if !slice.contains(part.runs, run) {return false}
	if part.config.runs == "" {return true}
	capture, matched := regex.match(pattern, run, permanent_allocator = allocator, temporary_allocator = allocator)
	regex.destroy(capture, allocator)
	return matched
}

@(private)
witness_open :: proc(t: Token) -> bool {return !t.quote && (t.text == "(" || t.text == "[" || t.text == "{")}
@(private)
witness_close :: proc(t: Token) -> bool {return !t.quote && (t.text == ")" || t.text == "]" || t.text == "}")}

@(private)
witness_end :: proc(ts: []Token, start: int) -> int {
	depth := 0
	for t, i in ts[start:] {
		if witness_open(t) {depth += 1}
		if witness_close(t) {
			depth -= 1
			if depth == 0 {return start+i}
		}
	}
	return -1
}

@(private)
witness_decl :: proc(t: Token) -> bool {
	if t.quote {return false}
	switch t.text {
	case "run", "action", "def", "val", "pure", "type", "var", "import", "export",
	     "const", "assume", "temporal", "nondet", "module": return true
	}
	return false
}

@(private)
witness_body :: proc(ts: []Token, kind, name: string) -> []Token {
	for i := 0; i+1 < len(ts); i += 1 {
		if witness_open(ts[i]) {
			i = witness_end(ts, i)
			if i < 0 {return nil}
			continue
		}
		if !is_word(ts[i], kind) || !is_word(ts[i+1], name) {continue}
		for j := i+2; j < len(ts); j += 1 {
			if witness_open(ts[j]) {
				j = witness_end(ts, j)
				if j < 0 {return nil}
				continue
			}
			if witness_decl(ts[j]) && !is_word(ts[j-1], ".") {return ts[i+2:j]}
		}
		return ts[i+2:]
	}
	return nil
}

@(private)
witness_words :: proc(ts: []Token, words: []string) -> bool {
	if len(ts) != len(words) {return false}
	for t, i in ts {if !is_word(t, words[i]) {return false}}
	return true
}

@(private)
witness_alias :: proc(body: []Token) -> []Token {
	ts := body
	if len(ts) >= 2 && witness_words(ts[:2], {":", "bool"}) {ts = ts[2:]}
	if len(ts) < 5 || !witness_words(ts[:3], {"=", "not", "("}) || witness_end(ts, 2) != len(ts)-1 {return nil}
	alias := ts[3:len(ts)-1]
	if len(alias)%2 == 0 {return nil}
	for t, i in alias {
		if i%2 == 0 {
			if t.quote || !test_identifier(t.text) {return nil}
		} else if !is_word(t, ".") {return nil}
	}
	return alias
}

@(private)
witness_term :: proc(ts, alias: []Token, witness: string) -> bool {
	if witness_words(ts, {"not", "(", witness, ")"}) {return true}
	if len(alias) == 0 || len(ts) != len(alias) {return false}
	for t, i in ts {if !is_word(t, alias[i].text) {return false}}
	return true
}

@(private)
witness_expect :: proc(ts, alias: []Token, witness: string) -> bool {
	matched := false
	start := 0
	for i := 0; i < len(ts); i += 1 {
		t := ts[i]
		if witness_open(t) {
			i = witness_end(ts, i)
			if i < 0 {return false}
			continue
		}
		if t.quote {continue}
		switch t.text {
		case "or", "implies", "iff", "if", "else", ",", "val", "def", "nondet": return false
		case "=": if i+1 < len(ts) && is_word(ts[i+1], ">") {return false}
		case "and":
			matched = matched || witness_term(ts[start:i], alias, witness)
			start = i+1
		}
	}
	return matched || witness_term(ts[start:], alias, witness)
}

asserts :: proc(text, module, run, witness: string, allocator: mem.Allocator) -> (ok: bool, err: mem.Allocator_Error) {
	ts := tokens(text, .Quint, allocator) or_return
	defer delete(ts)
	for t, i in ts {
		if !is_word(t, "module") || i+2 >= len(ts) || !is_word(ts[i+1], module) || !is_word(ts[i+2], "{") {continue}
		module_end := witness_end(ts[:], i+2)
		if module_end < 0 {return false, nil}
		module_body := ts[i+3:module_end]
		body := witness_body(module_body, "run", run)
		if len(body) < 2 || !is_word(body[0], "=") || body[1].quote || !test_identifier(body[1].text) || witness_decl(body[1]) {return false, nil}
		switch body[1].text {case "if", "any", "all", "and", "or", "not": return false, nil}
		alias := witness_alias(witness_body(module_body, "val", witness))
		j := 2
		if j < len(body) && is_word(body[j], "(") {
			end := witness_end(body, j)
			if end < 0 {return false, nil}
			j = end+1
		}
		matched := false
		for j < len(body) {
			if j+2 >= len(body) || !is_word(body[j], ".") || !is_word(body[j+2], "(") {return false, nil}
			link := body[j+1]
			if !is_word(link, "then") && !is_word(link, "expect") {return false, nil}
			end := witness_end(body, j+2)
			if end < 0 {return false, nil}
			if is_word(link, "expect") && witness_expect(body[j+3:end], alias, witness) {matched = true}
			j = end+1
		}
		return matched, nil
	}
	return false, nil
}
