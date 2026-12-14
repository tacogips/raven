package main

// Native replay of real Quint traces of specs/gate_controller_spec.qnt.
//
// The transition model in the trace is extracted from gate_controller.odin by
// raven-ir (specs/extracted/gate_controller.qnt). This runner applies each
// action of the trace to the *compiled* Odin package and compares every field
// of the resulting state, the returned value and the bookkeeping of the
// harness. Agreement on every step means the extraction and the native code
// behave identically on that trace; any difference fails with the step, the
// action and the field.
//
// Build with the raven attributes ignored by the compiler:
//   odin build examples/gate_controller/replay -custom-attribute:raven_checked,raven_wrap

import "core:fmt"
import "core:os"
import q "../../../quint-odin"
import gc ".."

Native_Result :: struct {
    kind:  int, // 0 none, 1 accepted, 2 headroom
    ok:    bool,
    value: i64,
}

last_result: Native_Result
prev_mode: gc.Mode
prev_faults: u32

event_of :: proc(e: Event) -> (gc.Event, bool) {
    switch _ in e {
    case Event_Event_Tick:          return .Tick, true
    case Event_Event_Request_Open:  return .Request_Open, true
    case Event_Event_Request_Close: return .Request_Close, true
    case Event_Event_Reset:         return .Reset, true
    }
    return .Tick, false
}

mode_name_expected :: proc(m: Mode) -> string {
    switch _ in m {
    case Mode_Mode_Closed: return "Closed"
    case Mode_Mode_Arming: return "Arming"
    case Mode_Mode_Open:   return "Open"
    case Mode_Mode_Fault:  return "Fault"
    }
    return "?"
}

mode_name_native :: proc(m: gc.Mode) -> string {
    switch m {
    case .Closed: return "Closed"
    case .Arming: return "Arming"
    case .Open:   return "Open"
    case .Fault:  return "Fault"
    }
    return "?"
}

result_text_expected :: proc(r: Result) -> string {
    switch v in r {
    case Result_NoResult: return "NoResult"
    case Result_Accepted: return "Accepted(true)" if v.value else "Accepted(false)"
    case Result_Headroom: return fmt.tprintf("Headroom(%d)", v.value)
    }
    return "?"
}

result_text_native :: proc(r: Native_Result) -> string {
    switch r.kind {
    case 0: return "NoResult"
    case 1: return "Accepted(true)" if r.ok else "Accepted(false)"
    case 2: return fmt.tprintf("Headroom(%d)", r.value)
    }
    return "?"
}

in_range :: proc(v: i64, lo, hi: i64) -> bool {
    return v >= lo && v <= hi
}

do_init :: proc(s: ^gc.State, t: i64) -> bool {
    if !in_range(t, -2147483648, 2147483647) { return false }
    prev_mode, prev_faults = s.mode, s.faults
    gc.init(s, i32(t))
    last_result = {}
    return true
}

apply_init :: proc(s: ^gc.State, a: Action) -> bool {
    act, ok := a.(Action_Init)
    if !ok { return false }
    s^ = {} // the model starts from the all-zero state
    return do_init(s, act.value)
}

apply_step :: proc(s: ^gc.State, a: Action) -> bool {
    switch act in a {
    case Action_Init:
        return do_init(s, act.value)
    case Action_Sense:
        if !in_range(act.value, 0, 65535) { return false }
        prev_mode, prev_faults = s.mode, s.faults
        gc.sense(s, u16(act.value))
        last_result = {}
    case Action_Step:
        ev, ok := event_of(act.value)
        if !ok { return false }
        prev_mode, prev_faults = s.mode, s.faults
        last_result = {kind = 1, ok = gc.step(s, ev)}
    case Action_Update:
        ev, ok := event_of(act.ev)
        if !ok || !in_range(act.pressure, 0, 65535) { return false }
        prev_mode, prev_faults = s.mode, s.faults
        last_result = {kind = 1, ok = gc.update(s, ev, u16(act.pressure))}
    case Action_Margin:
        prev_mode, prev_faults = s.mode, s.faults
        last_result = {kind = 2, value = i64(gc.margin(s))}
    case:
        return false
    }
    return true
}

compare :: proc(s: ^gc.State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := q.check_field(diffs, "st.mode", mode_name_expected(e.st.mode), mode_name_native(s.mode))
    ok = q.check_field(diffs, "st.pressure", e.st.pressure, i64(s.pressure)) && ok
    ok = q.check_field(diffs, "st.threshold", e.st.threshold, i64(s.threshold)) && ok
    ok = q.check_field(diffs, "st.arm_ticks", e.st.arm_ticks, i64(s.arm_ticks)) && ok
    ok = q.check_field(diffs, "st.faults", e.st.faults, i64(s.faults)) && ok
    ok = q.check_field(diffs, "result", result_text_expected(e.result), result_text_native(last_result)) && ok
    ok = q.check_field(diffs, "prev_mode", mode_name_expected(e.prev_mode), mode_name_native(prev_mode)) && ok
    ok = q.check_field(diffs, "prev_faults", e.prev_faults, i64(prev_faults)) && ok
    // the native code wraps silently, so the model must never report a fault on a trace
    ok = q.check_field(diffs, "faulted", e.faulted, false) && ok
    return ok
}

action_name :: proc(a: Action) -> string {
    switch _ in a {
    case Action_Init:   return "Init"
    case Action_Sense:  return "Sense"
    case Action_Step:   return "Step"
    case Action_Update: return "Update"
    case Action_Margin: return "Margin"
    }
    return "?"
}

main :: proc() {
    driver := q.Driver(gc.State, Expected, Action){
        name            = "gate_controller",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply_init,
        apply_step      = apply_step,
        compare         = compare,
        action_name     = action_name,
    }
    os.exit(q.run_cli(driver))
}
