package main

// Native replay of real Quint traces of specs/bounded_layout_spec.qnt.
//
// The transition model in the trace is extracted from bounded_layout.odin by raven-ir
// (specs/extracted/bounded_layout.qnt). This runner applies each action of the trace
// to the *compiled* Odin package and compares every field of the resulting state, the
// returned value and the previous state kept by the harness. Agreement on every step
// means the extraction and the native code behave identically on that trace; any
// difference fails with the step, the action and the field.
//
// Build with the raven attributes ignored by the compiler:
//   odin build examples/bounded_layout/replay -custom-attribute:raven_checked,raven_wrap

import "core:fmt"
import "core:os"
import q "../../../quint-odin"
import bl ".."

Native_Result :: struct {
    applied: bool, // an Applied(...) result (otherwise NoResult)
    ok:      bool,
}

last_result: Native_Result
prev_state: bl.State

// The state the model starts from (ZERO_STATE of the harness).
zero_state :: proc() -> bl.State {
    return bl.State{focused = .Main}
}

pane_of :: proc(p: Pane_Id) -> (bl.Pane_Id, bool) {
    switch _ in p {
    case Pane_Id_Pane_Id_Sidebar:   return .Sidebar, true
    case Pane_Id_Pane_Id_Main:      return .Main, true
    case Pane_Id_Pane_Id_Inspector: return .Inspector, true
    }
    return .Main, false
}

pane_name_expected :: proc(p: Pane_Id) -> string {
    switch _ in p {
    case Pane_Id_Pane_Id_Sidebar:   return "Sidebar"
    case Pane_Id_Pane_Id_Main:      return "Main"
    case Pane_Id_Pane_Id_Inspector: return "Inspector"
    }
    return "?"
}

pane_name_native :: proc(p: bl.Pane_Id) -> string {
    switch p {
    case .Sidebar:   return "Sidebar"
    case .Main:      return "Main"
    case .Inspector: return "Inspector"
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

begin :: proc(s: ^bl.State) {
    prev_state = s^
    last_result = {}
}

apply_init :: proc(s: ^bl.State, a: Action) -> bool {
    act, ok := a.(Action_Init)
    if !ok || !in_u32(act.width) || !in_u32(act.height) || !in_u32(act.gap) { return false }
    s^ = zero_state()
    prev_state = zero_state()
    last_result = {}
    bl.init_layout(s, u32(act.width), u32(act.height), u32(act.gap))
    return true
}

apply_step :: proc(s: ^bl.State, a: Action) -> bool {
    switch act in a {
    case Action_Init:
        if !in_u32(act.width) || !in_u32(act.height) || !in_u32(act.gap) { return false }
        begin(s)
        bl.init_layout(s, u32(act.width), u32(act.height), u32(act.gap))
    case Action_Resize:
        if !in_u32(act.value.width) || !in_u32(act.value.height) { return false }
        begin(s)
        bl.resize_viewport(s, u32(act.value.width), u32(act.value.height))
    case Action_Toggle:
        id, ok := pane_of(act.value)
        if !ok { return false }
        begin(s)
        last_result = {applied = true, ok = bl.toggle_pane(s, id)}
    case Action_DragSidebar:
        if !in_u32(act.value) { return false }
        begin(s)
        last_result = {applied = true, ok = bl.drag_sidebar(s, u32(act.value))}
    case Action_DragInspector:
        if !in_u32(act.value) { return false }
        begin(s)
        last_result = {applied = true, ok = bl.drag_inspector(s, u32(act.value))}
    case Action_FocusNext:
        begin(s)
        bl.focus_next(s)
    case:
        return false
    }
    return true
}

compare_pane :: proc(diffs: ^[dynamic]q.Field_Diff, path: string, e: Pane, n: bl.Pane) -> bool {
    ok := q.check_field(diffs, fmt.tprintf("%s.visible", path), e.visible, n.visible)
    ok = q.check_field(diffs, fmt.tprintf("%s.min_w", path), e.min_w, i64(n.min_w)) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.max_w", path), e.max_w, i64(n.max_w)) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.width", path), e.width, i64(n.width)) && ok
    return ok
}

compare_state :: proc(diffs: ^[dynamic]q.Field_Diff, path: string, e: State, n: bl.State) -> bool {
    ok := q.check_field(diffs, fmt.tprintf("%s.viewport.width", path), e.viewport.width, i64(n.viewport.width))
    ok = q.check_field(diffs, fmt.tprintf("%s.viewport.height", path), e.viewport.height, i64(n.viewport.height)) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.viewport.gap", path), e.viewport.gap, i64(n.viewport.gap)) && ok
    ok = compare_pane(diffs, fmt.tprintf("%s.sidebar", path), e.sidebar, n.sidebar) && ok
    ok = compare_pane(diffs, fmt.tprintf("%s.main", path), e.main, n.main) && ok
    ok = compare_pane(diffs, fmt.tprintf("%s.inspector", path), e.inspector, n.inspector) && ok
    ok = q.check_field(diffs, fmt.tprintf("%s.focused", path), pane_name_expected(e.focused), pane_name_native(n.focused)) && ok
    return ok
}

compare :: proc(s: ^bl.State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := compare_state(diffs, "st", e.st, s^)
    ok = compare_state(diffs, "prev", e.prev, prev_state) && ok
    ok = q.check_field(diffs, "result", result_text_expected(e.result), result_text_native(last_result)) && ok
    // the native code wraps silently, so the model must never report a fault on a trace
    ok = q.check_field(diffs, "faulted", e.faulted, false) && ok
    return ok
}

action_name :: proc(a: Action) -> string {
    switch _ in a {
    case Action_Init:          return "Init"
    case Action_Resize:        return "Resize"
    case Action_Toggle:        return "Toggle"
    case Action_DragSidebar:   return "DragSidebar"
    case Action_DragInspector: return "DragInspector"
    case Action_FocusNext:     return "FocusNext"
    }
    return "?"
}

main :: proc() {
    driver := q.Driver(bl.State, Expected, Action){
        name            = "bounded_layout",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply_init,
        apply_step      = apply_step,
        compare         = compare,
        action_name     = action_name,
    }
    os.exit(q.run_cli(driver))
}
