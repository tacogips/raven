package adv_tests

import ir ".."
import "base:runtime"
import "core:log"
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
pointer_faults_preserve_caller :: proc(t: ^testing.T) {
    module := ir.load_path("tests/ir_pointers/fixture", ir.Options{fragment = .Advanced})
    defer ir.destroy_module(module)
    if !testing.expect(t, ir.module_ok(module)) { return }
    Case :: struct {
        name: string,
        kind: ir.Fault_Kind,
        line, column: int,
    }
    cases := [?]Case{
        {"dead_helper", .Use_After_Free, 14, 12},
        {"dead_write", .Use_After_Free, 22, 5},
        {"null_chain", .Null_Deref, 28, 12},
        {"null_explicit", .Null_Deref, 34, 12},
        {"double_free_field", .Double_Free, 42, 5},
        {"stale_next", .Use_After_Free, 51, 12},
        {"lost_reference", .Memory_Leak, 56, 10},
    }
    values := [4]ir.Value{ir.value_int(6), ir.value_int(11), ir.value_int(13), ir.value_bool(true)}
    for item in cases {
        fields := values
        // lifetime: this test case owns fields through the call and assertions.
        state := ir.Value{kind = .Struct, fields = fields[:]}
        result, fault, ok := ir.call_proc(module, item.name, &state, nil, context.temp_allocator)
        testing.expectf(t, ok && fault.kind == item.kind, "%s: got %v (ok=%v)", item.name, fault, ok)
        testing.expect_value(t, result.kind, ir.Type_Kind.Invalid)
        testing.expect_value(t, fault.span.file, "pointer_faults.odin")
        testing.expect_value(t, fault.span.start_line, item.line)
        testing.expect_value(t, fault.span.start_col, item.column)
        testing.expect(t, raw_data(state.fields) == raw_data(fields[:]))
        for value, i in state.fields {
            testing.expect_value(t, value.i, values[i].i)
        }
    }
    fields := values
    state := ir.Value{kind = .Struct, fields = fields[:]} // lifetime: this test owns fields
    _, fault, ok := ir.call_proc(module, "alias_effect", &state, {ir.value_bool(true)}, mem.nil_allocator())
    testing.expect(t, !ok && fault.kind == .None)
    testing.expect(t, raw_data(state.fields) == raw_data(fields[:]))
    for value, i in state.fields {
        testing.expect_value(t, value.i, values[i].i)
    }
}

when ODIN_TEST {
    @(thread_local)
    pointer_seen: int
    @(thread_local)
    pointer_deny_at: int

    @(private = "file")
    pointer_allocation :: proc(_: int, loc: runtime.Source_Code_Location) -> bool {
        if strings.has_prefix(loc.procedure, "ptr_") || loc.procedure == "push_stmt" ||
           loc.procedure == "hidden_value" || loc.procedure == "new_expr" {
            pointer_seen += 1
            return pointer_seen == pointer_deny_at
        }
        return false
    }

    @(test)
    pointer_refusal_is_atomic :: proc(t: ^testing.T) {
        source := `package small
Box :: struct { p: ^u32 }
get :: proc(p: ^u32) -> u32 { return p^ }
run :: proc() -> u32 {
    a := new(u32)
    b := a
    defer free(b)
    a^ = 7
    box := Box{p = a}
    return get(box.p)
}
`
        options := ir.Options{fragment = .Advanced}
        pointer_seen, pointer_deny_at = 0, 0
        ir.test_deny_alloc = pointer_allocation
        module := ir.load_source("small.odin", source, options)
        ir.test_deny_alloc = nil
        requests := pointer_seen
        if !testing.expect(t, requests > 0 && ir.module_ok(module)) {
            ir.destroy_module(module)
            return
        }
        _, host_fault, called := ir.call_proc(module, "run", nil, nil, mem.nil_allocator())
        testing.expect(t, !called && host_fault.kind == .None)
        quint, _, quint_ok := ir.extract_quint(module, {}, mem.nil_allocator())
        lean, _, lean_ok := ir.extract_lean(module, {}, mem.nil_allocator())
        testing.expect(t, !quint_ok && len(quint) == 0 && !lean_ok && len(lean) == 0)
        ir.destroy_module(module)

        for request in 1..=requests {
            pointer_seen, pointer_deny_at = 0, request
            ir.test_deny_alloc = pointer_allocation
            refused := ir.load_source("small.odin", source, options)
            ir.test_deny_alloc = nil
            rejected := !ir.module_ok(refused)
            _, _, published := ir.call_proc(refused, "run", nil, nil, context.temp_allocator)
            ir.destroy_module(refused)
            testing.expectf(t, pointer_seen >= request && rejected && !published,
                "allocation %d of %d was published", request, requests)
        }
        log.infof("refused %d reached shared lowering allocations", requests)
    }
}
