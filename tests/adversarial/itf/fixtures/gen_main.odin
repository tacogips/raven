package main

// Model-independent runner over whatever `raven-quint codegen` generated next
// to it (Expected, Action, decode_expected, decode_action). run.py copies this
// file into a sandbox package; it is not built in place. Every action is
// accepted and every state "matches", so the exit status reflects the
// generated decoders only. Decoded values are printed for exact-value checks.

import "core:fmt"
import "core:os"
import q "../quint-odin"

State :: struct {}

apply :: proc(s: ^State, a: Action) -> bool {
    fmt.printfln("ACTION %v", a)
    return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    fmt.printfln("EXPECTED %v", e)
    return true
}

main :: proc() {
    driver := q.Driver(State, Expected, Action){
        name            = "generated",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply,
        apply_step      = apply,
        compare         = compare,
    }
    os.exit(q.run_cli(driver))
}
