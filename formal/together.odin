package formal

import "core:mem"
import "core:strconv"
import "core:strings"

TOGETHER_SAMPLES :: 1000

group_tool :: proc(tool: Tool) -> bool {
	return tool == .Witnesses || tool == .Simulations
}

@(private)
same_launch :: proc(a, b: Part) -> bool {
	if a.kind != b.kind || a.path != b.path || a.module != b.module {return false}
	x, y := a.config, b.config
	default_seed := 42 if a.kind == .Refute else DEFAULT_SEED
	if (x.seed if x.seed != 0 else default_seed) != (y.seed if y.seed != 0 else default_seed) {return false}
	if x.init != y.init || x.step != y.step {return false}
	return a.kind == .Refute || (b.simulate && !b.traces && x.samples == y.samples && x.steps == y.steps)
}

@(private)
together_parts :: proc(w: ^Work, quint: int) -> mem.Allocator_Error {
	count := len(w.parts)
	assigned := make([]bool, count, w.allocator) or_return
	members := make([dynamic]int, w.allocator) or_return
	defer delete(assigned, w.allocator)
	defer delete(members)
	for i in 0 ..< count {
		p := w.parts[i]
		if assigned[i] || (p.kind != .Refute && (p.kind != .Model || !p.simulate || p.traces)) {continue}
		clear(&members)
		for j in i ..< count {
			if !assigned[j] && same_launch(p, w.parts[j]) {append(&members, j) or_return}
		}
		if len(members) < 2 {continue}
		tool: Tool = .Witnesses if p.kind == .Refute else .Simulations
		group := add_part(w, Part{kind = .Tool, tool = tool, path = p.path, module = p.module, config = p.config}, {}, {quint}) or_return
		for j in members {
			before := w.parts[j].after
			needs := make([]int, len(before)+1, w.allocator) or_return
			copy(needs, before)
			needs[len(before)] = group
			w.parts[j].after = needs
			assigned[j] = true
		}
	}
	return nil
}

together_of :: proc(plan: Plan, part: int) -> (group: int, found: bool) {
	for need in plan.parts[part].after {
		if group_tool(plan.parts[need].tool) {return need, true}
	}
	return 0, false
}

// The array is allocated in the caller's arena and its names borrow the plan.
together_names :: proc(plan: Plan, runs: []bool, group: int, allocator: mem.Allocator) -> (names: []string, members: int, err: mem.Allocator_Error) {
	list := make([dynamic]string, allocator) or_return
	defer delete(list)
	count := 0
	for i in group+1 ..< len(plan.parts) {
		if !runs[i] {continue}
		need, found := together_of(plan, i)
		if !found || need != group {continue}
		count += 1
		part := plan.parts[i]
		name := part.property if part.kind == .Refute else part.config.invariant
		if !has(list[:], name) {append(&list, name) or_return}
	}
	result := clone_strings(list[:], allocator) or_return
	return result, count, nil
}

// The returned array belongs to the caller and its names borrow names.
witness_names :: proc(sources: []string, main_source, main: string, names: []string, allocator: mem.Allocator) -> (out: []string, err: mem.Allocator_Error) {
	for source in sources {
		list := tokens(source, .Quint, allocator) or_return
		defer delete(list)
		for t in list {
			if is_word(t, "Int") || is_word(t, "Nat") {return nil, nil}
		}
	}
	modules := scan_quint(main_source, allocator) or_return
	values: []string
	for m in modules {
		if m.name == main {values = m.values}
	}
	list := make([dynamic]string, allocator) or_return
	defer delete(list)
	for name in names {
		if has(values, name) {append(&list, name) or_return}
	}
	return clone_strings(list[:], allocator)
}

// Every witness needs exactly one complete report for the requested sample budget.
witness_report :: proc(text: string, names: []string, samples: int, allocator: mem.Allocator) -> (seen: []int, ok: bool) {
	if samples <= 0 || strings.contains(text, "") {return nil, false}
	counts, err := make([]int, len(names), allocator)
	if err != nil {return nil, false}
	published := false
	defer if !published {delete(counts, allocator)}
	for &count in counts {count = -1}
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		expression, found, start := strings.partition(line, " was observed in ")
		if found == "" {continue}
		if !strings.has_prefix(expression, "not(") || !strings.has_suffix(expression, ")") {return nil, false}
		name := expression[len("not("):len(expression)-1]
		index := -1
		for wanted, i in names {
			if name == wanted {index = i; break}
		}
		if index < 0 || counts[index] >= 0 {return nil, false}
		count, divided, total := strings.partition(start, " trace(s) out of ")
		budget, ended, suffix := strings.partition(total, " explored (")
		if divided == "" || ended == "" || !strings.has_suffix(suffix, ")") {return nil, false}
		n, valid := strconv.parse_int(count, 10)
		s, valid_total := strconv.parse_int(budget, 10)
		if !valid || !valid_total || n < 0 || n > samples || s != samples {return nil, false}
		counts[index] = n
	}
	for count in counts {
		if count < 0 {return nil, false}
	}
	published = true
	return counts, true
}
