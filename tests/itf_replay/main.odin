package main

import "core:os"
import q "../../quint-odin"

match :: proc(state: ^int, row: q.Row) -> bool { return true }

main :: proc() {
    state := 0
    model := q.Model(int){matches = match}
    if q.replay(model, &state, os.args[1]) { os.exit(1) }
}
