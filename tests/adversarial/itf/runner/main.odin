package main

// Minimal Driver-based runner for the adversarial shrinker/driver checks.
//
// Model: one i64 register `v`. Rows are {"op": str, "n": int, "v": int}.
//   init  (n must be 0)  v = 0
//   set                  v = n
//   add                  v = v + n
//   bad                  v = v + n + 1   deliberately wrong: stands in for an
//                                        implementation mutant, so a trace
//                                        containing "bad" has a known first
//                                        failing step.
// i64 lets traces carry integers above 2^53, which the two example models
// never do.

import "core:mem"
import "core:os"
import q "../../../../quint-odin"

State :: struct { v: i64 }
Expected :: struct { v: i64 }
Action :: struct { op: string, n: i64 }

FIELDS := []string{"op", "n", "v"}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
    q.require_exact_fields(row, FIELDS) or_return
    r.op = q.expect_string(q.field_value(row, "op")) or_return
    r.n = q.expect_int(q.field_value(row, "n"), i64) or_return
    return
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
    q.require_exact_fields(row, FIELDS) or_return
    r.v = q.expect_int(q.field_value(row, "v"), i64) or_return
    return
}

apply_init :: proc(s: ^State, a: Action) -> bool {
    if a.op != "init" || a.n != 0 { return false }
    s.v = 0
    return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
    switch a.op {
    case "set": s.v = a.n
    case "add": s.v += a.n
    case "bad": s.v += a.n + 1
    case: return false
    }
    return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    return q.check_field(diffs, "v", e.v, s.v)
}

main :: proc() {
    driver := q.Driver(State, Expected, Action){
        name            = "adversarial",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply_init,
        apply_step      = apply_step,
        compare         = compare,
        action_name     = proc(a: Action) -> string { return a.op },
    }
    os.exit(q.run_cli(driver))
}
