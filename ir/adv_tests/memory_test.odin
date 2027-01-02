package adv_tests

import ir ".."
import "base:runtime"
import "core:mem"
import "core:testing"

@(test)
memory_faults_preserve_caller :: proc(t: ^testing.T) {
    m := ir.load_path("tests/ir_memory/fixture", ir.Options{fragment = .Advanced})
    defer ir.destroy_module(m)
    if !testing.expect(t, ir.module_ok(m)) {
        return
    }
    Case :: struct {
        name: string,
        fault: ir.Fault_Kind,
        file: string,
        line: int,
        column: int,
        args: []ir.Value,
    }
    cases := []Case{
        {"dead_read", .Use_After_Free, "fault_contract.odin", 7, 12, nil},
        {"dead_write", .Use_After_Free, "faults.odin", 7, 5, nil},
        {"dead_resize", .Use_After_Free, "faults.odin", 14, 5, nil},
        {"double_release", .Double_Free, "fault_contract.odin", 13, 11, nil},
        {"double_delete", .Double_Free, "faults.odin", 21, 5, nil},
        {"leak_return", .Memory_Leak, "faults.odin", 26, 5, nil},
        {"leak_exit", .Memory_Leak, "fault_contract.odin", 19, 5, nil},
        {"null_read", .Null_Deref, "faults.odin", 33, 12, nil},
        {"negative_index", .Index_OOB, "faults.odin", 41, 12, nil},
        {"past_end", .Index_OOB, "faults.odin", 49, 12, nil},
        {"too_large", .Capacity_Exceeded, "faults.odin", 55, 5, nil},
        {"first_fault", .Div_By_Zero, "faults.odin", 64, 12, {ir.value_int(0)}},
        {"first_fault", .Double_Free, "faults.odin", 62, 11, {ir.value_int(1)}},
        {"failed_callee", .Use_After_Free, "fault_contract.odin", 7, 12, nil},
    }
    for item in cases {
        state, allocated := ir.value_struct({ir.value_int(6)}, context.temp_allocator)
        if !testing.expect(t, allocated) {
            return
        }
        _, fault, ok := ir.call_proc(m, item.name, &state, item.args, context.temp_allocator)
        testing.expectf(t, ok && fault.kind == item.fault, "%s: expected %v, got %v (%v)", item.name, item.fault, fault.kind, ok)
        testing.expect_value(t, fault.span.file, item.file)
        testing.expect_value(t, fault.span.start_line, item.line)
        testing.expect_value(t, fault.span.start_col, item.column)
        testing.expect_value(t, state.fields[0].i, i128(6))
    }
}

@(test)
memory_host_refusal_is_not_a_fault :: proc(t: ^testing.T) {
    m := ir.load_path("tests/ir_memory/fixture", ir.Options{fragment = .Advanced})
    defer ir.destroy_module(m)
    if !testing.expect(t, ir.module_ok(m)) {
        return
    }
    state, allocated := ir.value_struct({ir.value_int(6)}, context.temp_allocator)
    if !testing.expect(t, allocated) {
        return
    }
    _, fault, ok := ir.call_proc(m, "released", &state, nil, mem.nil_allocator())
    testing.expect(t, !ok)
    testing.expect_value(t, fault.kind, ir.Fault_Kind.None)
    testing.expect_value(t, state.fields[0].i, i128(6))
    _, fault, ok = ir.call_proc(m, "slice_cells", nil, nil, mem.nil_allocator())
    testing.expect(t, !ok)
    testing.expect_value(t, fault.kind, ir.Fault_Kind.None)
    quint, _, quint_ok := ir.extract_quint(m, {}, mem.nil_allocator())
    lean, _, lean_ok := ir.extract_lean(m, {}, mem.nil_allocator())
    testing.expect(t, !quint_ok && len(quint) == 0)
    testing.expect(t, !lean_ok && len(lean) == 0)
}

@(test)
memory_frame_storage_released :: proc(t: ^testing.T) {
    module := ir.load_path("tests/ir_memory/fixture", ir.Options{fragment = .Advanced})
    defer ir.destroy_module(module)
    if !testing.expect(t, ir.module_ok(module)) {
        return
    }
    tracker: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker, context.allocator)
    defer mem.tracking_allocator_destroy(&tracker)
    allocator := mem.tracking_allocator(&tracker) // lifetime: this test owns the tracker
    fields := [1]ir.Value{ir.value_int(6)}
    state := ir.Value{kind = .Struct, fields = fields[:]} // lifetime: this test owns fields

    _, outs, fault, ok := ir.call_proc_borrows(module, "failed_callee", &state, nil, {}, allocator)
    testing.expect(t, ok && fault.kind == .Use_After_Free && len(outs) == 0)
    testing.expect_value(t, state.fields[0].i, i128(6))
    testing.expect_value(t, len(tracker.allocation_map), 0)

    result, success_fault, called := ir.call_proc(module, "released", &state, nil, allocator)
    if !testing.expect(t, called && success_fault.kind == .None) {
        return
    }
    testing.expect_value(t, result.i, i128(7))
    testing.expect_value(t, state.fields[0].i, i128(42))
    testing.expect_value(t, len(tracker.allocation_map), 1)
    delete(state.fields, allocator)
    testing.expect_value(t, len(tracker.allocation_map), 0)
}

@(test)
scalar_defer_uses_advanced_backend :: proc(t: ^testing.T) {
    source := `package scoped
f :: proc() -> u32 {
    digit: u32 = 3
    defer digit = 7
    return digit
}
`
    module := ir.load_source("scoped.odin", source, ir.Options{fragment = .Advanced})
    defer ir.destroy_module(module)
    if !testing.expect(t, ir.module_ok(module)) {
        return
    }
    testing.expect(t, ir.module_is_advanced(module))
    result, fault, ok := ir.call_proc(module, "f", nil, nil, context.temp_allocator)
    testing.expect(t, ok && fault.kind == .None)
    testing.expect_value(t, result.i, i128(3))
}

when ODIN_TEST {
    @(private = "file")
    @(thread_local)
    memory_request_to_deny: int

    @(private = "file")
    deny_memory_expression :: proc(size: int, location: runtime.Source_Code_Location) -> bool {
        if size != size_of(ir.Expr) || location.procedure != "new_expr" {
            return false
        }
        memory_request_to_deny -= 1
        return memory_request_to_deny == 0
    }

    @(test)
    memory_refused_lowering_is_not_published :: proc(t: ^testing.T) {
        source := `package refused
f :: proc() -> u32 {
    p := new(u32)
    defer free(p)
    p^ = 7
    return p^
}
`
        for request in 1..=24 {
            memory_request_to_deny = request
            ir.test_deny_alloc = deny_memory_expression
            module := ir.load_source("refused.odin", source, ir.Options{fragment = .Advanced})
            ir.test_deny_alloc = nil
            testing.expect(t, memory_request_to_deny <= 0)
            testing.expect(t, !ir.module_ok(module))
            _, _, called := ir.call_proc(module, "f", nil, nil, context.temp_allocator)
            testing.expect(t, !called)
            ir.destroy_module(module)
        }
    }
}
