package adv_tests

import ir ".."
import "core:fmt"
import "core:os"
import "core:testing"

@(test)
contract_outcomes :: proc(t: ^testing.T) {
    folder := os.get_env_alloc("RAVEN_CONTRACT_FIXTURE", context.temp_allocator)
    if folder == "" do folder = "tests/ir_contracts"
    mode := os.get_env_alloc("RAVEN_CONTRACT_VARIANT", context.temp_allocator)
    root := fmt.tprintf("ioext=%s/opaque", folder)
    opts := ir.Options{fragment = .Advanced, contract_roots = {root}, contracts = fmt.tprintf("%s/contracts.json", folder)}
    m := ir.load_path(fmt.tprintf("%s/caller", folder), opts)
    defer ir.destroy_module(m)
    if !ir.module_ok(m) {
        for d in m.diags do testing.expectf(t, false, "%s", ir.format_diagnostic(d))
        testing.expect(t, false, "contract fixture refused")
        return
    }

    for choice in ([2]bool{false, true}) {
        for name in ([3]string{"apply", "requires_probe", "operand_probe"}) {
            // lifetime: this iteration owns the evaluator's initial state.
            state, allocated := ir.value_struct({ir.value_int(4)}, context.temp_allocator)
            if !testing.expect(t, allocated) do return
            args := [2]ir.Value{ir.value_int(0), ir.value_bool(choice)}
            arg_start := 0 if name == "operand_probe" else 1
            result, fault, ok := ir.call_proc_with(m, name, &state, args[arg_start:], {}, context.temp_allocator)
            testing.expect(t, ok)
            switch name {
            case "apply":
                if mode == "leak" {
                    testing.expect_value(t, fault.kind, ir.Fault_Kind.Memory_Leak)
                    testing.expect_value(t, state.fields[0].i, i128(4))
                } else {
                    testing.expect_value(t, fault.kind, ir.Fault_Kind.None)
                    testing.expect_value(t, state.fields[0].i, i128(9))
                    testing.expect_value(t, result.i, i128(7 if choice || mode == "failure" else 3))
                }
            case "requires_probe":
                testing.expect_value(t, fault.kind, ir.Fault_Kind.Contract_Precondition)
                testing.expect_value(t, state.fields[0].i, i128(4))
            case "operand_probe":
                testing.expect_value(t, fault.kind, ir.Fault_Kind.Div_By_Zero)
                testing.expect_value(t, state.fields[0].i, i128(4))
            }
        }
        for second in ([2]bool{false, true}) {
            result, fault, ok := ir.call_proc_with(m, "independent", nil, {ir.value_bool(choice), ir.value_bool(second)}, {}, context.temp_allocator)
            testing.expect(t, ok && fault.kind == .None)
            testing.expect_value(t, result.i, (i128(2) if choice else 0) + (i128(1) if second else 0))
        }
    }
    result, fault, ok := ir.call_proc_with(m, "echo", nil, {ir.value_int(255)}, {}, context.temp_allocator)
    testing.expect(t, ok && fault.kind == .None)
    testing.expect_value(t, result.i, i128(255))
}

@(test)
contract_pure_collection :: proc(t: ^testing.T) {
    opts := ir.Options{fragment = .Advanced, allow_odin = {"mathlib=tests/ir_contracts/pure"}}
    m := ir.load_path("tests/ir_contracts/pure_caller", opts)
    defer ir.destroy_module(m)
    if !testing.expect(t, ir.module_ok(m)) do return
    testing.expect_value(t, len(m.contract_assumptions), 0)
    for input in ([5]i128{0, 1, 127, 128, 255}) {
        value, allocated := ir.value_struct({ir.value_int(input)}, context.temp_allocator)
        if !testing.expect(t, allocated) do return
        result, fault, ok := ir.call_proc_with(m, "twice", nil, {value}, {}, context.temp_allocator)
        testing.expect(t, ok && fault.kind == .None)
        testing.expect_value(t, result.i, input * 2 % 256)
    }
}
