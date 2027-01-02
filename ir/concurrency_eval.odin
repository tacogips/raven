package ir

import "core:mem"

@(private = "file")
schedule_loaded :: proc(m: ^Module) -> bool {
    if m == nil || !module_ok(m) || !m.schedule.present {
        return false
    }
    for count, tid in m.schedule.count {
        if count == 0 || count > len(m.schedule.steps[tid]) {
            return false
        }
        for pc in 0..<count {
            step := m.schedule.steps[tid][pc]
            if step.proc_index < 0 || step.proc_index >= len(m.procs) || step.mutex > 1 ||
               step.op < .Lock || step.op > .Idle {
                return false
            }
        }
    }
    return true
}

@(private = "file")
schedule_state_valid :: proc(schedule: Schedule, s: Run_State) -> bool {
    return s.m0 <= 2 && s.m1 <= 2 && s.pc[0] <= schedule.count[0] && s.pc[1] <= schedule.count[1]
}

@(private = "file")
mutex_owner :: proc(s: Run_State, mutex: u8) -> u8 {
    return s.m0 if mutex == 0 else s.m1
}

// The schedule and its procedure indices are owned by m. The caller owns scratch
// and may reset it as soon as the scalar result has been returned.
schedule_step :: proc(m: ^Module, before: Run_State, tid, pc: u8, scratch: mem.Allocator) -> (Run_State, Step_Status, bool) {
    if !schedule_loaded(m) {
        return before, .Invalid, false
    }
    if !schedule_state_valid(m.schedule, before) || tid >= 2 || pc != before.pc[tid] {
        return before, .Invalid, true
    }
    if pc == m.schedule.count[tid] {
        return before, .Done, true
    }
    step := m.schedule.steps[tid][pc]
    owner := mutex_owner(before, step.mutex)
    if step.op == .Lock && owner != 0 {
        return before, (.Double_Lock if owner == tid+1 else .Blocked), true
    }
    if step.op == .Unlock && owner != tid+1 {
        return before, .Unowned, true
    }

    if scratch.procedure == nil {
        return before, .Invalid, false
    }
    // lifetime: the caller's scratch allocator owns the temporary Value fields.
    fields, err := make([]Value, len(schedule_fields), scratch)
    if err != nil {
        return before, .Invalid, false
    }
    fields[0], fields[1] = value_int(i128(before.x)), value_int(i128(before.a))
    fields[2], fields[3] = value_int(i128(before.l0)), value_int(i128(before.l1))
    fields[4], fields[5] = value_int(i128(before.m0)), value_int(i128(before.m1))
    fields[6], fields[7] = value_bool(before.ok0), value_bool(before.ok1)
    value := Value{kind = .Struct, fields = fields}
    // lifetime: this call owns the Value slot. call_proc may replace it using scratch.
    _, fault, ok := call_proc(m, m.procs[step.proc_index].name, &value, nil, scratch)
    if !ok || fault.kind != .None || len(value.fields) != len(schedule_fields) {
        return before, .Invalid, false
    }
    for field, i in value.fields {
        if i < 6 {
            if field.kind != .Int || field.i < 0 || field.i > 255 {
                return before, .Invalid, false
            }
        } else if field.kind != .Bool || field.i < 0 || field.i > 1 {
            return before, .Invalid, false
        }
    }
    next := before
    next.x, next.a = u8(value.fields[0].i), u8(value.fields[1].i)
    next.l0, next.l1 = u8(value.fields[2].i), u8(value.fields[3].i)
    next.m0, next.m1 = u8(value.fields[4].i), u8(value.fields[5].i)
    next.ok0, next.ok1 = value.fields[6].i == 1, value.fields[7].i == 1
    next.pc[tid] += 1
    if step.op == .Lock {
        next.seen01 ||= step.mutex == 1 && before.m0 == tid+1
        next.seen10 ||= step.mutex == 0 && before.m1 == tid+1
    }
    return next, .Advanced, true
}

schedule_flags :: proc(m: ^Module, s: Run_State) -> (complete, deadlock, race, inversion, valid: bool) {
    if !schedule_loaded(m) || !schedule_state_valid(m.schedule, s) {
        return
    }
    complete = true
    deadlock = true
    ops: [2]Thread_Op
    for count, tid in m.schedule.count {
        if s.pc[tid] == count {
            continue
        }
        complete = false
        step := m.schedule.steps[tid][s.pc[tid]]
        ops[tid] = step.op
        deadlock &&= step.op == .Lock && mutex_owner(s, step.mutex) == u8(2-tid)
    }
    deadlock &&= !complete
    race = (ops[0] == .Write_Add && (ops[1] == .Read || ops[1] == .Write_Add)) ||
        (ops[0] == .Read && ops[1] == .Write_Add)
    inversion = s.seen01 && s.seen10
    valid = true
    return
}
