#+test
package quint_odin

import "core:mem"
import "core:math"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// A tiny hand-decoded model exercising Driver without generated code.

@(private = "file")
Toy_State :: struct { v: i64, owned: []int } // owned: heap memory the driver must clean up
@(private = "file")
Toy_Expected :: struct { v: i64, tags: []string }
@(private = "file")
Toy_Action :: struct { op: string, n: i64 }

@(private = "file")
toy_decode_action :: proc(row: Record, a: mem.Allocator) -> (r: Toy_Action, err: Decode_Error) {
    r.op = expect_string(require_field(row, "op") or_return) or_return
    r.n = expect_int(require_field(row, "n") or_return, i64) or_return
    return
}

@(private = "file")
toy_decode_expected :: proc(row: Record, a: mem.Allocator) -> (r: Toy_Expected, err: Decode_Error) {
    r.v = expect_int(require_field(row, "v") or_return, i64) or_return
    set := expect_set(require_field(row, "tags") or_return) or_return
    r.tags = alloc_slice(string, len(set), a) or_return
    for e, i in set { r.tags[i] = expect_string(e) or_return }
    return
}

@(private = "file")
toy_init :: proc(s: ^Toy_State, a: Toy_Action) -> bool {
    if a.op != "init" { return false }
    s.v = 0
    s.owned = make([]int, 4)
    return true
}

@(private = "file")
toy_step :: proc(s: ^Toy_State, a: Toy_Action) -> bool {
    switch a.op {
    case "add": s.v += a.n; return a.n >= 0
    case "buggy_add": s.v += a.n + 1; return true
    }
    return false
}

@(private = "file")
toy_compare :: proc(s: ^Toy_State, e: Toy_Expected, diffs: ^[dynamic]Field_Diff) -> bool {
    ok := check_field(diffs, "v", e.v, s.v)
    actual_tags := []string{"x", "y"}
    ok = check_set(diffs, "tags", e.tags, actual_tags) && ok
    return ok
}

@(private = "file")
toy_cleanup :: proc(s: ^Toy_State) { delete(s.owned) }

@(private = "file")
toy_driver :: proc() -> Driver(Toy_State, Toy_Expected, Toy_Action) {
    return {
        name = "toy",
        decode_action = toy_decode_action,
        decode_expected = toy_decode_expected,
        apply_init = toy_init,
        apply_step = toy_step,
        compare = toy_compare,
        action_name = proc(a: Toy_Action) -> string { return a.op },
        cleanup = toy_cleanup,
    }
}

// Runs src through the driver under a tracking allocator, returns the failure.
@(private = "file")
run_toy :: proc(t: ^testing.T, src: string) -> (ok: bool, f: Failure, track: ^mem.Tracking_Allocator) {
    track = new(mem.Tracking_Allocator)
    mem.tracking_allocator_init(track, context.allocator)
    context.allocator = mem.tracking_allocator(track)
    tr: Trace
    err := parse_trace(&tr, transmute([]byte)src, context.allocator)
    testing.expectf(t, err == nil, "trace should parse: %s", error_string(err))
    if err != nil { return false, {}, track }
    ok = replay_trace(toy_driver(), &tr, "inline.json", &f)
    destroy_trace(&tr)
    return
}

@(private = "file")
finish :: proc(t: ^testing.T, f: ^Failure, track: ^mem.Tracking_Allocator) {
    backing := track.backing
    context.allocator = mem.tracking_allocator(track) // failure strings came from this allocator
    destroy_failure(f)
    testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
    testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
    mem.tracking_allocator_destroy(track)
    free(track, backing)
}

@(test)
test_driver_passes_clean_trace_without_leaks :: proc(t: ^testing.T) {
    ok, f, track := run_toy(t, `{"#meta":{"source":"toy.qnt"},"states":[
      {"#meta":{"index":0},"op":"init","n":0,"v":0,"tags":{"#set":["x","y"]}},
      {"#meta":{"index":1},"op":"add","n":5,"v":5,"tags":{"#set":["y","x"]}}]}`)
    testing.expect(t, ok)
    finish(t, &f, track)
}

@(test)
test_driver_reports_state_mismatch_with_field_diff :: proc(t: ^testing.T) {
    ok, f, track := run_toy(t, `{"#meta":{"source":"toy.qnt","seed":"7"},"states":[
      {"op":"init","n":0,"v":0,"tags":{"#set":["x","y"]}},
      {"op":"add","n":1,"v":1,"tags":{"#set":["x","y"]}},
      {"op":"buggy_add","n":2,"v":3,"tags":{"#set":["x","z"]}}]}`)
    testing.expect(t, !ok)
    testing.expect_value(t, f.kind, Failure_Kind.State_Mismatch)
    testing.expect_value(t, f.step, 2)
    testing.expect_value(t, f.action_name, "buggy_add")
    testing.expect_value(t, f.path, "inline.json")
    testing.expect(t, len(f.source) > 0)
    testing.expect_value(t, len(f.diffs), 2)
    if len(f.diffs) == 2 {
        testing.expect_value(t, f.diffs[0].field, "v")
        testing.expect_value(t, f.diffs[0].expected, "3")
        testing.expect_value(t, f.diffs[0].actual, "4")
        testing.expect_value(t, f.diffs[1].field, "tags")
    }
    finish(t, &f, track)
}

@(test)
test_driver_reports_rejected_action :: proc(t: ^testing.T) {
    ok, f, track := run_toy(t, `{"states":[
      {"op":"init","n":0,"v":0,"tags":{"#set":["x","y"]}},
      {"op":"add","n":-1,"v":-1,"tags":{"#set":["x","y"]}}]}`)
    testing.expect(t, !ok)
    testing.expect_value(t, f.kind, Failure_Kind.Action_Rejected)
    testing.expect_value(t, f.step, 1)
    finish(t, &f, track)
}

@(test)
test_driver_reports_decode_errors_for_action_and_state :: proc(t: ^testing.T) {
    ok, f, track := run_toy(t, `{"states":[{"op":"init","v":0,"tags":{"#set":[]}}]}`)
    testing.expect(t, !ok)
    testing.expect_value(t, f.kind, Failure_Kind.Decode)
    testing.expect_value(t, f.step, 0)
    finish(t, &f, track)

    ok, f, track = run_toy(t, `{"states":[{"op":"init","n":0,"v":"zero","tags":{"#set":[]}}]}`)
    testing.expect(t, !ok)
    testing.expect_value(t, f.kind, Failure_Kind.Decode)
    finish(t, &f, track)

    // Decoding error after slice allocation must not leak the step arena.
    ok, f, track = run_toy(t, `{"states":[{"op":"init","n":0,"v":0,"tags":{"#set":["a",1]}}]}`)
    testing.expect(t, !ok)
    testing.expect_value(t, f.kind, Failure_Kind.Decode)
    finish(t, &f, track)
}

@(test)
test_driver_rejects_empty_trace :: proc(t: ^testing.T) {
    ok, f, track := run_toy(t, `{"states":[]}`)
    testing.expect(t, !ok)
    testing.expect_value(t, f.kind, Failure_Kind.Bad_Trace)
    testing.expect_value(t, f.detail, "missing states")
    finish(t, &f, track)
}

@(test)
test_check_helpers_are_order_rules_correct :: proc(t: ^testing.T) {
    diffs := make([dynamic]Field_Diff, context.temp_allocator)
    testing.expect(t, check_set(&diffs, "s", []int{1, 2, 3}, []int{3, 1, 2}))
    testing.expect(t, !check_set(&diffs, "s", []int{1, 2, 3}, []int{1, 2, 2}))
    testing.expect(t, !check_set(&diffs, "s", []int{1, 2}, []int{1, 2, 3}))
    testing.expect(t, check_list(&diffs, "l", []int{1, 2}, []int{1, 2}))
    testing.expect(t, !check_list(&diffs, "l", []int{1, 2}, []int{2, 1}))
    testing.expect(t, check_field(&diffs, "f", "a", "a"))
    testing.expect(t, !check_field(&diffs, "f", 1, 2))
    testing.expect_value(t, len(diffs), 4)
}

@(test)
test_duplicate_expected_set :: proc(t: ^testing.T) {
    diffs: [dynamic]Field_Diff
    defer delete(diffs)
    testing.expect(t, !check_set(&diffs, "tags", []int{1, 1}, []int{1, 2}))
    testing.expect(t, !value_equal(Set{true, true}, Set{true, false}))
}

@(private = "file")
Scratch_Probe :: struct { backing: mem.Allocator, free_all_count: int }

@(private = "file")
scratch_probe_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
    probe := cast(^Scratch_Probe)data
    if mode == .Free_All {
        // Record the misuse without invalidating live test inputs.
        probe.free_all_count += 1
        return nil, .Mode_Not_Implemented
    }
    return probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
replay_with_caller_scratch :: proc(t: ^testing.T, src: string, contract: bool) -> (ok: bool, f: Failure) {
    scratch: mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&scratch)
    probe := Scratch_Probe{backing = mem.dynamic_arena_allocator(&scratch)}
    caller_temp := mem.Allocator{procedure = scratch_probe_proc, data = &probe}
    context.temp_allocator = caller_temp
    sentinel := fmt.tprintf("sentinel %d", 42)
    path := fmt.tprintf("caller-%d.json", 7)
    tr: Trace
    err := parse_trace(&tr, transmute([]byte)src, caller_temp)
    testing.expectf(t, err == nil, "trace should parse: %s", error_string(err))
    if err != nil { return }
    defer destroy_trace(&tr)

    d := toy_driver()
    d.decode_action = proc(row: Record, a: mem.Allocator) -> (action: Toy_Action, err: Decode_Error) {
        // Reject aliasing before the test can read freed memory in apply_step.
        if a == context.temp_allocator {
            return {}, Decode_Fault{.Bad_Trace, "decoder allocator aliases callback scratch", 0}
        }
        action = toy_decode_action(row, a) or_return
        op, alloc_err := strings.clone(action.op, a)
        if alloc_err != nil { return {}, Decode_Fault{.Out_Of_Memory, "action op", 0} }
        action.op = op
        return action, nil
    }
    d.action_name = proc(a: Toy_Action) -> string { return fmt.tprintf("%s", a.op) }
    d.apply_step = proc(s: ^Toy_State, a: Toy_Action) -> bool {
        free_all(context.temp_allocator)
        _ = fmt.tprintf("scratch reused during action %d", a.n)
        return toy_step(s, a)
    }
    d.compare = proc(s: ^Toy_State, e: Toy_Expected, diffs: ^[dynamic]Field_Diff) -> bool {
        free_all(context.temp_allocator)
        return toy_compare(s, e, diffs)
    }
    d.cleanup = proc(s: ^Toy_State) {
        free_all(context.temp_allocator)
        toy_cleanup(s)
    }
    if contract {
        c := Contract(Toy_State, Toy_Expected, Toy_Action){
            decode_action = d.decode_action,
            decode_expected = d.decode_expected,
            odin_init = d.apply_init,
            odin_step = d.apply_step,
            lean_init = d.apply_init,
            lean_step = d.apply_step,
            compare_expected = d.compare,
            compare_impls = proc(odin, lean: ^Toy_State, diffs: ^[dynamic]Field_Diff) -> bool {
                free_all(context.temp_allocator)
                return check_field(diffs, "v", lean.v, odin.v)
            },
            action_name = d.action_name,
            cleanup = d.cleanup,
        }
        ok = contract_replay_trace(c, &tr, path, &f)
    } else {
        ok = replay_trace(d, &tr, path, &f)
    }
    testing.expect(t, context.temp_allocator == caller_temp)
    testing.expect_value(t, probe.free_all_count, 0)
    testing.expect_value(t, sentinel, "sentinel 42")
    testing.expect_value(t, path, "caller-7.json")
    for value, i in tr.states {
        row, is_row := value.(Record)
        testing.expect(t, is_row)
        op, found := record_get(row, "op")
        testing.expect(t, found)
        testing.expect_value(t, op.(string) or_else "", "init" if i == 0 else "add")
    }
    return
}

@(test)
test_direct_replay_preserves_caller_scratch :: proc(t: ^testing.T) {
    for contract in ([]bool{false, true}) {
        for ending in ([]struct {n, v: int, kind: Failure_Kind}{
            {2, 3, .None},
            {-1, 0, .Action_Rejected},
            {2, 2, .State_Mismatch},
        }) {
            src := fmt.aprintf(`{{"#meta":{{"source":"toy.qnt","seed":"7"}},"states":[
              {{"op":"init","n":0,"v":0,"tags":{{"#set":["x","y"]}}}},
              {{"op":"add","n":1,"v":1,"tags":{{"#set":["x","y"]}}}},
              {{"#meta":{{"index":2}},"op":"add","n":%d,"v":%d,"tags":{{"#set":["x","y"]}}}}]}}`, ending.n, ending.v)
            defer delete(src)
            ok, f := replay_with_caller_scratch(t, src, contract)
            defer destroy_failure(&f)
            testing.expect_value(t, ok, ending.kind == .None)
            kind := ending.kind
            if contract && kind == .State_Mismatch { kind = .Contract_Divergence }
            testing.expect_value(t, f.kind, kind)
            if ok { continue }

            // The trace and the caller's scratch have both been destroyed.
            testing.expect_value(t, f.path, "caller-7.json")
            testing.expect_value(t, f.step, 2)
            testing.expect_value(t, f.action_name, "add")
            testing.expect(t, strings.contains(f.action_text, `"add"`))
            testing.expect_value(t, f.source, "source=toy.qnt seed=7 state_index=2")
            #partial switch kind {
            case .Action_Rejected:
                detail := "an implementation rejected an action the model allows: ODIN REJECTED, LEAN REJECTED" if contract else "implementation rejected an action the model allows"
                testing.expect_value(t, f.detail, detail)
                testing.expect_value(t, len(f.diffs), 0)
            case .State_Mismatch:
                testing.expect_value(t, f.detail, "implementation state differs from the model")
                testing.expect_value(t, len(f.diffs), 1)
                if len(f.diffs) == 1 {
                    testing.expect_value(t, f.diffs[0], Field_Diff{"v", "2", "3"})
                }
            case .Contract_Divergence:
                testing.expect_value(t, f.detail, "oracles diverged: ODIN != QUINT, LEAN != QUINT")
                testing.expect_value(t, len(f.diffs), 2)
                if len(f.diffs) == 2 {
                    testing.expect_value(t, f.diffs[0], Field_Diff{"v [ODIN != QUINT]", "2", "3"})
                    testing.expect_value(t, f.diffs[1], Field_Diff{"v [LEAN != QUINT]", "2", "3"})
                }
            }
        }
    }
}

// Exercise the public file entry points before any model callbacks are reached.
@(test)
test_file_failures_classification_and_ownership :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "raven-file-failures-", context.allocator)
    testing.expect(t, dir_err == nil)
    if dir_err != nil { return }
    defer delete(dir)
    defer os.remove(dir)

    fixtures := []struct { text: string, kind: Failure_Kind, detail: string } {
        {`{"vars":["x","y"],"states":[{"x":1}]}`, .Decode, "y"},
        {`{"vars":["x"],"states":[{"x":1,"y":2}]}`, .Decode, "y"},
        {`{"vars":["states"],"states":[{}]}`, .Decode, "states"},
        {`{"vars":["x"]}`, .Parse, "states"},
        {`{"states":[`, .Parse, "Syntax: unexpected end of input"},
        {`{"vars":["x","y"],"states":[{"x":null}]}`, .Parse, "Type_Mismatch"},
    }
    for contract in ([]bool{false, true}) {
        owned: mem.Tracking_Allocator
        mem.tracking_allocator_init(&owned, context.allocator)
        defer mem.tracking_allocator_destroy(&owned)
        scratch_track: mem.Tracking_Allocator
        mem.tracking_allocator_init(&scratch_track, context.allocator)
        defer mem.tracking_allocator_destroy(&scratch_track)
        scratch: mem.Dynamic_Arena
        mem.dynamic_arena_init(&scratch, mem.tracking_allocator(&scratch_track), mem.tracking_allocator(&scratch_track))
        context.allocator = mem.tracking_allocator(&owned)
        probe := Scratch_Probe{backing = mem.dynamic_arena_allocator(&scratch)}
        context.temp_allocator = mem.Allocator{procedure = scratch_probe_proc, data = &probe}
        canary := make([]byte, 32, context.temp_allocator)
        for &b in canary { b = 0x5a }
        scratch_count := len(scratch_track.allocation_map)
        first, second: Failure
        for fixture, i in fixtures {
            path := fmt.aprintf("%s/%d-%d.json", dir, (1 if contract else 0), i, allocator = owned.backing)
            write_err := os.write_entire_file(path, transmute([]byte)fixture.text)
            testing.expect(t, write_err == nil)
            f: Failure
            ok := false
            if contract {
                c: Contract(Toy_State, Toy_Expected, Toy_Action)
                ok = contract_replay_file(c, path, &f)
            } else {
                ok = replay_file(toy_driver(), path, &f)
            }
            testing.expect(t, !ok)
            testing.expect_value(t, f.kind, fixture.kind)
            testing.expect_value(t, f.path, path)
            testing.expectf(t, strings.contains(f.detail, fixture.detail), "unexpected detail: %s", f.detail)
            testing.expect_value(t, len(scratch_track.allocation_map), scratch_count)
            testing.expect_value(t, len(scratch_track.bad_free_array), 0)
            testing.expect_value(t, probe.free_all_count, 0)
            if i == 0 { first = f } else if i == 1 { second = f } else { destroy_failure(&f) }
            os.remove(path)
            delete(path, owned.backing)
        }
        missing := fmt.aprintf("%s/missing.json", dir, allocator = owned.backing)
        f: Failure
        if contract {
            c: Contract(Toy_State, Toy_Expected, Toy_Action)
            testing.expect(t, !contract_replay_file(c, missing, &f))
        } else {
            testing.expect(t, !replay_file(toy_driver(), missing, &f))
        }
        testing.expect_value(t, f.kind, Failure_Kind.Read)
        testing.expect_value(t, f.path, missing)
        destroy_failure(&f)
        delete(missing, owned.backing)
        extra := make([]byte, 32, context.temp_allocator)
        for &b in extra { b = 0xa5 }
        for b in canary { testing.expect_value(t, b, byte(0x5a)) }
        first_path := fmt.aprintf("%s/%d-0.json", dir, (1 if contract else 0), allocator = owned.backing)
        second_path := fmt.aprintf("%s/%d-1.json", dir, (1 if contract else 0), allocator = owned.backing)
        testing.expect_value(t, first.path, first_path)
        testing.expect_value(t, first.detail, "Missing_Field: y (offset 0)")
        testing.expect_value(t, second.path, second_path)
        testing.expect_value(t, second.detail, "Unexpected_Field: y (offset 0)")
        testing.expect_value(t, probe.free_all_count, 0)
        delete(first_path, owned.backing)
        delete(second_path, owned.backing)
        destroy_failure(&first)
        destroy_failure(&second)
        testing.expect_value(t, len(owned.allocation_map), 0)
        testing.expect_value(t, len(owned.bad_free_array), 0)
        mem.dynamic_arena_destroy(&scratch)
        testing.expect_value(t, len(scratch_track.allocation_map), 0)
        testing.expect_value(t, len(scratch_track.bad_free_array), 0)
        context.allocator = owned.backing
        context.temp_allocator = scratch_track.backing
    }
}

@(private = "file")
Legacy_Probe :: struct { actions, comparisons, sentinel: int, reject, values: bool }
@(private = "file")
legacy_probe_action :: proc(s: ^Legacy_Probe, row: Row) -> bool { s.actions += 1; s.sentinel += 1; return !s.reject }
@(private = "file")
legacy_probe_match :: proc(s: ^Legacy_Probe, row: Row) -> bool { s.comparisons += 1; return true }

@(test)
test_public_replay_rejects_duplicate_keys_before_dispatch :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "raven-replay-", context.allocator)
    testing.expect(t, err == nil)
    if err != nil { return }
    defer delete(dir)
    defer os.remove(dir)
    path := fmt.aprintf("%s/trace.json", dir)
    defer delete(path)
    defer os.remove(path)
    actions := make(map[string]proc(^Legacy_Probe, Row) -> bool)
    defer delete(actions)
    actions["init"] = legacy_probe_action
    actions["step"] = legacy_probe_action
    model := Model(Legacy_Probe){actions = actions, selector = "op", matches = legacy_probe_match}
    fixtures := []string {
        `{"states":[{"op":"init"}],"states":[{"op":"init"}]}`,
        `{"states":[{"op":"init"},{"op":"step","value":0,"\u0076alue":0}]}`,
        `{"states":[{"op":"init"},{"op":"step","value":18446744073709551616}]}`,
        `{"states":[{"op":"init","value":-0}]}`,
        `{"vars":["op","value"],"states":[{"op":"init"}]}`,
        `{"vars":["op","#meta"],"states":[{"op":"init","#meta":{}}]}`,
        "{\"states\":[{\"op\":\"init\"}]}\x00",
        `{"states":[{"op":"init"}]} garbage`,
        `{"states":[{"op":"init"}]}{"states":[{"op":"init"}]}`,
        `{"states":[{"op":"init"}],"loop":1}`,
        `{"states":[{"op":"init"}],"unknown":0}`,
        `{"states":[]}`,
        `{"states":[{"op":"init","value":0,"value":0}]}`,
        `{"states":[{"op":"init","value":0,"\u0076alue":0}]}`,
        `{"states":[{"op":"init","value":{"#bigint":"0","#bigint":"0"}}]}`,
    }
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)
    controls := []string {
        `{"states":[{"op":"init"}]}`,
        `{"states":[{"op":"init"},{"op":"step","value":0}]}`,
        `{"states":[{"op":"init"},{"op":"step","value":1}]}`,
        `{"states":[{"op":"init","value":0}]}`,
        `{"vars":["op","value"],"states":[{"op":"init","value":0}]}`,
        `{"vars":["op"],"states":[{"op":"init","#meta":{}}]}`,
        `{"states":[{"op":"init"}]}`, `{"states":[{"op":"init"}]}`, `{"states":[{"op":"init"}]}`,
        `{"states":[{"op":"init"}],"loop":0}`, `{"states":[{"op":"init"}]}`,
        `{"states":[{"op":"init"}]}`, `{"states":[{"op":"init","value":0}]}`,
        `{"states":[{"op":"init","value":0}]}`, `{"states":[{"op":"init","value":{"#bigint":"0"}}]}`,
    }
    for fixture, i in fixtures {
        testing.expect(t, os.write_entire_file(path, transmute([]byte)fixture) == nil)
        state := Legacy_Probe{sentinel = 41}
        context.allocator = mem.tracking_allocator(&track)
        testing.expect(t, !replay(model, &state, path))
        context.allocator = track.backing
        testing.expect_value(t, state.actions, 0)
        testing.expect_value(t, state.comparisons, 0)
        testing.expect_value(t, state.sentinel, 41)
        testing.expect_value(t, len(track.allocation_map), 0)
        testing.expect_value(t, len(track.bad_free_array), 0)
        testing.expect(t, os.write_entire_file(path, transmute([]byte)controls[i]) == nil)
        state = Legacy_Probe{sentinel = 41}
        context.allocator = mem.tracking_allocator(&track)
        testing.expect(t, replay(model, &state, path))
        context.allocator = track.backing
        count := 1
        if i == 1 || i == 2 { count = 2 }
        testing.expect_value(t, state.actions, count)
        testing.expect_value(t, state.comparisons, count)
        testing.expect_value(t, state.sentinel, 41 + count)
        testing.expect_value(t, len(track.allocation_map), 0)
        testing.expect_value(t, len(track.bad_free_array), 0)
    }
}

@(private = "file")
legacy_values_action :: proc(s: ^Legacy_Probe, row: Row) -> bool {
    n, ok := integer(row["large"])
    lo, ok_lo := integer(row["lo"])
    hi, ok_hi := integer(row["hi"])
    tagged, ok_tag := integer(row["tag"])
    nested, ok_nested := row["nested"].(json.Array)
    fraction, ok_fraction := row["fraction"].(f64)
    exponent, ok_exponent := row["exponent"].(f64)
    overflow, ok_overflow := row["overflow"].(f64)
    valid_null := false
    if ok_nested && len(nested) == 1 { _, valid_null = nested[0].(json.Null) }
    op, ok_op := row["op"].(string)
    s.values = s.values && ok && n == 9007199254740993 && ok_lo && lo == -9223372036854775807-1 && ok_hi && hi == 9223372036854775807 && ok_tag && tagged == -42 && valid_null && ok_fraction && fraction == 1.25 && ok_exponent && exponent == 100.0 && ok_overflow && math.is_inf(overflow, 1) && ok_op && ((s.actions == 0 && op == "init") || (s.actions == 1 && op == "step")) && s.comparisons == s.actions
    s.actions += 1
    return !s.reject
}

@(test)
test_public_replay_values_and_cleanup :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "raven-values-", context.allocator)
    testing.expect(t, err == nil)
    if err != nil { return }
    defer delete(dir)
    defer os.remove(dir)
    path := fmt.aprintf("%s/trace.json", dir)
    defer delete(path)
    defer os.remove(path)
    fixture := `{"states":[{"op":"init","large":9007199254740993,"lo":-9223372036854775808,"hi":9223372036854775807,"tag":{"#bigint":"-42"},"nested":[null],"fraction":1.25,"exponent":1e2,"overflow":1e309},{"op":"step","large":9007199254740993,"lo":-9223372036854775808,"hi":9223372036854775807,"tag":{"#bigint":"-42"},"nested":[null],"fraction":1.25,"exponent":1e2,"overflow":1e309}]}`
    testing.expect(t, os.write_entire_file(path, transmute([]byte)fixture) == nil)
    actions := make(map[string]proc(^Legacy_Probe, Row) -> bool)
    defer delete(actions)
    actions["init"] = legacy_values_action
    actions["step"] = legacy_values_action
    model := Model(Legacy_Probe){actions = actions, selector = "op", matches = legacy_probe_match}
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)
    for reject in ([]bool{false, true}) {
        state := Legacy_Probe{values = true, reject = reject}
        context.allocator = mem.tracking_allocator(&track)
        ok := replay(model, &state, path)
        context.allocator = track.backing
        testing.expect_value(t, ok, !reject)
        testing.expect(t, state.values)
        testing.expect_value(t, state.actions, 1 if reject else 2)
        testing.expect_value(t, state.comparisons, 0 if reject else 2)
        testing.expect_value(t, len(track.allocation_map), 0)
        testing.expect_value(t, len(track.bad_free_array), 0)
    }
}

@(private = "file")
Replay_Deny :: struct {
    backing: mem.Allocator,
    enabled, denied: bool,
    earlier: int,
}

@(private = "file")
replay_deny_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
    d := cast(^Replay_Deny)data
    #partial switch mode {
    case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
        if strings.contains(loc.procedure, "legacy_convert") {
            if size >= 150000 && d.enabled {
                d.denied = true
                return nil, .Out_Of_Memory
            }

        }
    }
    result, err := d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
    if err == nil && strings.contains(loc.procedure, "legacy_convert") && size >= 40000 && size < 150000 { d.earlier += 1 }
    return result, err
}

@(test)
test_public_replay_allocation_rollback :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "raven-replay-oom-", context.allocator)
    testing.expect(t, err == nil)
    if err != nil { return }
    defer delete(dir)
    defer os.remove(dir)
    path := fmt.aprintf("%s/trace.json", dir)
    defer delete(path)
    defer os.remove(path)
    prefix := `{"states":[{"op":"init","value":[`
    middle := `0]},{"op":"step","value":[`
    suffix := `0]}]}`
    src := make([]byte, len(prefix) + 6000 + len(middle) + 20000 + len(suffix))
    defer delete(src)
    copy(src, prefix)
    for i in 0 ..< 6000 { src[len(prefix)+i] = i % 2 == 0 ? '1' : ',' }
    copy(src[len(prefix)+6000:], middle)
    for i in 0 ..< 20000 { src[len(prefix)+6000+len(middle)+i] = i % 2 == 0 ? '1' : ',' }
    copy(src[len(prefix)+6000+len(middle)+20000:], suffix)
    testing.expect(t, os.write_entire_file(path, src) == nil)
    actions := make(map[string]proc(^Legacy_Probe, Row) -> bool)
    defer delete(actions)
    actions["init"] = legacy_probe_action
    actions["step"] = legacy_probe_action
    model := Model(Legacy_Probe){actions = actions, selector = "op", matches = legacy_probe_match}
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)
    deny := Replay_Deny{backing = mem.tracking_allocator(&track)}
    alloc := mem.Allocator{procedure = replay_deny_proc, data = &deny}
    state := Legacy_Probe{sentinel = 41}
    context.allocator = alloc
    ok := replay(model, &state, path)
    context.allocator = track.backing
    testing.expect(t, ok)
    testing.expect_value(t, state.actions, 2)
    testing.expect_value(t, state.comparisons, 2)
    testing.expect_value(t, len(track.allocation_map), 0)
    testing.expect_value(t, len(track.bad_free_array), 0)
    deny.enabled = true
    deny.earlier = 0
    state = Legacy_Probe{sentinel = 41}
    context.allocator = alloc
    ok = replay(model, &state, path)
    context.allocator = track.backing
    testing.expect(t, !ok && deny.denied && deny.earlier > 0)
    testing.expect_value(t, state.actions, 0)
    testing.expect_value(t, state.comparisons, 0)
    testing.expect_value(t, state.sentinel, 41)
    testing.expect_value(t, len(track.allocation_map), 0)
    testing.expect_value(t, len(track.bad_free_array), 0)
}
