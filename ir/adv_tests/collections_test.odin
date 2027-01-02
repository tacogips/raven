package adv_tests

import ir ".."
import "base:runtime"
import "core:strings"
import "core:fmt"
import "core:testing"

@(test)
collections_rollback :: proc(t: ^testing.T) {
    m := load_adv(t, "tests/ir_collections/sample")
    defer ir.destroy_module(m)
    if !ir.module_ok(m) {
        return
    }
    cases := [?]struct {name: string, kind: ir.Fault_Kind} {
        {"assert_fault", .Type_Assertion},
        {"append_fault", .Capacity_Exceeded},
        {"map_fault", .Capacity_Exceeded},
        {"string_fault", .Slice_OOB},
        {"pop_fault", .Index_OOB},
        {"wide_index_fault", .Index_OOB},
        {"remove_fault", .Index_OOB},
        {"view_fault", .Index_OOB},
    }
    for row in cases {
        state := vstruct(vi(41))
        // lifetime: the call borrows state from this iteration and returns in the test arena.
        _, fault, called := ir.call_proc(m, row.name, &state, nil, context.temp_allocator)
        testing.expectf(t, called && fault.kind == row.kind && fault.span.start_line > 0,
            "unexpected fault for %s: %v", row.name, fault)
        testing.expect_value(t, state.fields[0].i, i128(41))
    }
    state := vstruct(vi(41))
    ret, fault := call(t, m, "optional_return", &state)
    testing.expect_value(t, fault, ir.Fault_Kind.None)
    testing.expect_value(t, ret.i, i128(0))
    testing.expect_value(t, state.fields[0].i, i128(5))
}


when ODIN_TEST {
    @(thread_local)
    collection_fail_at, collection_requests: int

    collection_deny :: proc(size: int, loc: runtime.Source_Code_Location) -> bool {
        if strings.has_prefix(loc.procedure, "collection_") || loc.procedure == "lower_collection_union" {
            collection_requests += 1
            return collection_requests == collection_fail_at
        }
        return false
    }

    @(test)
    collections_allocation_refusals :: proc(t: ^testing.T) {
        source :: #load("../../tests/ir_collections/sample/collections.odin", string) + "\n" +
            #load("../../tests/ir_collections/sample/witnesses.odin", string)[len("package collections\n"):]
        defer ir.test_deny_alloc = nil
        collection_fail_at, collection_requests = 0, 0
        ir.test_deny_alloc = collection_deny
        baseline := ir.load_source("collections.odin", source, ADV)
        ir.test_deny_alloc = nil
        baseline_ok := ir.module_ok(baseline)
        ir.destroy_module(baseline)
        total := collection_requests
        if !testing.expect(t, baseline_ok && total > 0) {
            return
        }
        for nth in 1 ..= total {
            collection_fail_at, collection_requests = nth, 0
            ir.test_deny_alloc = collection_deny
            m := ir.load_source("collections.odin", source, ADV)
            ir.test_deny_alloc = nil
            refused := !ir.module_ok(m)
            ir.destroy_module(m)
            testing.expectf(t, collection_requests >= nth && refused,
                "collection allocation %d was not refused or the module passed", nth)
        }
        fmt.printf("Refused each of %d bounded value allocation requests\n", total)
    }
}
