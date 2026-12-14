package main

// Native replay of real Quint traces of specs/tab_focus_spec.qnt.
//
// The transition model in the trace is extracted from tab_focus.odin by raven-ir
// (specs/extracted/tab_focus.qnt). This runner applies each action of the trace to
// the *compiled* Odin package and compares every field of the resulting state, the
// returned value and the previous state kept by the harness. Agreement on every step
// means the extraction and the native code behave identically on that trace; any
// difference fails with the step, the action and the field.
//
// Build with the raven attributes ignored by the compiler:
//   odin build examples/tab_focus/replay -custom-attribute:raven_checked,raven_wrap

import "core:fmt"
import "core:os"
import q "../../../quint-odin"
import tf ".."

Native_Result :: struct {
    applied: bool, // an Applied(...) result (otherwise NoResult)
    ok:      bool,
}

last_result: Native_Result
prev_state: tf.State

slot_of :: proc(s: Slot) -> (tf.Slot, bool) {
    switch _ in s {
    case Slot_Slot_Slot0: return .Slot0, true
    case Slot_Slot_Slot1: return .Slot1, true
    case Slot_Slot_Slot2: return .Slot2, true
    }
    return .Slot0, false
}

status_expected :: proc(m: Tab_Status) -> string {
    switch _ in m {
    case Tab_Status_Tab_Status_Closed:  return "Closed"
    case Tab_Status_Tab_Status_Loading: return "Loading"
    case Tab_Status_Tab_Status_Ready:   return "Ready"
    }
    return "?"
}

status_native :: proc(m: tf.Tab_Status) -> string {
    switch m {
    case .Closed:  return "Closed"
    case .Loading: return "Loading"
    case .Ready:   return "Ready"
    }
    return "?"
}

active_expected :: proc(m: Active_Tab) -> string {
    switch _ in m {
    case Active_Tab_Active_Tab_None:  return "None"
    case Active_Tab_Active_Tab_Slot0: return "Slot0"
    case Active_Tab_Active_Tab_Slot1: return "Slot1"
    case Active_Tab_Active_Tab_Slot2: return "Slot2"
    }
    return "?"
}

active_native :: proc(m: tf.Active_Tab) -> string {
    switch m {
    case .None:  return "None"
    case .Slot0: return "Slot0"
    case .Slot1: return "Slot1"
    case .Slot2: return "Slot2"
    }
    return "?"
}

result_text_expected :: proc(r: Result) -> string {
    switch v in r {
    case Result_NoResult: return "NoResult"
    case Result_Applied: return "Applied(true)" if v.value else "Applied(false)"
    }
    return "?"
}

result_text_native :: proc(r: Native_Result) -> string {
    if !r.applied { return "NoResult" }
    return "Applied(true)" if r.ok else "Applied(false)"
}

in_u32 :: proc(v: i64) -> bool {
    return v >= 0 && v <= 4294967295
}

begin :: proc(s: ^tf.State) {
    prev_state = s^
    last_result = {}
}

apply_init :: proc(s: ^tf.State, a: Action) -> bool {
    _, ok := a.(Action_Init)
    if !ok { return false }
    s^ = {} // the model starts from the all-zero state
    prev_state = {}
    last_result = {}
    tf.init(s)
    return true
}

apply_step :: proc(s: ^tf.State, a: Action) -> bool {
    switch act in a {
    case Action_Init:
        begin(s)
        tf.init(s)
    case Action_Open:
        slot, ok := slot_of(act.value)
        if !ok { return false }
        begin(s)
        last_result = {applied = true, ok = tf.open_tab(s, slot)}
    case Action_Close:
        slot, ok := slot_of(act.value)
        if !ok { return false }
        begin(s)
        last_result = {applied = true, ok = tf.close_tab(s, slot)}
    case Action_Focus:
        slot, ok := slot_of(act.value)
        if !ok { return false }
        begin(s)
        last_result = {applied = true, ok = tf.focus_tab(s, slot)}
    case Action_Start:
        slot, ok := slot_of(act.value)
        if !ok { return false }
        begin(s)
        last_result = {applied = true, ok = tf.start_load(s, slot)}
    case Action_Complete:
        slot, ok := slot_of(act.value.slot)
        if !ok || !in_u32(act.value.req) || !in_u32(act.value.version) { return false }
        begin(s)
        last_result = {applied = true, ok = tf.complete_load(s, slot, u32(act.value.req), u32(act.value.version))}
    case:
        return false
    }
    return true
}

compare_tab :: proc(diffs: ^[dynamic]q.Field_Diff, path: string, e: Tab, n: tf.Tab) -> bool {
    ok := q.check_field(diffs, fmt.tprintf("%s.status", path), status_expected(e.status), status_native(n.status))
    ok = q.check_field(diffs, fmt.tprintf("%s.epoch", path), e.epoch, i64(n.epoch)) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.pending_epoch", path), e.pending_epoch, i64(n.pending_epoch)) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.doc_version", path), e.doc_version, i64(n.doc_version)) && ok
    return ok
}

compare_state :: proc(diffs: ^[dynamic]q.Field_Diff, path: string, e: State, n: tf.State) -> bool {
    ok := compare_tab(diffs, fmt.tprintf("%s.tab0", path), e.tab0, n.tab0)
    ok = compare_tab(diffs, fmt.tprintf("%s.tab1", path), e.tab1, n.tab1) && ok
    ok = compare_tab(diffs, fmt.tprintf("%s.tab2", path), e.tab2, n.tab2) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.active", path), active_expected(e.active), active_native(n.active)) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.next_epoch", path), e.next_epoch, i64(n.next_epoch)) && ok
    return ok
}

compare :: proc(s: ^tf.State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := compare_state(diffs, "st", e.st, s^)
    ok = compare_state(diffs, "prev", e.prev, prev_state) && ok
    ok = q.check_field(diffs, "result", result_text_expected(e.result), result_text_native(last_result)) && ok
    // the native code wraps silently, so the model must never report a fault on a trace
    ok = q.check_field(diffs, "faulted", e.faulted, false) && ok
    return ok
}

action_name :: proc(a: Action) -> string {
    switch _ in a {
    case Action_Init:     return "Init"
    case Action_Open:     return "Open"
    case Action_Close:    return "Close"
    case Action_Focus:    return "Focus"
    case Action_Start:    return "Start"
    case Action_Complete: return "Complete"
    }
    return "?"
}

main :: proc() {
    driver := q.Driver(tf.State, Expected, Action){
        name            = "tab_focus",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply_init,
        apply_step      = apply_step,
        compare         = compare,
        action_name     = action_name,
    }
    os.exit(q.run_cli(driver))
}
