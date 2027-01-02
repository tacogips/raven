package ir

import "core:mem"

@(private)
eval_memory_check :: proc(ev: ^Interp, fr: ^Frame, n: Memory_Check, sp: Source_Span) -> Fault {
    condition, fault := eval_expr(ev, fr, n.condition)
    if fault.kind != .None {
        return fault
    }
    if condition.i == 0 {
        return Fault{n.fault, sp}
    }
    return {}
}

// Only published values survive an owned-memory or cleanup call. The backing
// allocator supplies the frame arena and the final copies separately.
@(private)
eval_cleanup_call :: proc(m: ^Module, p: ^Proc_Decl, state: ^Value, args: []Value, opts: Eval_Options,
                          backing: mem.Allocator, budget: ^Vector_Budget, outs: ^[]Value) -> (Value, Fault, bool) {
    refused := false
    gate := Alloc_Gate{inner = backing, refused = &refused} // lifetime: this call owns the refusal flag
    watched := gate_allocator(&gate)
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, watched, watched)
    defer mem.dynamic_arena_destroy(&arena)
    // lifetime: this call owns the arena until staging and publication finish
    allocator := mem.dynamic_arena_allocator(&arena)
    ev := Interp{m = m, alloc = allocator, opts = opts, budget = budget}
    staged: Value
    staged_state: ^Value // lifetime: this call owns staged
    if state != nil {
        copied: bool
        staged, copied = clone_value(state^, allocator)
        if !copied {
            return {}, {}, false
        }
        staged_state = &staged
    }
    // Effect analysis excludes caller-backed mutable slices, so all writes are staged.
    staged_outs: []Value // lifetime: the arena owns the callee's local frame
    staged_out_ptr := &staged_outs if outs != nil else nil // lifetime: this call owns the slice descriptor
    result, fault := exec_proc(&ev, p, staged_state, args, nil, {}, staged_out_ptr)
    if refused || ev.refused || budget != nil && budget.exhausted {
        return {}, {}, false
    }
    if !tx_decide(fault.kind).commit {
        return {}, fault, true
    }
    return publish_cleanup_call(backing, state, staged, result, outs, staged_outs)
}

@(private = "file")
publish_cleanup_call :: proc(backing: mem.Allocator, state: ^Value, staged, result: Value,
                             outs: ^[]Value, staged_outs: []Value) -> (Value, Fault, bool) {
    published, ok := clone_value(result, backing)
    if !ok {
        return {}, {}, false
    }
    next_state, state_ok := clone_value(staged, backing)
    if !state_ok {
        release_value(published, backing)
        return {}, {}, false
    }
    if outs != nil {
        next_outs, outs_ok := clone_value(Value{kind = .Array, elems = staged_outs}, backing)
        if !outs_ok {
            release_value(next_state, backing)
            release_value(published, backing)
            return {}, {}, false
        }
        outs^ = next_outs.elems
    }
    if state != nil {
        state^ = next_state
    }
    return published, {}, true
}
