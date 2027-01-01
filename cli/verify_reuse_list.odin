package main

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../formal"
import "../reuse"

@(private = "file")
replay_input_advice :: proc(state: ^Verify_Reuse, replays: []formal.Replay_Config, index: int) {
	part := state.plan.parts[index]
	if part.kind != .Replay || part.inputs_declared {return}
	suffix := fmt.aprintf("; list what the replay reads under replays.%s.inputs in raven.json", part.path)
	if !strings.has_suffix(state.choices[index].reason, suffix) {return}
	for earlier, i in state.plan.parts[:index] {
		if earlier.kind == .Replay && earlier.path == part.path && state.run_parts[i] &&
		   strings.has_suffix(state.choices[i].reason, suffix) {return}
	}

	fields: [3]Json_Pair
	count := 0
	for replay in replays {
		if replay.path != part.path {continue}
		for option, field in ([2][]string{replay.models, replay.flags}) {
			if len(option) == 0 {continue}
			items, err := make([]Json_Data, len(option))
			if err != nil {return}
			for word, i in option {items[i] = word}
			fields[count] = Json_Pair{"models" if field == 0 else "flags", Json_List(items)}
			count += 1
		}
		break
	}
	fields[count] = Json_Pair{"inputs", Json_List(nil)}
	entries := Json_Dict{{part.path, Json_Dict(fields[:count+1])}}
	fmt.println("  if it reads only its traces, add (otherwise put its files and directories in the list):")
	fmt.println(" ", json_dumps(Json_Dict{{"version", Json_Number_Int("1")}, {"replays", entries}}))
}

reuse_list :: proc(state: ^Verify_Reuse, replays: []formal.Replay_Config) {
	if state.unshared != "" {fmt.printfln("note: passes are not shared: %s", state.unshared)}
	ran, reused := 0, 0
	for part, i in state.plan.parts {
		if part.kind == .Tool {continue}
		label := part_label(state.plan, i)
		choice := state.choices[i]
		if !state.run_parts[i] {
			if choice.from != "" && choice.from != state.root {
				fmt.printfln("would reuse  %s (passed in %s)", label, choice.from)
			} else {
				fmt.printfln("would reuse  %s", label)
			}
			reused += 1
			continue
		}
		ran += 1
		reason := "no stored pass for these inputs"
		if state.fresh {reason = "--fresh"}
		else if choice.reason != "" {reason = fmt.aprintf("cannot be reused: %s", choice.reason)}
		else if choice.reusable {reason = "a replay that runs needs it"}
		else {reason = fmt.aprintf("%s%s", reason, input_changes(state, i, label))}
		if state.shared.dir != "" && !kind_is_local(part.kind) && choice.local != "" {
			reason = fmt.aprintf("%s; its pass stays with its checkout: %s", reason, choice.local)
		}
		fmt.printfln("would run    %s: %s", label, reason)
		if !state.fresh {replay_input_advice(state, replays, i)}
	}
	fmt.printfln("raven verify: %d would run, %d would be reused", ran, reused)
}

reuse_runs :: proc(state: ^Verify_Reuse) -> bool {
	for part, i in state.plan.parts {
		if part.kind != .Tool && state.run_parts[i] {return true}
	}
	return false
}

reuse_announcements :: proc(state: ^Verify_Reuse, replays: []formal.Replay_Config) {
	for part, i in state.plan.parts {
		if part.kind == .Tool {continue}
		if !state.run_parts[i] {
			fmt.printfln("reused  %s", part_label(state.plan, i))
		} else {
			if reason := state.choices[i].reason; reason != "" {
				fmt.printfln("note: %s cannot be reused: %s", part_label(state.plan, i), reason)
				replay_input_advice(state, replays, i)
			}
		}
	}
}

@(private = "file")
part_need :: proc(plan: formal.Plan, part, n: int) -> (need: int, found: bool) {
	ordinal := 0
	for index in plan.parts[part].after {
		if plan.parts[index].kind == .Tool {continue}
		if n == ordinal {return index, true}
		ordinal += 1
	}
	return 0, false
}

@(private = "file")
input_name :: proc(state: ^Verify_Reuse, index: int, tag: string) -> (string, int) {
	switch tag {
	case "raven-source-v1": return "Raven itself", 0
	case "veil-lock": return "the Veil lock file", 5
	case "sdk": return "the SDK", 5
	case "system": return "the operating system", 5
	case "lean-audit-program": return "the Lean audit program", 5
	}
	if strings.has_prefix(tag, "environment ") {return tag, 1}
	for prefix in ([4]string{"file:", "absent:", "directory:", "tree:"}) {
		if strings.has_prefix(tag, prefix) {return tag[len(prefix):], 2}
	}
	if strings.has_prefix(tag, "odin-flag.") {return "RAVEN_ODIN_FLAGS", 3}
	if strings.has_prefix(tag, "step.") {return "its command", 4}
	if strings.has_prefix(tag, "version.") {return fmt.aprintf("version of %s", tag[len("version."):]), 5}
	if strings.has_prefix(tag, "need.") {
		if n, ok := strconv.parse_int(tag[len("need."):]); ok && n >= 0 {
			if need, found := part_need(state.plan, index, n); found {
				return fmt.aprintf("part %s", part_label(state.plan, need)), 6
			}
		}
	}
	return tag, 7
}

@(private = "file")
input_changes :: proc(state: ^Verify_Reuse, index: int, label: string) -> string {
	choice := verify_part_inputs(state, &state.cache, index, state.choices, describe = true)
	diff, ok := reuse.inputs_difference(part_store(state, index), label, choice.inputs, context.allocator)
	if !ok || len(diff) == 0 {return ""}
	Change :: struct {name: string, rank: int}
	changes, err := make([]Change, len(diff))
	if err != nil {return ""}
	for tag, i in diff {changes[i].name, changes[i].rank = input_name(state, index, tag)}
	slice.sort_by(changes, proc(a, b: Change) -> bool {
		if a.rank != b.rank {return a.rank < b.rank}
		return a.name < b.name
	})
	first: [3]string
	count := 0
	seen, seen_err := make(map[string]bool, len(changes))
	if seen_err != nil {return ""}
	for change in changes {
		if seen[change.name] {continue}
		if _, set_err := map_insert(&seen, change.name, true); set_err != nil {return ""}
		if count < len(first) {first[count] = change.name}
		count += 1
	}
	ending := fmt.aprintf(" and %d more", count-len(first)) if count > len(first) else ""
	return fmt.aprintf("; changed since the last pass: %s%s", strings.join(first[:min(count, len(first))], ", "), ending)
}
